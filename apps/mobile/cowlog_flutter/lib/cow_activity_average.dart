import 'activity_rhythm.dart';
import 'activity_summary.dart';
import 'models.dart';
import 'route_segments.dart';

const _minimumCoverage = .7;

class CowActivityAverage {
  const CowActivityAverage({
    required this.firstRecordedDay,
    required this.lastCompletedDay,
    required this.recordedDays,
    required this.activityDays,
    required this.distanceDays,
    required this.activity,
    required this.distanceKm,
    required this.hours,
  });

  final DateTime? firstRecordedDay;
  final DateTime lastCompletedDay;
  final int recordedDays;
  final int activityDays;
  final int distanceDays;
  final double? activity;
  final double? distanceKm;
  final List<ActivityHour> hours;

  bool get hasAverage => activity != null || distanceKm != null;

  String get note {
    if (!hasAverage) return '平均を出せる記録がまだ足りません。';
    final ranked = [
      for (final (index, hour) in hours.indexed)
        if (hour.today case final ratio?) (hour: index, ratio: ratio),
    ]..sort((a, b) => b.ratio.compareTo(a.ratio));
    if (ranked.length >= 2 && ranked.first.ratio - ranked.last.ratio >= .1) {
      final tied = ranked
          .where((hour) => ranked.first.ratio - hour.ratio < .02)
          .toList();
      if (tied.length == 1) return '平均では${ranked.first.hour}時台によく動きます。';
      if (tied.length == 2) {
        final hours = tied.map((hour) => hour.hour).toList()..sort();
        return '平均では${hours.first}時台と${hours.last}時台によく動きます。';
      }
      return '活発な時間帯がいくつかあります。';
    }
    return ranked.isEmpty
        ? '測位記録から1日あたりの移動距離を集計しました。'
        : '平均では、時間帯による活動量の差は小さめです。';
  }
}

/// The input pages are ordered by measurement time. Retain only the unfinished
/// day between pages, including when a single day's measurements span pages.
Stream<CowActivityAverage> activityAverages(
  Stream<List<Measurement>> pages, {
  required DateTime before,
}) async* {
  final totals = _AverageTotals(before);
  final samples = <Measurement>[];
  DateTime? pendingDay;
  await for (final page in pages) {
    for (final sample in page) {
      final day = farmToday(sample.measuredAt);
      if (!day.isBefore(before)) continue;
      if (pendingDay != null && day != pendingDay) {
        totals.add(pendingDay, samples);
        samples.clear();
      }
      pendingDay = day;
      samples.add(sample);
    }
    yield totals.result();
  }
  if (pendingDay != null) totals.add(pendingDay, samples);
  yield totals.result();
}

class _AverageTotals {
  _AverageTotals(this.before);

  final DateTime before;
  final _hourSums = List.filled(24, 0.0);
  final _hourCounts = List.filled(24, 0);
  DateTime? _first;
  int _days = 0;
  int _activityDays = 0;
  int _distanceDays = 0;
  double _activity = 0;
  double _distanceMeters = 0;

  void add(DateTime day, List<Measurement> samples) {
    _first ??= day;
    _days++;
    final midnight = DateTime.utc(day.year, day.month, day.day, -9);
    final summary = DailyActivity.fromMeasurements(
      day,
      samples,
      now: midnight.add(const Duration(days: 1)),
    );
    if (summary.coverageRatio >= _minimumCoverage &&
        summary.activityRatio != null) {
      _activityDays++;
      _activity += summary.activityRatio!;
      for (var hour = 0; hour < 24; hour++) {
        final hourly = DailyActivity.fromMeasurements(
          day,
          samples,
          since: midnight.add(Duration(hours: hour)),
          now: midnight.add(Duration(hours: hour + 1)),
        );
        if (hourly.coverageRatio >= _minimumCoverage &&
            hourly.activityRatio != null) {
          _hourSums[hour] += hourly.activityRatio!;
          _hourCounts[hour]++;
        }
      }
    }

    final route = routeMeasurementSegments(samples);
    final meters = routeMetres(route);
    final seconds = route.fold<int>(
      0,
      (total, segment) =>
          total +
          segment.last.measuredAt
              .difference(segment.first.measuredAt)
              .inSeconds,
    );
    if (seconds >= Duration.secondsPerDay * _minimumCoverage) {
      _distanceDays++;
      _distanceMeters += meters;
    }
  }

  CowActivityAverage result() => CowActivityAverage(
    firstRecordedDay: _first,
    lastCompletedDay: DateTime(before.year, before.month, before.day - 1),
    recordedDays: _days,
    activityDays: _activityDays,
    distanceDays: _distanceDays,
    activity: _activityDays == 0 ? null : _activity / _activityDays,
    distanceKm: _distanceDays == 0
        ? null
        : _distanceMeters / _distanceDays / 1000,
    hours: [
      for (var hour = 0; hour < 24; hour++)
        (
          today: _hourCounts[hour] == 0
              ? null
              : _hourSums[hour] / _hourCounts[hour],
          usual: null,
        ),
    ],
  );
}
