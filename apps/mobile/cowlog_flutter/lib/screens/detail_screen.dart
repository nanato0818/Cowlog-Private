import '../widgets/field_controls.dart';
import 'dart:async';
import '../widgets/cow_ear_tag.dart';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../models.dart';
import '../activity_rhythm.dart';
import '../cow_daily_note.dart';
import '../cow_activity_average.dart';
import '../widgets/cow_average_activity_sheet.dart';
import '../cow_profile_book.dart';
import '../widgets/cow_activity_sheet.dart'
    show CowStatusSticker, DatedCowActivityReport;
import '../widgets/cow_profile_panel.dart';
import '../farm_map.dart';
import '../app_theme.dart';
import '../activity_summary.dart';
import '../widgets/cow_avatar.dart';
import '../route_segments.dart';
import '../state/app_store.dart';
import 'dashboard_screen.dart';
import 'map_screen.dart';

String dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.store,
    required this.cow,
    this.openProfile = false,
  });
  final bool openProfile;
  final AppStore store;
  final Cow cow;
  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen>
    with SingleTickerProviderStateMixin {
  late DateTime _date;
  late final _dateStamp = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 360),
  );
  CowHistory? _history;
  static final _earliestDay = DateTime(2025);
  ActivityRhythm? _rhythm;
  String? _dailyNote;
  late bool _showProfile = widget.openProfile;
  bool _loading = true, _failed = false, _partial = false;
  int _request = 0, _pointIndex = 0;
  @override
  void initState() {
    super.initState();
    _date = farmToday();
    unawaited(widget.store.profileBook.load());
    _load();
  }

  @override
  void dispose() {
    _dateStamp.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request, date = _date;
    setState(() {
      _loading = true;
      _failed = false;
      _partial = false;
    });
    final now = DateTime.now();
    try {
      final current = await widget.store.history(
        widget.cow.id,
        date,
        force: true,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _history = current;
        _updateReport(current, date, now, const []);
        _pointIndex = (routeFixes(current.measurements).length - 1).clamp(
          0,
          1000000,
        );
      });
      if (current.measurements.isEmpty) return;
      final previous = await Future.wait(
        List.generate(7, (index) async {
          final day = DateTime(date.year, date.month, date.day - index - 1);
          try {
            final history = await widget.store.history(widget.cow.id, day);
            return history.measurements;
          } catch (_) {
            return null;
          }
        }),
      );
      if (!mounted || request != _request) return;
      setState(() {
        _partial = previous.any((records) => records == null);
        _updateReport(current, date, now, previous);
      });
    } catch (_) {
      if (mounted && request == _request) setState(() => _failed = true);
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _updateReport(
    CowHistory history,
    DateTime date,
    DateTime now,
    List<List<Measurement>?> previous,
  ) {
    final today = dayKey(date) == dayKey(farmToday(now));
    final cutoff = today
        ? now
        : DateTime.utc(
            date.year,
            date.month,
            date.day + 1,
            -9,
          ).subtract(const Duration(milliseconds: 1));
    final rhythm = ActivityRhythm.compare(
      now: cutoff,
      today: history.measurements,
      previousDays: previous,
    );
    _rhythm = rhythm;
    final note = CowDailyNote(
      cowId: widget.cow.id,
      historical: !today,
      now: cutoff,
      records: history.measurements,
      rhythm: rhythm,
    );
    _dailyNote = !today && history.measurements.isEmpty
        ? (widget.cow.registeredAt != null &&
                  date.isBefore(farmToday(widget.cow.registeredAt!))
              ? 'この日は首輪の登録前です。'
              : 'この日の活動記録はありません。')
        : note.message(previous);
  }

  bool _starting = false;
  Future<void> _start(Cow cow, String name) async {
    if (_starting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$name の記録を開始しますか？'),
        content: Text(
          '管理番号 ${cow.number}　首輪 ${cow.deviceId}\n装着済みであることを確認してください。開始前の測定は、この牛の履歴に含まれません。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('記録を開始'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _starting = true);
    try {
      final time = await widget.store.startRecording(cow);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${dateTimeLabel(time.toLocal())} に記録を開始しました。')),
      );
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('開始結果を確認できませんでした。通信を確認してもう一度お試しください。')),
        );
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _selectDate(DateTime date) {
    if (dayKey(date) == dayKey(_date) ||
        date.isBefore(_earliestDay) ||
        date.isAfter(farmToday())) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _date = date;
      _history = null;
      _rhythm = null;
      _dailyNote = null;
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      _dateStamp.value = 1;
    } else {
      _dateStamp.forward(from: 0);
    }
    _load();
  }

  Future<void> _pickActivityDate(DateTime lastDay) async {
    final date = await showModalBottomSheet<DateTime>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.surface,
      builder: (_) => _ActivityDateList(
        firstDay: _earliestDay,
        lastDay: lastDay,
        selectedDay: _date,
      ),
    );
    if (date != null && mounted) _selectDate(date);
  }

  void _showAverage(Cow cow, String name, DateTime before) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: AppColors.surface,
      builder: (_) => CowAverageActivitySheet(
        cow: cow,
        name: name,
        load: () => activityAverages(
          widget.store.completedHistory(cow.id, before),
          before: before,
        ),
      ),
    );
  }

  double? get _distanceKm {
    final route = routeMeasurementSegments(_history?.measurements ?? []);
    return route.isEmpty ? null : routeMetres(route) / 1000;
  }

  bool _choosingPhoto = false;

  Future<void> _changePhoto(Cow cow) async {
    if (_choosingPhoto) return;
    _choosingPhoto = true;
    final book = widget.store.profileBook;
    try {
      final action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('写真を撮る'),
                onTap: () => Navigator.pop(sheet, 'camera'),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('ライブラリから選ぶ'),
                onTap: () => Navigator.pop(sheet, 'library'),
              ),
              if (book.photoPath(cow.id) != null)
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: const Text('牛のイラストに戻す'),
                  onTap: () => Navigator.pop(sheet, 'reset'),
                ),
            ],
          ),
        ),
      );
      if (action == null || !mounted) return;
      if (action == 'reset') {
        await book.savePhoto(cow.id, null);
      } else {
        await book.pickPhoto(
          cow.id,
          action == 'camera' ? ImageSource.camera : ImageSource.gallery,
        );
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = switch (error.code) {
        'camera_access_denied' ||
        'photo_access_denied' => '設定でカメラ・写真へのアクセスを許可してください。',
        'no_available_camera' ||
        'camera_unavailable' => 'この端末ではカメラを使用できません。ライブラリから選べます。',
        _ => '写真を開けませんでした。もう一度お試しください。',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('写真を保存できませんでした。')));
      }
    } finally {
      _choosingPhoto = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.store, widget.store.profileBook]),
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final cow =
        widget.store.dashboard?.cows
            .where((c) => c.id == widget.cow.id)
            .firstOrNull ??
        widget.cow;
    final records = _history?.measurements ?? const <Measurement>[];
    final points = routeFixes(records).toList();
    final notice = widget.store.isOffline
        ? 'オフライン'
        : (_failed || _partial)
        ? '一部未取得'
        : null;
    final entry = widget.store.profileBook.entry(cow.id);
    final name = entry.value(cow, CowProfileField.name);
    final number = entry.value(cow, CowProfileField.herdNumber);
    final distanceKm = _distanceKm;
    final currentDay = farmToday();
    final today = DateUtils.isSameDay(_date, currentDay);
    final note = cowReportNote(
      cow,
      observation:
          _dailyNote ?? (_failed ? 'この日の活動記録を取得できませんでした。' : '活動記録を確認しています。'),
      notice: today ? cowCommunicationNotice(cow, DateTime.now()) : null,
      historical: !today,
    );
    final beforeStart =
        cow.recordingStartedAt != null &&
        _date.isBefore(farmToday(cow.recordingStartedAt!));
    final identity = Row(
      children: [
        IconButton(
          tooltip: '牛の写真を変更',
          padding: EdgeInsets.zero,
          onPressed: () => _changePhoto(cow),
          icon: Stack(
            children: [
              CowAvatar(
                style: entry.iconStyle ?? cow.style,
                size: 52,
                photoPath: widget.store.profileBook.photoPath(cow.id),
              ),
              const Positioned(
                right: 0,
                bottom: 0,
                child: CircleAvatar(
                  radius: 9,
                  backgroundColor: AppColors.ink,
                  child: Icon(
                    Icons.photo_camera_rounded,
                    size: 12,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.7,
                ),
              ),
              if (number.isNotEmpty && number != name) CowEarTag(number),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: CowStatusSticker(status: cow.status),
          ),
        ),
      ],
    );
    final sectionSelector = SizedBox(
      width: double.infinity,
      child: FieldSelector(
        selected: _showProfile,
        labels: const ('活動履歴', '個体情報'),
        icons: const (
          CupertinoIcons.chart_bar,
          CupertinoIcons.person_crop_square,
        ),
        onChanged: (value) => setState(() => _showProfile = value),
      ),
    );
    final content = ListView(
      padding: EdgeInsets.fromLTRB(
        20,
        CowlogUi.isRefreshed(context) ? 8 : 0,
        20,
        40,
      ),
      children: [
        sectionSelector,
        if (cow.status == CowStatus.pendingAttachment)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: FilledButton.icon(
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(_starting ? '開始を確認中…' : '装着して記録を開始'),
              onPressed: !_starting && widget.store.canManageNumbers
                  ? () => _start(cow, name)
                  : null,
            ),
          ),
        if (_showProfile && cow.recordingStartedAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              '記録開始　${dateTimeLabel(cow.recordingStartedAt!.toLocal())}',
            ),
          ),

        const SizedBox(height: 16),
        if (_showProfile) ...[
          identity,
          const SizedBox(height: 12),
          CowProfilePanel(cow: cow, book: widget.store.profileBook),
        ] else ...[
          Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: _date.isAfter(_earliestDay)
                        ? () => _selectDate(DateUtils.addDaysToDate(_date, -1))
                        : null,
                    child: const Text('前日'),
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Center(
                  child: AnimatedBuilder(
                    animation: _dateStamp,
                    child: Text(
                      '${_date.month}月${_date.day}日',
                      textAlign: TextAlign.center,
                    ),
                    builder: (context, label) {
                      final progress = _dateStamp.value;
                      final drop = const Interval(
                        0,
                        .34,
                        curve: Curves.easeInCubic,
                      ).transform(progress);
                      final impact = const Interval(
                        .2,
                        .34,
                      ).transform(progress);
                      final settle = const Interval(
                        .34,
                        .72,
                        curve: Curves.easeOutCubic,
                      ).transform(progress);
                      final fade = const Interval(
                        .34,
                        1,
                        curve: Curves.easeOut,
                      ).transform(progress);
                      return Transform.translate(
                        offset: Offset(0, -3 * (1 - drop)),
                        transformHitTests: false,
                        child: Transform.scale(
                          scale: 1 - .04 * (impact - settle),
                          transformHitTests: false,
                          child: TextButton(
                            onPressed: () => _pickActivityDate(currentDay),
                            style: TextButton.styleFrom(
                              animationDuration: Duration.zero,
                              backgroundColor: Color.alphaBlend(
                                AppColors.accent.withValues(
                                  alpha: .18 * impact * (1 - fade),
                                ),
                                AppColors.surfaceHigh,
                              ),
                              minimumSize: const Size(0, 44),
                              textStyle: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontFeatures: tabularFigures,
                              ),
                            ),
                            child: label!,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: today
                        ? null
                        : () => _selectDate(DateUtils.addDaysToDate(_date, 1)),
                    child: const Text('翌日'),
                  ),
                ),
              ),
            ],
          ),
          if (notice != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: NoticeBadge(text: notice),
            ),
          const SizedBox(height: 6),
          DatedCowActivityReport(
            key: ValueKey(dayKey(_date)),
            cow: cow,
            name: name,
            note: beforeStart ? 'この日は記録開始前です。' : note,
            today: today,
            rhythm: _rhythm,
            distance: distanceKm,
            failed: _failed,
            lastFix: points.fold<DateTime?>(
              null,
              (last, point) => last == null || point.measuredAt.isAfter(last)
                  ? point.measuredAt
                  : last,
            ),
          ),
          if (today && cow.coveredSeconds != null && cow.comparableDays != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: Text(
                '直近2時間の有効記録 ${cow.coveredSeconds! ~/ 60}分　同じ時間帯の比較記録 ${cow.comparableDays}日',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 16),
          _RoutePresentation(
            key: ValueKey('route-${dayKey(_date)}'),
            records: records,
            points: points,
            index: _pointIndex,
            distance: distanceKm,
            mapHeight: 290,
            onPositionChanged: (index) => setState(() => _pointIndex = index),
            expand: IconButton(
              tooltip: '全画面',
              onPressed: points.isEmpty
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => RouteMapScreen(
                          name: name,
                          records: records,
                          points: points,
                          date: _date,
                          initialIndex: _pointIndex,
                          onPositionChanged: (index) {
                            if (mounted) setState(() => _pointIndex = index);
                          },
                        ),
                      ),
                    ),
              icon: const Icon(
                CupertinoIcons.arrow_up_left_arrow_down_right,
                size: 21,
              ),
            ),
          ),
        ],
      ],
    );
    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        actions: [
          if (!_showProfile)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: TextButton.icon(
                onPressed: () => _showAverage(cow, name, currentDay),
                icon: const Icon(CupertinoIcons.chart_bar, size: 16),
                label: const Text('これまでの平均'),
              ),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: _loading && !_showProfile
              ? const LinearProgressIndicator(minHeight: 2)
              : const SizedBox(height: 2),
        ),
      ),
      body: content,
    );
  }
}

class _ActivityDateList extends StatelessWidget {
  const _ActivityDateList({
    required this.firstDay,
    required this.lastDay,
    required this.selectedDay,
  });

  final DateTime firstDay;
  final DateTime lastDay;
  final DateTime selectedDay;

  @override
  Widget build(BuildContext context) {
    final monthCount =
        (lastDay.year - firstDay.year) * 12 +
        lastDay.month -
        firstDay.month +
        1;
    return FractionallySizedBox(
      heightFactor: .84,
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 20, end: 10),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '日付を選ぶ',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '閉じる',
                    icon: const Icon(CupertinoIcons.xmark, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: monthCount,
                itemBuilder: (context, index) {
                  final month = DateTime(lastDay.year, lastDay.month - index);
                  final from = month.isBefore(firstDay) ? firstDay : month;
                  final monthEnd = DateTime(month.year, month.month + 1, 0);
                  final to = monthEnd.isAfter(lastDay) ? lastDay : monthEnd;
                  final selectedMonth =
                      selectedDay.year == month.year &&
                      selectedDay.month == month.month;
                  return ExpansionTile(
                    key: PageStorageKey(dayKey(month)),
                    initiallyExpanded: index == 0 || selectedMonth,
                    tilePadding: EdgeInsets.zero,
                    title: Text(
                      '${month.year}年${month.month}月',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    children: [
                      for (var day = to.day; day >= from.day; day--)
                        _ActivityDateRow(
                          date: DateTime(month.year, month.month, day),
                          selectedDay: selectedDay,
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActivityDateRow extends StatelessWidget {
  const _ActivityDateRow({required this.date, required this.selectedDay});
  final DateTime date;
  final DateTime selectedDay;

  @override
  Widget build(BuildContext context) {
    const weekdays = ['月', '火', '水', '木', '金', '土', '日'];
    final selected = DateUtils.isSameDay(date, selectedDay);
    return ListTile(
      dense: true,
      selected: selected,
      selectedColor: AppColors.accent,
      title: Text('${date.month}月${date.day}日（${weekdays[date.weekday - 1]}）'),
      trailing: selected
          ? const Icon(CupertinoIcons.check_mark, size: 16)
          : null,
      onTap: () => Navigator.of(context).pop(date),
    );
  }
}

class _RoutePresentation extends StatelessWidget {
  const _RoutePresentation({
    super.key,
    required this.records,
    required this.points,
    required this.index,
    required this.distance,
    required this.onPositionChanged,
    this.mapHeight,
    this.expand,
  });

  final List<Measurement> records;
  final List<Measurement> points;
  final int index;
  final double? distance;
  final ValueChanged<int> onPositionChanged;
  final double? mapHeight;
  final Widget? expand;

  @override
  Widget build(BuildContext context) {
    final selectedIndex = points.isEmpty
        ? 0
        : index.clamp(0, points.length - 1);
    final selected = points.isEmpty ? null : points[selectedIndex];
    final map = RouteMapCanvas(records: records, selected: selected);
    return Material(
      color: AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(15, 5, 5, 5),
            child: Row(
              children: [
                const Icon(
                  CupertinoIcons.map_pin_ellipse,
                  size: 16,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 7),
                const Text(
                  '経路',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    distance == null
                        ? '—'
                        : '約 ${distance!.toStringAsFixed(1)} km',
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontFeatures: tabularFigures,
                    ),
                  ),
                ),
                expand ?? const SizedBox(height: 48),
              ],
            ),
          ),
          if (mapHeight case final height?)
            SizedBox(height: height, child: map)
          else
            Expanded(child: map),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 9, 14, 4),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '測位時刻',
                    style: TextStyle(fontSize: 13, color: AppColors.muted),
                  ),
                ),
                Text(
                  selected == null
                      ? '位置なし'
                      : dateTimeLabel(selected.measuredAt),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ],
            ),
          ),
          if (points.length > 1)
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                tickMarkShape: SliderTickMarkShape.noTickMark,
                activeTrackColor: AppColors.accent,
                inactiveTrackColor: AppColors.line,
              ),
              child: Slider(
                value: selectedIndex.toDouble(),
                max: (points.length - 1).toDouble(),
                divisions: points.length - 1,
                onChanged: (value) => onPositionChanged(value.round()),
                semanticFormatterCallback: (value) =>
                    dateTimeLabel(points[value.round()].measuredAt),
              ),
            )
          else
            const SizedBox(height: 9),
        ],
      ),
    );
  }
}

class RouteMapCanvas extends StatelessWidget {
  const RouteMapCanvas({
    super.key,
    required this.records,
    required this.selected,
    this.padding = const EdgeInsets.all(30),
    this.showCredit = true,
  });
  final List<Measurement> records;
  final Measurement? selected;
  final EdgeInsets padding;
  final bool showCredit;
  @override
  Widget build(BuildContext context) {
    final points = routeFixes(
      records,
    ).map((m) => LatLng(m.latitude!, m.longitude!)).toList();
    return Stack(
      children: [
        Positioned.fill(
          child: FlutterMap(
            options: MapOptions(
              initialCenter: FarmMap.center,
              maxZoom: 20,
              initialCameraFit: CameraFit.bounds(
                bounds: LatLngBounds.fromPoints(
                  points.isEmpty ? FarmMap.boundary : points,
                ),
                padding: padding,
                maxZoom: 17,
              ),
            ),
            children: [
              FarmMap.clearAerial(),
              FarmMap.outline(),
              PolylineLayer(
                polylines: [
                  for (final segment in routeSegments(records))
                    FarmMap.routeLine(segment),
                ],
              ),
              if (selected?.gpsAccuracyM != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: LatLng(selected!.latitude!, selected!.longitude!),
                      radius: selected!.gpsAccuracyM!,
                      useRadiusInMeter: true,
                      color: Colors.white.withValues(alpha: .14),
                      borderColor: Colors.white.withValues(alpha: .6),
                      borderStrokeWidth: 1,
                    ),
                  ],
                ),
              MarkerLayer(
                markers: [
                  if (points.isNotEmpty)
                    Marker(
                      point: points.first,
                      width: 22,
                      height: 22,
                      child: const Icon(
                        CupertinoIcons.circle,
                        color: Colors.white,
                        size: 17,
                      ),
                    ),
                  if (selected != null)
                    Marker(
                      point: LatLng(selected!.latitude!, selected!.longitude!),
                      width: 26,
                      height: 26,
                      child: Container(
                        margin: const EdgeInsets.all(4),
                        decoration: FarmMap.routeMarker(),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (showCredit)
          const Positioned(right: 5, bottom: 5, child: MapCredit(aerial: true)),
      ],
    );
  }
}

class RouteMapScreen extends StatefulWidget {
  const RouteMapScreen({
    super.key,
    required this.name,
    required this.records,
    required this.points,
    required this.date,
    required this.initialIndex,
    required this.onPositionChanged,
  });

  final String name;
  final List<Measurement> records;
  final List<Measurement> points;
  final DateTime date;
  final int initialIndex;
  final ValueChanged<int> onPositionChanged;

  @override
  State<RouteMapScreen> createState() => _RouteMapScreenState();
}

class _RouteMapScreenState extends State<RouteMapScreen> {
  late int _index = widget.initialIndex;
  late final _distances = _cumulativeDistances();

  Map<Measurement, double> _cumulativeDistances() {
    final steps = routeSteps(routeMeasurementSegments(widget.records));
    var meters = 0.0;
    final points = [...widget.points]
      ..sort((a, b) => a.measuredAt.compareTo(b.measuredAt));
    return {for (final point in points) point: meters += steps[point] ?? 0};
  }

  String _clock(DateTime time) {
    final jst = time.toUtc().add(const Duration(hours: 9));
    return '${jst.hour.toString().padLeft(2, '0')}:${jst.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.points;
    final selectedIndex = points.isEmpty
        ? 0
        : _index.clamp(0, points.length - 1);
    final selected = points.isEmpty ? null : points[selectedIndex];
    final meters = selected == null ? null : _distances[selected]?.round();
    final distance = switch (meters) {
      null => '—',
      < 1000 => '$meters m',
      _ => '${(meters / 1000).toStringAsFixed(2)} km',
    };
    final safe = MediaQuery.paddingOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: AppColors.night,
        body: LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              RouteMapCanvas(
                records: widget.records,
                selected: selected,
                showCredit: false,
                padding: EdgeInsets.fromLTRB(
                  26,
                  (safe.top + 90).clamp(0.0, constraints.maxHeight * .32),
                  26,
                  (safe.bottom + 134).clamp(0.0, constraints.maxHeight * .36),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: safe.top + 125,
                child: const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black87, Colors.transparent],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: safe.top + 8,
                left: safe.left + 14,
                child: Material(
                  color: AppColors.surface,
                  shape: const CircleBorder(),
                  child: IconButton(
                    tooltip: '戻る',
                    icon: const Icon(
                      CupertinoIcons.chevron_left,
                      color: AppColors.ink,
                      size: 20,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
              Positioned(
                top: safe.top + 9,
                left: safe.left + 70,
                right: safe.right + 70,
                child: Column(
                  children: [
                    Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.onInk,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      FarmDate.format(widget.date),
                      style: const TextStyle(
                        color: AppColors.onInk,
                        fontSize: 12,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: safe.left + 14,
                right: safe.right + 14,
                bottom: safe.bottom + 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(right: 3, bottom: 6),
                      child: MapCredit(aerial: true),
                    ),
                    Material(
                      color: AppColors.surface,
                      elevation: 3,
                      borderRadius: BorderRadius.circular(24),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 3),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: _RouteReadout(
                                    label: '測位時刻',
                                    value: selected == null
                                        ? '位置なし'
                                        : _clock(selected.measuredAt),
                                  ),
                                ),
                                Expanded(
                                  child: _RouteReadout(
                                    label: '累計距離',
                                    value: distance,
                                    trailing: true,
                                  ),
                                ),
                              ],
                            ),
                            if (points.length > 1)
                              SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 3,
                                  tickMarkShape: SliderTickMarkShape.noTickMark,
                                  activeTrackColor: AppColors.accent,
                                  inactiveTrackColor: AppColors.line,
                                ),
                                child: Slider(
                                  value: selectedIndex.toDouble(),
                                  max: (points.length - 1).toDouble(),
                                  divisions: points.length - 1,
                                  semanticFormatterCallback: (value) =>
                                      _clock(points[value.round()].measuredAt),
                                  onChanged: (value) {
                                    final index = value.round();
                                    setState(() => _index = index);
                                    widget.onPositionChanged(index);
                                  },
                                ),
                              )
                            else
                              const SizedBox(height: 9),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RouteReadout extends StatelessWidget {
  const _RouteReadout({
    required this.label,
    required this.value,
    this.trailing = false,
  });

  final String label;
  final String value;
  final bool trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.symmetric(horizontal: 5),
    child: Column(
      crossAxisAlignment: trailing
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: AppColors.muted, fontSize: 12),
        ),
        Text(
          value,
          style: const TextStyle(
            color: AppColors.ink,
            fontSize: 21,
            fontWeight: FontWeight.w700,
            fontFeatures: tabularFigures,
          ),
          textAlign: trailing ? TextAlign.end : TextAlign.start,
        ),
      ],
    ),
  );
}
