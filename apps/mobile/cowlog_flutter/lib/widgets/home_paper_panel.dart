import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';

class HomePaperPanel extends StatelessWidget {
  const HomePaperPanel({
    super.key,
    required this.anchor,
    required this.progress,
    required this.search,
    required this.notificationCount,
    required this.child,
  });

  final Rect anchor;
  final Animation<double> progress;
  final bool search;
  final int notificationCount;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final right = constraints.maxWidth - 14;
        final left = math.max(14.0, right - 420);
        final top = media.viewPadding.top + 8;
        final available =
            constraints.maxHeight -
            top -
            math.max(media.viewInsets.bottom, media.viewPadding.bottom) -
            18;
        final target = Rect.fromLTWH(
          left,
          top,
          right - left,
          math.max(
            0,
            math.min(
              available,
              search
                  ? 485
                  : (74.0 + 96 * notificationCount).clamp(
                      160.0,
                      available.clamp(160.0, 560.0),
                    ),
            ),
          ),
        );
        return AnimatedBuilder(
          animation: progress,
          child: child,
          builder: (context, body) {
            final t = Curves.easeOutCubic.transform(progress.value);
            final paperRect = Rect.fromLTRB(
              lerpDouble(anchor.left, target.left, t),
              lerpDouble(anchor.top, target.top, t),
              lerpDouble(anchor.right, target.right, t),
              lerpDouble(anchor.bottom, target.bottom, t),
            );
            final reveal = const Interval(
              .23,
              .84,
              curve: Curves.easeOut,
            ).transform(progress.value);
            final radius = BorderRadius.circular(lerpDouble(24, 12, t));
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fromRect(
                  rect: paperRect.shift(Offset(-2 * t, 4 * t)),
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: reveal,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppColors.reportPaperBack,
                          borderRadius: radius,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned.fromRect(
                  rect: paperRect,
                  child: Material(
                    color: AppColors.reportPaper,
                    elevation: 6 * t,
                    shadowColor: Colors.black54,
                    borderRadius: radius,
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      children: [
                        if (reveal < 1)
                          Center(
                            child: Opacity(
                              opacity: 1 - reveal,
                              child: Icon(
                                search
                                    ? CupertinoIcons.search
                                    : CupertinoIcons.bell,
                                color: AppColors.ink,
                                size: 21,
                              ),
                            ),
                          ),
                        Positioned.fill(
                          child: OverflowBox(
                            alignment: Alignment.topRight,
                            minWidth: target.width,
                            maxWidth: target.width,
                            minHeight: target.height,
                            maxHeight: target.height,
                            child: IgnorePointer(
                              ignoring: reveal < 1,
                              child: Opacity(
                                opacity: reveal,
                                child: Column(
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        18,
                                        6,
                                        6,
                                        4,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            search
                                                ? CupertinoIcons.search
                                                : CupertinoIcons.bell,
                                            color: AppColors.accent,
                                            size: 18,
                                          ),
                                          const SizedBox(width: 9),
                                          Expanded(
                                            child: Text(
                                              search ? '牛を探す' : '通知',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleMedium
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: '閉じる',
                                            onPressed: () => Navigator.of(
                                              context,
                                            ).maybePop(),
                                            icon: const Icon(
                                              CupertinoIcons.xmark,
                                              size: 16,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const Divider(
                                      color: AppColors.line,
                                      height: 1,
                                      indent: 18,
                                      endIndent: 18,
                                    ),
                                    if (target.height >= 105)
                                      Expanded(
                                        child: Padding(
                                          padding: EdgeInsets.only(
                                            top: search ? 8 : 0,
                                            bottom: search ? 0 : 10,
                                          ),
                                          child: body,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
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

  double lerpDouble(double a, double b, double t) => a + (b - a) * t;
}
