import 'package:cowlog_flutter/farm_map.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/pasture_activity.dart';
import 'package:cowlog_flutter/route_segments.dart';
import 'package:flutter_test/flutter_test.dart';

final start = DateTime.utc(2026, 12, 20);
Measurement fix(
  int second,
  double metres, {
  double? accuracy = 8,
  int stream = 1,
  bool? accepted,
}) {
  final p = FarmMap.areas.first.labelPosition;
  return Measurement.fromJson({
    'stream_id': stream,
    'measured_at': start.add(Duration(seconds: second)).toIso8601String(),
    'latitude': p.latitude + metres / 111195,
    'longitude': p.longitude,
    'gps_accuracy_m': accuracy,
    'track_usable': accepted,
    'interval_seconds': 60,
    'activity_seconds': 0,
    'coverage_seconds': 0,
  });
}

void main() {
  test('未確認の精度・位置飛び・AWSの除外点を距離と牧草に使わない', () {
    for (final middle in [
      fix(60, 1, accuracy: null),
      fix(60, 0, accuracy: 26),
      fix(60, 0, accuracy: 0),
      fix(60, 0, accepted: false),
      fix(60, 35),
      fix(60, 130),
    ]) {
      final rows = [fix(120, 0), middle, fix(0, 0)];
      expect(routeFixes(rows).length, 2);
      expect(routeMeasurementSegments(rows), isEmpty);
      final pasture = PastureActivity()..add('cow', start, 0, rows);
      expect(pasture.fixCount, 2);
      expect(pasture.cells.values.single.seconds, 0);
    }
  });
  test('連続した反射点を除き、同じ方向の移動を残す', () {
    final points = [fix(0, 0), fix(60, 35), fix(120, -6), fix(150, 30)];
    expect(routeFixes(points), [points.first, points.last]);
    expect(
      routeMetres(
        routeMeasurementSegments([fix(0, 0), fix(60, 35), fix(120, 70)]),
      ),
      closeTo(70, .05),
    );
    expect(
      routeMeasurementSegments([
        fix(0, 0),
        fix(60, 10, accuracy: null),
        fix(120, 40),
      ]),
      isEmpty,
    );
    expect(routeFixes([fix(0, 0), fix(80, 35), fix(160, 0)]).length, 3);
  });
  test('再起動・欠測・同時刻の重複をまたいで滞在時間を加算しない', () {
    for (final rows in [
      [fix(0, 0), fix(60, 0, stream: 2)],
      [fix(0, 0), fix(120, 0)],
      [fix(0, 0), fix(60, 0), fix(60, 1)],
    ]) {
      final pasture = PastureActivity()..add('cow', start, 0, rows);
      expect(pasture.cells.values.single.seconds, 0);
      expect(routeMeasurementSegments(rows), isEmpty);
    }
    final data = PastureActivity()
      ..add('cow', start, 0, [fix(0, 0), fix(60, 0)]);
    expect(data.cells.values.single.seconds, 60);
  });
}
