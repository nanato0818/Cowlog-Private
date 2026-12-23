import 'package:cowlog_flutter/pasture_activity.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Monthly demo adds new grazing locations and valid minute fixes',
    () async {
      final now = DateTime.utc(2026, 12, 11, 8);
      final totals = {
        for (final days in [1, 7, 30]) days: PastureActivity(),
      };
      for (var age = 0; age < 30; age++) {
        final date = DateTime(2026, 12, 11 - age);
        final day = PastureActivity();
        for (var cow = 1; cow <= 8; cow++) {
          final id = 'demo-$cow';
          final records = DemoData.history(
            cowId: id,
            date: date,
            asOf: now,
          ).measurements;
          if (records.isNotEmpty) expect(records.first.intervalSeconds, 60);
          day.add(id, date, 0, records);
        }
        for (final t in totals.entries.where((e) => age < e.key)) {
          t.value.includeDay(day, age);
        }
      }
      expect(totals[30]!.fixCount, greaterThan(285000));
      for (final d in [1, 7, 30]) {
        final t = totals[d]!;
        await t.render();
        // ignore: avoid_print
        print('$d days: ${t.fixCount} fixes, ${t.cells.length} grazing cells');
      }
      for (final pair in [(1, 7), (7, 30)]) {
        final shorter = totals[pair.$1]!, longer = totals[pair.$2]!;
        expect(longer.cells.length, greaterThan(shorter.cells.length));
        expect(longer.heat, isNot(orderedEquals(shorter.heat)));
        expect(longer.tracks, isNot(orderedEquals(shorter.tracks)));
      }
    },
  );
}
