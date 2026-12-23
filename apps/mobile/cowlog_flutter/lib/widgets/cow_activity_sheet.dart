import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../activity_rhythm.dart';
import '../cow_activity_average.dart';
import '../activity_summary.dart';
import '../app_theme.dart';
import '../cow_daily_note.dart';
import '../models.dart';
import '../route_segments.dart';
import '../state/app_store.dart';
import 'collar_battery.dart';
import 'cow_ear_tag.dart';
import '../cow_profile_book.dart';

class CowActivitySheet extends StatefulWidget {
  const CowActivitySheet({
    super.key,
    required this.controller,
    required this.store,
    required this.cow,
    required this.cows,
    this.mapTarget,
    required this.onTurn,
    required this.suggested,
    required this.now,
    required this.onDetails,
    required this.onRoute,
    required this.notices,
  });

  static int noteLines(TextScaler scaler, double width) =>
      scaler.scale(13) > 16 || width < 335 ? 2 : 1;

  static double foldedHeight(TextScaler scaler, double width) =>
      88 +
      math.max(0.0, scaler.scale(14) - 14) * 3 +
      scaler.scale(13) * 1.3 * noteLines(scaler, width);

  final DraggableScrollableController controller;
  final AppStore store;
  final Cow cow;
  final List<Cow> cows;
  final Cow? mapTarget;
  final ValueChanged<Cow> onTurn;
  final bool suggested;
  final DateTime now;
  final VoidCallback onDetails;
  final ValueChanged<List<List<Measurement>>> onRoute;
  final Map<String, CowNotice> notices;

  @override
  State<CowActivitySheet> createState() => _CowActivitySheetState();
}

typedef _ActivityRecord = ({
  ActivityRhythm rhythm,
  double? distance,
  List<List<Measurement>> route,
  String note,
  Future<String>? comparison,
});

class _CowActivitySheetState extends State<CowActivitySheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turn;

  @override
  void initState() {
    super.initState();
    unawaited(widget.store.profileBook.load());
    _turn = AnimationController(
      vsync: this,
      lowerBound: -1,
      upperBound: 1,
      value: 0,
    );
  }

  final _records = <String, Future<_ActivityRecord>>{};
  bool _turning = false;
  double _compactExtent = 0;
  bool get _isCover =>
      widget.controller.isAttached &&
      widget.controller.size <= _compactExtent + .035;
  String? _lastTurnedCowId;
  Cow? _mapTurnTarget;
  ScrollController? _paperScroll;

  Cow? _neighbor(int step) {
    final index = widget.cows.indexWhere((cow) => cow.id == widget.cow.id);
    if (index < 0 || widget.cows.length < 2) return null;
    return widget.cows[(index + step) % widget.cows.length];
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CowActivitySheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      unawaited(widget.store.profileBook.load());
    }
    if (oldWidget.store != widget.store ||
        farmToday(oldWidget.now) != farmToday(widget.now) ||
        !identical(widget.cows, oldWidget.cows)) {
      _records.clear();
    }
    if (oldWidget.cow.id != widget.cow.id) {
      _turn.value = 0;
      if (_lastTurnedCowId != widget.cow.id) _lastTurnedCowId = null;
    }
    final target = widget.mapTarget;
    if (target != null && oldWidget.mapTarget?.id != target.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.mapTarget?.id != target.id) return;
        _turning = false;
        _turn.value = 0;
        if (target.id == widget.cow.id) {
          _mapTurnTarget = null;
          widget.onTurn(target);
        } else {
          _mapTurnTarget = target;
          _finish(true, scroll: _paperScroll, mapTarget: target);
        }
      });
    }
  }

  Future<void> _finish(
    bool commit, {
    ScrollController? scroll,
    Cow? mapTarget,
  }) async {
    final direction = mapTarget == null ? _turn.value.sign : -1.0;
    final target = mapTarget ?? _neighbor(direction < 0 ? 1 : -1);
    final startId = widget.cow.id;
    final finishTurn = commit && target != null;
    final settleTime = _isCover
        ? Duration(
            milliseconds: mapTarget != null
                ? 280
                : (180 + 170 * (1 - _turn.value.abs())).round(),
          )
        : finishTurn
        ? Duration(milliseconds: (380 + 270 * (1 - _turn.value.abs())).round())
        : const Duration(milliseconds: 340);
    try {
      await _turn
          .animateTo(
            finishTurn ? direction : 0,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : settleTime,
            curve: const Cubic(.30, .16, .32, 1),
          )
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted) return;
    _mapTurnTarget = null;
    if (commit &&
        direction != 0 &&
        target != null &&
        startId == widget.cow.id &&
        widget.cows.any((c) => c.id == target.id)) {
      // The incoming preview is shown at the top of its report. Match that
      // offset when it takes over the live scroll controller.
      if (scroll != null && scroll.hasClients) {
        final top = scroll.position.minScrollExtent;
        if (scroll.offset != top) scroll.jumpTo(top);
      }
      _lastTurnedCowId = target.id;
      HapticFeedback.selectionClick();
      widget.onTurn(target);
    }
    _turn.value = 0;
  }

  void _cancelTurn() {
    if (!_turning) return;
    _turning = false;
    _finish(false);
  }

  void _endTurn(double speed, ScrollController scroll) {
    if (!_turning) return;
    _turning = false;
    _finish(
      _turn.value.abs() > .28 ||
          (speed.abs() > 500 && speed.sign == _turn.value.sign),
      scroll: scroll,
    );
  }

  // Pull right or up from the bottom-left corner to advance.
  double _cornerPull(Offset delta) => -delta.dx + .65 * delta.dy;

  Future<_ActivityRecord> _recordFor(Cow cow) {
    return _records.putIfAbsent(cow.id, () {
      late final Future<_ActivityRecord> pending;
      pending = _load(cow).then((record) {
        // Reuse the revealed data immediately when the preview becomes active.
        if (mounted && identical(_records[cow.id], pending)) {
          _records[cow.id] = SynchronousFuture(record);
        }
        return record;
      });
      return pending;
    });
  }

  Future<_ActivityRecord> _load(Cow cow) async {
    final now = widget.now;
    final today = farmToday(now);
    final store = widget.store;
    final history = await store.history(cow.id, today);
    final start = DateTime.utc(
      today.year,
      today.month,
      today.day,
    ).subtract(const Duration(hours: 9));
    final route = routeMeasurementSegments([
      for (final sample in history.measurements)
        if (!sample.measuredAt.isBefore(start) &&
            !sample.measuredAt.isAfter(now))
          sample,
    ]);
    final meters = routeMetres(route);
    final rhythm = ActivityRhythm.compare(
      now: now,
      today: history.measurements,
      previousDays: const [],
    );
    final note = CowDailyNote(
      cowId: cow.id,
      now: now,
      records: history.measurements,
      rhythm: rhythm,
    );
    return (
      rhythm: rhythm,
      distance: route.any((leg) => leg.length >= 2) ? meters / 1000 : null,
      route: route,
      note: note.message(const []),
      comparison:
          cow.status == CowStatus.check ||
              cow.status.isDataProblem ||
              !note.canCompare
          ? null
          : _compareHistory(store, cow.id, note),
    );
  }

  Future<String> _compareHistory(
    AppStore store,
    String cowId,
    CowDailyNote note,
  ) async {
    Future<List<Measurement>?> historyFor(int offset) async {
      final date = DateTime(
        note.day.year,
        note.day.month,
        note.day.day - offset,
      );
      try {
        return (await store.history(cowId, date)).measurements;
      } on Exception {
        return null;
      }
    }

    return note.message(
      await Future.wait([
        for (var offset = 1; offset <= 7; offset++) historyFor(offset),
      ]),
    );
  }

  void _toggle(double compact, double expanded) {
    final controller = widget.controller;
    if (!controller.isAttached) return;
    final target = controller.size > compact + .035 ? compact : expanded;
    HapticFeedback.selectionClick();
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpTo(target);
    } else {
      controller.animateTo(
        target,
        duration: const Duration(milliseconds: 390),
        curve: Curves.easeOutQuart,
      );
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_ActivityRecord>(
    future: _recordFor(widget.cow),
    builder: (context, snapshot) => _buildPaperStack(context, snapshot),
  );

  Widget _buildPaperStack(
    BuildContext context,
    AsyncSnapshot<_ActivityRecord> active,
  ) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        final scaler = MediaQuery.textScalerOf(context);
        final textScale = scaler.scale(14);
        final extraText = math.max(0.0, textScale - 14);
        final noteLines = CowActivitySheet.noteLines(scaler, box.maxWidth);
        final coverHeight = CowActivitySheet.foldedHeight(scaler, box.maxWidth);
        final compact = (coverHeight / box.maxHeight).clamp(.12, .79);
        _compactExtent = compact;
        final expanded =
            ((528 +
                        (widget.cow.status == CowStatus.check
                            ? 92 + 52 * (cowCheckReasons(widget.cow).length - 1)
                            : 0) +
                        extraText * 8) /
                    box.maxHeight)
                .clamp(compact + .10, .98);
        return DraggableScrollableSheet(
          controller: widget.controller,
          initialChildSize: compact,
          minChildSize: compact,
          maxChildSize: expanded,
          snap: !reduced,
          snapAnimationDuration: const Duration(milliseconds: 285),
          builder: (context, scroll) {
            _paperScroll = scroll;
            Widget page(
              Cow cow,
              ScrollController? scroll,
              AsyncSnapshot<_ActivityRecord> snapshot,
            ) {
              final loading = snapshot.connectionState != ConnectionState.done;
              final record = loading ? null : snapshot.data;
              return Material(
                color: AppColors.reportPaper,
                shape: const RoundedRectangleBorder(
                  borderRadius: _reportCorners,
                ),
                clipBehavior: Clip.antiAlias,
                child: CustomPaint(
                  painter: const _PaperGrain(),
                  child: ListView.builder(
                    controller: scroll,
                    primary: false,
                    physics: const AlwaysScrollableScrollPhysics(),
                    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                    padding: EdgeInsets.zero,
                    itemCount: 2,
                    itemBuilder: (context, i) => i == 0
                        ? ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: box.maxHeight * compact,
                            ),
                            child: _CowSheetHeader(
                              profileBook: widget.store.profileBook,
                              cow: cow,
                              now: widget.now,
                              noteLines: noteLines,
                              note: cowReportNote(
                                cow,
                                notice: widget.notices[cow.id],
                                observation:
                                    record?.note ??
                                    (snapshot.hasError
                                        ? '今日の記録を取得できませんでした。'
                                        : '今日の記録を確認しています。'),
                              ),
                              comparison:
                                  cow.status == CowStatus.check ||
                                      widget.notices.containsKey(cow.id)
                                  ? null
                                  : record?.comparison,
                              suggested:
                                  cow.id == widget.cow.id && widget.suggested,
                              onToggle: () => _toggle(compact, expanded),
                              onDetails: widget.onDetails,
                            ),
                          )
                        : _ActivitySheetBody(
                            key: ValueKey(cow.id),
                            record: record,
                            loading: loading,
                            error: !loading && snapshot.hasError,
                            cow: cow,
                            onRoute: widget.onRoute,
                            animateEntrance:
                                scroll != null && _lastTurnedCowId != cow.id,
                          ),
                  ),
                ),
              );
            }

            return Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (_) {
                    _turning = widget.cows.length > 1 && _mapTurnTarget == null;
                    if (_turning) _turn.stop();
                  },
                  onHorizontalDragUpdate: (event) {
                    if (!_turning) return;
                    _turn.value =
                        (_turn.value - event.delta.dx / (box.maxWidth * .84))
                            .clamp(-1.0, 1.0);
                  },
                  onHorizontalDragCancel: _cancelTurn,
                  onHorizontalDragEnd: (event) =>
                      _endTurn(-(event.primaryVelocity ?? 0), scroll),
                  child: AnimatedBuilder(
                    animation: _turn,
                    child: page(widget.cow, scroll, active),
                    builder: (context, front) {
                      final value = _turn.value;
                      final previous = value > 0;
                      final neighbor = reduced || value == 0
                          ? null
                          : _mapTurnTarget ?? _neighbor(previous ? -1 : 1);
                      final fold = neighbor == null
                          ? 0.0
                          : previous
                          ? 1 - value
                          : -value;
                      final cover = _isCover && neighbor != null;
                      final progress = value.abs();
                      final peel = cover && _mapTurnTarget == null;
                      final release = peel
                          ? Curves.easeInOut.transform(
                              ((progress - .20) / .80).clamp(0.0, 1.0),
                            )
                          : 0.0;
                      final corner = peel
                          ? 13 *
                                Curves.easeOut.transform(
                                  (progress * 3).clamp(0.0, 1.0),
                                )
                          : 0.0;
                      final preview = neighbor == null
                          ? null
                          : ExcludeSemantics(
                              child: IgnorePointer(
                                child: FutureBuilder<_ActivityRecord>(
                                  key: ValueKey(neighbor.id),
                                  future: _recordFor(neighbor),
                                  builder: (context, snapshot) =>
                                      page(neighbor, null, snapshot),
                                ),
                              ),
                            );
                      return Stack(
                        clipBehavior: Clip.none,
                        fit: StackFit.expand,
                        children: [
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: _reportCorners,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black38,
                                  offset: Offset(0, 4),
                                  blurRadius: 13,
                                ),
                              ],
                            ),
                          ),
                          for (
                            var depth = math.min(2, widget.cows.length - 1);
                            depth >= 1;
                            depth--
                          )
                            Positioned(
                              left: -depth * 2.0,
                              right: depth * 2.0,
                              top: depth * 2.0,
                              bottom: -depth * 2.0,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Color.lerp(
                                    AppColors.reportPaper,
                                    AppColors.reportRule,
                                    depth * .24,
                                  ),
                                  borderRadius: _reportCorners,
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Colors.black12,
                                      blurRadius: 2,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (cover && preview != null)
                            ColoredBox(
                              color: AppColors.reportPaper,
                              child: Opacity(
                                opacity: peel
                                    ? ((release - .46) / .54).clamp(0.0, 1.0)
                                    : 1,
                                child: preview,
                              ),
                            )
                          else if (!previous && preview != null)
                            preview,
                          Opacity(
                            key: const ValueKey('report-front'),
                            opacity: cover
                                ? 1 -
                                      (peel
                                          ? (release / .46).clamp(0.0, 1.0)
                                          : progress)
                                : 1,
                            child: Transform.translate(
                              offset: Offset(
                                peel ? -value.sign * 18 * release : 0,
                                0,
                              ),
                              child: CustomPaint(
                                foregroundPainter: corner > 0
                                    ? _StickerLift(corner)
                                    : null,
                                child: ClipPath(
                                  clipper: cover
                                      ? _StickerFace(corner)
                                      : _ReportFaceClipper(previous ? 0 : fold),
                                  child: front,
                                ),
                              ),
                            ),
                          ),
                          if (!cover && previous && preview != null)
                            ClipPath(
                              clipper: _ReportFaceClipper(fold),
                              child: preview,
                            ),
                          if (!cover && fold > 0 && fold < 1)
                            IgnorePointer(
                              child: CustomPaint(
                                painter: _ReportFoldPainter(fold),
                              ),
                            ),
                          if (widget.cows.length > 1)
                            const Positioned(
                              right: 15,
                              top: 10,
                              child: IgnorePointer(
                                child: CustomPaint(
                                  size: Size(29, 15),
                                  painter: _StaplePainter(),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                if (widget.cows.length > 1)
                  Positioned(
                    left: 0,
                    bottom: 0,
                    width: 100,
                    height: 24,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onPanStart: (_) {
                        if (_mapTurnTarget != null) return;
                        _turning = true;
                        _turn.stop();
                      },
                      onPanUpdate: (event) {
                        if (!_turning) return;
                        _turn.value =
                            (_turn.value +
                                    _cornerPull(event.delta) /
                                        (box.maxWidth * .84))
                                .clamp(-1.0, 1.0);
                      },
                      onPanCancel: _cancelTurn,
                      onPanEnd: (event) => _endTurn(
                        _cornerPull(event.velocity.pixelsPerSecond),
                        scroll,
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

const _dailyNoteStyle = TextStyle(
  fontSize: 13,
  height: 1.3,
  color: AppColors.ink,
);

const _reportCorners = BorderRadius.all(Radius.circular(3));

// The lifted corner is confined to the bottom margin beneath the daily note.
class _StickerFace extends CustomClipper<Path> {
  const _StickerFace(this.lift);
  final double lift;

  @override
  Path getClip(Size size) => Path()
    ..moveTo(0, 0)
    ..lineTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(lift * 2.2, size.height)
    ..quadraticBezierTo(
      lift * .65,
      size.height - lift * .15,
      0,
      size.height - lift,
    )
    ..close();

  @override
  bool shouldReclip(_StickerFace oldClipper) => lift != oldClipper.lift;
}

class _StickerLift extends CustomPainter {
  const _StickerLift(this.lift);
  final double lift;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(0, size.height);
    // A curved silhouette and a tapering shadow make the corner lift
    // without drawing a crease across the cow's name.
    final lip = Path()
      ..moveTo(0, -lift)
      ..quadraticBezierTo(lift * .65, -lift * .15, lift * 2.2, 0)
      ..quadraticBezierTo(lift * .85, -lift * 1.14, 0, -lift)
      ..close();
    canvas.drawShadow(lip, Colors.black54, lift * .22, false);
    canvas.drawPath(
      lip,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, -lift),
          Offset(0, 0),
          [Colors.white, AppColors.reportPaperBack, AppColors.reportRule],
          [0, .68, 1],
        ),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StickerLift oldDelegate) => lift != oldDelegate.lift;
}

/// Sweeps from the loose lower-left corner toward the stapled upper-right.
class _ReportFold {
  _ReportFold(this.size, this.progress)
    : anchor = Offset(size.width * progress, size.height * (1 - progress)) {
    // On the short cover, sweep across the text with a narrow rolled edge.
    // Blend back into the full report fold as the sheet grows taller.
    final reportAngle = math.atan2(-size.width, size.height);
    final angle =
        ui.lerpDouble(reportAngle, -.28, coverBlend)! +
        .16 * math.sin(math.pi * progress) * (1 - coverBlend);
    normal = Offset(math.cos(angle), math.sin(angle));
    tangent = Offset(-normal.dy, normal.dx);
  }

  final Size size;
  final double progress;
  final Offset anchor;
  late final Offset normal;
  late final Offset tangent;

  double get coverBlend =>
      ((size.width / size.height - 1.4) / 1.1).clamp(0.0, 1.0);

  Path get sheet =>
      Path()..addRRect(_reportCorners.toRRect(Offset.zero & size));

  Path halfPlane(double side) {
    final reach = size.width + size.height;
    final along = tangent * reach;
    final across = normal * (reach * side);
    return Path()..addPolygon([
      anchor - along,
      anchor + along,
      anchor + along + across,
      anchor - along + across,
    ], true);
  }

  Path get face => Path.combine(PathOperation.intersect, sheet, halfPlane(1));

  double _depth(Offset point) {
    final relative = anchor - point;
    return relative.dx * normal.dx + relative.dy * normal.dy;
  }

  Path get reverse {
    final bounds = Offset.zero & size;
    final corners = [
      bounds.topLeft,
      bounds.bottomLeft,
      bounds.bottomRight,
      bounds.topRight,
    ];
    final lifted = <Offset>[];
    for (var index = 0; index < corners.length; index++) {
      final start = corners[index];
      final end = corners[(index + 1) % corners.length];
      final startDepth = _depth(start);
      final endDepth = _depth(end);
      if (startDepth >= 0) lifted.add(start);
      if ((startDepth > 0 && endDepth < 0) ||
          (startDepth < 0 && endDepth > 0)) {
        lifted.add(
          Offset.lerp(start, end, startDepth / (startDepth - endDepth))!,
        );
      }
    }
    if (lifted.isEmpty) return Path();

    final curl = math.sin(math.pi * progress);
    final close = Curves.easeInOut.transform(
      ((progress - .52) / .48).clamp(0.0, 1.0),
    );
    final projection = (.49 + .20 * curl) * (1 - .87 * close);
    final span = math.min(size.width, size.height);

    Offset project(Offset point) {
      final depth = math.max(0.0, _depth(point));
      final bow = depth * depth / span * curl;
      final fullLift =
          point +
          normal * (depth * (1 + projection) - bow * .14) -
          tangent * (bow * .23);
      final crease = point + normal * depth;
      final rollWidth = math.min(23.0, span * .16);
      final rolledEdge =
          crease +
          normal * (rollWidth * (1 - math.exp(-depth / rollWidth)) * curl);
      final liftedPoint = Offset.lerp(fullLift, rolledEdge, coverBlend)!;
      // Keep the lift shallow above the stack. Preserve the horizontal
      // projection so the flap can pass the paper margin and reach the screen edge.
      const riseLimit = 24.0;
      final y = liftedPoint.dy;
      return Offset(
        liftedPoint.dx,
        y < 0 ? riseLimit * (math.exp(y / riseLimit) - 1) : y,
      );
    }

    final first = project(lifted.first);
    final path = Path()..moveTo(first.dx, first.dy);
    for (var index = 0; index < lifted.length; index++) {
      final start = lifted[index];
      final end = lifted[(index + 1) % lifted.length];
      const sections = 4;
      var from = project(start);
      for (var section = 0; section < sections; section++) {
        final to = project(Offset.lerp(start, end, (section + 1) / sections)!);
        final middle = project(
          Offset.lerp(start, end, (section + .5) / sections)!,
        );
        final control = middle * 2 - (from + to) * .5;
        path.quadraticBezierTo(control.dx, control.dy, to.dx, to.dy);
        from = to;
      }
    }
    return path..close();
  }
}

class _ReportFaceClipper extends CustomClipper<Path> {
  const _ReportFaceClipper(this.progress);

  final double progress;

  @override
  Path getClip(Size size) {
    if (progress == 0) return Path()..addRect(Offset.zero & size);
    if (progress >= 1 || size.isEmpty) return Path();
    return _ReportFold(size, progress).face;
  }

  @override
  bool shouldReclip(_ReportFaceClipper oldClipper) =>
      oldClipper.progress != progress;
}

class _ReportFoldPainter extends CustomPainter {
  const _ReportFoldPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final fold = _ReportFold(size, progress);
    final reverse = fold.reverse;
    final lift = math.sin(math.pi * progress);
    final opacity =
        1 - Curves.easeIn.transform(((progress - .83) / .17).clamp(0.0, 1.0));
    const paperBack = AppColors.reportPaperBack;
    final creaseShade = Color.lerp(paperBack, AppColors.reportRule, .44)!;
    final curlHighlight = Color.lerp(paperBack, Colors.white, .62)!;

    canvas.save();
    canvas.clipPath(fold.sheet);
    canvas.drawPath(
      reverse.shift(-fold.normal * (5 + 10 * lift)),
      Paint()
        ..color = Colors.black.withValues(alpha: .29 * opacity * lift)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3 + 9 * lift),
    );
    canvas.drawPath(
      reverse.shift(-fold.normal * (2 * lift)),
      Paint()
        ..color = Colors.black.withValues(alpha: .13 * opacity * lift)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.restore();
    canvas.drawPath(
      reverse,
      Paint()
        ..shader = ui.Gradient.linear(
          fold.anchor,
          fold.anchor +
              fold.normal *
                  ui.lerpDouble(
                    24 + 68 * lift,
                    6 + 12 * lift,
                    fold.coverBlend,
                  )!,
          [
            creaseShade.withValues(alpha: opacity),
            curlHighlight.withValues(alpha: opacity),
            paperBack.withValues(alpha: opacity),
          ],
          [0, .43, 1],
        ),
    );
    canvas.drawPath(
      reverse,
      Paint()
        ..color = Colors.white.withValues(alpha: .46 * opacity)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = .5,
    );
  }

  @override
  bool shouldRepaint(_ReportFoldPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

class _StaplePainter extends CustomPainter {
  const _StaplePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final start = const Offset(3, 2.5);
    final end = Offset(size.width - 3, size.height - 2.5);
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (final tip in [start, end]) {
      canvas.drawCircle(tip, 1.85, paint..color = Colors.black38);
    }
    canvas.drawLine(
      start.translate(0, .65),
      end.translate(0, .65),
      paint..strokeWidth = 3.0,
    );
    canvas.drawLine(
      start,
      end,
      paint
        ..strokeWidth = 2.35
        ..color = const Color(0xff96999b),
    );
    canvas.drawLine(
      start.translate(0, -.35),
      end.translate(0, -.35),
      paint
        ..strokeWidth = .8
        ..color = const Color(0xffeef0ef),
    );
  }

  @override
  bool shouldRepaint(_StaplePainter oldDelegate) => false;
}

class _PaperGrain extends CustomPainter {
  const _PaperGrain();

  @override
  void paint(Canvas canvas, Size size) {
    final grain = Paint()..color = AppColors.reportRule.withValues(alpha: .055);
    final random = math.Random(42);
    for (var i = 0; i < size.width * size.height / 70; i++) {
      canvas.drawCircle(
        Offset(
          random.nextDouble() * size.width,
          random.nextDouble() * size.height,
        ),
        .25 + random.nextDouble() * .2,
        grain,
      );
    }
  }

  @override
  bool shouldRepaint(_PaperGrain oldDelegate) => false;
}

String _fixAgeLabel(DateTime measuredAt, DateTime now) {
  final age = now.difference(measuredAt);
  if (age.inDays > 0) return '${age.inDays}日前';
  if (age.inHours > 0) return '${age.inHours}時間前';
  if (age.inMinutes > 0) return '${age.inMinutes}分前';
  return 'たった今';
}

class _CowSheetHeader extends StatelessWidget {
  const _CowSheetHeader({
    required this.cow,
    required this.now,
    required this.note,
    required this.noteLines,
    required this.comparison,
    this.suggested = false,
    this.onToggle,
    this.onDetails,
    this.reportName,
    this.profileBook,
    this.historicalFix,
    this.historical = false,
  });

  final Cow cow;
  final DateTime now;
  final String note;
  final int noteLines;
  final Future<String>? comparison;
  final bool suggested;
  final VoidCallback? onToggle;
  final VoidCallback? onDetails;
  final String? reportName;
  final CowProfileBook? profileBook;
  final String? historicalFix;
  final bool historical;

  @override
  Widget build(BuildContext context) {
    final gps = cow.latestPosition;
    final age = gps != null && gps.isUsable
        ? _fixAgeLabel(gps.measuredAt, now)
        : null;
    final ageRow = Container(
      constraints: const BoxConstraints(minHeight: 31),
      alignment: AlignmentDirectional.centerStart,
      padding: const EdgeInsetsDirectional.fromSTEB(17, 5, 44, 5),
      child: Text(
        (historical ? historicalFix : age) ?? '位置情報なし',
        key: onToggle == null ? null : const ValueKey('home-fix-age'),
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: AppColors.muted,
          fontFeatures: tabularFigures,
        ),
      ),
    );
    Widget nameText(String value) => Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 27,
        height: 1.1,
        letterSpacing: -.6,
        fontWeight: FontWeight.w600,
        fontFeatures: tabularFigures,
      ),
    );
    final book = profileBook;
    final name = book == null
        ? nameText(reportName ?? cow.displayName)
        : ListenableBuilder(
            listenable: book,
            builder: (context, _) {
              final entry = book.entry(cow.id);
              final label = entry.value(cow, CowProfileField.name);
              final number = entry.value(cow, CowProfileField.herdNumber);
              if (number.isEmpty || number == label) return nameText(label);
              return LayoutBuilder(
                builder: (context, box) => Row(
                  children: [
                    Flexible(child: nameText(label)),
                    const SizedBox(width: 6),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: box.maxWidth * .4),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: CowEarTag(number, compact: true),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (onToggle == null)
          ageRow
        else
          Semantics(
            button: true,
            label: age == null ? '活動シートを開閉、位置情報なし' : '活動シートを開閉、測位から$age',
            onTap: onToggle,
            excludeSemantics: true,
            child: InkWell(
              key: const ValueKey('activity-sheet-handle'),
              onTap: onToggle,
              child: ageRow,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 0, 17, 5),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: onDetails == null
                    ? name
                    : Tooltip(
                        message: '詳細を見る',
                        child: InkWell(
                          onTap: onDetails,
                          child: Semantics(
                            label: suggested ? '気になる牛' : '選択中の牛',
                            child: name,
                          ),
                        ),
                      ),
              ),
              if (!historical) ...[
                const SizedBox(width: 6),
                Expanded(
                  flex: 2,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: CowStatusSticker(status: cow.status),
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 2, 17, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 2,
                height: 12,
                margin: const EdgeInsetsDirectional.only(top: 2, end: 8),
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
              Expanded(
                child: FutureBuilder<String>(
                  key: ValueKey(cow.id),
                  future: comparison,
                  builder: (context, snapshot) {
                    final text =
                        snapshot.connectionState == ConnectionState.done
                        ? snapshot.data ?? note
                        : note;
                    return Tooltip(
                      message: text,
                      child: Text(
                        text,
                        key: onToggle == null
                            ? null
                            : const ValueKey('home-daily-note'),
                        maxLines: noteLines,
                        overflow: TextOverflow.ellipsis,
                        style: _dailyNoteStyle,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

IconData cowStatusIcon(CowStatus status) => switch (status) {
  CowStatus.normal => Icons.check_rounded,
  CowStatus.check => Icons.error_outline_rounded,
  CowStatus.disconnected => Icons.wifi_off_rounded,
  CowStatus.locating => Icons.gps_not_fixed_rounded,
  CowStatus.learning => Icons.hourglass_empty_rounded,
  CowStatus.insufficient => Icons.data_usage_rounded,
  CowStatus.pendingAttachment => Icons.schedule_rounded,
  CowStatus.noData => Icons.sensors_off_rounded,
  CowStatus.unknown => Icons.help_outline_rounded,
};

class CowStatusSticker extends StatelessWidget {
  const CowStatusSticker({super.key, required this.status});

  final CowStatus status;

  @override
  Widget build(BuildContext context) {
    final icon = cowStatusIcon(status);
    final needsCheck = status == CowStatus.check;

    final ink = switch (status) {
      CowStatus.check => Colors.white,
      CowStatus.normal => AppColors.accent,
      _ => AppColors.muted,
    };
    final fill = switch (status) {
      CowStatus.check => AppColors.accent,
      CowStatus.normal => Color.alphaBlend(
        AppColors.accent.withValues(alpha: .09),
        AppColors.reportPaper,
      ),
      _ => AppColors.surfaceHigh,
    };

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(5, 4, 10, 4),
        decoration: BoxDecoration(
          color: fill,
          border: Border.all(color: AppColors.surface, width: 2),
          borderRadius: BorderRadius.circular(19),
          boxShadow: [
            BoxShadow(
              color: AppColors.ink.withValues(alpha: .10),
              blurRadius: 2,
              offset: const Offset(0, 1),
            ),
            BoxShadow(
              color: AppColors.ink.withValues(alpha: .06),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: needsCheck ? Colors.transparent : AppColors.surface,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(3.5),
                  child: Icon(icon, size: 17, color: ink),
                ),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              status.label,
              style: TextStyle(
                color: needsCheck ? Colors.white : AppColors.ink,
                fontSize: 13,
                height: 1.15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HourReadout extends StatelessWidget {
  const _HourReadout({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: AppColors.surfaceHigh,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(
        label,
        style: const TextStyle(
          color: AppColors.ink,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          fontFeatures: tabularFigures,
        ),
      ),
    ),
  );
}

class _CheckReasonDetails extends StatelessWidget {
  const _CheckReasonDetails(this.cow);

  final Cow cow;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        '判定の理由',
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
      for (final (i, reason) in cowCheckReasons(cow).indexed)
        if (i > 0 || reason.detail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              [
                if (i > 0) reason.summary,
                if (reason.detail.isNotEmpty) reason.detail,
              ].join(' '),
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                color: AppColors.ink,
              ),
            ),
          ),
      const SizedBox(height: 10),
    ],
  );
}

class _ActivitySheetBody extends StatelessWidget {
  const _ActivitySheetBody({
    super.key,
    required this.record,
    required this.loading,
    required this.error,
    required this.cow,
    required this.onRoute,
    required this.animateEntrance,
  });

  final _ActivityRecord? record;
  final bool loading;
  final bool error;
  final Cow cow;
  final ValueChanged<List<List<Measurement>>> onRoute;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final rhythm = record?.rhythm;
    final km = record?.distance;
    final check = cow.status == CowStatus.check;
    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 0, 15, 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Perforation(),
          const SizedBox(height: 8),
          if (check) _CheckReasonDetails(cow),
          if (rhythm != null)
            CowActivityMetrics(
              activity: rhythm.today,
              activityLabel: '今日の活動率',
              distanceLabel: '今日の移動距離',
              hours: rhythm.hours,
              distance: km,
              animateEntrance: animateEntrance,
            ),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: LinearProgressIndicator(semanticsLabel: '活動量を読み込み中'),
            )
          else if (error)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('活動量を取得できません'),
            ),
          const _Perforation(),
          _ReportBattery(
            percentage: cow.batteryPercent,
            gaugeKey: const ValueKey('sheet-battery'),
          ),
          if (rhythm != null) ...[
            const SizedBox(height: 8),
            Center(
              child: FilledButton.icon(
                key: const ValueKey('home-show-route'),
                onPressed: () => onRoute(record!.route),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.ink,
                  foregroundColor: AppColors.onInk,
                  minimumSize: const Size(140, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  textStyle: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                icon: const Icon(Icons.route_rounded, size: 18),
                label: const Text('経路を確認'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class DatedCowActivityReport extends StatelessWidget {
  const DatedCowActivityReport({
    super.key,
    required this.cow,
    required this.name,
    required this.note,
    required this.today,
    required this.rhythm,
    required this.distance,
    required this.failed,
    this.lastFix,
  });

  final Cow cow;
  final String name;
  final String note;
  final bool today;
  final ActivityRhythm? rhythm;
  final double? distance;
  final bool failed;
  final DateTime? lastFix;

  @override
  Widget build(BuildContext context) {
    final timeInJapan = lastFix?.toUtc().add(const Duration(hours: 9));
    final fix = timeInJapan == null
        ? null
        : '最終測位 ${timeInJapan.hour.toString().padLeft(2, '0')}:${timeInJapan.minute.toString().padLeft(2, '0')}';
    return _ActivityPaper(
      header: _CowSheetHeader(
        cow: cow,
        now: DateTime.now(),
        note: note,
        noteLines: 3,
        comparison: null,
        reportName: name,
        historical: !today,
        historicalFix: fix,
      ),
      body: [
        if (today && cow.status == CowStatus.check) _CheckReasonDetails(cow),
        if (rhythm case final activity?)
          CowActivityMetrics(
            activity: activity.today,
            activityLabel: today ? '今日の活動率' : '活動率',
            distanceLabel: today ? '今日の移動距離' : '移動距離',
            hours: activity.hours,
            distance: distance,
            animateEntrance: true,
          )
        else if (!failed)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: LinearProgressIndicator(semanticsLabel: '活動量を読み込み中'),
          ),
      ],
    );
  }
}

class CowAverageActivityReport extends StatelessWidget {
  const CowAverageActivityReport({
    super.key,
    required this.cow,
    required this.name,
    required this.average,
  });

  final Cow cow;
  final String name;
  final CowActivityAverage average;

  @override
  Widget build(BuildContext context) {
    final first = average.firstRecordedDay;
    final period = first == null
        ? '過去の記録なし'
        : '${FarmDate.format(first)} 〜 ${FarmDate.format(average.lastCompletedDay)}';
    return _ActivityPaper(
      header: _CowSheetHeader(
        cow: cow,
        now: DateTime.now(),
        note: average.note,
        noteLines: 3,
        comparison: null,
        reportName: name,
        historical: true,
        historicalFix: period,
      ),
      body: [
        if (average.hasAverage)
          CowActivityMetrics(
            activity: average.activity,
            hours: average.hours,
            distance: average.distanceKm,
            animateEntrance: true,
            activityLabel: '平均活動率',
            activityDetail: '${average.activityDays}日分',
            distanceLabel: '平均移動距離',
            distanceDetail: '1日あたり・${average.distanceDays}日分',
            chartTitle: '時間帯別の平均',
          ),
      ],
    );
  }
}

class _ActivityPaper extends StatelessWidget {
  const _ActivityPaper({required this.header, required this.body});
  final Widget header;
  final List<Widget> body;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: AppColors.reportPaper,
      borderRadius: _reportCorners,
      boxShadow: AppColors.cardShadow,
    ),
    child: CustomPaint(
      painter: const _PaperGrain(),
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Padding(
                padding: const EdgeInsets.fromLTRB(15, 0, 15, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _Perforation(),
                    const SizedBox(height: 8),
                    ...body,
                    const _Perforation(),
                  ],
                ),
              ),
            ],
          ),
          const Positioned(
            right: 15,
            top: 10,
            child: IgnorePointer(
              child: CustomPaint(size: Size(29, 15), painter: _StaplePainter()),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ReportBattery extends StatelessWidget {
  const _ReportBattery({required this.percentage, this.gaugeKey});
  final int? percentage;
  final Key? gaugeKey;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Expanded(
        child: Text(
          '首輪の電池',
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
      ),
      CollarBattery(
        key: gaugeKey,
        percentage: percentage,
        fontSize: 15,
        glyphWidth: 32,
      ),
    ],
  );
}

class CowActivityMetrics extends StatelessWidget {
  const CowActivityMetrics({
    super.key,
    required this.activity,
    required this.hours,
    required this.distance,
    required this.animateEntrance,
    this.activityLabel = '活動率',
    this.distanceLabel = '移動距離',
    this.activityDetail,
    this.activityValue,
    this.activitySource,
    this.distanceDetail,
    this.chartTitle = '時間帯別',
  });

  final double? activity;
  final List<ActivityHour> hours;
  final double? distance;
  final bool animateEntrance;
  final String activityLabel;
  final String distanceLabel;
  final String? activityDetail;
  final String? activityValue;
  final String? activitySource;
  final String? distanceDetail;
  final String chartTitle;

  @override
  Widget build(BuildContext context) {
    final km = distance;
    const detailStyle = TextStyle(fontSize: 11, color: AppColors.muted);
    return Column(
      children: [
        LayoutBuilder(
          builder: (context, box) {
            const gap = 12.0;
            final diameter = math.min(145.0, (box.maxWidth - gap) / 2);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    children: [
                      _MetricRing(
                        key: const ValueKey('sheet-activity'),
                        diameter: diameter,
                        ratio: activity,
                        value:
                            activityValue ??
                            (activity == null
                                ? '—'
                                : (activity! * 100).round().toString()),
                        unit: '%',
                        label: activityLabel,
                        animateEntrance: animateEntrance,
                      ),
                      if (activityDetail case final detail?)
                        Text(
                          detail,
                          style: activityValue == null
                              ? detailStyle
                              : const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.ink,
                                ),
                          textAlign: TextAlign.center,
                        ),
                      if (activitySource case final source?)
                        Text(
                          source,
                          style: detailStyle,
                          textAlign: TextAlign.center,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: gap),
                Expanded(
                  child: Column(
                    children: [
                      Tooltip(
                        message: '4 kmでアークが満ちる（表示の目安）',
                        child: _MetricRing(
                          key: const ValueKey('sheet-distance'),
                          diameter: diameter,
                          ratio: km == null ? null : (km / 4).clamp(0.0, 1.0),
                          value: km?.toStringAsFixed(1) ?? '—',
                          unit: 'km',
                          label: distanceLabel,
                          animateEntrance: animateEntrance,
                        ),
                      ),
                      if (distanceDetail case final detail?)
                        Text(
                          detail,
                          style: detailStyle,
                          textAlign: TextAlign.center,
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 6),
        if (hours.isNotEmpty)
          _RhythmChart(
            hours: hours,
            animateEntrance: animateEntrance,
            title: chartTitle,
          ),
      ],
    );
  }
}

class _Perforation extends StatelessWidget {
  const _Perforation();
  @override
  Widget build(BuildContext context) => const SizedBox(
    height: 18,
    width: double.infinity,
    child: CustomPaint(painter: PaperRulePainter()),
  );
}

class PaperRulePainter extends CustomPainter {
  const PaperRulePainter();
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = AppColors.reportRule
      ..strokeWidth = 1;
    for (double x = 0; x < size.width; x += 7) {
      canvas.drawLine(
        Offset(x, size.height / 2),
        Offset(math.min(x + 3, size.width), size.height / 2),
        ink,
      );
    }
  }

  @override
  bool shouldRepaint(PaperRulePainter oldDelegate) => false;
}

String _percent(double? ratio) =>
    ratio == null ? '—' : '${(ratio * 100).round()}%';

class _MetricRing extends StatelessWidget {
  const _MetricRing({
    super.key,
    required this.diameter,
    required this.ratio,
    required this.value,
    required this.label,
    required this.unit,
    required this.animateEntrance,
  });
  final double diameter;
  final double? ratio;
  final String value;
  final String label;
  final String unit;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final reduced = !animateEntrance || MediaQuery.disableAnimationsOf(context);
    final suffix = ratio == null ? '' : unit;
    final displayValue = suffix == 'km' ? '$value km' : '$value$suffix';
    return SizedBox.square(
      dimension: diameter,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: ratio ?? 0),
              duration: reduced
                  ? Duration.zero
                  : const Duration(milliseconds: 720),
              curve: Curves.easeOutCubic,
              builder: (context, rate, _) => CustomPaint(
                painter: _ActivityRing(reduced ? (ratio ?? 0) : rate),
              ),
            ),
          ),
          Center(
            child: SizedBox(
              width: diameter * .73,
              height: diameter * .59,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        displayValue,
                        style: TextStyle(
                          color: AppColors.ink,
                          fontSize: unit == '%' ? 36 : 30,
                          height: 1.12,
                          letterSpacing: -.9,
                          fontWeight: FontWeight.w700,
                          fontFeatures: tabularFigures,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.2,
                          fontWeight: FontWeight.w400,
                          color: AppColors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivityRing extends CustomPainter {
  const _ActivityRing(this.rate);
  final double rate;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.shortestSide * 11 / 145;
    final radius = (size.shortestSide - stroke) / 2 - 1.5;
    final center = size.center(Offset.zero);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = AppColors.surfaceHigh;
    const start = -math.pi / 2;
    const sweep = math.pi * 2;
    final bounds = Rect.fromCircle(center: center, radius: radius);
    canvas.drawArc(bounds, start, sweep, false, paint);
    if (rate > 0) {
      paint.color = AppColors.ringActive;
      canvas.drawArc(bounds, start, sweep * rate, false, paint);
    }
  }

  @override
  bool shouldRepaint(_ActivityRing oldDelegate) => oldDelegate.rate != rate;
}

class _RhythmChart extends StatefulWidget {
  const _RhythmChart({
    required this.hours,
    required this.animateEntrance,
    required this.title,
  });
  final List<ActivityHour> hours;
  final bool animateEntrance;
  final String title;

  @override
  State<_RhythmChart> createState() => _RhythmChartState();
}

class _RhythmChartState extends State<_RhythmChart> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final hours = widget.hours;
    final selected = _selected != null && _selected! < hours.length
        ? _selected
        : null;
    final reduced =
        !widget.animateEntrance || MediaQuery.disableAnimationsOf(context);
    final scale = hours.any((h) => (h.today ?? 0) > .5) ? 1.0 : .5;
    final plot = SizedBox(
      height: 101,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: reduced ? 1 : 0, end: 1),
        duration: reduced ? Duration.zero : const Duration(milliseconds: 820),
        curve: const Interval(.18, 1, curve: Curves.easeOutCubic),
        builder: (context, t, child) => CustomPaint(
          painter: _RhythmPainter(hours, reduced ? 1 : t, selected, scale),
          child: child,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < hours.length; i++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: selected == i,
                  label: '$i時台の活動率 ${_percent(hours[i].today)}',
                  child: GestureDetector(
                    key: ValueKey('activity-hour-$i'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _selected = selected == i ? null : i);
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 7),
        if (hours.every((h) => h.today == null))
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Text('活動の記録はまだありません'),
          )
        else ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: SizedBox(
                  height: 101,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${(scale * 100).round()}%', style: _axisStyle),
                      Text('${(scale * 50).round()}', style: _axisStyle),
                      const Text('0', style: _axisStyle),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  children: [
                    plot,
                    Row(
                      children: [
                        for (var h = 0; h < hours.length; h++)
                          Expanded(
                            child:
                                h % 6 == 0 ||
                                    (h == hours.length - 1 && h % 6 >= 3)
                                ? FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text('$h時', style: _axisStyle),
                                  )
                                : const SizedBox(height: 14),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          AnimatedSwitcher(
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 260),
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween(begin: .86, end: 1.0).animate(
                  CurvedAnimation(parent: animation, curve: Curves.easeOutBack),
                ),
                alignment: Alignment.topLeft,
                child: child,
              ),
            ),
            child: selected == null
                ? const SizedBox.shrink()
                : Padding(
                    key: ValueKey(selected),
                    padding: const EdgeInsets.only(top: 7, bottom: 2),
                    child: _HourReadout(
                      label:
                          '$selected時台　活動率 ${_percent(hours[selected].today)}',
                    ),
                  ),
          ),
        ],
      ],
    );
  }
}

const _axisStyle = TextStyle(fontSize: 10, color: AppColors.muted);

class _RhythmPainter extends CustomPainter {
  const _RhythmPainter(this.hours, this.progress, this.selected, this.scale);

  final List<ActivityHour> hours;
  final double progress;
  final int? selected;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / hours.length;
    const top = 4.0;
    final bottom = size.height - 2;
    final grid = Paint()..color = AppColors.line;
    for (final y in [top, (top + bottom) / 2, bottom]) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    double yOf(double rate) => bottom - (bottom - top) * rate / scale;
    final width = math.min(15.0, step * .67);
    for (var i = 0; i < hours.length; i++) {
      final x = step * (i + .5);
      final hour = hours[i];
      if (i == selected) {
        final highlight = Paint()..color = AppColors.surfaceHigh;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(x - step / 2, top, x + step / 2, bottom),
            const Radius.circular(5),
          ),
          highlight,
        );
      }
      final today = hour.today;
      if (today != null) {
        final y = math.min(yOf(today * progress), bottom - 2);
        final bar = Paint()..color = AppColors.accent;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(x - width / 2, y, x + width / 2, bottom),
            const Radius.circular(5),
          ),
          bar,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_RhythmPainter oldDelegate) =>
      oldDelegate.hours != hours ||
      oldDelegate.progress != progress ||
      oldDelegate.scale != scale ||
      oldDelegate.selected != selected;
}
