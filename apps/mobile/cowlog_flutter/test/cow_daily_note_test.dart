import 'package:cowlog_flutter/activity_rhythm.dart';
import 'package:cowlog_flutter/cow_daily_note.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cowlog_flutter/state/app_store.dart';

void main() {
  final midnight = DateTime.utc(2026, 12, 6, 15);
  final now = midnight.add(const Duration(hours: 4));

  Measurement activity(int day, int active, {int covered = 4 * 3600}) =>
      Measurement(
        measuredAt: now.subtract(Duration(days: day)),
        activitySeconds: active,
        coverageSeconds: covered,
        intervalSeconds: 4 * 3600,
      );

  CowDailyNote note(List<Measurement> today) => CowDailyNote(
    now: now,
    records: today,
    rhythm: ActivityRhythm.compare(
      now: now,
      today: today,
      previousDays: const [],
    ),
  );

  test(
    'Demo cows surface distinct observations from their own measurements',
    () {
      final date = DateTime(2026, 12, 7);
      final asOf = DateTime.utc(2026, 12, 7, 5, 30); // 14:30 JST
      final texts = <String>{};
      for (final cow in [1, 2, 5, 6, 7, 8]) {
        final id = 'demo-$cow';
        final days = List.generate(
          8,
          (i) => DemoData.history(
            cowId: id,
            date: DateTime(date.year, date.month, date.day - i),
            asOf: asOf,
          ).measurements,
        );
        final note = CowDailyNote(
          cowId: id,
          now: asOf,
          records: days.first,
          rhythm: ActivityRhythm.compare(
            now: asOf,
            today: days.first,
            previousDays: const [],
          ),
        );
        final previous = days.skip(1).toList();
        final text = note.message(previous);
        expect(note.message(previous), text);
        texts.add(text);
      }
      expect(texts.length, greaterThanOrEqualTo(5));
    },
  );

  test('Compares adequate prior days at the same JST time', () {
    final historical = [
      for (var i = 1; i <= 3; i++)
        [
          activity(i, 3600),
          Measurement(
            measuredAt: now
                .subtract(Duration(days: i))
                .add(const Duration(hours: 4)),
            activitySeconds: 4 * 3600,
            coverageSeconds: 4 * 3600,
            intervalSeconds: 4 * 3600,
          ),
        ],
    ];
    expect(note([activity(0, 7200)]).message(historical), contains('より活発'));
    expect(note([activity(0, 0)]).message(historical), contains('より少なめ'));
    expect(note([activity(0, 3600)]).message(historical), contains('同じくらい'));
    expect(
      note([activity(0, 7200)]).message(historical.take(2).toList()),
      isNot(contains('普段')),
    );
    expect(
      note([activity(0, 0, covered: 60)]).message(historical),
      contains('記録を集めています'),
    );
  });

  test('Uses time-specific notes when activity is not yet measurable', () {
    String at(int hour) {
      final time = midnight.add(Duration(hours: hour));
      return CowDailyNote(
        now: time,
        records: const [],
        rhythm: ActivityRhythm.compare(
          now: time,
          today: const [],
          previousDays: const [],
        ),
      ).message(const []);
    }

    expect(at(1), '日付が変わってからの記録を集めています。');
    expect(at(7), '今朝はまだ、活動の記録が少なめです。');
    expect(at(16), contains('もう少し記録が必要'));
  });

  test(
    'Compares GPS distance with adequate coverage on at least three days',
    () {
      List<Measurement> route(int day, double increment, {int steps = 48}) => [
        for (var i = 0; i <= steps; i++)
          Measurement(
            measuredAt: midnight
                .subtract(Duration(days: day))
                .add(Duration(minutes: i * 5)),
            latitude: 33,
            longitude: 132 + increment * i,
            gpsAccuracyM: 8,
            activitySeconds: 0,
            coverageSeconds: 0,
            intervalSeconds: 300,
          ),
      ];
      expect(note(route(0, .00012)).message(const []), contains('移動距離は約'));
      final past = [route(1, .00003), route(2, .00003), route(3, .00003)];
      expect(note(route(0, .00012)).message(past), contains('同時刻より約'));
      expect(
        note(route(0, .00012, steps: 8)).message(past),
        isNot(contains('普段')),
      );
      expect(
        note(route(0, .00012)).message(past.take(2).toList()),
        isNot(contains('普段')),
      );
    },
  );

  test(
    'Distinguishes recent telemetry without a fresh GPS fix from an outage',
    () {
      Cow cow(CowStatus status) => Cow(
        id: '1',
        name: 'すず',
        deviceId: 'a',
        status: status,
        reason: '',
        latestMeasuredAt: now.subtract(const Duration(minutes: 5)),
        latestPosition: CowPosition(
          latitude: 33,
          longitude: 132,
          measuredAt: now.subtract(const Duration(hours: 2)),
        ),
      );
      expect(cowCommunicationNotice(cow(CowStatus.normal), now)?.label, '測位停止');
      expect(
        cowCommunicationNotice(cow(CowStatus.disconnected), now)?.label,
        '通信途絶',
      );
      expect(
        cowCommunicationNotice(cow(CowStatus.noData), now)?.label,
        '初回受信待ち',
      );
    },
  );
}
