import 'dart:async';
import 'dart:convert';
import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:cowlog_flutter/widgets/collar_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('デモだけ管理番号で照合し、首輪IDと従来のタグも読める', () {
    final cows = DemoData.dashboard().cows;
    for (final text in [
      '0199',
      'cowlog:collar:0199',
      'cowlog:collar:001',
      'cowlog:collar:sample-1',
    ]) {
      expect(cowForCollar(text, cows, demoMode: true)?.name, 'こむぎ');
    }
    for (final text in ['0199', 'cowlog:collar:0199', 'cowlog:collar:001']) {
      expect(cowForCollar(text, cows, demoMode: false), isNull);
    }
    expect(
      cowForCollar('cowlog:collar:sample-1', cows, demoMode: false)?.name,
      'こむぎ',
    );
    expect(cowForCollar('9999', cows, demoMode: true), isNull);
  });
  testWidgets('NFC非対応なら読み取り画面を開かない', (tester) async {
    const channel = MethodChannel('flutter_nfc_kit/method');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getNFCAvailability');
      return 'not_supported';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = AppStore();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => openCollarReader(context, store),
            child: const Text('NFC'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('NFC'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('NFC').hitTestable(), findsOneWidget);
  });
  testWidgets('未登録タグから再試行し、登録済みの首輪ならこむぎを返す', (tester) async {
    const channel = MethodChannel('flutter_nfc_kit/method');
    final messenger = tester.binding.defaultBinaryMessenger;
    final firstPoll = Completer<void>();
    var tag = 'other';
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getNFCAvailability':
          return 'available';
        case 'poll':
          await firstPoll.future;
          return jsonEncode({
            'id': '01',
            'type': 'mifare_ultralight',
            'standard': 'ISO 14443',
            'ndefAvailable': true,
          });
        case 'readNDEF':
          final bytes = [2, ...utf8.encode('en$tag')];
          return jsonEncode([
            {
              'identifier': '',
              'payload': bytes
                  .map((b) => b.toRadixString(16).padLeft(2, '0'))
                  .join(),
              'type': '54',
              'typeNameFormat': 'nfcWellKnown',
            },
          ]);
        case 'finish':
          return null;
      }
      throw StateError(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final store = AppStore()..dashboard = DemoData.dashboard();
    Cow? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await openCollarReader(context, store);
            },
            child: const Text('NFC'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('NFC'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('首輪にかざしてください'), findsNothing);
    firstPoll.complete();
    await tester.pumpAndSettle();
    expect(find.text('この首輪に対応する牛が見つかりません'), findsOneWidget);
    tag = '0199';
    await tester.tap(find.text('もう一度読む'));
    await tester.pumpAndSettle();
    expect(result?.name, 'こむぎ');
  });
}
