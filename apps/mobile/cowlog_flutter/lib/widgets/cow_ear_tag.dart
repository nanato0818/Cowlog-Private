import 'package:flutter/material.dart';
import '../app_theme.dart';

class CowEarTag extends StatelessWidget {
  const CowEarTag(this.number, {super.key, this.compact = false});

  final String number;
  final bool compact;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '管理番号 $number',
    excludeSemantics: true,
    child: ClipPath(
      clipper: const _EarTagClipper(),
      child: ColoredBox(
        color: AppColors.earTag,
        child: Padding(
          padding: EdgeInsets.fromLTRB(compact ? 6 : 7, 2, compact ? 7 : 9, 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(dimension: 5),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  number,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.ink,
                    fontSize: compact ? 11 : 13,
                    letterSpacing: 1.2,
                    fontWeight: FontWeight.w700,
                    fontFeatures: tabularFigures,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _EarTagClipper extends CustomClipper<Path> {
  const _EarTagClipper();

  @override
  Path getClip(Size size) => Path()
    ..moveTo(6, 0)
    ..lineTo(size.width - 3, 0)
    ..quadraticBezierTo(size.width, 0, size.width, 3)
    ..lineTo(size.width, size.height - 3)
    ..quadraticBezierTo(size.width, size.height, size.width - 3, size.height)
    ..lineTo(6, size.height)
    ..lineTo(0, size.height - 6)
    ..lineTo(0, 6)
    ..close();

  @override
  bool shouldReclip(_EarTagClipper oldClipper) => false;
}
