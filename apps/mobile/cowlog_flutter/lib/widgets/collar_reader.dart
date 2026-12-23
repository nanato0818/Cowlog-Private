import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_nfc_kit/flutter_nfc_kit.dart';
import 'package:ndef/ndef.dart' as ndef;
import '../app_theme.dart';
import '../app_config.dart';
import '../models.dart';
import '../state/app_store.dart';

Cow? cowForCollar(
  String text,
  Iterable<Cow> cows, {
  bool demoMode = AppConfig.demoMode,
}) {
  const prefix = 'cowlog:collar:';
  final value = demoMode ? text.trim() : text;
  final hasPrefix = value.startsWith(prefix);
  if (!hasPrefix && !demoMode) return null;
  final id = hasPrefix ? value.substring(prefix.length) : value;
  if (id.isEmpty) return null;
  if (hasPrefix) {
    final device = demoMode && id == '001' ? 'sample-1' : id;
    final match = cows.where((cow) => cow.deviceId == device).firstOrNull;
    if (match != null) return match;
  }
  if (!demoMode || !RegExp(r'^[0-9]+$').hasMatch(id)) return null;
  return cows.where((cow) => cow.number == id).firstOrNull;
}

Future<Cow?> openCollarReader(BuildContext context, AppStore store) async {
  final route = ModalRoute.of(context);
  while (context.mounted && route?.isCurrent != false) {
    Cow? cow;
    String? error;
    bool session = false;
    DialogRoute<void>? prompt;
    try {
      final availability = await FlutterNfcKit.nfcAvailability;
      if (!context.mounted || route?.isCurrent == false) return null;
      if (availability == NFCAvailability.not_supported) {
        if (Scaffold.maybeOf(context) == null) return null;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('この端末はNFCに対応していません。牛の一覧から選んでください。')),
        );
        return null;
      }
      if (availability == NFCAvailability.disabled) {
        error = '端末のNFCをオンにしてください';
      } else {
        session = true;
        if (defaultTargetPlatform == TargetPlatform.android) {
          prompt = DialogRoute<void>(
            context: context,
            builder: (dialog) => AlertDialog(
              scrollable: true,
              icon: const Icon(Icons.nfc, color: AppColors.accent, size: 40),
              title: const Text('首輪を読み取ります'),
              content: const Text('スマートフォンの背面を首輪のタグに近づけてください。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('キャンセル'),
                ),
              ],
            ),
          );
          unawaited(Navigator.of(context).push(prompt));
        }
        final tag = await Future.any<NFCTag?>([
          if (prompt != null) prompt.popped.then((_) => null),
          FlutterNfcKit.poll(
            timeout: const Duration(seconds: 25),
            readIso15693: false,
            iosAlertMessage: '首輪をタッチしてください',
            iosMultipleTagMessage: '首輪のタグを1つだけ近づけてください',
          ),
        ]);
        if (tag == null) return null;
        final records = tag.ndefAvailable == true
            ? await FlutterNfcKit.readNDEFRecords()
            : const [];
        if (prompt != null && !prompt.isActive) return null;
        for (final record in records.whereType<ndef.TextRecord>()) {
          cow = cowForCollar(
            record.text ?? '',
            store.dashboard?.cows ?? [],
            demoMode: store.demoMode,
          );
          if (cow != null) break;
        }
        if (cow == null) error = 'この首輪に対応する牛が見つかりません';
      }
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      if (e.code == '409') return null;
      error = e.code == '408' ? '読み取り時間を過ぎました' : '首輪を読み取れませんでした';
    } catch (_) {
      error = '首輪を読み取れませんでした';
    } finally {
      if (prompt != null && prompt.isActive) {
        prompt.navigator?.removeRoute(prompt);
      }
      if (session) {
        try {
          await FlutterNfcKit.finish(
            iosAlertMessage: cow == null ? null : '首輪を読み取りました',
          );
        } on PlatformException {
          // The native session may already be closed.
        }
      }
    }
    if (!context.mounted || route?.isCurrent == false) return null;
    if (cow != null) {
      unawaited(HapticFeedback.selectionClick());
      await showModalBottomSheet<void>(
        context: context,
        isDismissible: false,
        enableDrag: false,
        builder: (_) => const _ScanSuccess(),
      );
      return context.mounted && route?.isCurrent != false ? cow : null;
    }
    final retry = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error!,
                textAlign: TextAlign.center,
                style: Theme.of(sheet).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => Navigator.pop(sheet, true),
                child: const Text('もう一度読む'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(sheet, false),
                child: const Text('一覧に戻る'),
              ),
            ],
          ),
        ),
      ),
    );
    if (retry != true) return null;
  }
  return null;
}

class _ScanSuccess extends StatelessWidget {
  const _ScanSuccess();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 58,
            height: 58,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              color: AppColors.accent,
              shape: BoxShape.circle,
            ),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 460),
              onEnd: () {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.pop(context);
                }
              },
              builder: (_, t, _) => CustomPaint(
                size: const Size(30, 30),
                painter: _SuccessCheck(
                  MediaQuery.disableAnimationsOf(context)
                      ? 1
                      : Curves.easeOut.transform((t * 1.75).clamp(0, 1)),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text('読み取りました'),
        ],
      ),
    ),
  );
}

class _SuccessCheck extends CustomPainter {
  const _SuccessCheck(this.progress);
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Path()
      ..moveTo(size.width * .13, size.height * .51)
      ..lineTo(size.width * .39, size.height * .76)
      ..lineTo(size.width * .88, size.height * .24);
    final metric = line.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * progress),
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_SuccessCheck oldDelegate) =>
      oldDelegate.progress != progress;
}
