import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../app_theme.dart';

/// White controls shared by the aerial maps.
class MapToolTray extends StatelessWidget {
  const MapToolTray({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: AppColors.reportPaper,
      borderRadius: BorderRadius.circular(28),
      border: Border.all(color: Colors.white, width: 1.5),
      boxShadow: const [
        BoxShadow(
          color: Color(0x28000000),
          blurRadius: 14,
          offset: Offset(0, 5),
        ),
        BoxShadow(
          color: Color(0x1c000000),
          blurRadius: 3,
          offset: Offset(0, 1),
        ),
      ],
    ),
    child: child,
  );
}

class FieldSelector extends StatelessWidget {
  const FieldSelector({
    super.key,
    required this.selected,
    required this.onChanged,
    required this.labels,
    required this.icons,
    this.onMap = false,
  });
  final bool selected;
  final ValueChanged<bool> onChanged;
  final (String, String) labels;
  final (IconData, IconData) icons;
  final bool onMap;

  @override
  Widget build(BuildContext context) {
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);
    Widget option(bool value) {
      final active = selected == value;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedScale(
              duration: motion,
              curve: Curves.easeOutBack,
              scale: active ? 1 : .91,
              child: Icon(
                value ? icons.$2 : icons.$1,
                size: 17,
                color: active ? AppColors.accent : AppColors.muted,
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                value ? labels.$2 : labels.$1,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: active ? AppColors.ink : AppColors.muted,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final control = CupertinoSlidingSegmentedControl<bool>(
      padding: const EdgeInsets.all(4),
      backgroundColor: onMap ? AppColors.reportPaper : AppColors.surfaceHigh,
      thumbColor: onMap ? const Color(0xffffefeb) : Colors.white,
      groupValue: selected,
      children: {false: option(false), true: option(true)},
      onValueChanged: (value) {
        if (value != null && value != selected) onChanged(value);
      },
    );
    return onMap
        ? MapToolTray(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(24),
              child: control,
            ),
          )
        : control;
  }
}

/// Keep stagger short, even when scrolling through a large herd.
class FieldArrival extends StatelessWidget {
  const FieldArrival({
    super.key,
    required this.order,
    required this.animate,
    required this.child,
  });
  final int order;
  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!animate || MediaQuery.disableAnimationsOf(context) || order >= 8) {
      return child;
    }
    final delay = order * 18;
    final duration = 240 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: duration),
      curve: Interval(delay / duration, 1, curve: Curves.easeOutCubic),
      child: child,
      builder: (context, t, content) => Transform.translate(
        offset: Offset(0, 10 * (1 - t)),
        child: Opacity(opacity: t, child: content),
      ),
    );
  }
}
