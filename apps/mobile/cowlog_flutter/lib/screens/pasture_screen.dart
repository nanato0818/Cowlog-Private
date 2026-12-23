import '../widgets/field_controls.dart';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import '../pasture_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../activity_summary.dart';
import '../farm_map.dart';
import '../state/app_store.dart';

class PastureScreen extends StatefulWidget {
  const PastureScreen({super.key, required this.store, required this.active});
  final AppStore store;
  final bool active;
  @override
  State<PastureScreen> createState() => _PastureScreenState();
}

class _PastureScreenState extends State<PastureScreen> {
  static const periods = {0: 'これまで', 1: '今日', 7: '過去7日間', 30: '過去30日間'};
  bool footprints = false;
  LatLng? selected;
  late Future<PastureActivity> history;
  String roster = '';
  String cacheScope = '';
  final completeDays = <DateTime, (DateTime, PastureActivity)>{};
  int generation = 0;
  bool loading = false;
  DateTime? reusableUntil;
  final _map = MapController();
  Future<PastureActivity> load() async {
    final request = ++generation;
    loading = true;
    reusableUntil = null;
    try {
      final result = PastureActivity(),
          today = farmToday(),
          store = widget.store;
      final cows =
          store.dashboard?.cows
              .where((cow) => cow.recordingStartedAt != null)
              .toList() ??
          [];
      final reset = store.pastureResetAt;
      var first = today;
      for (final cow in cows) {
        final start = farmToday(cow.recordingStartedAt!);
        if (start.isBefore(first)) first = start;
      }
      if (reset != null && farmToday(reset).isAfter(first)) {
        first = farmToday(reset);
      }
      if (store.pastureDays > 0) {
        final floor = DateTime(
          today.year,
          today.month,
          today.day - store.pastureDays + 1,
        );
        if (floor.isAfter(first)) first = floor;
      }
      final scope =
          '$reset|${store.demoMode}|${store.baseUrl}|${(cows.map((c) => '${c.id}/${c.recordingStartedAt}').toList()..sort()).join(",")}';
      if (scope != cacheScope) {
        completeDays.clear();
        cacheScope = scope;
      }
      completeDays.removeWhere(
        (day, v) => day.isAfter(today) || !v.$1.isAfter(DateTime.now()),
      );
      for (var age = 0; ; age++) {
        final day = DateTime(today.year, today.month, today.day - age);
        if (day.isBefore(first)) break;
        final hit = completeDays[day];
        if (hit != null && hit.$1.isAfter(DateTime.now())) {
          result.includeDay(hit.$2, age);
          continue;
        }
        if (store.demoMode) await WidgetsBinding.instance.endOfFrame;
        final daily = PastureActivity();
        for (final cow in cows) {
          if (!mounted || request != generation) return result;
          if (day.isBefore(farmToday(cow.recordingStartedAt!))) continue;
          try {
            final h = await store.history(
              cow.id,
              day,
              retainRaw: false,
              force: true,
            );
            daily.add(
              cow.id,
              day,
              0,
              reset == null
                  ? h.measurements
                  : h.measurements
                        .where((m) => !m.measuredAt.isBefore(reset))
                        .toList(),
            );
          } catch (_) {
            daily.failedDays++;
          }
        }
        if (!mounted || request != generation) return result;
        if (age > 0 && age <= 30 && daily.failedDays == 0 && !store.isOffline) {
          completeDays[day] = (
            DateTime.now().add(const Duration(hours: 1)),
            daily,
          );
        }
        result.includeDay(daily, age);
      }
      await result.render();
      if (result.failedDays == 0 && !store.isOffline && request == generation) {
        reusableUntil = DateTime.now().add(const Duration(minutes: 5));
      }
      return result;
    } finally {
      if (request == generation) loading = false;
    }
  }

  String get signature =>
      '${widget.store.pastureDays}|${widget.store.pastureResetAt}|${farmToday()}|${widget.store.baseUrl}|${widget.store.demoMode}|${(widget.store.dashboard?.cows.map((c) => '${c.id}/${c.recordingStartedAt}').toList() ?? [])..sort()}';
  @override
  void initState() {
    super.initState();
    roster = signature;
    history = load();
    widget.store.addListener(changed);
  }

  void changed() {
    if (mounted && widget.active && roster != signature) {
      setState(() {
        roster = signature;
        history = load();
      });
    }
  }

  @override
  void didUpdateWidget(PastureScreen old) {
    super.didUpdateWidget(old);
    if (widget.active &&
        !old.active &&
        (roster != signature ||
            (!loading && !(reusableUntil?.isAfter(DateTime.now()) ?? false)))) {
      roster = signature;
      history = load();
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(changed);
    _map.dispose();
    super.dispose();
  }

  Future<void> _choosePeriod() async {
    final current = widget.store.pastureDays;
    final next = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: Colors.white,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    '集計期間',
                    style: Theme.of(sheet).textTheme.titleLarge,
                  ),
                ),
                for (final entry in periods.entries)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    tileColor: entry.key == current
                        ? const Color(0xfff3f3f5)
                        : null,
                    title: Text(entry.value),
                    selected: entry.key == current,
                    selectedColor: Colors.black,
                    trailing: entry.key == current
                        ? const Icon(CupertinoIcons.checkmark, size: 19)
                        : null,
                    onTap: () => Navigator.pop(sheet, entry.key),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || next == null || next == current) return;
    try {
      await widget.store.setPastureDays(next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('期間を保存できませんでした')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<PastureActivity>(
    future: history,
    builder: (context, s) {
      final data = s.connectionState == ConnectionState.done ? s.data : null,
          p = selected;
      final area = p == null ? null : PastureActivity.areaAt(p);
      final cell = area == null ? null : data?.cells[data.key(area, p!)];
      final loading = s.connectionState == ConnectionState.waiting;
      final hasEstimate =
          data?.cells.values.any((cell) => cell.supported) ?? false;
      final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
      // With extendBody, the scaffold includes the tab bar in the body padding.
      final tabsBottomInset = math.max(
        MediaQuery.paddingOf(context).bottom,
        safeBottom + 74,
      );
      final legendBottom = tabsBottomInset + 8;
      final legendHeight = math.max(
        56.0,
        16 +
            MediaQuery.textScalerOf(context).scale(14) * 1.4 +
            MediaQuery.textScalerOf(context).scale(12) * 1.4,
      );
      return Stack(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final size = constraints.biggest;
              if (size.isEmpty) return const SizedBox.shrink();
              final viewport = MapCamera.initialCamera(
                const MapOptions(),
              ).withNonRotatedSize(size);
              final overview = CameraFit.bounds(
                bounds: FarmMap.bounds,
                padding: EdgeInsets.fromLTRB(
                  18,
                  math.min(
                    math.max(122.0, MediaQuery.viewPaddingOf(context).top + 74),
                    size.height * .25,
                  ),
                  18,
                  math.min(legendBottom + legendHeight + 18, size.height * .44),
                ),
                maxZoom: 19,
              ).fit(viewport);
              final window = LatLngBounds(
                FarmMap.cameraWindow.southWest,
                FarmMap.cameraWindow.northEast,
              );
              // Allow just enough headroom for the selector above the north field.
              if (size.width > size.height) {
                window.extendBounds(overview.visibleBounds);
              } else if (MediaQuery.viewPaddingOf(context).top > 0) {
                window.extend(overview.visibleBounds.northWest);
              }
              final fit = CameraFit.insideBounds(bounds: window).fit(viewport);
              final minimum = fit.zoom + .001;
              final limit = CameraConstraint.contain(bounds: window);
              final initial =
                  limit.constrain(
                    overview.withPosition(
                      zoom: math.max(overview.zoom, minimum),
                    ),
                  ) ??
                  fit;
              return FlutterMap(
                mapController: _map,
                options: MapOptions(
                  initialCenter: initial.center,
                  initialZoom: initial.zoom,
                  minZoom: minimum,
                  maxZoom: 19,
                  cameraConstraint: limit,
                  interactionOptions: const InteractionOptions(
                    flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                  ),
                  onMapEvent: (event) {
                    if (event is MapEventNonRotatedSizeChange && mounted) {
                      final camera = _map.camera;
                      _map.move(camera.center, math.max(camera.zoom, minimum));
                    }
                  },
                  onTap: (_, point) => setState(
                    () => selected = PastureActivity.areaAt(point) == null
                        ? null
                        : point,
                  ),
                ),
                children: [
                  FarmMap.clearAerial(),
                  if (data != null)
                    AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 240),
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeIn,
                      layoutBuilder: (current, previous) => Stack(
                        fit: StackFit.expand,
                        children: [...previous, ?current],
                      ),
                      child: OverlayImageLayer(
                        key: ValueKey((data, footprints)),
                        overlayImages: [
                          OverlayImage(
                            bounds: FarmMap.bounds,
                            imageProvider: MemoryImage(
                              footprints ? data.tracks : data.heat,
                            ),
                          ),
                        ],
                      ),
                    ),
                  PolygonLayer(
                    polygons: [
                      for (final a in FarmMap.areas)
                        Polygon(
                          points: a.points,
                          color: Colors.transparent,
                          borderColor: Colors.white70,
                          borderStrokeWidth: 1.3,
                        ),
                    ],
                  ),
                  if (area != null && p != null)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: p,
                          width: 186,
                          height: 82,
                          alignment: Alignment.topCenter,
                          child: IgnorePointer(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Colors.black26,
                                        blurRadius: 8,
                                      ),
                                    ],
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '区画${area.id} · ${footprints && cell != null
                                              ? "足あと"
                                              : cell?.supported != true
                                              ? "記録待ち"
                                              : cell!.score > .66
                                              ? "減少の可能性 高"
                                              : cell.score > .33
                                              ? "減少の可能性 中"
                                              : "減少の可能性 低"}',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        if (cell != null)
                                          Text(
                                            '${cell.cows.length}頭 · ${cell.days.length}日 · 延べ${activityDuration(cell.seconds.toDouble())}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                const Icon(
                                  Icons.radio_button_checked,
                                  color: Colors.white,
                                  size: 16,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: FieldSelector(
                  onMap: true,
                  selected: footprints,
                  labels: const ('推定', '足あと'),
                  icons: const (Icons.eco_outlined, Icons.route_outlined),
                  onChanged: (value) => setState(() => footprints = value),
                ),
              ),
            ),
          ),
          Positioned(
            right: 18,
            bottom: legendBottom,
            child: Tooltip(
              key: const ValueKey('pasture-legend'),
              message: '航空写真：国土地理院',
              child: MapToolTray(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(26),
                    onTap: _choosePeriod,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(7, 6, 14, 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedSwitcher(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 200),
                            child: CircleAvatar(
                              key: ValueKey(footprints),
                              radius: 20,
                              backgroundColor: Colors.white,
                              child: Transform.rotate(
                                angle: footprints ? 0 : -.16,
                                child: Icon(
                                  footprints
                                      ? Icons.route_outlined
                                      : Icons.eco_outlined,
                                  color: const Color(0xffd9473d),
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                footprints ? '足あと' : '牧草が減った可能性',
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    periods[widget.store.pastureDays]!,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(width: 3),
                                  const Icon(
                                    CupertinoIcons.chevron_down,
                                    size: 11,
                                  ),
                                  if (footprints && data != null)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: Text(
                                        '${data.fixCount.toString().replaceAllMapped(RegExp(r"(\d)(?=(\d{3})+$)"), (m) => "${m[1]},")}件',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.black54,
                                        ),
                                      ),
                                    ),
                                  if (!footprints && hasEstimate) ...[
                                    const SizedBox(width: 9),
                                    const Text(
                                      '低',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.black54,
                                      ),
                                    ),
                                    for (var i = 0; i < 5; i++)
                                      Container(
                                        width: 8,
                                        height: 5 + i.toDouble(),
                                        margin: const EdgeInsets.only(left: 2),
                                        decoration: BoxDecoration(
                                          color: Color.lerp(
                                            PastureActivity.low,
                                            PastureActivity.high,
                                            i / 4,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            2,
                                          ),
                                        ),
                                      ),
                                    const Text(
                                      ' 高',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.black54,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (loading ||
                                  s.hasError ||
                                  data?.failedDays != 0 ||
                                  data?.cells.isEmpty == true ||
                                  (!footprints && !hasEstimate))
                                Text(
                                  loading
                                      ? '読み込み中…'
                                      : s.hasError
                                      ? '取得できません'
                                      : (data?.failedDays ?? 0) > 0
                                      ? '一部取得できません'
                                      : data?.cells.isNotEmpty == true
                                      ? '足あとを記録中'
                                      : '牧区内の測位待ち',
                                  style: const TextStyle(fontSize: 12),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
