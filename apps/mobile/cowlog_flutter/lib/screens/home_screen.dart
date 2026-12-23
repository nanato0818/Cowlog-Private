import '../widgets/field_controls.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;

import '../app_theme.dart';
import '../cow_daily_note.dart';
import '../farm_map.dart';
import '../models.dart';
import '../state/app_store.dart';
import '../widgets/cow_activity_sheet.dart';
import '../widgets/home_route_replay.dart';
import '../widgets/home_herd.dart';
import '../widgets/home_notifications.dart';
import '../widgets/home_paper_panel.dart';
import 'detail_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.store,
    this.nativeTabs = false,
    this.allNames = false,
    this.groupNearby = true,
  });

  final AppStore store;
  final bool nativeTabs;
  final bool allNames, groupNearby;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  late final AnimationController _pan;
  late final AnimationController _pinBounce;
  late final AnimationController _replay;
  late final AnimationController _paperSlide;
  late final Animation<Offset> _paperOffset;
  late final Timer _ageTimer;
  Dashboard? _lastDashboard;
  final _recoveredAt = <String, DateTime>{};
  Cow? _pendingReportCow;
  String? _focusReportId;
  bool _bounceSearchResult = false;
  String? _bouncingPinId;
  ({Cow cow, HomeRouteReplay route, MapCamera camera})? _route;

  @override
  void initState() {
    super.initState();
    _lastDashboard = widget.store.dashboard;
    widget.store.addListener(_rememberRecovery);
    _ageTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      setState(() {});
    });
    _pan = AnimationController(vsync: this)..addListener(_moveCamera);
    _pinBounce = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _replay = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
    );
    _paperSlide = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 390),
    );
    _paperOffset = _paperSlide.drive(
      Tween(
        begin: Offset.zero,
        end: const Offset(0, 1),
      ).chain(CurveTween(curve: Curves.easeInOutCubic)),
    );
  }

  late MapCamera _cameraFrom, _cameraTo;

  TickerFuture _tweenCamera(
    MapCamera target, {
    Duration duration = const Duration(milliseconds: 330),
  }) {
    _cameraFrom = _map.camera;
    _cameraTo = target;
    _pan.duration = duration;
    return _pan.forward(from: 0);
  }

  void _moveCamera() {
    final t = Curves.easeOutCubic.transform(_pan.value);
    final a = _cameraFrom.center, b = _cameraTo.center;
    _map.move(
      LatLng(
        a.latitude + (b.latitude - a.latitude) * t,
        a.longitude + (b.longitude - a.longitude) * t,
      ),
      _cameraFrom.zoom + (_cameraTo.zoom - _cameraFrom.zoom) * t,
    );
  }

  final _map = MapController();
  final _sheet = DraggableScrollableController();
  String? _selectedId;
  String? _selectedHerdMember;
  bool _mapReady = false;
  static const _previewPastureMap = bool.fromEnvironment('COWLOG_PASTURE_MAP');
  bool _illustrated = _previewPastureMap;

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.groupNearby) _selectedHerdMember = null;
    if (oldWidget.store == widget.store) return;
    oldWidget.store.removeListener(_rememberRecovery);
    _recoveredAt.clear();
    _lastDashboard = widget.store.dashboard;
    widget.store.addListener(_rememberRecovery);
  }

  void _rememberRecovery() {
    final store = widget.store;
    final dashboard = store.dashboard;
    if (store.isOffline ||
        dashboard == null ||
        identical(dashboard, _lastDashboard)) {
      return;
    }
    final previous = {
      for (final cow in _lastDashboard?.cows ?? const <Cow>[]) cow.id: cow,
    };
    _lastDashboard = dashboard;
    final now = DateTime.now();
    _recoveredAt.removeWhere(
      (id, time) => now.difference(time) >= const Duration(minutes: 30),
    );
    for (final cow in dashboard.cows) {
      if (cow.status == CowStatus.disconnected ||
          cow.status == CowStatus.noData) {
        _recoveredAt.remove(cow.id);
        continue;
      }
      final old = previous[cow.id];
      final measured = cow.lastReceivedAt ?? cow.latestMeasuredAt;
      final oldMeasured = old?.lastReceivedAt ?? old?.latestMeasuredAt;
      if (old?.status == CowStatus.disconnected &&
          cow.deviceId != null &&
          cow.deviceId == old?.deviceId &&
          measured != null &&
          oldMeasured != null &&
          measured.isAfter(oldMeasured) &&
          !measured.isAfter(now) &&
          now.difference(measured) <= const Duration(minutes: 15)) {
        _recoveredAt[cow.id] = now;
      }
    }
  }

  CowNotice? _cowNotice(Cow cow, DateTime now) {
    final issue = cowCommunicationNotice(cow, now);
    if (issue != null) return issue;
    final recoveredAt = _recoveredAt[cow.id];
    if (recoveredAt != null &&
        now.difference(recoveredAt) < const Duration(minutes: 30)) {
      return (label: '通信再開', message: '首輪からのデータ受信が再開しました。', urgent: false);
    }
    return null;
  }

  @override
  void dispose() {
    widget.store.removeListener(_rememberRecovery);
    _ageTimer.cancel();
    _pan.dispose();
    _pinBounce.dispose();
    _replay.dispose();
    _paperSlide.dispose();
    _sheet.dispose();
    _map.dispose();
    super.dispose();
  }

  Future<void> _turnReport(Cow cow) async {
    _pan.stop();
    final centerOnCow = _focusReportId == cow.id;
    final fromSearch = centerOnCow && _bounceSearchResult;
    _focusReportId = null;
    _bounceSearchResult = false;
    _pinBounce.reset();
    setState(() {
      _bouncingPinId = null;
      _selectedId = cow.id;
      _pendingReportCow = null;
    });
    final gps = cow.latestPosition;
    if (!_mapReady || gps == null || !gps.isUsable) return;
    final camera = _map.camera;
    final location = LatLng(gps.latitude, gps.longitude);
    final point = camera.latLngToScreenOffset(location);
    final height = camera.nonRotatedSize.height;
    final visibleBottom = height - (_sheet.isAttached ? _sheet.pixels : 0) - 90;
    if (!centerOnCow &&
        point.dy > 60 &&
        point.dy < visibleBottom &&
        point.dx > 25 &&
        point.dx < camera.nonRotatedSize.width - 25) {
      return;
    }
    final target = camera.screenOffsetToLatLng(
      point +
          Offset(
            centerOnCow ? point.dx - camera.nonRotatedSize.width / 2 : 0,
            height / 2 - (60 + visibleBottom) / 2,
          ),
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      _map.move(target, camera.zoom);
      return;
    }
    try {
      await _tweenCamera(camera.withPosition(center: target)).orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted ||
        !fromSearch ||
        _selectedId != cow.id ||
        _route != null ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    setState(() => _bouncingPinId = cow.id);
    _pinBounce.forward(from: 0);
  }

  void _openDetails(Cow cow) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailScreen(store: widget.store, cow: cow),
      ),
    );
  }

  void _pickMapCow(Cow cow) {
    if (_pendingReportCow?.id == cow.id ||
        (_pendingReportCow == null && _selectedId == cow.id)) {
      return;
    }
    _pan.stop();
    setState(() => _pendingReportCow = cow);
  }

  final _searchAnchor = GlobalKey();
  final _noticeAnchor = GlobalKey();
  bool _panelOpen = false;

  Future<void> _openHomePanel({required bool search}) async {
    if (_panelOpen) return;
    final navigator = Navigator.of(context);
    final button = (search ? _searchAnchor : _noticeAnchor).currentContext
        ?.findRenderObject();
    final overlay = navigator.overlay?.context.findRenderObject();
    if (button is! RenderBox || overlay is! RenderBox) return;
    final anchor =
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
    final reduced = MediaQuery.disableAnimationsOf(context);
    var query = '';
    final searchFocus = FocusNode();
    final now = DateTime.now();
    final notificationCount = search
        ? 0
        : widget.store.dashboard?.notices?.length ??
              (widget.store.dashboard?.cows ?? const <Cow>[])
                  .where((cow) => _notificationFor(cow, now) != null)
                  .length;
    final route = PageRouteBuilder<Cow>(
      opaque: false,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: const Color(0x42000000),
      transitionDuration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 420),
      reverseTransitionDuration: Duration(milliseconds: reduced ? 0 : 310),
      pageBuilder: (context, animation, _) => HomePaperPanel(
        anchor: anchor,
        notificationCount: notificationCount,
        progress: animation,
        search: search,
        child: search
            ? StatefulBuilder(
                builder: (context, setPanelState) => ListenableBuilder(
                  listenable: widget.store,
                  builder: (context, _) {
                    final cows = widget.store.dashboard?.cows ?? const <Cow>[];
                    final matches = cows
                        .where(
                          (cow) =>
                              cow.displayName.toLowerCase().contains(query) ||
                              cow.displayNumber.toLowerCase().contains(query),
                        )
                        .toList();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                          child: TextField(
                            focusNode: searchFocus,
                            textInputAction: TextInputAction.search,
                            decoration: const InputDecoration(
                              prefixIcon: Icon(CupertinoIcons.search),
                              hintText: '名前・番号で検索',
                            ),
                            onChanged: (value) => setPanelState(
                              () => query = value.trim().toLowerCase(),
                            ),
                          ),
                        ),
                        Expanded(
                          child: matches.isEmpty
                              ? Center(
                                  child: Text(
                                    widget.store.isLoading && cows.isEmpty
                                        ? '読み込み中'
                                        : '該当する牛が見つかりません',
                                  ),
                                )
                              : ListView.builder(
                                  keyboardDismissBehavior:
                                      ScrollViewKeyboardDismissBehavior.onDrag,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  itemCount: matches.length,
                                  itemBuilder: (context, index) {
                                    final cow = matches[index];
                                    return ListTile(
                                      title: Text(cow.displayName),
                                      subtitle: Text(
                                        cow.displayNumber == cow.displayName
                                            ? cow.status.label
                                            : cow.displayNumber,
                                      ),
                                      trailing: const Icon(
                                        CupertinoIcons.chevron_right,
                                        size: 15,
                                      ),
                                      onTap: () => Navigator.pop(context, cow),
                                    );
                                  },
                                ),
                        ),
                      ],
                    );
                  },
                ),
              )
            : ListenableBuilder(
                listenable: widget.store,
                builder: (context, _) {
                  final store = widget.store;
                  final cows = store.dashboard?.cows ?? const <Cow>[];
                  final now = DateTime.now();
                  final history = store.dashboard?.notices;
                  return HomeNotifications(
                    entries: history != null
                        ? [
                            for (final item in history)
                              (
                                title: item.title,
                                message: item.comment,
                                at: item.at,
                                cow: cows
                                    .where((c) => c.id == item.cowId)
                                    .firstOrNull,
                              ),
                          ]
                        : [
                            for (final cow in cows)
                              if (_notificationFor(cow, now) case final notice?)
                                (
                                  title: '${cow.displayName} · ${notice.label}',
                                  message: notice.message == notice.label
                                      ? ''
                                      : notice.message,
                                  at: null,
                                  cow: cow,
                                ),
                          ],
                    loading: history == null && store.isLoading && cows.isEmpty,
                    onPick: (cow) => Navigator.pop(context, cow),
                  );
                },
              ),
      ),
    );
    _panelOpen = true;
    Cow? picked;
    try {
      final selection = navigator.push(route);
      if (search) {
        final animation = route.animation!;
        if (animation.isCompleted) {
          searchFocus.requestFocus();
        } else {
          animation.addStatusListener((status) {
            if (status == AnimationStatus.completed) searchFocus.requestFocus();
          });
        }
      }
      picked = await selection;
      searchFocus.unfocus();
      await route.completed;
    } finally {
      searchFocus.dispose();
      _panelOpen = false;
    }
    if (!mounted || picked == null) return;
    if (!search && widget.store.dashboard?.notices != null) {
      final cow = picked;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DetailScreen(store: widget.store, cow: cow),
        ),
      );
      return;
    }
    setState(() => _selectedHerdMember = null);
    _focusReportId = picked.id;
    _bounceSearchResult = search;
    if (picked.id == _selectedId && _pendingReportCow == null) {
      _turnReport(picked);
    } else {
      _pickMapCow(picked);
    }
  }

  CowNotice? _notificationFor(Cow cow, DateTime now) {
    if (cow.status == CowStatus.pendingAttachment ||
        cow.status == CowStatus.noData ||
        cow.status == CowStatus.locating) {
      return null;
    }
    final notice = _cowNotice(cow, now);
    if (notice != null && notice.label != '通信再開') return notice;
    if (cow.status == CowStatus.check) {
      return (
        label: cow.status.label,
        message: cow.reason.trim(),
        urgent: true,
      );
    }
    return notice;
  }

  Widget _homeButton(
    String label,
    Widget icon,
    VoidCallback onPressed, {
    bool indicator = false,
    Key? anchor,
  }) => Material(
    key: anchor,
    shape: const CircleBorder(),
    color: Colors.transparent,
    child: IconButton(
      tooltip: label,
      color: AppColors.ink,
      onPressed: onPressed,
      icon: Badge(
        isLabelVisible: indicator,
        backgroundColor: AppColors.accent,
        child: icon,
      ),
    ),
  );

  void _pickHerd(List<Cow> cows) {
    setState(() => _selectedHerdMember = cows.first.id);
  }

  void _pickIndividual(Cow cow) {
    if (_selectedHerdMember != null) {
      setState(() => _selectedHerdMember = null);
    }
    _pickMapCow(cow);
  }

  Future<void> _showRoute(Cow cow, List<List<Measurement>> samples) async {
    if (_route != null || _paperSlide.isAnimating) return;
    if (samples.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('今日の経路を表示できる測位記録がありません')));
      return;
    }
    _pan.stop();
    final route = HomeRouteReplay(samples);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    if (reduceMotion) {
      _paperSlide.value = 1;
    } else {
      try {
        await _paperSlide.forward().orCancel;
      } on TickerCanceled {
        return;
      }
      if (!mounted) return;
    }

    final camera = _map.camera;
    final padding = MediaQuery.paddingOf(context);
    final routePadding = EdgeInsets.fromLTRB(
      28,
      padding.top + 34,
      28,
      padding.bottom + 100,
    );
    final viewport = routePadding.deflateRect(
      Offset.zero & camera.nonRotatedSize,
    );
    final points = route.points.toList();
    final projected = points.map(camera.latLngToScreenOffset).toList();
    final footprint = projected.fold(
      Rect.fromPoints(projected.first, projected.first),
      (bounds, point) => bounds.expandToInclude(Rect.fromPoints(point, point)),
    );
    final span = math.max(footprint.width, footprint.height);
    // Keep the trail visible beyond the 24 pt playback marker.
    const readableSpan = 76.0;
    final needsZoom = span > 0 && span < readableSpan && camera.zoom < 19.5;
    final outside = projected.any((point) => !viewport.contains(point));
    if (needsZoom || outside) {
      final target = CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: routePadding,
        maxZoom: needsZoom
            ? math.min(
                19.5,
                camera.zoom + math.log(readableSpan / span) / math.ln2,
              )
            : camera.zoom,
      ).fit(camera);
      if (reduceMotion) {
        _map.move(target.center, target.zoom);
      } else {
        _tweenCamera(target, duration: const Duration(milliseconds: 740));
      }
    }

    setState(() => _route = (cow: cow, route: route, camera: camera));
    if (reduceMotion) {
      _replay.value = 1;
    } else {
      _replay.forward(from: 0);
    }
  }

  void _closeRoute() {
    final camera = _route!.camera;
    _replay.stop();
    _pan.stop();
    _map.moveAndRotate(camera.center, camera.zoom, camera.rotation);
    setState(() => _route = null);
    if (MediaQuery.disableAnimationsOf(context)) {
      _paperSlide.value = 0;
    } else {
      _paperSlide.reverse();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final store = widget.store;
      final cows = store.dashboard?.cows ?? const <Cow>[];
      final suggested = cows
          .where(
            (cow) =>
                cow.status == CowStatus.check ||
                cow.status == CowStatus.unknown ||
                cow.status.isDataProblem,
          )
          .firstOrNull;
      final selected = cows.where((cow) => cow.id == _selectedId).firstOrNull;
      final cow = selected ?? suggested ?? cows.firstOrNull;
      final padding = MediaQuery.paddingOf(context);
      // UIKit's floating glass is inset within the native tab bar.
      final paperBottom = padding.bottom + (widget.nativeTabs ? 0 : 4);
      final notice = store.isOffline ? 'オフライン' : store.errorMessage;
      final now = DateTime.now();
      final herds = widget.groupNearby ? nearbyHerds(cows, now) : <List<Cow>>[];
      final herd = herds
          .where((group) => group.any((cow) => cow.id == _selectedHerdMember))
          .firstOrNull;
      final route = _route;
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Material(
          color: AppColors.refreshStageEdge,
          child: Stack(
            fit: StackFit.expand,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final size = constraints.biggest;
                  if (size.isEmpty) return const SizedBox.shrink();
                  final viewport = MapCamera.initialCamera(
                    const MapOptions(),
                  ).withNonRotatedSize(size);
                  final fit = CameraFit.insideBounds(
                    bounds: FarmMap.cameraWindow,
                  ).fit(viewport);
                  // Leave a subpixel margin for Mercator roundoff at the limit.
                  final minimum = fit.zoom + .001;
                  final folded = CowActivitySheet.foldedHeight(
                    MediaQuery.textScalerOf(context),
                    size.width - 28,
                  );
                  final usableHeight = math.max(
                    1.0,
                    size.height - padding.vertical - 105,
                  );
                  final cardHeight = folded.clamp(
                    usableHeight * .12,
                    usableHeight * .79,
                  );
                  final overview = CameraFit.bounds(
                    bounds: FarmMap.bounds,
                    padding: EdgeInsets.fromLTRB(
                      12,
                      padding.top + 12,
                      12,
                      math.min(
                        size.height * .65,
                        paperBottom + cardHeight + 14,
                      ),
                    ),
                    minZoom: minimum,
                    maxZoom: 20,
                  ).fit(viewport);
                  final limit = CameraConstraint.contain(
                    bounds: FarmMap.cameraWindow,
                  );
                  final initial = limit.constrain(overview) ?? fit;
                  return FlutterMap(
                    key: const ValueKey('home-map'),
                    mapController: _map,
                    options: MapOptions(
                      initialCenter: initial.center,
                      initialZoom: initial.zoom,
                      minZoom: minimum,
                      maxZoom: 20,
                      cameraConstraint: limit,
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                      ),
                      onMapReady: () => _mapReady = true,
                      onMapEvent: (event) {
                        if (event is MapEventNonRotatedSizeChange && mounted) {
                          final camera = _map.camera;
                          _map.move(
                            camera.center,
                            math.max(camera.zoom, minimum),
                          );
                        }
                      },
                    ),
                    children: [
                      if (_illustrated)
                        const _PastureIllustration()
                      else
                        FarmMap.clearAerial(),
                      FarmMap.outline(),
                      if (route != null)
                        HomeRouteLayer(
                          replay: route.route,
                          progress: _replay,
                          cowName: route.cow.displayName,
                          readoutTop: padding.top + (notice == null ? 13 : 54),
                        )
                      else if (cows.any(
                        (cow) => cow.latestPosition?.isUsable == true,
                      ))
                        _HerdPins(
                          allNames: widget.allNames,
                          cows: cows,
                          selectedId: selected?.id,
                          highlightedId: cow?.id,
                          bouncingPinId: _bouncingPinId,
                          bounce: _pinBounce,
                          now: now,
                          onCowTap: _pickIndividual,
                          onCluster: _pickHerd,
                          herds: herds,
                          selectedHerd: herd,
                        ),
                    ],
                  );
                },
              ),
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 116,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x58000000), Colors.transparent],
                      ),
                    ),
                  ),
                ),
              ),
              if (notice != null)
                Positioned(
                  top: padding.top + 9,
                  left: 14,
                  right: _previewPastureMap ? 178 : 126,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: NoticeBadge(text: notice),
                  ),
                ),
              if (route == null)
                Positioned(
                  top: padding.top + 8,
                  right: 14,
                  child: MapToolTray(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_previewPastureMap) ...[
                          _homeButton(
                            _illustrated ? '航空写真に切り替え' : '牧場マップに切り替え',
                            const Icon(Icons.layers_outlined, size: 21),
                            () => setState(() => _illustrated = !_illustrated),
                          ),
                          const SizedBox(width: 8),
                        ],
                        _homeButton(
                          '牛を探す',
                          const CustomPaint(
                            size: Size.square(24),
                            painter: _HomeActionGlyph(),
                          ),
                          () => _openHomePanel(search: true),
                          anchor: _searchAnchor,
                        ),
                        const SizedBox(
                          height: 20,
                          child: VerticalDivider(
                            width: 1,
                            thickness: 1,
                            color: AppColors.line,
                          ),
                        ),
                        _homeButton(
                          '通知',
                          const CustomPaint(
                            size: Size.square(24),
                            painter: _HomeActionGlyph(bell: true),
                          ),
                          () => _openHomePanel(search: false),
                          anchor: _noticeAnchor,
                          indicator:
                              widget.store.dashboard?.notices?.isNotEmpty ??
                              cows.any(
                                (cow) => _notificationFor(cow, now) != null,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              Positioned(
                key: const ValueKey('home-cow-sheet'),
                top: padding.top + 98,
                left: 14,
                right: 14,
                bottom: paperBottom,
                child: Visibility(
                  visible: route == null,
                  maintainState: true,
                  child: SlideTransition(
                    key: const ValueKey('home-paper-slide'),
                    position: _paperOffset,
                    child: Visibility(
                      visible: herd == null,
                      maintainState: true,
                      child: cow == null
                          ? Align(
                              alignment: Alignment.bottomCenter,
                              child: _SheetSurface(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Text(
                                    store.isLoading
                                        ? '牛の情報を読み込み中'
                                        : cows.isEmpty
                                        ? '表示できる牛はいません'
                                        : '地図の牛をタップ',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            )
                          : CowActivitySheet(
                              controller: _sheet,
                              store: store,
                              cows: cows,
                              onTurn: _turnReport,
                              notices: {
                                for (final cow in cows)
                                  cow.id: ?_cowNotice(cow, now),
                              },
                              cow: cow,
                              mapTarget: _pendingReportCow,
                              suggested: selected == null,
                              now: now,
                              onDetails: () => _openDetails(cow),
                              onRoute: (samples) => _showRoute(cow, samples),
                            ),
                    ),
                  ),
                ),
              ),
              if (route == null && herd != null)
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: paperBottom,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    builder: (context, t, child) => Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, 9 * (1 - t)),
                        child: child,
                      ),
                    ),
                    child: HomeHerdPaper(
                      cows: herd,
                      onClose: () => setState(() => _selectedHerdMember = null),
                      onPick: _pickIndividual,
                    ),
                  ),
                ),
              if (route != null)
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: padding.bottom + 12,
                  child: _RouteControls(
                    progress: _replay,
                    onSkip: () => _replay.value = 1,
                    onClose: _closeRoute,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _HomeActionGlyph extends CustomPainter {
  const _HomeActionGlyph({this.bell = false});

  final bool bell;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    if (bell) {
      final outline = Path()
        ..moveTo(20, 17.5)
        ..lineTo(4, 17.5)
        ..cubicTo(3.3, 17.5, 3, 16.7, 3.5, 16.2)
        ..cubicTo(5.2, 14.4, 5.8, 13.4, 5.8, 9.7)
        ..cubicTo(5.8, 6.4, 8.5, 3.7, 12, 3.7)
        ..cubicTo(15.5, 3.7, 18.2, 6.4, 18.2, 9.7)
        ..cubicTo(18.2, 13.4, 18.8, 14.4, 20.5, 16.2)
        ..cubicTo(21, 16.7, 20.7, 17.5, 20, 17.5)
        ..close();
      final clapper = Path()
        ..moveTo(9.6, 17.5)
        ..cubicTo(9.6, 21.3, 14.4, 21.3, 14.4, 17.5);
      canvas.drawPath(outline, paint);
      canvas.drawPath(clapper, paint);
    } else {
      canvas.drawCircle(const Offset(10.3, 10.3), 6.5, paint);
      canvas.drawLine(const Offset(15, 15), const Offset(20.8, 20.8), paint);
    }
  }

  @override
  bool shouldRepaint(_HomeActionGlyph oldDelegate) => bell != oldDelegate.bell;
}

class _PastureIllustration extends StatelessWidget {
  const _PastureIllustration();

  // Extent of the 800 px Web Mercator crop at zoom 16 used for the artwork.
  static const northWest = LatLng(33.5075681092, 132.6654052734);
  static const southEast = LatLng(33.4932535784, 132.6825714111);

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    final rect = Rect.fromPoints(
      camera.projectAtZoom(northWest) - camera.pixelOrigin,
      camera.projectAtZoom(southEast) - camera.pixelOrigin,
    );
    return IgnorePointer(
      child: MobileLayerTransformer(
        child: ColoredBox(
          color: const Color(0xff2c4b2b),
          child: Stack(
            children: [
              Positioned.fromRect(
                rect: rect,
                child: SvgPicture.asset(
                  'assets/maps/pasture.svg',
                  fit: BoxFit.fill,
                  excludeFromSemantics: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RouteControls extends StatelessWidget {
  const _RouteControls({
    required this.progress,
    required this.onSkip,
    required this.onClose,
  });

  final Animation<double> progress;
  final VoidCallback onSkip;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    child: Material(
      color: AppColors.surface.withValues(alpha: .94),
      elevation: 3,
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9),
        child: AnimatedBuilder(
          animation: progress,
          builder: (context, _) => Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            children: [
              TextButton(onPressed: onClose, child: const Text('全頭に戻る')),
              if (!progress.isCompleted)
                TextButton.icon(
                  onPressed: onSkip,
                  icon: const Icon(CupertinoIcons.forward_end_fill, size: 14),
                  label: const Text('スキップ'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _HerdPins extends StatefulWidget {
  final bool allNames;
  const _HerdPins({
    required this.allNames,
    required this.cows,
    required this.selectedId,
    required this.highlightedId,
    required this.bouncingPinId,
    required this.bounce,
    required this.now,
    required this.onCowTap,
    required this.onCluster,
    required this.herds,
    required this.selectedHerd,
  });

  final List<Cow> cows;
  final String? selectedId;
  final String? highlightedId;
  final String? bouncingPinId;
  final Animation<double> bounce;
  final DateTime now;
  final ValueChanged<Cow> onCowTap;
  final ValueChanged<List<Cow>> onCluster;
  final List<List<Cow>> herds;
  final List<Cow>? selectedHerd;

  @override
  State<_HerdPins> createState() => _HerdPinsState();
}

class _HerdPinsState extends State<_HerdPins>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final routeVisible = ModalRoute.isCurrentOf(context) ?? true;
    final tabVisible = TickerMode.valuesOf(context).enabled;
    if (reduceMotion || !routeVisible || !tabVisible) {
      _motion.stop();
    } else if (!_motion.isAnimating) {
      _motion.repeat();
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context);
    final byCow = {
      for (final group in widget.herds)
        for (final cow in group) cow.id: group,
    };
    final cows = widget.cows
        .where((cow) => cow.latestPosition?.isUsable == true)
        .toList();
    cows.sort(
      (a, b) => (a.id == widget.highlightedId ? 1 : 0).compareTo(
        b.id == widget.highlightedId ? 1 : 0,
      ),
    );
    final packed = <String>{};
    final capsules = [
      for (final group in widget.herds)
        _capsule(context, camera, group, packed),
    ];
    return MarkerLayer(
      markers: [
        ...capsules,
        for (final group in widget.herds)
          if (packed.contains(group.first.id)) ..._nameLabel(group, camera),
        for (final cow in cows)
          if (!packed.contains(cow.id)) ..._nameLabel([cow], camera),
        for (final cow in cows)
          if (!packed.contains(cow.id))
            _marker(context, camera, cow, byCow[cow.id]),
      ],
    );
  }

  Iterable<Marker> _nameLabel(List<Cow> group, MapCamera camera) sync* {
    final names = group
        .where((cow) => widget.allNames || cow.id == widget.selectedId)
        .map((cow) => cow.displayName)
        .toList();
    if (names.isEmpty) return;
    final center =
        group
            .map((cow) => camera.projectAtZoom(cowPoint(cow)))
            .reduce((a, b) => a + b) /
        group.length.toDouble();
    yield Marker(
      point: camera.unprojectAtZoom(center),
      alignment: Alignment.topCenter,
      width: 152,
      height: 64,
      child: IgnorePointer(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                child: Text(
                  names.join('・'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Marker _capsule(
    BuildContext context,
    MapCamera camera,
    List<Cow> group,
    Set<String> packed,
  ) {
    final points = group
        .map((cow) => camera.projectAtZoom(cowPoint(cow)))
        .toList();
    var axis = Offset.zero;
    for (var i = 0; i < points.length; i++) {
      for (var j = i + 1; j < points.length; j++) {
        final delta = points[j] - points[i];
        if (delta.distanceSquared > axis.distanceSquared) axis = delta;
      }
    }
    final condensed = axis.distanceSquared < 16 * 16;
    if (condensed) packed.addAll(group.map((cow) => cow.id));
    final direction = condensed ? const Offset(1, 0) : axis / axis.distance;
    final normal = Offset(-direction.dy, direction.dx);
    double dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
    final along = points.map((p) => dot(p, direction)).toList()..sort();
    final across = points.map((p) => dot(p, normal)).toList()..sort();
    final center =
        direction * ((along.first + along.last) / 2) +
        normal * ((across.first + across.last) / 2);
    final height = across.last - across.first + 27;
    final width = condensed
        ? 44.0 + 8 * (math.min(group.length, 4) - 2)
        : along.last - along.first + height;
    final extent = math.sqrt(width * width + height * height) * 1.17;
    final selected = widget.selectedHerd == group;
    void open() => widget.onCluster(group);
    return Marker(
      point: camera.unprojectAtZoom(center),
      width: extent,
      height: extent,
      child: Center(
        child: Transform.rotate(
          angle: direction.direction,
          child: Semantics(
            button: true,
            selected: selected,
            label: 'この群れ、${group.length}頭',
            onTap: open,
            child: GestureDetector(
              key: ValueKey('home-herd-${group.first.id}'),
              onTap: open,
              behavior: HitTestBehavior.opaque,
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: selected ? 1 : 0),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 400),
                curve: Curves.easeOutCubic,
                builder: (context, t, contents) => Transform.scale(
                  scale: 1 + .07 * math.sin(t * math.pi),
                  child: SizedBox(
                    width: width,
                    height: height,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(height / 2),
                        border: Border.all(color: Colors.white, width: 1.25),
                        color: Color.lerp(
                          const Color(0xffffdcd9),
                          const Color(0xfffac5bf),
                          t,
                        )!.withValues(alpha: .66 + .12 * t),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x40332422),
                            blurRadius: 5,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                      child: contents,
                    ),
                  ),
                ),
                child: condensed
                    ? Center(
                        child: SizedBox(
                          width: 18.0 + 8 * (math.min(group.length, 4) - 1),
                          height: 18,
                          child: Stack(
                            children: [
                              for (
                                var i = 0;
                                i < math.min(group.length, 4);
                                i++
                              )
                                Positioned(
                                  left: i * 8.0,
                                  child: Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: AppColors.accent,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Marker _marker(
    BuildContext context,
    MapCamera camera,
    Cow cow,
    List<Cow>? group,
  ) {
    final position = cow.latestPosition!;
    final stale = position.isStaleAt(widget.now);
    final isSelected = cow.id == widget.selectedId;
    final active = cow.id == widget.highlightedId;
    final point = camera.projectAtZoom(cowPoint(cow));
    final obscured =
        group?.any(
          (other) =>
              other.id != cow.id &&
              (camera.projectAtZoom(cowPoint(other)) - point).distanceSquared <
                  16 * 16,
        ) ??
        false;
    final accessibilityLabel =
        '${cow.displayName}、${stale ? '更新が止まっている位置' : '最近更新した位置'}';
    void onTap() {
      if (obscured && group != null) {
        widget.onCluster(group);
      } else {
        widget.onCowTap(cow);
      }
    }

    final diameter = active ? 20.0 : 16.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final dot = Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: stale ? AppColors.dataNeutral : AppColors.accent,
        border: Border.all(
          color: AppColors.surface,
          width: active ? 3.5 : 2.75,
        ),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 3)],
      ),
    );
    final pin = Stack(
      alignment: Alignment.center,
      children: [
        if (!reduceMotion && (active || stale))
          RepaintBoundary(
            child: CustomPaint(
              key: ValueKey('home-pin-status-${cow.id}'),
              size: const Size.square(36),
              painter: _PinStatusPainter(
                motion: _motion,
                stale: stale,
                radius: diameter / 2,
                phase: stale ? (cow.id.hashCode % 101) / 101 : 0,
              ),
            ),
          ),
        if (!reduceMotion && cow.id == widget.bouncingPinId)
          AnimatedBuilder(
            animation: widget.bounce,
            child: dot,
            builder: (context, child) {
              final lift = math.sin(widget.bounce.value * math.pi);
              return Transform.translate(
                key: ValueKey('home-pin-bounce-${cow.id}'),
                offset: Offset(0, -5 * lift),
                child: Transform.scale(scale: 1 + .20 * lift, child: child),
              );
            },
          )
        else
          dot,
      ],
    );
    return Marker(
      point: LatLng(position.latitude, position.longitude),
      width: group == null ? 44 : 36,
      height: group == null ? 44 : 36,
      child: Semantics(
        button: true,
        selected: isSelected,
        label: accessibilityLabel,
        onTap: onTap,
        excludeSemantics: true,
        child: GestureDetector(
          key: ValueKey('home-pin-${cow.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Center(child: pin),
        ),
      ),
    );
  }
}

class _PinStatusPainter extends CustomPainter {
  _PinStatusPainter({
    required this.motion,
    required this.stale,
    required this.radius,
    required this.phase,
  }) : super(repaint: motion);

  final Animation<double> motion;
  final bool stale;
  final double radius;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final progress = (motion.value + phase) % 1;
    final center = size.center(Offset.zero);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    if (stale) {
      final track = Rect.fromCircle(center: center, radius: radius + 4);
      stroke
        ..strokeWidth = 1
        ..color = AppColors.surface.withValues(alpha: .28);
      canvas.drawOval(track, stroke);
      stroke
        ..strokeWidth = 1.75
        ..color = Color.lerp(AppColors.dataNeutral, AppColors.surface, .45)!;
      canvas.drawArc(
        track,
        progress * 4 * math.pi,
        math.pi * .64,
        false,
        stroke,
      );
    } else {
      final expansion = Curves.easeOut.transform(progress);
      final waveRadius = radius + 2 + 5 * expansion;
      final fade = 1 - progress;
      canvas.drawCircle(
        center,
        waveRadius,
        Paint()..color = AppColors.accent.withValues(alpha: .24 * fade),
      );
      stroke
        ..strokeWidth = 1.25
        ..color = AppColors.accent.withValues(alpha: .65 * fade);
      canvas.drawCircle(center, waveRadius, stroke);
    }
  }

  @override
  bool shouldRepaint(_PinStatusPainter oldDelegate) =>
      stale != oldDelegate.stale ||
      radius != oldDelegate.radius ||
      phase != oldDelegate.phase;
}

class _SheetSurface extends StatelessWidget {
  const _SheetSurface({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    elevation: 6,
    color: AppColors.surface,
    borderRadius: BorderRadius.circular(25),
    clipBehavior: Clip.antiAlias,
    child: SizedBox(width: double.infinity, child: child),
  );
}
