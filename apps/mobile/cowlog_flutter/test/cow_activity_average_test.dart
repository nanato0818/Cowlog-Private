import 'package:cowlog_flutter/cow_activity_average.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'averages completed JST days across pages and counts GPS independently',
    () async {
      final first = DateTime.utc(2026, 12, 1, -9);
      List<Measurement> samples(
        DateTime midnight,
        int active, {
        bool gps = false,
        int slots = 95,
      }) => [
        for (var slot = 1; slot <= slots; slot++)
          Measurement(
            measuredAt: midnight.add(Duration(minutes: 15 * slot)),
            latitude: gps ? 33.5 : null,
            gpsAccuracyM: gps ? 8 : null,
            longitude: gps ? 132.67 : null,
            activitySeconds: active,
            coverageSeconds: 900,
            intervalSeconds: 900,
          ),
      ];
      final day1 = samples(first, 225, gps: true);
      final day2 = samples(first.add(const Duration(days: 1)), 675);
      final day3 = samples(first.add(const Duration(days: 2)), 900, slots: 2);
      final today = samples(first.add(const Duration(days: 3)), 900, gps: true);
      final averages = await activityAverages(
        Stream.fromIterable([
          day1.sublist(0, 20),
          [...day1.sublist(20), ...day2],
          [...day3, ...today],
        ]),
        before: DateTime(2026, 12, 4),
      ).last;

      expect(averages.firstRecordedDay, DateTime(2026, 12, 1));
      expect(averages.lastCompletedDay, DateTime(2026, 12, 3));
      expect(averages.recordedDays, 3);
      expect(averages.activityDays, 2);
      expect(averages.distanceDays, 1);
      expect(averages.activity, .5);
      expect(averages.distanceKm, 0);
      expect(averages.hours[6].today, .5);
    },
  );
}
