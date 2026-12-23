import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show Distance, LatLng;
import 'farm_map.dart';
import 'models.dart';
import 'route_segments.dart';

class PastureCell {
  final cows = <String>{};
  final days = <DateTime>{};
  int fixes = 0, seconds = 0;
  double weightedMinutes = 0;
  bool get supported => fixes >= 3 && seconds >= 300;
  double get score =>
      1 -
      math.exp(
        -weightedMinutes *
            (1 + 0.12 * math.min(4, cows.length - 1)) *
            (1 + 0.10 * math.min(5, days.length - 1)) /
            900,
      );
}

class PastureActivity {
  final bounds = LatLngBounds.fromPoints(FarmMap.boundary);
  final cells = <(String, int, int), PastureCell>{};
  // Count fixes in four-metre squares. Memory and paint operations are
  // bounded by the observed surface, even for months of overlapping tracks.
  final _footprints = <FarmArea, Map<(int, int), int>>{};
  int fixCount = 0;
  static const footprintMetres = 4.0;
  static final _areaBounds = {
    for (final a in FarmMap.areas) a: LatLngBounds.fromPoints(a.points),
  };
  int failedDays = 0;
  late Uint8List heat, tracks;
  static const low = Color(0xfff8dfae), high = Color(0xffdc8726);
  static const cellMetres = 35.0;
  double _x(LatLng p) => (p.longitude - bounds.west) * 92800;
  double _y(LatLng p) => (bounds.north - p.latitude) * 111000;
  (String, int, int) key(FarmArea a, LatLng p) =>
      (a.id, (_x(p) / cellMetres).floor(), (_y(p) / cellMetres).floor());

  static FarmArea? areaAt(LatLng point) {
    for (final area in FarmMap.areas) {
      if (!_areaBounds[area]!.contains(point)) continue;
      var inside = false;
      final v = area.points;
      for (int i = 0, j = v.length - 1; i < v.length; j = i++) {
        final a = v[i], b = v[j];
        if ((a.latitude > point.latitude) != (b.latitude > point.latitude) &&
            point.longitude <
                (b.longitude - a.longitude) *
                        (point.latitude - a.latitude) /
                        (b.latitude - a.latitude) +
                    a.longitude) {
          inside = !inside;
        }
      }
      if (inside) return area;
    }
    return null;
  }

  void add(String cow, DateTime day, int age, List<Measurement> measurements) {
    Measurement? previous;

    FarmArea? lastArea;
    for (final m in trackSamples(measurements)) {
      if (m == null) {
        previous = null;
        continue;
      }
      final p = LatLng(m.latitude!, m.longitude!), area = areaAt(p);
      if (area == null) {
        previous = null;

        continue;
      }
      final dt = previous == null
          ? 0
          : m.measuredAt.difference(previous.measuredAt).inSeconds;
      if (previous != null && dt == 0) continue;
      final cell = cells.putIfAbsent(key(area, p), PastureCell.new);
      cell.fixes++;
      cell.cows.add(cow);
      cell.days.add(day);
      fixCount++;
      final footprint = (
        (_x(p) / footprintMetres).floor(),
        (_y(p) / footprintMetres).floor(),
      );
      final counts = _footprints[area] ??= {};
      counts[footprint] = (counts[footprint] ?? 0) + 1;
      if (previous != null &&
          dt > 0 &&
          dt <= 900 &&
          lastArea == area &&
          routeLinked(previous, m)) {
        final metres = const Distance()(
          LatLng(previous.latitude!, previous.longitude!),
          p,
        );
        final speed = metres / dt;
        // Only slow displacement beyond typical GPS jitter gives full weight.
        final weight = metres >= math.max(10, m.gpsAccuracyM!) && speed <= 0.65
            ? 1.0
            : 0.16;
        final seconds = math.min(dt, m.intervalSeconds.clamp(0, 900));
        cell.seconds += seconds;
        cell.weightedMinutes += seconds / 60 * weight * math.pow(.84, age);
      }
      lastArea = area;
      previous = m;
    }
  }

  void includeDay(PastureActivity daily, int age) {
    for (final e in daily.cells.entries) {
      final target = cells.putIfAbsent(e.key, PastureCell.new),
          source = e.value;
      target.cows.addAll(source.cows);
      target.days.addAll(source.days);
      target.seconds += source.seconds;
      target.fixes += source.fixes;
      target.weightedMinutes += source.weightedMinutes * math.pow(.84, age);
    }
    fixCount += daily.fixCount;
    for (final entry in daily._footprints.entries) {
      final totals = _footprints[entry.key] ??= {};
      for (final e in entry.value.entries) {
        totals[e.key] = (totals[e.key] ?? 0) + e.value;
      }
    }
    failedDays += daily.failedDays;
  }

  Future<void> render() async {
    final width = _x(bounds.northEast).ceil() + 1,
        height = _y(bounds.southWest).ceil() + 1;
    Offset offset(LatLng p) => Offset(_x(p), _y(p));
    Future<Uint8List> raster(bool paths) async {
      final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
      for (final area in FarmMap.areas) {
        final clip = Path()..addPolygon(area.points.map(offset).toList(), true);
        canvas.save();
        canvas.clipPath(clip);
        if (paths) {
          final bands = List.generate(5, (_) => <Offset>[]);
          for (final e
              in (_footprints[area] ?? const <(int, int), int>{}).entries) {
            final count = e.value;
            final band = count < 3
                ? 0
                : count < 8
                ? 1
                : count < 24
                ? 2
                : count < 64
                ? 3
                : 4;
            bands[band].add(
              Offset(
                (e.key.$1 + .5) * footprintMetres,
                (e.key.$2 + .5) * footprintMetres,
              ),
            );
          }
          for (var i = 0; i < bands.length; i++) {
            final ink = Paint()
              ..color = Color.lerp(
                const Color(0xaa71d6ec),
                const Color(0xffefffff),
                i / 4,
              )!
              ..strokeWidth = 3.5 + i * .45
              ..strokeCap = StrokeCap.round;
            canvas.drawPoints(ui.PointMode.points, bands[i], ink);
          }
        } else {
          for (final entry in cells.entries) {
            final (id, x, y) = entry.key;
            final cell = entry.value;
            if (id != area.id || !cell.supported) continue;
            // A fixed transfer curve keeps low evidence translucent and uses
            // the same colour for the same score at every period.
            final tone = math.sqrt(cell.score);
            final paint = Paint()
              ..color = Color.lerp(
                low,
                high,
                tone,
              )!.withValues(alpha: .13 + .84 * tone)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
            canvas.drawCircle(
              Offset((x + .5) * cellMetres, (y + .5) * cellMetres),
              cellMetres * .64,
              paint,
            );
          }
        }
        canvas.restore();
      }
      final picture = recorder.endRecording();
      final img = await picture.toImage(width, height);
      picture.dispose();
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return bytes!.buffer.asUint8List();
    }

    heat = await raster(false);
    tracks = await raster(true);
    _footprints.clear();
  }
}
