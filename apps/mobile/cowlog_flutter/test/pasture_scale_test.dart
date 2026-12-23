import 'package:cowlog_flutter/farm_map.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/pasture_activity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('20 collars for 30 days, rendering the final rolling week', () async {
    final data = PastureActivity();
    int generated = 0;
    final watch = Stopwatch()..start();
    for (int d = 0; d < 30; d++) {
      final day = DateTime.utc(2026, 10, d + 1);
      final daily = PastureActivity();
      for (int cow = 0; cow < 20; cow++) {
        final p = FarmMap.areas[cow % FarmMap.areas.length].labelPosition;
        final records = List.generate(
          5760,
          (i) => Measurement(
            measuredAt: day.add(Duration(seconds: 15 * i)),
            latitude: p.latitude + (i % 3) * .00004,
            longitude: p.longitude,
            gpsAccuracyM: 8,
            intervalSeconds: 15,
            coverageSeconds: 15,
            activitySeconds: 3,
          ),
        );
        generated += records.length;
        if (d >= 23) daily.add('$cow', day, 0, records);
      }
      if (d >= 23) data.includeDay(daily, 29 - d);
    }
    expect(generated, 3456000);
    expect(data.cells.values.fold<int>(0, (v, c) => v + c.fixes), 806400);
    expect(data.cells.values.expand((c) => c.days).toSet().length, 7);
    await data.render();
    expect(data.heat, isNotEmpty);
    expect(data.tracks, isNotEmpty);
    // ignore: avoid_print
    print(
      'Synthetic month + final 7-day render: ${watch.elapsedMilliseconds} ms',
    );
  });
}
