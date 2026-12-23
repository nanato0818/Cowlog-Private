import '../widgets/field_controls.dart';
import 'dart:async';
import 'package:flutter/services.dart' show HapticFeedback;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import '../app_theme.dart';
import '../cow_profile_book.dart';
import '../widgets/cow_avatar.dart';
import '../widgets/cow_activity_sheet.dart' show CowStatusSticker;
import '../widgets/cow_ear_tag.dart';
import '../models.dart';
import '../state/app_store.dart';
import 'detail_screen.dart';
import '../widgets/collar_reader.dart';

String dateTimeLabel(DateTime v) =>
    '${v.month}/${v.day} ${v.hour.toString().padLeft(2, '0')}:${v.minute.toString().padLeft(2, '0')}';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.store});
  final AppStore store;
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  bool _readingCollar = false;
  String _query = '';
  CowStatus? _status;
  @override
  void initState() {
    super.initState();
    unawaited(widget.store.profileBook.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.store, widget.store.profileBook]),
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final store = widget.store;
    final all = store.dashboard?.cows ?? <Cow>[];
    final book = store.profileBook;
    final cows = all.where((cow) {
      final profile = book.entry(cow.id);
      return (_status == null || cow.status == _status) &&
          [
            CowProfileField.name,
            CowProfileField.herdNumber,
            CowProfileField.individualNumber,
          ].any(
            (field) => profile.value(cow, field).toLowerCase().contains(_query),
          );
    }).toList();
    final refreshed = CowlogUi.isRefreshed(context);
    final filterPadding = refreshed ? 11.0 : 12.0;
    final filters = [
      Pill(
        label: 'すべて',
        horizontalPadding: filterPadding,
        selected: _status == null,
        onTap: () => setState(() => _status = null),
      ),
      for (final status in CowStatus.values)
        if (status != CowStatus.unknown || all.any((c) => c.status == status))
          Pill(
            label:
                '${status.label} ${all.where((c) => c.status == status).length}',
            horizontalPadding: filterPadding,
            selected: _status == status,
            onTap: () =>
                setState(() => _status = _status == status ? null : status),
          ),
    ];
    final controls = <Widget>[
      TextField(
        style: const TextStyle(fontSize: 16, fontFeatures: tabularFigures),
        decoration: const InputDecoration(
          prefixIcon: Icon(CupertinoIcons.search, size: 21),
          hintText: '名前・番号で検索',
        ),
        onChanged: (value) =>
            setState(() => _query = value.trim().toLowerCase()),
      ),
      const SizedBox(height: 10),
      if (refreshed)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Wrap(
            key: const ValueKey('dashboard-status-filters'),
            spacing: 6,
            runSpacing: 6,
            children: filters,
          ),
        )
      else
        SizedBox(
          height: (MediaQuery.textScalerOf(context).scale(13) * 1.25 + 12)
              .clamp(40.0, double.infinity),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.hardEdge,
            itemCount: filters.length,
            itemBuilder: (context, index) => filters[index],
            separatorBuilder: (_, _) => const SizedBox(width: 6),
          ),
        ),
    ];
    return Material(
      color: refreshed ? AppColors.refreshCanvas : AppColors.background,
      child: SafeArea(
        bottom: false,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              bottom:
                  MediaQuery.paddingOf(context).bottom +
                  _NfcScanButton.diameter +
                  10,
              child: RefreshIndicator(
                color: AppColors.ink,
                backgroundColor: AppColors.surface,
                onRefresh: store.refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(16, refreshed ? 14 : 12, 16, 32),
                  children: [
                    if (refreshed)
                      Container(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                        decoration: CowlogUi.panel(),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: controls,
                        ),
                      )
                    else
                      ...controls,
                    SizedBox(height: refreshed ? 14 : 8),
                    if (store.isLoading && all.isEmpty)
                      for (var i = 0; i < 4; i++) const _CardPlaceholder(),
                    if (cows.isEmpty && !store.isLoading)
                      const Padding(
                        padding: EdgeInsets.all(40),
                        child: Center(
                          child: Text(
                            '該当する牛がいません',
                            style: TextStyle(
                              fontSize: 15,
                              color: AppColors.muted,
                            ),
                          ),
                        ),
                      ),
                    for (final (index, cow) in cows.indexed)
                      FieldArrival(
                        key: ValueKey((cow.id, _status)),
                        order: index,
                        animate: _status != null,
                        child: CowCard(
                          key: ValueKey(cow.id),
                          cow: cow,
                          profile: book.entry(cow.id),
                          photoPath: book.photoPath(cow.id),
                          first: index == 0,
                          last: index == cows.length - 1,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) =>
                                  DetailScreen(store: store, cow: cow),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom:
                  MediaQuery.paddingOf(context).bottom +
                  _NfcScanButton.diameter +
                  10,
              height: 26,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        (refreshed
                                ? AppColors.refreshCanvas
                                : AppColors.surface)
                            .withValues(alpha: 0),
                        refreshed ? AppColors.refreshCanvas : AppColors.surface,
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.paddingOf(context).bottom + 4,
              child: Center(
                child: _NfcScanButton(
                  onPressed: () async {
                    if (_readingCollar) return;
                    _readingCollar = true;
                    FocusScope.of(context).unfocus();
                    final Cow? cow;
                    try {
                      cow = await openCollarReader(context, store);
                    } finally {
                      _readingCollar = false;
                    }
                    final selectedCow = cow;
                    if (selectedCow == null || !context.mounted) return;
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => DetailScreen(
                          store: store,
                          cow: selectedCow,
                          openProfile: true,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NfcScanButton extends StatefulWidget {
  const _NfcScanButton({required this.onPressed});
  static const diameter = 72.0;
  final VoidCallback onPressed;

  @override
  State<_NfcScanButton> createState() => _NfcScanButtonState();
}

class _NfcScanButtonState extends State<_NfcScanButton> {
  bool pressed = false;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Duration(milliseconds: pressed ? 65 : 140);
    return Tooltip(
      message: '首輪のNFCを読み取る',
      child: SizedBox.square(
        dimension: _NfcScanButton.diameter,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              top: 2,
              child: AnimatedContainer(
                duration: duration,
                decoration: BoxDecoration(
                  color: const Color(0xFF982F28),
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: pressed ? .11 : .17,
                      ),
                      blurRadius: pressed ? 2 : 6,
                      offset: Offset(0, pressed ? 1 : 3),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedPositioned(
              duration: duration,
              curve: Curves.easeOut,
              top: pressed ? 2 : 0,
              width: 70,
              height: 70,
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.accent,
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CustomPaint(
                          size: Size(44, 30),
                          painter: _NfcCollarIcon(),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'NFC',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onHighlightChanged: (value) =>
                      setState(() => pressed = value),
                  enableFeedback: false,
                  onTap: () {
                    unawaited(HapticFeedback.lightImpact());
                    widget.onPressed();
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NfcCollarIcon extends CustomPainter {
  const _NfcCollarIcon();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final signal = Path()
      ..moveTo(12, 7)
      ..cubicTo(17.5, 2, 26.5, 2, 32, 7)
      ..moveTo(15.8, 12.3)
      ..cubicTo(19.2, 8.9, 24.8, 8.9, 28.2, 12.3);
    final strap = Path()
      ..moveTo(4.5, 10.5)
      ..cubicTo(-1.6, 17, 4.2, 23, 14, 23)
      ..moveTo(39.5, 10.5)
      ..cubicTo(45.6, 17, 39.8, 23, 30, 23);
    final tracker = Path()
      ..moveTo(16, 18.8)
      ..lineTo(28, 18.8)
      ..lineTo(30, 20.8)
      ..lineTo(30, 25.8)
      ..lineTo(28, 27.8)
      ..lineTo(16, 27.8)
      ..lineTo(14, 25.8)
      ..lineTo(14, 20.8)
      ..close();
    canvas.drawPath(signal, paint);
    canvas.drawPath(strap, paint);
    canvas.drawPath(tracker, paint..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(_NfcCollarIcon oldDelegate) => false;
}

class _CardPlaceholder extends StatelessWidget {
  const _CardPlaceholder();
  @override
  Widget build(BuildContext context) => Container(
    height: 72,
    margin: const EdgeInsets.symmetric(vertical: 5),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(28),
    ),
  );
}

class CowCard extends StatelessWidget {
  const CowCard({
    super.key,
    required this.cow,
    this.profile = const CowProfileEntry(),
    this.photoPath,
    required this.onTap,
    required this.first,
    required this.last,
  });

  final Cow cow;
  final String? photoPath;
  final CowProfileEntry profile;
  final VoidCallback onTap;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final name = profile.value(cow, CowProfileField.name);
    final tag = profile.value(cow, CowProfileField.herdNumber);
    final individualNumber = profile
        .value(cow, CowProfileField.individualNumber)
        .trim();
    final number = individualNumber.isNotEmpty
        ? individualNumber
        : profile.value(cow, CowProfileField.herdNumber);
    final radius = BorderRadius.vertical(
      top: first ? const Radius.circular(22) : Radius.zero,
      bottom: last ? const Radius.circular(22) : Radius.zero,
    );
    return Material(
      color: AppColors.reportPaper,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 13, 4, 13),
              child: Row(
                children: [
                  CowAvatar(
                    style: profile.iconStyle ?? cow.style,
                    size: 48,
                    photoPath: photoPath,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 7,
                          runSpacing: 3,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              name,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                fontFeatures: tabularFigures,
                              ),
                            ),
                            if (tag.isNotEmpty && tag != name && tag != number)
                              CowEarTag(tag, compact: true),
                          ],
                        ),
                        if (number.isNotEmpty && number != name)
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              number,
                              semanticsLabel: '番号 $number',
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppColors.muted,
                                fontFeatures: tabularFigures,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.sizeOf(context).width * .31,
                    ),
                    child: CowStatusSticker(status: cow.status),
                  ),
                  const SizedBox(width: 8),
                  const Icon(
                    CupertinoIcons.chevron_right,
                    size: 14,
                    color: AppColors.muted,
                  ),
                ],
              ),
            ),
            if (!last)
              const Divider(
                height: 1,
                indent: 60,
                endIndent: 2,
                color: AppColors.line,
              ),
          ],
        ),
      ),
    );
  }
}
