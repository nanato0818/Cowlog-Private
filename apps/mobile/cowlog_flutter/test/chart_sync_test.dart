import 'dart:io';
import 'dart:convert';
import 'package:cowlog_flutter/cow_profile_book.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/services/member.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image/image.dart' as image;

class Farm extends Member {
  Farm() : super('', '');
  Map<String, dynamic> saved = {'version': 1};
  @override
  Future<Map<String, dynamic>> api(
    String path, {
    Map<String, dynamic>? body,
    bool deleting = false,
  }) async {
    if (body != null) {
      if (body['expected_version'] != saved['version']) {
        throw const FormatException('競合');
      }
      saved = {...body, 'version': saved['version'] + 1};
    }
    return saved;
  }

  Cow get cow => Cow.fromJson({
    'id': 'test',
    'name': saved['name'] ?? 'こむぎ',
    'number': '0199',
    'status': 'normal',
    'profile_version': saved['version'],
    'has_chart': saved['version'] > 1,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'legacy data stays local until confirmed and merges other days',
    () async {
      SharedPreferences.setMockInitialValues({});
      final farm = Farm();
      final local = CowProfileBook('legacy');
      await local.saveRecord(
        'test',
        CowMeasurementRecord(DateTime(2026, 1, 2), {CowMetric.milk: 24}),
      );
      final first = CowProfileBook('other', remote: farm);
      await first.sync([farm.cow]);
      await first.saveRecord(
        'test',
        CowMeasurementRecord(DateTime(2026, 1, 1), {CowMetric.milk: 19}),
      );
      final migrated = CowProfileBook('legacy', remote: farm);
      await migrated.sync([farm.cow]);
      expect(migrated.hasLegacy('test'), isTrue);
      expect(farm.saved['records'], hasLength(1));
      await migrated.shareLegacy('test');
      expect(farm.saved['records'], hasLength(2));
      expect(migrated.hasLegacy('test'), isFalse);
    },
  );
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'two farm members synchronize photo, measurements and name; stale writes fail',
    () async {
      SharedPreferences.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('chart-test');
      addTearDown(() => dir.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => dir.path);
      final farm = Farm();
      final a = CowProfileBook('a', remote: farm),
          b = CowProfileBook('b', remote: farm);
      await a.sync([farm.cow]);
      await b.sync([farm.cow]);
      await a.saveFields('test', {CowProfileField.name: 'すず'});
      await expectLater(
        b.saveFields('test', {CowProfileField.name: 'もも'}),
        throwsFormatException,
      );
      await b.sync([farm.cow]);
      expect(b.entry('test').value(farm.cow, CowProfileField.name), 'すず');
      await b.saveRecord(
        'test',
        CowMeasurementRecord(DateTime(2026, 1, 12), {CowMetric.milk: 19.5}),
      );
      await a.sync([farm.cow]);
      expect(a.entry('test').records.single.values[CowMetric.milk], 19.5);
      await a.savePhoto(
        'test',
        image.encodePng(image.Image(width: 4, height: 4)),
      );
      expect(image.decodeJpg(base64Decode(farm.saved['photo'])), isNotNull);
      await b.sync([farm.cow]);
      expect(File(b.photoPath('test')!).existsSync(), true);
      await b.savePhoto('test', null);
      await a.sync([farm.cow]);
      expect(a.photoPath('test'), null);
      await a.clearLocal();
      expect(a.entry('test').records, isEmpty);
    },
  );
}
