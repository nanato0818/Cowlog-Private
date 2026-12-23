import 'dart:async';
import 'dart:math' as math;
import 'dart:io' show SocketException;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../services/member.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../activity_summary.dart' show farmToday;
import '../cow_profile_book.dart';
import '../models.dart';
import '../app_config.dart';
import '../pasture_activity.dart' show PastureActivity;
import 'package:latlong2/latlong.dart' show LatLng;
import '../services/api_client.dart';

const _offlineMessage = '通信できません。保存済みデータを表示中';

class AppStore extends ChangeNotifier {
  AppStore({this.httpClient, String? readToken, DateTime Function()? clock})
    : _readToken = readToken ?? (httpClient is Member ? 'session' : ''),
      _clock = clock ?? DateTime.now;

  /// Injectable for tests; production uses the default client.
  final http.Client? httpClient;
  final String _readToken;
  final DateTime Function() _clock;
  Member? get member => httpClient is Member ? httpClient as Member : null;
  String get localScope =>
      member == null ? baseUrl : '$baseUrl${member!.scope}';
  Future<void> Function()? logout;
  Dashboard? dashboard;
  String? errorMessage;
  bool isOffline = false;
  bool isLoading = false;
  bool demoMode = true;
  String baseUrl = AppConfig.apiUrl;
  late final profileBook = CowProfileBook(
    demoMode
        ? (member?.review == true ? 'review:$localScope' : 'demo')
        : localScope,
    remote: demoMode ? null : member,
    afterSave: refresh,
    sampleRecords: demoMode ? DemoData.profileRecords : null,
  );

  Future<void> registerPush(Map<String, dynamic> registration) => ApiClient(
    baseUrl: baseUrl,
    token: _readToken,
    httpClient: httpClient,
  ).registerPush(registration);

  Future<void> testPush(String installation) => ApiClient(
    baseUrl: baseUrl,
    token: _readToken,
    httpClient: httpClient,
  ).testPush(installation);

  Future<void>? _refreshJob;
  static const _historyCacheLimit = 100;
  // Insertion-ordered: oldest entries are first.
  // Late collar uploads can change even a completed day.
  final Map<String, (DateTime, CowHistory)> _historyCache = {};

  static List<Cow> sortedCows(Iterable<Cow> cows) {
    final list = cows.toList();
    // Decorate with the original index so the sort is stable.
    final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
    indexed.sort((a, b) {
      final byStatus = a.$2.status.index.compareTo(b.$2.status.index);
      if (byStatus != 0) return byStatus;
      final byNumber = a.$2.displayNumber.compareTo(b.$2.displayNumber);
      return byNumber != 0 ? byNumber : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2];
  }

  /// Anything except an [ApiException] (auth, configuration, bad status) is
  /// treated as a connectivity problem: timeouts, sockets, http client errors.
  static bool isNetworkError(Object error) =>
      error is! ApiException ||
      error is TimeoutException ||
      error is SocketException ||
      error is http.ClientException;

  void clearHistoryCache() => _historyCache.clear();
  bool _savingNumber = false;
  final Map<String, String> _demoNumbers = {};
  final Map<String, CowStyle> _demoStyles = {};
  final Map<String, Cow> _demoAdded = {};
  bool get canManageNumbers => demoMode || member != null;

  Future<List<Collar>> loadCollars() async {
    if (demoMode) {
      return (dashboard ?? DemoData.dashboard()).cows
          .where((c) => c.deviceId != null)
          .map(
            (c) => Collar(
              deviceId: c.deviceId!,
              number: c.displayNumber,
              style: c.style,
              lastSeenAt: c.latestMeasuredAt,
            ),
          )
          .toList();
    }
    return ApiClient(
      baseUrl: baseUrl,
      httpClient: httpClient,
      token: _readToken,
    ).collars();
  }

  Future<void> addCollar(String device, String number, CowStyle style) async {
    device = device.trim();
    number = number.trim();
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}$').hasMatch(device)) {
      throw const ApiException('首輪IDを確認してください');
    }
    if (!RegExp(r'^[0-9]{1,12}$').hasMatch(number)) {
      throw const ApiException('番号は半角数字1〜12桁');
    }
    if (_savingNumber) throw const ApiException('保存中です');
    _savingNumber = true;
    try {
      await _refreshJob;
      if (demoMode) {
        final existing = await loadCollars();
        final same = existing.where((c) => c.deviceId == device).firstOrNull;
        if (same != null && (same.number != number || same.style != style)) {
          throw const ApiException('首輪IDは使用中です');
        }
        if (existing.any((c) => c.deviceId != device && c.number == number)) {
          throw const ApiException('番号は使用中です');
        }
        if (same == null) {
          _demoAdded[device] = Cow(
            id: 'added-$device',
            name: number,
            number: number,
            style: style,
            deviceId: device,
            status: CowStatus.noData,
            reason: '測定データがありません',
          );
        }
      } else {
        await ApiClient(
          baseUrl: baseUrl,
          httpClient: httpClient,
          token: _readToken,
        ).createCollar(device, number, style, _readToken);
        dashboard = null;
      }
      _historyCache.clear();
    } finally {
      _savingNumber = false;
    }
    await refresh();
  }

  Future<void> saveNumber(
    Collar collar,
    String number, {
    CowStyle? style,
  }) async {
    if (!RegExp(r'^[0-9]{1,12}$').hasMatch(number)) {
      throw const ApiException('番号は半角数字1〜12桁で入力してください');
    }
    if (_savingNumber) throw const ApiException('番号を保存中です');
    _savingNumber = true;
    try {
      // Finish any old read before committing/invalidation; never re-cache an old label.
      await _refreshJob;
      if (demoMode) {
        final current = await loadCollars();
        if (current.any(
          (c) => c.deviceId != collar.deviceId && c.number == number,
        )) {
          throw const ApiException('この番号は別の首輪で使用中です');
        }
        _demoNumbers[collar.deviceId] = number;
        if (style != null) _demoStyles[collar.deviceId] = style;
        _historyCache.clear();
      } else {
        await ApiClient(
          baseUrl: baseUrl,
          httpClient: httpClient,
          token: _readToken,
        ).setNumber(collar, number, _readToken, style: style);
        // Remove the in-memory dashboard too; failed refresh cannot show old labels.
        dashboard = null;
      }
      _historyCache.clear();
    } finally {
      _savingNumber = false;
    }
    await refresh();
  }

  Future<DateTime> startRecording(Cow cow) async {
    if (demoMode || !canManageNumbers || cow.deviceId == null) {
      throw const ApiException('この首輪の記録を開始する権限がありません。');
    }
    await _refreshJob;
    final start = await ApiClient(
      baseUrl: baseUrl,
      token: _readToken,
      httpClient: httpClient,
    ).startRecording(cow, _readToken);
    clearHistoryCache();
    await refresh();
    return start;
  }

  String get _pastureScope =>
      'cowlog.pasture.${demoMode ? "demo" : localScope}';
  int pastureDays = 0;
  DateTime? pastureResetAt;
  Future<void> setPastureDays(int days) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setInt('$_pastureScope.days', days)) {
      throw StateError('期間を保存できませんでした');
    }
    pastureDays = days;
    notifyListeners();
  }

  Future<void> resetPasture() async {
    final prefs = await SharedPreferences.getInstance();
    final now = _clock().toUtc();
    if (!await prefs.setInt(
      '$_pastureScope.reset',
      now.millisecondsSinceEpoch,
    )) {
      throw StateError('リセットを保存できませんでした');
    }
    pastureResetAt = now;
    notifyListeners();
  }

  Future<void> initialize({VoidCallback? onDashboardReady}) async {
    final prefs = await SharedPreferences.getInstance();
    final days = prefs.getInt('$_pastureScope.days') ?? 0;
    pastureDays = const [1, 7, 30].contains(days) ? days : 0;
    final reset = prefs.getInt('$_pastureScope.reset');
    if (reset != null) {
      pastureResetAt = DateTime.fromMillisecondsSinceEpoch(reset, isUtc: true);
    }
    await _refresh(onDashboardReady);
  }

  Future<void> refresh() => _refresh(null);

  Future<void> _refresh(VoidCallback? onDashboardReady) {
    if (_savingNumber) return Future.value();
    return _refreshJob ??= _refreshOnce(
      onDashboardReady,
    ).whenComplete(() => _refreshJob = null);
  }

  Future<void> _refreshOnce(VoidCallback? onDashboardReady) async {
    isLoading = true;
    notifyListeners();
    if (demoMode) {
      final demo = DemoData.dashboard();
      dashboard = Dashboard(
        generatedAt: demo.generatedAt,
        notices: demo.notices,
        cows: sortedCows(
          [...demo.cows, ..._demoAdded.values].map(
            (c) => Cow(
              id: c.id,
              name: c.name,
              number: _demoNumbers[c.deviceId] ?? c.displayNumber,
              style: _demoStyles[c.deviceId] ?? c.style,
              deviceId: c.deviceId,
              profile: c.profile,
              recordingStartedAt: c.recordingStartedAt,
              status: c.status,
              reason: c.reason,
              latestMeasuredAt: c.latestMeasuredAt,
              batteryPercent: c.batteryPercent,
              activityRatio: c.activityRatio,
              activityComparison: c.activityComparison,
              gpsReasons: c.gpsReasons,
              activityCheck: c.activityCheck,
              latestPosition: c.latestPosition,
            ),
          ),
        ),
      );
      errorMessage = null;
      isOffline = false;
      isLoading = false;
      notifyListeners();
      return;
    }
    try {
      final client = ApiClient(
        baseUrl: baseUrl,
        token: _readToken,
        httpClient: httpClient,
      );
      final loaded = await client.dashboard();
      dashboard = Dashboard(
        generatedAt: loaded.generatedAt,
        notices: loaded.notices,
        cows: sortedCows(loaded.cows),
      );
      // Keep sync inside the same job so edits and refreshes still serialize.
      // Only the startup overlay can finish early.
      isOffline = client.usedCache;
      errorMessage = client.usedCache ? _offlineMessage : null;
      onDashboardReady?.call();
      if (!client.usedCache && member != null) {
        try {
          await profileBook.sync(loaded.cows);
        } catch (_) {
          errorMessage = '個体情報を同期できませんでした。再読み込みしてください。';
          return;
        }
      }
    } catch (error) {
      if (isNetworkError(error)) {
        isOffline = true;
        errorMessage = _offlineMessage;
      } else {
        isOffline = false;
        errorMessage = error.toString();
      }
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Stream<List<Measurement>> completedHistory(
    String cowId,
    DateTime before,
  ) async* {
    if (demoMode) {
      // The demo treats these thirty complete days as its stored history.
      if (cowId.startsWith('added-')) return;
      for (var offset = 30; offset > 0; offset--) {
        final day = DateTime(before.year, before.month, before.day - offset);
        yield DemoData.history(cowId: cowId, date: day).measurements;
      }
      return;
    }
    yield* ApiClient(
      baseUrl: baseUrl,
      token: _readToken,
      httpClient: httpClient,
    ).completedHistory(cowId: cowId, before: FarmDate.format(before));
  }

  Future<CowHistory> history(
    String cowId,
    DateTime date, {
    bool force = false,
    bool retainRaw = true,
  }) async {
    if (demoMode) {
      if (cowId.startsWith('added-')) {
        return CowHistory(
          cowId: cowId,
          date: FarmDate.format(date),
          measurements: [],
        );
      }
      return DemoData.history(cowId: cowId, date: date);
    }
    final dateText = FarmDate.format(date);
    final key = '$cowId$dateText';
    final cacheable = dateText != FarmDate.format(farmToday(_clock()));
    if (cacheable && !force) {
      final hit = _historyCache[key];
      if (hit != null) {
        final age = _clock().difference(hit.$1);
        if (!age.isNegative && age < const Duration(minutes: 5)) return hit.$2;
      }
    }
    final client = ApiClient(
      baseUrl: baseUrl,
      token: _readToken,
      httpClient: httpClient,
    );
    final result = await client.history(
      cowId: cowId,
      date: dateText,
      persist: retainRaw,
    );
    if (client.usedCache) {
      isOffline = true;
      errorMessage = _offlineMessage;
      notifyListeners();
    } else if (cacheable && retainRaw) {
      _historyCache.remove(key);
      _historyCache[key] = (_clock(), result);
      while (_historyCache.length > _historyCacheLimit) {
        _historyCache.remove(_historyCache.keys.first);
      }
    }
    return result;
  }
}

class DemoData {
  static const _names = ['こむぎ', 'すず', 'あずき', 'モカ', 'ひなた', 'しらゆき', 'つむぎ', 'くるみ'];
  // Fictional walking loops follow the two grazing areas on the farm map.
  static const _mainPasture = [
    (33.49980, 132.67185),
    (33.50003, 132.67216),
    (33.50004, 132.67354),
    (33.50049, 132.67432),
    (33.50077, 132.67527),
    (33.50083, 132.67620),
    (33.50058, 132.67646),
    (33.50080, 132.67620),
    (33.50087, 132.67579),
    (33.50074, 132.67538),
    (33.50036, 132.67510),
    (33.49970, 132.67490),
    (33.49910, 132.67473),
    (33.49853, 132.67486),
    (33.49835, 132.67382),
    (33.49834, 132.67304),
    (33.49792, 132.67305),
    (33.49724, 132.67356),
    (33.49708, 132.67297),
    (33.49762, 132.67272),
    (33.49836, 132.67268),
    (33.49855, 132.67290),
    (33.49867, 132.67326),
    (33.49938, 132.67349),
    (33.49984, 132.67345),
    (33.50002, 132.67242),
    (33.50001, 132.67185),
  ];
  static const _northPasture = [
    (33.50244, 132.67248),
    (33.50246, 132.67299),
    (33.50266, 132.67280),
    (33.50298, 132.67284),
    (33.50279, 132.67325),
    (33.50265, 132.67359),
    (33.50215, 132.67365),
    (33.50235, 132.67331),
    (33.50233, 132.67275),
  ];
  static const _startingLeg = [0, 1, 2, 3, 6, 12, 16, 21];

  static const numbers = [
    '0199',
    '0201',
    '0204',
    '0205',
    '0212',
    '0215',
    '0216',
    '0218',
  ];
  static const statuses = [
    CowStatus.check,
    CowStatus.normal,
    CowStatus.disconnected,
    CowStatus.insufficient,
    CowStatus.learning,
    CowStatus.normal,
    CowStatus.normal,
    CowStatus.normal,
  ];
  static const _birthdays = [
    '2021-04-18',
    '2020-08-23',
    '2022-03-10',
    '2021-11-06',
    '2022-05-14',
    '2019-12-02',
    '2021-06-28',
    '2020-09-15',
  ];
  static const _notes = [
    '額に白いひし形。しらゆきと並んで歩くことが多い。',
    '右耳の下に小さな黒斑。北側の区画で過ごすことが多い。',
    '淡い茶色の毛並み。北側の木陰でよく休む。',
    '全身が黒く、左耳に小さな切れ込みがある。',
    '鼻先が白い。午後になると斜面に上がることが多い。',
    '背中の白い模様が広い。朝はこむぎと一緒に移動する。',
    '左肩に丸い黒斑。群れの先頭を歩くことが多い。',
    '額に短い巻き毛。集合時はゆっくり最後に戻る。',
  ];
  static const _breeds = [
    'ホルスタイン種',
    'ホルスタイン種',
    'ジャージー種',
    '黒毛和種',
    'ジャージー種',
    'ホルスタイン種',
    'ホルスタイン種',
    '黒毛和種',
  ];

  static List<CowMeasurementRecord> profileRecords(String id) {
    final match = RegExp(r'^demo-([1-8])$').firstMatch(id);
    if (match == null) return const [];
    final cow = int.parse(match.group(1)!) - 1;
    final today = farmToday();
    final records = <CowMeasurementRecord>[];
    for (var age = 1; age <= 30; age++) {
      final day = DateTime(today.year, today.month, today.day - age);
      final serial = _dayNumber(day);
      final weighIn = (serial + cow) % 7 == 0;
      final dairy = cow != 3 && cow != 7;
      if (!weighIn && !dairy) continue;
      final random = math.Random(serial * 11 + cow);
      final values = <CowMetric, double>{
        if (dairy)
          CowMetric.milk:
              ((cow == 2 || cow == 4 ? 187 : 263) +
                  cow * 3 +
                  random.nextInt(26) +
                  (12 * math.sin(serial / 4 + cow)).round()) /
              10,
        if (weighIn) ...{
          CowMetric.weight:
              [598, 632, 421, 472, 438, 653, 586, 501][cow] +
              (4 * math.sin(serial / 15 + cow)).roundToDouble() +
              random.nextInt(4),
          CowMetric.height: [
            143,
            147,
            126,
            132,
            128,
            149,
            141,
            135,
          ][cow].toDouble(),
          CowMetric.chest:
              [194, 201, 169, 181, 174, 204, 190, 185][cow].toDouble() +
              random.nextInt(3),
        },
      };
      records.add(CowMeasurementRecord(day, values));
    }
    return records;
  }

  static int _dayNumber(DateTime date) =>
      DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;

  static int _batteryAt(int cow, DateTime observed) {
    // Stagger fictional battery changes so the reading follows the same
    // collar through the month, including its last reception during an outage.
    final hours = observed.toUtc().millisecondsSinceEpoch ~/ 3600000;
    final cycleHours = (34 + cow) * 24;
    return 100 - ((hours + cow * 109) % cycleHours) * 85 ~/ cycleHours;
  }

  static bool _afternoonOutage(int day) => day % 9 == 2;

  static ActivityComparison? _recentBaseline(String id, DateTime now) {
    final ratios = <double>[];
    for (var back = 1; back <= 7; back++) {
      final end = now.subtract(Duration(days: back));
      final start = end.subtract(const Duration(hours: 2));
      var coverage = 0, active = 0;
      for (final m in _window(id, now, start, end)) {
        coverage += m.coverageSeconds;
        active += m.activitySeconds;
      }
      if (coverage >= 5040) ratios.add(active / coverage);
    }
    return ratios.length < 3
        ? null
        : (
            ratio: ratios.reduce((a, b) => a + b) / ratios.length,
            days: ratios.length,
          );
  }

  static const _outage = Duration(hours: 3);

  static List<Measurement> _window(
    String id,
    DateTime now,
    DateTime start,
    DateTime end,
  ) => [
    for (final day in {farmToday(start), farmToday(end)})
      ..._history(
        cowId: id,
        date: day,
        asOf: now,
        after: start,
        through: end,
      ).measurements,
  ];

  static Dashboard dashboard({DateTime? asOf}) {
    final now = asOf ?? DateTime.now();
    final today = farmToday(now);
    return Dashboard(
      generatedAt: now,
      notices: [
        FarmNotice(
          'demo-check',
          'demo-1',
          'こむぎ · 要確認',
          '直近2時間の活動量が普段より低下しています。',
          now.subtract(const Duration(minutes: 5)),
        ),
        FarmNotice(
          'demo-signal',
          'demo-3',
          'あずき · 通信途絶',
          '3時間測定が届いていません。',
          now.subtract(const Duration(minutes: 10)),
        ),
        for (var back = 1; back <= 30; back++)
          if (_afternoonOutage(_dayNumber(today) - back))
            FarmNotice(
              'demo-outage-${_dayNumber(today) - back}',
              'demo-2',
              'すず · 通信途絶',
              '午後の放牧中、首輪からの受信が3時間途切れました。',
              DateTime.utc(today.year, today.month, today.day - back, 8),
            ),
      ],
      cows: List.generate(numbers.length, (i) {
        final id = 'demo-${i + 1}';
        final since = now.subtract(const Duration(hours: 2));
        // The disconnected collar has no recent readings. Include its last
        // two hours of reception for the position, never for today's ratio.
        final end = i == 2 ? now.subtract(_outage) : now;
        final records = _window(
          id,
          now,
          end.subtract(const Duration(hours: 2)),
          end,
        );
        // Longer outages can leave the window without a usable fix.
        if (records.isEmpty ||
            (i != 3 && !records.any((m) => m.hasUsableCoordinate))) {
          records.clear();
          for (final day in [
            DateTime(today.year, today.month, today.day - 1),
            today,
          ]) {
            records.addAll(
              history(cowId: id, date: day, asOf: now).measurements,
            );
          }
        }
        final last = records.last;
        final fix = i == 3
            ? null
            : records.where((m) => m.hasUsableCoordinate).lastOrNull;
        final window = records.where((m) => m.measuredAt.isAfter(since));
        final coverage = window.fold(0, (sum, m) => sum + m.coverageSeconds);
        final active = window.fold(0, (sum, m) => sum + m.activitySeconds);
        return Cow(
          id: 'demo-${i + 1}',
          name: _names[i],
          number: numbers[i],
          style: switch (i) {
            2 || 4 => CowStyle.brown,
            3 || 7 => CowStyle.black,
            _ => CowStyle.holstein,
          },
          deviceId: 'sample-${i + 1}',
          status: statuses[i],
          reason: switch (statuses[i]) {
            CowStatus.check => '直近2時間の活動量が普段より低下しています',
            CowStatus.disconnected => '3時間測定が届いていません。位置は過去の記録です',
            CowStatus.insufficient => '測定に空白があります。活動量の比較には情報が不足しています',
            CowStatus.learning => '普段の活動量を学習中です',
            _ => '行動量に大きな低下はありません',
          },
          profile: CowProfile(
            herdNumber: numbers[i],
            breed: _breeds[i],
            birthDate: _birthdays[i],
            individualNumber: '990000${numbers[i]}',
            features: _notes[i],
          ),
          recordingStartedAt: DateTime.utc(
            today.year,
            today.month,
            today.day - (i == 4 ? 2 : 30),
            -9,
          ),
          latestMeasuredAt: last.measuredAt,
          batteryPercent: _batteryAt(i, last.measuredAt),
          activityComparison: i == 0 ? _recentBaseline(id, now) : null,
          activityRatio: coverage == 0 || i == 3 || i == 4
              ? null
              : active / coverage,
          latestPosition: fix == null
              ? null
              : CowPosition(
                  latitude: fix.latitude!,
                  longitude: fix.longitude!,
                  measuredAt: fix.measuredAt,
                  accuracyM: fix.gpsAccuracyM,
                ),
        );
      }),
    );
  }

  static (double, double) coordinate(int cow, int step) {
    // Two demo cows walk the same circuit, one sample apart.
    if (cow == 5) return coordinate(0, step + 1);
    final north = cow == 1 || cow == 2;
    final loop = north ? _northPasture : _mainPasture;
    final samplesPerLeg = north ? 7 : 6;
    final fromIndex = (step ~/ samplesPerLeg + _startingLeg[cow]) % loop.length;
    final fraction = (step % samplesPerLeg) / samplesPerLeg;
    final (lat, lng) = loop[fromIndex];
    final (nextLat, nextLng) = loop[(fromIndex + 1) % loop.length];
    return (lat + (nextLat - lat) * fraction, lng + (nextLng - lng) * fraction);
  }

  static CowHistory history({
    required String cowId,
    required DateTime date,
    DateTime? asOf,
  }) => _history(cowId: cowId, date: date, asOf: asOf);

  static CowHistory _history({
    required String cowId,
    required DateTime date,
    DateTime? asOf,
    DateTime? after,
    DateTime? through,
  }) {
    final cow = int.parse(cowId.split('-').last) - 1;
    final start = DateTime.utc(date.year, date.month, date.day, -9);
    final now = asOf ?? DateTime.now();
    final serial = _dayNumber(date);
    final age = _dayNumber(farmToday(now)) - serial;
    final data = <Measurement>[];
    if (age >= 0 && age <= (cow == 4 ? 2 : 30)) {
      final random = math.Random(serial * 31 + cow);
      // The pair shares a route, while each animal has its own activity samples.
      final route = math.Random(serial * 31 + (cow == 5 ? 0 : cow));
      final routeCow = cow == 5 ? 0 : cow;
      int boundary(int day) =>
          day * (128 + routeCow * 7) +
          math.Random(day * 31 + routeCow).nextInt(65);
      final origin = boundary(serial);
      final travel = boundary(serial + 1) - origin;
      final morning = 4.5 + route.nextDouble() * 2;
      final afternoon = 13 + route.nextDouble() * 2;
      final share = .35 + route.nextDouble() * .30;
      double progress(double hour, double start, double length) {
        final t = ((hour - start) / length).clamp(0.0, 1.0);
        return t * t * (3 - 2 * t);
      }

      final dawn = 5 + random.nextDouble() * 2;
      final dusk = 15 + random.nextDouble() * 3;
      final baseline = 15 + random.nextInt(34) + cow * 2;
      final intensity = 55 + random.nextInt(80);
      final missedFix = 36 + random.nextInt(180);
      final gapStart = 50 + random.nextInt(165);
      final gapLength = random.nextInt(5) == 0 ? 4 + random.nextInt(13) : 0;

      // Each day has its own grazing lanes. Anchor them inside the same
      // paddock and taper the variation at midnight to join adjacent days.
      final loopSize = (cow == 1 || cow == 2)
          ? _northPasture.length * 7
          : _mainPasture.length * 6;
      final phase = route.nextDouble() * 2 * math.pi;
      final turn = route.nextDouble() * 2 * math.pi;
      final laneWidth =
          (cow == 1 || cow == 2 ? 27 : 68) * (.5 + route.nextDouble());
      late final lane = List.generate(loopSize, (index) {
        final base = coordinate(cow, index);
        final area = PastureActivity.areaAt(LatLng(base.$1, base.$2));
        final angle = 2 * math.pi * index / loopSize;
        final dy = laneWidth * math.sin(phase + 3 * angle) / 111000;
        final dx = laneWidth * math.cos(turn + 2 * angle) / 92800;
        var scale = 1.0;
        while (scale > .02 &&
            PastureActivity.areaAt(
                  LatLng(base.$1 + dy * scale, base.$2 + dx * scale),
                ) !=
                area) {
          scale *= .5;
        }
        return (dy * scale, dx * scale);
      });
      final cutoff = now.subtract(
        cow == 2 ? _outage : Duration(minutes: 1 + cow % 3),
      );
      for (var minute = 0; minute < 1440; minute++) {
        final time = start.add(Duration(minutes: minute));
        if (time.isAfter(cutoff) ||
            (through != null && time.isAfter(through))) {
          break;
        }
        final step = minute ~/ 5;
        if (step >= gapStart && step < gapStart + gapLength) continue;
        if (cow == 1 && _afternoonOutage(serial) && step > 168 && step <= 204) {
          continue;
        }
        final hour = minute / 60;
        final subdued =
            cow == 0 && time.isAfter(now.subtract(const Duration(hours: 2)));
        if (after != null && !time.isAfter(after)) {
          // Preserve the daily activity and accuracy sequence without running
          // the route interpolation and pasture boundary checks.
          random.nextInt(subdued ? 12 : 22);
          random.nextDouble();
          continue;
        }
        // Two main grazing bouts plus slower movement through the rest of the day.
        final portion =
            .80 *
                (share * progress(hour, morning, 4.5) +
                    (1 - share) * progress(hour, afternoon, 5)) +
            .20 * hour / 24;
        final position = origin + travel * portion;
        final index = position.floor() % loopSize;
        final next = (index + 1) % loopSize;
        final blend = position - position.floor();
        final variation = math.min(1.0, math.min(hour, 24 - hour));
        final a = coordinate(cow, index), b = coordinate(cow, next);
        final baseLat = a.$1 + (b.$1 - a.$1) * blend;
        final baseLng = a.$2 + (b.$2 - a.$2) * blend;
        final dy =
            (lane[index].$1 * (1 - blend) + lane[next].$1 * blend) * variation;
        final dx =
            (lane[index].$2 * (1 - blend) + lane[next].$2 * blend) * variation;
        var point = (baseLat + dy, baseLng + dx);
        if (PastureActivity.areaAt(LatLng(point.$1, point.$2))?.use != '放牧地') {
          point = (baseLat, baseLng);
        }
        final missing = (cow == 3 && age == 0) || step == missedFix;
        final peaks =
            math.exp(-math.pow((hour - dawn) / 2.3, 2)) +
            math.exp(-math.pow((hour - dusk) / 2.8, 2));
        final covered = missing ? 0 : 60;
        final active = subdued
            ? random.nextInt(12)
            : (baseline + intensity * peaks + random.nextInt(22)).round();
        data.add(
          Measurement(
            measuredAt: time,
            latitude: missing ? null : point.$1,
            longitude: missing ? null : point.$2,
            gpsAccuracyM: 6 + random.nextDouble() * 8,
            activitySeconds: (active * covered / 300).round().clamp(0, covered),
            coverageSeconds: covered,
            intervalSeconds: 60,
          ),
        );
      }
    }
    return CowHistory(
      cowId: cowId,
      date: FarmDate.format(date),
      measurements: data,
    );
  }
}
