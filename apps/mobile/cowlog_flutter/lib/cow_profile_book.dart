import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'services/member.dart';
import 'package:image/image.dart' as image;

Uint8List _portraitJpeg(Uint8List bytes) {
  final raw = image.decodeImage(bytes);
  if (raw == null) {
    throw const FormatException('写真を読み取れません。JPEGまたはPNGを選んでください。');
  }
  final upright = image.bakeOrientation(raw);
  final resized = upright.width > upright.height
      ? image.copyResize(upright, width: 400)
      : image.copyResize(upright, height: 400);
  // Rebuild pixels to keep EXIF and embedded location out of the shared file.
  final clean = image.Image(width: resized.width, height: resized.height);
  image.compositeImage(clean, resized);
  for (final q in [86, 70, 50]) {
    final jpeg = image.encodeJpg(clean, quality: q);
    if (jpeg.length <= 120000) return jpeg;
  }
  throw const FormatException('写真のサイズを小さくしてください。');
}

enum CowProfileField {
  name('名前'),
  herdNumber('管理番号'),
  individualNumber('個体識別番号'),
  breed('品種'),
  birthDate('生年月日'),
  notes('特徴・メモ');

  const CowProfileField(this.label);
  final String label;

  String fromCow(Cow cow) => switch (this) {
    name => cow.displayName,
    herdNumber => cow.number ?? cow.profile?.herdNumber ?? '',
    individualNumber => cow.profile?.individualNumber ?? '',
    breed => cow.profile?.breed ?? '',
    birthDate => cow.profile?.birthDate ?? '',
    notes => cow.profile?.features ?? '',
  };
}

enum CowMetric {
  milk('乳量', 'L'),
  weight('体重', 'kg'),
  height('体高', 'cm'),
  chest('胸囲', 'cm');

  const CowMetric(this.label, this.unit);
  final String label;
  final String unit;
  String format(double value) =>
      '${value.toString().replaceFirst(RegExp(r'\.0$'), '')} $unit';
}

class CowMeasurementRecord {
  const CowMeasurementRecord(this.date, this.values);

  final DateTime date;
  final Map<CowMetric, double> values;

  factory CowMeasurementRecord.fromJson(Map<String, dynamic> json) {
    final values = json['values'] as Map<String, dynamic>;
    return CowMeasurementRecord(DateTime.parse(json['date'] as String), {
      for (final metric in CowMetric.values)
        if (values[metric.name] case final num value) metric: value.toDouble(),
    });
  }

  Map<String, dynamic> toJson() => {
    'date': FarmDate.format(date),
    'values': {for (final item in values.entries) item.key.name: item.value},
  };
}

class CowProfileEntry {
  const CowProfileEntry({
    this.fields = const {},
    this.records = const [],
    this.hiddenSampleDates = const {},
    this.photoName,
    this.iconStyle,
  });

  final CowStyle? iconStyle;
  final String? photoName;
  final Map<CowProfileField, String> fields;
  final List<CowMeasurementRecord> records;
  final Set<String> hiddenSampleDates;

  String value(Cow cow, CowProfileField field) =>
      fields[field] ?? field.fromCow(cow);

  factory CowProfileEntry.fromJson(Map<String, dynamic> json) {
    final fields = json['fields'] as Map<String, dynamic>;
    return CowProfileEntry(
      hiddenSampleDates:
          (json['hiddenSampleDates'] as List?)?.cast<String>().toSet() ?? {},
      iconStyle: json['iconStyle'] == null
          ? null
          : CowStyle.fromWire(json['iconStyle']),
      photoName: json['photo'] as String?,
      fields: {
        for (final field in CowProfileField.values)
          if (fields[field.name] case final String value) field: value,
      },
      records: [
        for (final record in json['records'] as List<dynamic>)
          CowMeasurementRecord.fromJson(record as Map<String, dynamic>),
      ]..sort((a, b) => b.date.compareTo(a.date)),
    );
  }

  Map<String, dynamic> toJson() => {
    if (hiddenSampleDates.isNotEmpty)
      'hiddenSampleDates': hiddenSampleDates.toList(),
    if (iconStyle != null) 'iconStyle': iconStyle!.name,
    if (photoName != null) 'photo': photoName,
    'fields': {for (final field in fields.entries) field.key.name: field.value},
    'records': records.map((record) => record.toJson()).toList(),
  };
}

/// The demo stays local. Signed-in users share versioned farm records.
class CowProfileBook extends ChangeNotifier {
  CowProfileBook(
    String scope, {
    this.sampleRecords,
    this.remote,
    this.afterSave,
  }) : _key = 'cowlog_profile_book.v1:$scope';

  final Member? remote;
  final Future<void> Function()? afterSave;
  final _versions = <String, int>{};
  final _legacy = <String>{};
  bool hasLegacy(String id) => _legacy.contains(id);
  Future<void> shareLegacy(String id) =>
      _save(id, (entry) => entry, sharing: true);
  int? revision(String id) => _versions[id];
  final _cows = <String, Cow>{};
  String _path(String id) => 'v1/cows/${Uri.encodeComponent(id)}/chart';

  Future<void> clearLocal() async {
    await load();
    for (final id in _entries.keys) {
      final path = photoPath(id);
      if (path != null) await _removePortrait(path);
    }
    for (final key
        in _preferences?.getKeys().where(
              (k) => k.startsWith('$_key:version:'),
            ) ??
            <String>[]) {
      await _preferences?.remove(key);
    }
    _entries.clear();
    _versions.clear();
    await _preferences?.remove(_key);
    await _preferences?.remove('$_key:pending-photo');
  }

  Future<void> _removePortrait(String path) async {
    try {
      await File(path).parent.delete(recursive: true);
    } on FileSystemException {
      /* Already removed. */
    }
  }

  Future<String> _writePortrait(Uint8List bytes) async {
    _photoDir ??= await _directory();
    final dir = await _photoDir!.createTemp('portrait-');
    await File('${dir.path}/image').writeAsBytes(bytes, flush: true);
    return '${dir.path.substring(_photoDir!.path.length + 1)}/image';
  }

  Future<void> sync(List<Cow> cows) async {
    if (remote == null) return;
    await load();
    if (_saving) return;
    _saving = true;
    bool failed = false;
    try {
      _cows
        ..clear()
        ..addEntries(cows.map((c) => MapEntry(c.id, c)));
      for (final c in cows) {
        final version = c.profileVersion;
        if (version == null || _versions[c.id] == version) continue;
        try {
          final old = _entries[c.id];
          final previous = photoPath(c.id);
          final cached = _preferences?.getInt('$_key:version:${c.id}');
          if (cached == version &&
              old != null &&
              (previous == null || await File(previous).exists())) {
            _versions[c.id] = version;
            continue;
          }
          CowProfileEntry next;
          if (cached == null && old != null) {
            _legacy.add(c.id);
            _versions[c.id] = version;
            continue;
          }
          if (!c.hasChart) {
            next = const CowProfileEntry();
          } else {
            final data = await remote!.api(_path(c.id));
            if (data['version'] != version) {
              throw const FormatException('個体情報が変更されました');
            }
            final photo = data['photo'] as String?;
            next = CowProfileEntry(
              records: CowProfileEntry.fromJson({
                'fields': <String, dynamic>{},
                'records': data['records'],
              }).records,
              photoName: photo == null
                  ? null
                  : await _writePortrait(base64Decode(photo)),
            );
          }
          if (remote!.deleted) return;
          await _persist(c.id, next, version);
          if (previous != null && previous != photoPath(c.id)) {
            await _removePortrait(previous);
          }
        } catch (_) {
          failed = true;
        }
      }
    } finally {
      _saving = false;
      notifyListeners();
    }
    if (failed) throw const FormatException('個体情報の同期に失敗しました');
  }

  Future<void> _persist(String id, CowProfileEntry next, int? version) async {
    final entries = {..._entries, id: next};
    final data = jsonEncode(
      entries.map((id, entry) => MapEntry(id, entry.toJson())),
    );
    if (!await _preferences!.setString(_key, data)) {
      throw StateError('カルテを保存できません');
    }
    _entries = entries;
    if (version != null) {
      _versions[id] = version;
      await _preferences!.setInt('$_key:version:$id', version);
    }
  }

  Future<int> _publish(String id, CowProfileEntry next) async {
    final cow = _cows[id];
    if (cow == null ||
        cow.profileVersion != _versions[id] ||
        cow.profileVersion == null) {
      throw const FormatException('一覧を更新してから保存してください。');
    }
    String field(CowProfileField f) => next.value(cow, f);
    final name = field(CowProfileField.name);
    final file = next.photoName;
    String? photo;
    if (file != null) {
      if (!RegExp(r'^portrait-[A-Za-z0-9_-]+/image$').hasMatch(file)) {
        throw const FormatException('写真を確認してください');
      }
      final bytes = await File('${_photoDir!.path}/$file').readAsBytes();
      photo = base64Encode(await compute(_portraitJpeg, bytes));
    }
    final result = await remote!.api(
      _path(id),
      body: {
        'expected_version': cow.profileVersion,
        'number': field(CowProfileField.herdNumber),
        'name': name == cow.number ? '' : name,
        'profile': {
          'individual_number': field(CowProfileField.individualNumber),
          'breed': field(CowProfileField.breed),
          'birth_date': field(CowProfileField.birthDate),
          'features': field(CowProfileField.notes),
        },
        'cow_style': (next.iconStyle ?? cow.style).name,
        'photo': photo,
        'records': next.records.map((r) => r.toJson()).toList(),
      },
    );
    return result['version'] as int;
  }

  final String _key;
  final List<CowMeasurementRecord> Function(String)? sampleRecords;
  Map<String, CowProfileEntry> _entries = {};
  Future<void>? _initialLoad;
  SharedPreferences? _preferences;
  bool _saving = false;
  Directory? _photoDir;
  String? photoPath(String id) {
    final name = entry(id).photoName;
    if (name == null ||
        _photoDir == null ||
        !RegExp(r'^portrait-[A-Za-z0-9_-]+/image$').hasMatch(name)) {
      return null;
    }
    return '${_photoDir!.path}/$name';
  }

  Future<Directory> _directory() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/cow-portraits').create(recursive: true);
  }

  Future<void> pickPhoto(String id, ImageSource source) async {
    await load();
    final prefs = _preferences;
    if (prefs == null) throw StateError('カルテを保存できません');
    final pending = '$_key:pending-photo';
    if (Platform.isAndroid && !await prefs.setString(pending, id)) {
      throw StateError('写真を準備できません');
    }
    try {
      final photo = await ImagePicker().pickImage(
        source: source,
        maxWidth: 640,
        maxHeight: 640,
        imageQuality: 85,
        requestFullMetadata: false,
      );
      if (photo != null) await savePhoto(id, await photo.readAsBytes());
    } finally {
      if (Platform.isAndroid) await prefs.remove(pending);
    }
  }

  Future<void> _recoverPhoto(SharedPreferences prefs, String id) async {
    try {
      final response = await ImagePicker().retrieveLostData();
      final file = response.files?.firstOrNull;
      if (file != null) await savePhoto(id, await file.readAsBytes());
    } on Exception {
      // Keep the previously saved portrait when an interrupted picker returns no usable file.
    } finally {
      await prefs.remove('$_key:pending-photo');
    }
  }

  Future<void> savePhoto(String id, Uint8List? bytes) async {
    await load();
    _photoDir ??= await _directory();
    final previous = photoPath(id);
    File? file;
    try {
      if (bytes != null) {
        final temp = await _photoDir!.createTemp('portrait-');
        file = File('${temp.path}/image');
        await file.writeAsBytes(bytes, flush: true);
      }
      final name = file?.path.substring(_photoDir!.path.length + 1);
      await _save(
        id,
        (old) => CowProfileEntry(
          iconStyle: old.iconStyle,
          fields: old.fields,
          records: old.records,
          hiddenSampleDates: old.hiddenSampleDates,
          photoName: name,
        ),
      );
    } catch (_) {
      if (file != null) await file.parent.delete(recursive: true);
      rethrow;
    }
    if (previous != null) {
      try {
        await File(previous).parent.delete(recursive: true);
      } on FileSystemException {
        /* The new portrait is already saved. */
      }
    }
  }

  CowProfileEntry entry(String cowId) {
    final raw = _entries[cowId] ?? const CowProfileEntry();
    final samples = sampleRecords?.call(cowId);
    if (samples == null || samples.isEmpty) return raw;
    final occupied = {
      ...raw.hiddenSampleDates,
      for (final r in raw.records) FarmDate.format(r.date),
    };
    return CowProfileEntry(
      fields: raw.fields,
      iconStyle: raw.iconStyle,
      photoName: raw.photoName,
      records: [
        ...raw.records,
        ...samples.where((r) => !occupied.contains(FarmDate.format(r.date))),
      ]..sort((a, b) => b.date.compareTo(a.date)),
    );
  }

  Future<void> load() => _initialLoad ??= _load();

  Future<void> _load() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final data = preferences.getString(_key);
      if (data != null) {
        final entries = jsonDecode(data) as Map<String, dynamic>;
        _entries = entries.map(
          (id, value) => MapEntry(
            id,
            CowProfileEntry.fromJson(value as Map<String, dynamic>),
          ),
        );
      }
      if (_entries.values.any((e) => e.photoName != null)) {
        _photoDir = await _directory();
      }
      _preferences = preferences;
      final id = preferences.getString('$_key:pending-photo');
      if (Platform.isAndroid && id != null) {
        unawaited(_recoverPhoto(preferences, id));
      }
    } catch (_) {
      // Keep unreadable data intact and reject edits until it can be read.
    }
    notifyListeners();
  }

  Future<void> saveFields(
    String cowId,
    Map<CowProfileField, String> fields, {
    CowStyle? iconStyle,
  }) => _save(
    cowId,
    (entry) => CowProfileEntry(
      iconStyle: iconStyle ?? entry.iconStyle,
      fields: fields,
      records: entry.records,
      hiddenSampleDates: entry.hiddenSampleDates,
      photoName: entry.photoName,
    ),
  );

  Future<void> saveRecord(
    String cowId,
    CowMeasurementRecord record, {
    CowMeasurementRecord? previous,
  }) => _save(cowId, (entry) {
    final records = entry.records
        .where((item) => item.date != previous?.date)
        .toList();
    if (previous?.date != record.date &&
        this.entry(cowId).records.any((item) => item.date == record.date)) {
      throw const FormatException('この日付の記録は入力済みです。');
    }
    records.add(record);
    records.sort((a, b) => b.date.compareTo(a.date));
    return CowProfileEntry(
      iconStyle: entry.iconStyle,
      fields: entry.fields,
      records: records,
      hiddenSampleDates: {
        ...entry.hiddenSampleDates,
        if (sampleRecords != null &&
            previous != null &&
            previous.date != record.date)
          FarmDate.format(previous.date),
      },
      photoName: entry.photoName,
    );
  });

  Future<void> _save(
    String cowId,
    CowProfileEntry Function(CowProfileEntry) update, {
    bool sharing = false,
  }) async {
    await load();
    final preferences = _preferences;
    if (preferences == null || _saving) throw StateError('カルテを保存できません');
    _saving = true;
    try {
      var next = update(_entries[cowId] ?? const CowProfileEntry());
      if (_legacy.contains(cowId)) {
        if (!sharing) throw const FormatException('個体情報から端末の記録を共有してください。');
        final existing = await remote!.api(_path(cowId));
        if (existing['version'] != _versions[cowId]) {
          throw const FormatException('更新してからやり直してください。');
        }
        final shared = CowProfileEntry.fromJson({
          'fields': <String, dynamic>{},
          'records': existing['records'],
        });
        final occupied = next.records
            .map((r) => FarmDate.format(r.date))
            .toSet();
        final records = [
          ...next.records,
          ...shared.records.where(
            (r) => !occupied.contains(FarmDate.format(r.date)),
          ),
        ]..sort((a, b) => b.date.compareTo(a.date));
        final photo = existing['photo'] as String?;
        next = CowProfileEntry(
          fields: next.fields,
          iconStyle: next.iconStyle,
          records: records,
          photoName:
              next.photoName ??
              (photo != null
                  ? await _writePortrait(base64Decode(photo))
                  : null),
        );
      }
      final version = remote == null ? null : await _publish(cowId, next);
      await _persist(cowId, next, version);
      _legacy.remove(cowId);
      notifyListeners();
    } finally {
      _saving = false;
      if (remote != null && afterSave != null) unawaited(afterSave!());
    }
  }
}
