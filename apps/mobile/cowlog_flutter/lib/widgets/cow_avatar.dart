import 'dart:io';
import 'package:flutter/material.dart';
import '../app_theme.dart';
import '../models.dart';

/// Full-body images use the bundled GLB; avatars use a dedicated portrait mesh.
String cowModelImage(CowStyle style, {bool avatar = false}) {
  final name = switch (style) {
    CowStyle.holstein => 'holstein',
    CowStyle.brown => 'brown',
    CowStyle.black => 'black',
    CowStyle.unknown => 'unknown',
  };
  return 'assets/models/cow_$name${avatar ? '_avatar' : ''}.png';
}

class CowAvatar extends StatelessWidget {
  const CowAvatar({
    super.key,
    required this.style,
    this.size = 54,
    this.photoPath,
  });
  final String? photoPath;
  final CowStyle style;
  final double size;
  @override
  Widget build(BuildContext context) => Semantics(
    label: photoPath != null
        ? '牛の写真'
        : switch (style) {
            CowStyle.holstein => 'ホルスタインの牛アイコン',
            CowStyle.brown => '茶色の牛アイコン',
            CowStyle.black => '黒い牛のアイコン',
            CowStyle.unknown => '牛アイコン・種類未設定',
          },
    child: ClipOval(
      child: ColoredBox(
        color: AppColors.surfaceHigh,
        child: photoPath == null
            ? _illustration()
            : Image.file(
                File(photoPath!),
                width: size,
                height: size,
                fit: BoxFit.cover,
                cacheWidth: 240,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => _illustration(),
              ),
      ),
    ),
  );

  Widget _illustration() => Image.asset(
    cowModelImage(style, avatar: true),
    width: size,
    height: size,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
  );
}
