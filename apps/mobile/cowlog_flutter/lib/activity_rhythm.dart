import 'activity_summary.dart';
import 'models.dart';

typedef ActivityHour = ({double? today, double? usual});

/// Activity observed so far today in Japan, compared with the same time
/// windows on the preceding seven calendar days.
class ActivityRhythm {
  ActivityRhythm._(this.today, this.usual, this.hours, this.highlight);

  final double? today;
  final double? usual;
  final List<ActivityHour> hours;
  final ({int hour, bool sharedPeak})? highlight;

  factory ActivityRhythm.compare({
    required DateTime now,
    required List<Measurement> today,
    required List<List<Measurement>?> previousDays,
  }) {
    final day = farmToday(now);
    final midnight = DateTime.utc(
      day.year,
      day.month,
      day.day,
    ).subtract(const Duration(hours: 9));
    final elapsed = now.difference(midnight);

    DailyActivity aggregate(
      int daysAgo,
      List<Measurement> records,
      Duration start,
      Duration end,
    ) {
      final prior = Duration(days: daysAgo);
      final date = DateTime(day.year, day.month, day.day - daysAgo);
      return DailyActivity.fromMeasurements(
        date,
        records,
        since: midnight.subtract(prior).add(start),
        now: midnight.subtract(prior).add(end),
      );
    }

    double? baseline(Duration start, Duration end) {
      final ratios = <double>[];
      for (var i = 0; i < previousDays.length && i < 7; i++) {
        final records = previousDays[i];
        if (records == null) continue;
        final summary = aggregate(i + 1, records, start, end);
        final ratio = summary.activityRatio;
        if (ratio != null && summary.coverageRatio >= .7) ratios.add(ratio);
      }
      if (ratios.length < 3) return null;
      return ratios.reduce((a, b) => a + b) / ratios.length;
    }

    final summary = aggregate(0, today, Duration.zero, elapsed);
    final hours = <ActivityHour>[];
    final comparable = <({int hour, double ratio})>[];
    for (var hour = 0; hour < 24 && Duration(hours: hour) < elapsed; hour++) {
      final start = Duration(hours: hour);
      final next = Duration(hours: hour + 1);
      final end = next < elapsed ? next : elapsed;
      final hourly = aggregate(0, today, start, end);
      final ratio = hourly.activityRatio;
      hours.add((today: ratio, usual: baseline(start, end)));
      if (end == next && hourly.coverageRatio >= .70 && ratio != null) {
        comparable.add((hour: hour, ratio: ratio));
      }
    }
    // Prefer the most recent hour when several share the highest rate.
    comparable.sort((a, b) {
      final byRate = b.ratio.compareTo(a.ratio);
      return byRate != 0 ? byRate : b.hour.compareTo(a.hour);
    });
    final leading = comparable.firstOrNull;
    final highlight =
        comparable.length >= 2 &&
            leading!.ratio - comparable.last.ratio >= .10 - 1e-9
        ? (
            hour: leading.hour,
            sharedPeak: leading.ratio - comparable[1].ratio < .05,
          )
        : null;
    return ActivityRhythm._(
      summary.coveredSeconds >= 15 * 60 * .7 ? summary.activityRatio : null,
      summary.coverageRatio >= .7 ? baseline(Duration.zero, elapsed) : null,
      hours,
      highlight,
    );
  }
}
