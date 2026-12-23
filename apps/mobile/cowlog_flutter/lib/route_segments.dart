import 'dart:math' as math;
import 'package:latlong2/latlong.dart';
import 'models.dart';

List<List<LatLng>> routeSegments(List<Measurement> measurements) => [
  for (final segment in routeMeasurementSegments(measurements))
    [for (final sample in segment) LatLng(sample.latitude!, sample.longitude!)],
];

// Keep breaks in the stream, even for a single rejected fix. Inspect the
// original neighbours so two adjacent spikes cannot mask one another.
Iterable<Measurement?> trackSamples(List<Measurement> measurements) sync* {
  final rows = List<Measurement>.of(measurements)
    ..sort((a, b) => a.measuredAt.compareTo(b.measuredAt));
  bool valid(int i) =>
      usableRoutePoint(rows[i]) &&
      (i == 0 || rows[i - 1].measuredAt.isBefore(rows[i].measuredAt)) &&
      (i + 1 == rows.length ||
          rows[i].measuredAt.isBefore(rows[i + 1].measuredAt));
  for (var i = 0; i < rows.length; i++) {
    final m = rows[i];
    if (!valid(i)) {
      yield null;
      continue;
    }
    if (i > 0 && i + 1 < rows.length && valid(i - 1) && valid(i + 1)) {
      final a = rows[i - 1], b = rows[i + 1];
      if (a.streamId == m.streamId &&
          m.streamId == b.streamId &&
          b.measuredAt.difference(a.measuredAt) <=
              const Duration(seconds: 150) &&
          _metres(a, m) >= 30 &&
          _metres(m, b) >= 30 &&
          _metres(a, b) <= 12) {
        yield null;
        continue;
      }
    }
    yield m;
  }
}

Iterable<Measurement> routeFixes(List<Measurement> records) =>
    trackSamples(records).whereType<Measurement>();

List<List<Measurement>> routeMeasurementSegments(
  List<Measurement> measurements,
) {
  final segments = <List<Measurement>>[];
  var current = <Measurement>[];
  Measurement? previous;
  void finish() {
    if (current.length > 1) segments.add(current);
    current = [];
  }

  for (final item in trackSamples(measurements)) {
    if (item == null) {
      finish();
      previous = null;
      continue;
    }
    if (previous != null && !routeLinked(previous, item)) finish();
    current.add(item);
    previous = item;
  }
  finish();
  return segments;
}

// Keep the same thresholds and Earth radius as console/analysis.js.
bool usableRoutePoint(Measurement m) =>
    m.hasUsableCoordinate &&
    (m.latitude != 0 || m.longitude != 0) &&
    m.gpsAccuracyM != null &&
    m.gpsAccuracyM! > 0 &&
    m.gpsAccuracyM! <= 25 &&
    (m.satellites == null || m.satellites! >= 4) &&
    (m.hdop == null || (m.hdop! > 0 && m.hdop! <= 5));

double _metres(Measurement a, Measurement b) {
  const rad = math.pi / 180;
  final x = math.sin((b.latitude! - a.latitude!) * rad / 2);
  final y = math.sin((b.longitude! - a.longitude!) * rad / 2);
  final h =
      x * x + math.cos(a.latitude! * rad) * math.cos(b.latitude! * rad) * y * y;
  return 12742000 * math.asin(math.sqrt(math.min(1, h)));
}

bool routeLinked(Measurement a, Measurement b) {
  final gap = b.measuredAt.difference(a.measuredAt).inMilliseconds / 1000;
  final period = b.intervalSeconds > 0 ? b.intervalSeconds : 300;
  final limit = math.max(period * 1.25, math.min(150, period * 1.5));
  return a.streamId == b.streamId &&
      gap > 0 &&
      gap <= limit &&
      _metres(a, b) <= math.max(18, gap * 2.5);
}

// Hold a reference fix through small oscillations. Slow travel accumulates
// until displacement exceeds both fixes' uncertainty.
Map<Measurement, double> routeSteps(List<List<Measurement>> route) {
  final steps = <Measurement, double>{};
  for (final segment in route) {
    if (segment.isEmpty) continue;
    var anchor = segment.first;
    for (final point in segment.skip(1)) {
      final radius = math.max(
        10.0,
        (anchor.gpsAccuracyM ?? 8) + (point.gpsAccuracyM ?? 8),
      );
      final metres = _metres(anchor, point);
      if (metres > radius) {
        steps[point] = metres;
        anchor = point;
      }
    }
  }
  return steps;
}

double routeMetres(List<List<Measurement>> route) =>
    routeSteps(route).values.fold(0.0, (total, step) => total + step);
