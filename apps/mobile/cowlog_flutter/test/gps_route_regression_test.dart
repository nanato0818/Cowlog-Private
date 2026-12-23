import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/route_segments.dart';
import 'package:cowlog_flutter/widgets/home_route_replay.dart';
import 'package:flutter_test/flutter_test.dart';

Measurement point(
  int minute,
  double latitudeOffset, {
  int stream = 1,
  double hdop = 2,
  int period = 60,
  int satellites = 8,
}) => Measurement.fromJson({
  'stream_id': stream,
  'measured_at': DateTime.utc(2026, 12, 16, 0, minute).toIso8601String(),
  'latitude': 35 + latitudeOffset,
  'longitude': 139,
  'gps_accuracy_m': 10,
  'interval_seconds': period,
  'activity_seconds': 0,
  'coverage_seconds': 0,
  'satellites': satellites,
  'hdop': hdop,
});
void main() {
  test('静止時の6mの往復は経路の再生でも0m', () {
    final segments = routeMeasurementSegments(
      List.generate(121, (i) => point(i, i % 2 * 0.000054)),
    );
    expect(segments.single.length, 121);
    expect(routeMetres(segments), 0);
    expect(HomeRouteReplay(segments).frame(1).meters, 0);
  });
  test('小さい移動が積み重なると距離に入る', () {
    final path = List.generate(13, (i) => point(i, i * 0.000054));
    final segments = routeMeasurementSegments(path.reversed.toList());
    expect(routeMetres(segments), closeTo(72.0543, 0.01));
    expect(HomeRouteReplay(segments).frame(1).meters, routeMetres(segments));
  });
  test('送信間隔、再起動、飛び、同時刻、低品質測位を区別', () {
    final a = point(0, 0);
    for (final b in [
      point(5, .0009),
      point(1, .0009, stream: 2),
      point(0, .0009),
      point(1, .003),
      point(1, .0009, hdop: 6),
      point(1, .0009, satellites: 3),
    ]) {
      expect(routeMeasurementSegments([a, b]), isEmpty);
    }
    expect(
      routeMetres(
        routeMeasurementSegments([
          point(0, 0, period: 300),
          point(5, .0009, period: 300),
        ]),
      ),
      closeTo(100.0754, .01),
    );
  });
}
