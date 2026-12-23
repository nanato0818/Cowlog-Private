import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../app_theme.dart';
import '../models.dart';
import '../route_segments.dart';
import '../farm_map.dart';

typedef _Fix = ({LatLng point, DateTime time, double meters});

class HomeRouteReplay {
  HomeRouteReplay(List<List<Measurement>> route) : _segments = _prepare(route);

  static List<List<_Fix>> _prepare(List<List<Measurement>> route) {
    final steps = routeSteps(route);
    final segments = <List<_Fix>>[];
    var meters = 0.0;
    for (final samples in route) {
      final segment = <_Fix>[];
      for (final sample in samples) {
        final point = LatLng(sample.latitude!, sample.longitude!);
        meters += steps[sample] ?? 0;
        segment.add((point: point, time: sample.measuredAt, meters: meters));
      }
      segments.add(segment);
    }
    return segments;
  }

  final List<List<_Fix>> _segments;
  Iterable<LatLng> get points =>
      _segments.expand((segment) => segment.map((fix) => fix.point));

  ({List<List<LatLng>> lines, LatLng marker, DateTime time, double meters})
  frame(double progress) {
    final first = _segments.first.first;
    final end = _segments.last.last.time;
    final until = first.time.add(end.difference(first.time) * progress);
    final lines = <List<LatLng>>[];
    var marker = first.point;
    var meters = 0.0;
    for (final segment in _segments) {
      if (segment.first.time.isAfter(until)) break;
      final visible = <LatLng>[];
      for (final fix in segment) {
        if (fix.time.isAfter(until)) {
          final previous = segment[visible.length - 1];
          if (until == previous.time) break;
          final fraction =
              until.difference(previous.time).inMicroseconds /
              fix.time.difference(previous.time).inMicroseconds;
          meters = previous.meters + (fix.meters - previous.meters) * fraction;
          visible.add(
            LatLng(
              previous.point.latitude +
                  (fix.point.latitude - previous.point.latitude) * fraction,
              previous.point.longitude +
                  (fix.point.longitude - previous.point.longitude) * fraction,
            ),
          );
          break;
        }
        visible.add(fix.point);
        meters = fix.meters;
      }
      marker = visible.last;
      if (visible.length > 1) lines.add(visible);
    }
    return (lines: lines, marker: marker, time: until, meters: meters);
  }
}

class HomeRouteLayer extends StatelessWidget {
  const HomeRouteLayer({
    super.key,
    required this.replay,
    required this.progress,
    required this.cowName,
    required this.readoutTop,
  });

  final HomeRouteReplay replay;
  final Animation<double> progress;
  final String cowName;
  final double readoutTop;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: progress,
    builder: (context, _) {
      final frame = replay.frame(progress.value);
      return Stack(
        fit: StackFit.expand,
        children: [
          PolylineLayer(
            polylines: [
              for (final points in frame.lines) FarmMap.routeLine(points),
            ],
          ),
          MarkerLayer(
            markers: [
              Marker(
                point: frame.marker,
                width: 24,
                height: 24,
                child: Semantics(
                  label: '$cowNameの経路上の位置',
                  child: Container(
                    key: const ValueKey('home-route-marker'),
                    decoration: FarmMap.routeMarker(),
                  ),
                ),
              ),
            ],
          ),
          PositionedDirectional(
            top: readoutTop,
            start: 14,
            child: IgnorePointer(
              child: _RouteReadout(time: frame.time, meters: frame.meters),
            ),
          ),
        ],
      );
    },
  );
}

class _RouteReadout extends StatelessWidget {
  const _RouteReadout({required this.time, required this.meters});

  final DateTime time;
  final double meters;

  @override
  Widget build(BuildContext context) {
    final jst = time.toUtc().add(const Duration(hours: 9));
    final hour = jst.hour.toString().padLeft(2, '0');
    final minute = jst.minute.toString().padLeft(2, '0');
    final clock = '$hour:$minute';
    final wholeMeters = meters.round();
    final distance = wholeMeters < 1000
        ? '$wholeMeters m'
        : '${(meters / 1000).toStringAsFixed(2)} km';

    return Semantics(
      label: '経路時刻 $clock、累計距離 $distance',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.surface.withValues(alpha: .96),
          borderRadius: BorderRadius.circular(15),
          boxShadow: AppColors.cardShadow,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                clock,
                style: const TextStyle(
                  color: AppColors.ink,
                  fontSize: 22,
                  height: 1.12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: tabularFigures,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '累計 $distance',
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  fontFeatures: tabularFigures,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
