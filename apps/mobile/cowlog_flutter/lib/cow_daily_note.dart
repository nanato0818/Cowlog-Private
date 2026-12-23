import 'dart:math' as math;

import 'activity_rhythm.dart';
import 'activity_summary.dart';
import 'models.dart';
import 'route_segments.dart';

typedef CowNotice = ({String label, String message, bool urgent});
typedef _Window = ({DateTime day, DateTime from, DateTime to});

const _minimumWindow = Duration(hours: 2);
const _coverage = .7;
const _activityChange = .1;

CowNotice? cowCommunicationNotice(Cow cow, DateTime now) {
  switch (cow.status) {
    case CowStatus.disconnected:
      final at = cow.lastReceivedAt;
      final minutes = at == null ? null : now.difference(at).inMinutes;
      return (
        label: '通信途絶',
        message: minutes == null || minutes < 1
            ? '首輪との通信が途切れています。'
            : '最後に通信したのは${minutes < 60 ? '$minutes分' : '${minutes ~/ 60}時間'}前です。',
        urgent: true,
      );
    case CowStatus.pendingAttachment:
      return (
        label: cow.status.label,
        message: '装着したら、個別確認から記録を開始してください。',
        urgent: false,
      );
    case CowStatus.noData:
      return (
        label: cow.status.label,
        message: '首輪からの最初の通信を待っています。',
        urgent: false,
      );
    case CowStatus.locating:
      return (
        label: cow.status.label,
        message: '首輪と通信できました。最初の位置を待っています。',
        urgent: false,
      );
    case CowStatus.insufficient:
      return (label: 'データ不足', message: '今日の記録がまだ足りません。', urgent: false);
    default:
      break;
  }
  final measured = cow.lastReceivedAt ?? cow.latestMeasuredAt;
  if (measured == null ||
      measured.isAfter(now) ||
      now.difference(measured) > const Duration(minutes: 15)) {
    return null;
  }
  final gps = cow.latestPosition;
  if (gps == null || !gps.isUsable) {
    return (label: '位置なし', message: '通信できていますが、まだ位置情報がありません。', urgent: false);
  }
  if (gps.isStaleAt(now)) {
    return (label: '測位停止', message: '通信できていますが、位置が更新されていません。', urgent: false);
  }
  return null;
}

double? _activity(_Window window, List<Measurement> records) {
  final summary = DailyActivity.fromMeasurements(
    window.day,
    records,
    since: window.from,
    now: window.to,
  );
  return summary.coverageRatio >= _coverage ? summary.activityRatio : null;
}

String _formatDistance(double meters) => meters >= 1000
    ? '${(meters / 1000).toStringAsFixed(1)} km'
    : '${meters.round()} m';

double? _distance(_Window window, List<Measurement> records) {
  final duration = window.to.difference(window.from).inSeconds;
  if (duration <= 0) return null;
  final route = routeMeasurementSegments([
    for (final sample in records)
      if (!sample.measuredAt.isBefore(window.from) &&
          !sample.measuredAt.isAfter(window.to))
        sample,
  ]);
  final meters = routeMetres(route);
  final covered = route.fold<int>(
    0,
    (total, segment) =>
        total +
        segment.last.measuredAt.difference(segment.first.measuredAt).inSeconds,
  );
  return covered >= duration * _coverage ? meters : null;
}

class CowDailyNote {
  CowDailyNote({
    required this.now,
    required this.records,
    required this.rhythm,
    this.cowId = '',
    this.historical = false,
  }) : day = farmToday(now);

  final DateTime now;
  final DateTime day;
  final List<Measurement> records;
  final ActivityRhythm rhythm;
  final String cowId;
  final bool historical;

  DateTime get _midnight => DateTime.utc(day.year, day.month, day.day, -9);
  Duration get _elapsed => now.difference(_midnight);

  _Window _window(Duration start, Duration end, {int daysAgo = 0}) {
    final midnight = _midnight.subtract(Duration(days: daysAgo));
    return (
      day: DateTime(day.year, day.month, day.day - daysAgo),
      from: midnight.add(start),
      to: midnight.add(end),
    );
  }

  bool get canCompare =>
      _elapsed >= _minimumWindow &&
      (_activity(_window(Duration.zero, _elapsed), records) != null ||
          _distance(_window(Duration.zero, _elapsed), records) != null);

  String message(List<List<Measurement>?> previous) {
    final today = _window(Duration.zero, _elapsed);
    final activity = _elapsed >= _minimumWindow
        ? _activity(today, records)
        : null;
    final distance = _elapsed >= _minimumWindow
        ? _distance(today, records)
        : null;

    double? usual(
      double? Function(_Window, List<Measurement>) measure,
      Duration start,
      Duration end,
    ) {
      final values = <double>[];
      for (var i = 0; i < previous.length; i++) {
        if (previous[i] case final samples?) {
          final value = measure(_window(start, end, daysAgo: i + 1), samples);
          if (value != null) values.add(value);
        }
      }
      return values.length < 3
          ? null
          : values.reduce((a, b) => a + b) / values.length;
    }

    final typicalActivity = activity == null
        ? null
        : usual(_activity, Duration.zero, _elapsed);
    final typicalDistance = distance == null
        ? null
        : usual(_distance, Duration.zero, _elapsed);
    const noon = Duration(hours: 12);
    final canComparePeriods = _elapsed >= noon + _minimumWindow;
    final morning = canComparePeriods
        ? _activity(_window(Duration.zero, noon), records)
        : null;
    final afternoon = canComparePeriods
        ? _activity(_window(noon, _elapsed), records)
        : null;

    final observations = <({double weight, String text})>[];
    void add(String text, [double weight = 0]) =>
        observations.add((weight: weight, text: text));
    final dayLabel = historical ? 'この日' : '今日';
    final period = historical
        ? 'この日'
        : switch (_elapsed.inHours) {
            < 5 => '日付が変わってから',
            < 12 => '今朝',
            < 17 => '今日ここまで',
            < 20 => '夕方まで',
            _ => '夜まで',
          };
    if (morning != null && afternoon != null) {
      final pastMorning = usual(_activity, Duration.zero, noon);
      final pastAfternoon = usual(_activity, noon, _elapsed);
      if (pastMorning != null && pastAfternoon != null) {
        if (pastAfternoon - pastMorning >= _activityChange &&
            morning - afternoon >= _activityChange) {
          add(
            '普段と違い、$dayLabelは午前中によく動きました。',
            (morning - afternoon + pastAfternoon - pastMorning) /
                _activityChange,
          );
        }
        if (pastMorning - pastAfternoon >= _activityChange &&
            afternoon - morning >= _activityChange) {
          add(
            '普段と違い、$dayLabelは午後によく動きました。',
            (afternoon - morning + pastMorning - pastAfternoon) /
                _activityChange,
          );
        }
      }
    }

    if (typicalActivity != null) {
      final difference = activity! - typicalActivity;
      if (difference >= _activityChange) {
        add(
          historical ? 'この日は普段より活発でした。' : 'この時刻までの活動は、普段より活発です。',
          difference / _activityChange,
        );
      }
      if (difference <= -_activityChange) {
        add(
          historical ? 'この日は普段より動きが少なめでした。' : 'この時刻までの動きが、普段より少なめです。',
          -difference / _activityChange,
        );
      }
    }
    if (typicalDistance != null) {
      final difference = distance! - typicalDistance;
      if (difference.abs() >= math.max(200, typicalDistance * .25)) {
        final amount = _formatDistance((difference.abs() / 50).round() * 50);
        final direction = difference > 0 ? '長く' : '短く';
        add(
          'いつもの同時刻より約$amount$direction移動しました。',
          difference.abs() / math.max(200, typicalDistance * .25),
        );
      }
    }
    if (_elapsed >= _minimumWindow * 2) {
      final recent = _activity(
        _window(_elapsed - _minimumWindow, _elapsed),
        records,
      );
      final before = _activity(
        _window(_elapsed - _minimumWindow * 2, _elapsed - _minimumWindow),
        records,
      );
      if (recent != null && before != null) {
        if (recent - before >= _activityChange) {
          add(
            historical
                ? '一日の終わりにかけて動きが増えました。'
                : _elapsed.inHours >= 5 && _elapsed.inHours < 12
                ? '今朝はここ2時間で、それまでよりよく動きました。'
                : 'その前の2時間より、ここ2時間でよく動きました。',
            (recent - before) / _activityChange,
          );
        }
        if (before - recent >= _activityChange) {
          add(
            historical ? '一日の終わりは、その前より動きが少なめでした。' : 'ここ2時間は、その前より動きが少なめでした。',
            (before - recent) / _activityChange,
          );
        }
      }
    }
    if (morning != null && afternoon != null) {
      if (morning - afternoon >= _activityChange) {
        add('午前中によく動いていました。', (morning - afternoon).abs() / _activityChange);
      }
      if (afternoon - morning >= _activityChange) {
        add('午前中より午後によく動きました。', (morning - afternoon).abs() / _activityChange);
      }
    }

    final peak = rhythm.highlight;
    if (peak != null && activity != null) {
      final other = rhythm.hours.indexed
          .where(
            (entry) =>
                (entry.$1 - peak.hour).abs() >= 2 &&
                entry.$1 < _elapsed.inHours &&
                entry.$2.today != null &&
                (entry.$2.today! - rhythm.hours[peak.hour].today!).abs() < .02,
          )
          .where(
            (entry) =>
                _activity(
                  _window(
                    Duration(hours: entry.$1),
                    Duration(hours: entry.$1 + 1),
                  ),
                  records,
                ) !=
                null,
          )
          .lastOrNull;
      if (peak.sharedPeak && other != null) {
        final first = math.min(peak.hour, other.$1);
        final last = math.max(peak.hour, other.$1);
        add('$first時台と$last時台によく動きました。');
      } else {
        add(
          peak.sharedPeak
              ? '${peak.hour}時台によく動きました。'
              : '${peak.hour}時台によく動きました。',
        );
      }
    }

    final distances = <({int hour, double meters})>[];
    for (var hour = 0; distance != null && hour < _elapsed.inHours; hour++) {
      final value = _distance(
        _window(Duration(hours: hour), Duration(hours: hour + 1)),
        records,
      );
      if (value != null) distances.add((hour: hour, meters: value));
    }
    if (distance != null && distances.length >= 2) {
      distances.sort((a, b) => b.meters.compareTo(a.meters));
      final peak = distances.first;
      if (peak.meters >= 150 && peak.meters - distances[1].meters >= 50) {
        add('${peak.hour}時台に約${_formatDistance(peak.meters)}移動しました。');
      }
    }
    if (_elapsed >= noon) {
      final morningDistance = _distance(_window(Duration.zero, noon), records);
      if (morningDistance != null && morningDistance < 150) {
        add('午前中は記録上の移動が少なめでした。');
      }
    }
    if (typicalActivity != null &&
        (activity! - typicalActivity).abs() < _activityChange) {
      add(
        historical ? 'この日は、いつもと同じくらいのペースで動いていました。' : 'この時刻までの活動は、普段と同じくらいです。',
        -1,
      );
    }
    if (typicalDistance != null &&
        (distance! - typicalDistance).abs() <
            math.max(200, typicalDistance * .25)) {
      add('この時刻までの移動距離は、普段と同じくらいです。', -1);
    }
    if (observations.isEmpty) {
      if (activity == null && peak != null) return '${peak.hour}時台によく動きました。';
      if (activity == null) {
        for (var h = _elapsed.inHours - 1; h >= 0; h--) {
          final value = _activity(
            _window(Duration(hours: h), Duration(hours: h + 1)),
            records,
          );
          if (value != null) return '$h時台の活動率は${(value * 100).round()}%でした。';
        }
      }
      if (distance != null && distance >= 50) {
        return '$periodの移動距離は約${_formatDistance(distance)}です。';
      }
      if (activity != null) {
        return '$periodの活動率は${(activity * 100).round()}%です。';
      }
      if (distance != null) {
        return '$periodの測位記録では、移動はわずかです。';
      }
      if (historical) return 'この日は活動の記録が足りません。';
      final positions = records
          .where((r) => r.hasUsableCoordinate)
          .take(2)
          .length;
      if (positions == 1) return '位置が届きました。ここから移動を記録します。';
      if (positions > 1) return '位置を受信し、移動を記録しています。';
      return switch (_elapsed.inHours) {
        < 5 => '日付が変わってからの記録を集めています。',
        < 12 => '今朝はまだ、活動の記録が少なめです。',
        _ => '今日の様子がわかるまで、もう少し記録が必要です。',
      };
    }
    final strongest = observations.map((item) => item.weight).reduce(math.max);
    final matches = observations
        .where((item) => item.weight == strongest)
        .toList();
    var seed = day.year * 372 + day.month * 31 + day.day;
    for (final unit in cowId.codeUnits) {
      seed = (seed * 31 + unit) & 0x7fffffff;
    }
    return matches[seed % matches.length].text;
  }
}

String _displayPoints(double value) =>
    value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');

List<CheckReason> cowCheckReasons(Cow cow) {
  final reasons = [...cow.gpsReasons];
  if (reasons.isNotEmpty && cow.activityCheck != true) return reasons;
  final recent = cow.activityRatio;
  final usual = cow.activityComparison;
  final low = recent != null && recent <= .01;
  final decline =
      recent != null &&
      usual != null &&
      recent < usual.ratio * .5 &&
      usual.ratio - recent >= .10;
  final summary = low && decline
      ? '普段よく動く時間帯に、ほとんど動いていません。'
      : low
      ? '直近2時間、体の動きがほとんどありません。'
      : decline
      ? 'いつもより体を動かす時間が短くなっています。'
      : cow.reason.isEmpty
      ? '活動記録を確認してください。'
      : cow.reason;
  final detail = [
    if (decline)
      '普段、この時間帯の活動率は${_displayPoints(usual.ratio * 100)}%ですが、直近2時間は${_displayPoints(recent * 100)}%でした。'
    else if (recent != null) ...[
      '直近2時間の活動率は${_displayPoints(recent * 100)}%です。',
      if (low) '要確認の目安は1%以下です。',
    ],
  ].join();
  return [...reasons, (summary: summary, detail: detail)];
}

String cowReportNote(
  Cow cow, {
  required String observation,
  CowNotice? notice,
  bool historical = false,
}) {
  if (historical) return observation;
  if (cow.status == CowStatus.check) return cowCheckReasons(cow).first.summary;
  return notice?.message ?? observation;
}
