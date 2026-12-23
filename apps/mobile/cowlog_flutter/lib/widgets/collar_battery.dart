import 'package:flutter/material.dart';

import '../app_theme.dart';

/// Battery shape, actual fill level and label shared across all cow screens.
class CollarBattery extends StatelessWidget {
  const CollarBattery({
    super.key,
    required this.percentage,
    this.fontSize = 14,
    this.glyphWidth = 22,
  });

  final int? percentage;
  final double fontSize;
  final double glyphWidth;

  @override
  Widget build(BuildContext context) {
    final value = percentage?.clamp(0, 100);
    final fill = switch (value) {
      null => AppColors.muted,
      <= 20 => AppColors.batteryRed,
      <= 50 => AppColors.batteryYellow,
      _ => AppColors.batteryGreen,
    };
    final low = value != null && value <= 20;
    final outline = low ? fill : AppColors.muted;
    final label = value == null ? '—' : '$value%';
    return Semantics(
      label: value == null ? '首輪の電池残量なし' : '首輪の電池 $label',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(
            size: Size(glyphWidth, glyphWidth * 12 / 22),
            painter: _BatteryGlyph(value, fill: fill, outline: outline),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: value == null
                  ? AppColors.muted
                  : low
                  ? fill
                  : AppColors.ink,
              fontSize: fontSize,
              fontWeight: FontWeight.w600,
              fontFeatures: tabularFigures,
            ),
          ),
        ],
      ),
    );
  }
}

class _BatteryGlyph extends CustomPainter {
  const _BatteryGlyph(
    this.percentage, {
    required this.fill,
    required this.outline,
  });
  final int? percentage;
  final Color fill;
  final Color outline;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 22, size.height / 12);
    const body = Rect.fromLTWH(.6, 1.35, 18, 9.3);
    final paint = Paint()..color = outline;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(19.6, 4, 1.8, 4),
        const Radius.circular(.8),
      ),
      paint,
    );
    paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15;
    canvas.drawRRect(
      RRect.fromRectAndRadius(body, const Radius.circular(2.8)),
      paint,
    );
    final level = (percentage ?? 0) / 100;
    if (level > 0) {
      final inside = body.deflate(2);
      paint
        ..style = PaintingStyle.fill
        ..color = fill;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            inside.left,
            inside.top,
            inside.width * level,
            inside.height,
          ),
          const Radius.circular(1),
        ),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BatteryGlyph oldDelegate) =>
      oldDelegate.percentage != percentage ||
      oldDelegate.fill != fill ||
      oldDelegate.outline != outline;
}
