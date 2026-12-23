import 'dart:convert';

import 'package:cowlog_flutter/screens/detail_screen.dart';
import 'package:cowlog_flutter/screens/push_settings.dart';
import 'package:cowlog_flutter/screens/root_screen.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(PushController.channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('Android は FCM トークンと配信先を登録する', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final token = 'abcdefghij:${'y' * 145}';
    final sent = <Map<String, dynamic>>[];
    final store =
        AppStore(
            readToken: 'test',
            httpClient: MockClient((request) async {
              sent.add(jsonDecode(request.body) as Map<String, dynamic>);
              return http.Response('{}', 200);
            }),
          )
          ..demoMode = false
          ..baseUrl = 'https://example.test';
    messenger.setMockMethodCallHandler(
      PushController.channel,
      (call) async => switch (call.method) {
        'status' => 2,
        'register' => token,
        'environment' => 'android',
        _ => null,
      },
    );
    final controller = PushController(store);
    await controller.refresh();
    expect(sent.single['environment'], 'android');
    expect(sent.single['token'], token);
    expect(sent.single['battery'], true);
    controller.dispose();
  });

  test('通知設定の失敗後に再試行でき、同じ端末登録を解除できる', () async {
    var fail = true;
    final sent = <Map<String, dynamic>>[];
    final store =
        AppStore(
            readToken: 'test',
            httpClient: MockClient((request) async {
              expect(request.url.path, '/v1/push/installation');
              expect(request.headers['Authorization'], 'Bearer test');
              sent.add(jsonDecode(request.body) as Map<String, dynamic>);
              return http.Response('{}', fail ? 503 : 200);
            }),
          )
          ..demoMode = false
          ..baseUrl = 'https://example.test';
    messenger.setMockMethodCallHandler(
      PushController.channel,
      (call) async => call.method == 'status' ? 2 : ('a' * 64),
    );
    final settings = PushController(store);
    await settings.change('check', true);
    expect(settings.check, false);
    expect(settings.error, isNotNull);
    fail = false;
    await settings.retry();
    expect(settings.error, isNull);
    expect(settings.check, true);
    await settings.change('check', false);
    expect(sent.last['check'], false);
    expect(sent.last['battery'], true);
    await settings.change('battery', false);
    expect(sent.last['battery'], false);
    expect(sent.last['token'], isNull);
    final reopened = PushController(store);
    await reopened.refresh();
    expect(reopened.battery, false);
    reopened.dispose();
    expect(sent.first['installation'], sent.last['installation']);
    settings.dispose();
  });

  test('通知を試すは登録を同期し、その端末だけに送る', () async {
    final calls = <String>[];
    final installs = <String>[];
    final store =
        AppStore(
            readToken: 'test',
            httpClient: MockClient((request) async {
              calls.add('${request.method} ${request.url.path}');
              installs.add(jsonDecode(request.body)['installation'] as String);
              return http.Response('{}', 200);
            }),
          )
          ..demoMode = false
          ..baseUrl = 'https://example.test';
    messenger.setMockMethodCallHandler(
      PushController.channel,
      (call) async => call.method == 'status' ? 2 : 'a' * 64,
    );
    final controller = PushController(store);
    await controller.sendTest();
    expect(calls, isEmpty);
    await controller.change('communication', true);
    await controller.sendTest();
    expect(calls, [
      'PUT /v1/push/installation',
      'PUT /v1/push/installation',
      'POST /v1/push/test',
    ]);
    expect(installs.toSet(), hasLength(1));
    expect(controller.testFeedback, contains('受け付け'));
    controller.dispose();
  });

  testWidgets('通知から該当する牛の活動履歴を開く', (tester) async {
    final store = AppStore()..demoMode = false;
    store.dashboard = DemoData.dashboard();
    final cow = store.dashboard!.cows.last;
    messenger.setMockMethodCallHandler(
      PushController.channel,
      (call) async => call.method == 'takeOpened'
          ? {'event_id': 'example', 'cow_id': cow.id}
          : null,
    );
    await tester.pumpWidget(MaterialApp(home: RootScreen(store: store)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester.widget<DetailScreen>(find.byType(DetailScreen)).cow.id,
      cow.id,
    );
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });
}
