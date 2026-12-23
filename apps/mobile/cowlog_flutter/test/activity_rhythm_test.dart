import 'package:cowlog_flutter/activity_rhythm.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // May 10 in Japan, 10:30. The data after 10:30 must not affect the average.
  final midnight = DateTime.utc(2026, 5, 9, 15);
  final now = midnight.add(const Duration(hours: 10, minutes: 30));

  Measurement record(int daysAgo, int endMinute, int minutes, int active) =>
      Measurement(
        measuredAt: midnight
            .subtract(Duration(days: daysAgo))
            .add(Duration(minutes: endMinute)),
        activitySeconds: active * 60,
        coverageSeconds: minutes * 60,
        intervalSeconds: minutes * 60,
      );

  test('Compares the same JST cutoff and excludes later hours', () {
    final result = ActivityRhythm.compare(
      now: now,
      today: [record(0, 630, 630, 126)],
      previousDays: [
        for (var day = 1; day <= 3; day++)
          [record(day, 630, 630, 252), record(day, 690, 60, 60)],
      ],
    );
    expect(result.today, closeTo(.2, .0001));
    expect(result.usual, closeTo(.4, .0001));
    expect(result.hours, hasLength(11));
    expect(result.hours.last.today, closeTo(.2, .0001));
    expect(result.hours.last.usual, closeTo(.4, .0001));
  });

  test('Gaps stay empty and sparse prior records do not form a baseline', () {
    final result = ActivityRhythm.compare(
      now: now,
      today: [record(0, 30, 30, 30)],
      previousDays: [
        [record(1, 60, 60, 45)],
        [record(2, 60, 60, 45)],
        [record(3, 15, 15, 15)],
      ],
    );
    expect(result.today, 1);
    expect(result.usual, isNull);
    expect(result.hours.first.usual, isNull);
    expect(result.hours[1].today, isNull);
  });

  test(
    'Daily note compares only sufficiently measured, completed JST hours',
    () {
      final result = ActivityRhythm.compare(
        now: now,
        today: [
          record(0, 480, 60, 12),
          record(0, 540, 60, 30),
          record(0, 600, 30, 30),
          record(0, 630, 30, 30),
        ],
        previousDays: const [],
      );
      expect(result.highlight, (hour: 8, sharedPeak: false));
    },
  );

  test('One minute on the first day cannot establish a daily rate', () {
    final result = ActivityRhythm.compare(
      now: now,
      today: [record(0, 625, 1, 0)],
      previousDays: const [],
    );
    expect(result.today, isNull);
    expect(result.usual, isNull);
  });

  test('Daily note flags a shared peak and omits unremarkable days', () {
    final similar = [record(0, 480, 60, 29), record(0, 540, 60, 30)];
    ActivityRhythm rhythm(List<Measurement> today) =>
        ActivityRhythm.compare(now: now, today: today, previousDays: const []);
    expect(rhythm(similar).highlight, isNull);
    expect(rhythm([...similar, record(0, 600, 60, 15)]).highlight, (
      hour: 8,
      sharedPeak: true,
    ));
    expect(rhythm([record(0, 540, 60, 30)]).highlight, isNull);
  });
}
