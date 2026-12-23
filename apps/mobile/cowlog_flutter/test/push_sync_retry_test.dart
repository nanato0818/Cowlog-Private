import 'dart:convert';
import 'package:cowlog_flutter/screens/push_settings.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('登録の一時失敗時は同じ端末・設定で再試行し、破棄時は終了する', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      PushController.channel,
      (call) async => switch (call.method) {
        'register' => 'a' * 64,
        'status' => 2,
        'environment' => 'development',
        _ => null,
      },
    );
    final paths = <String>[];
    final seen = <Map<String, dynamic>>[];
    final store =
        AppStore(
            readToken: 'test',
            httpClient: MockClient((req) async {
              paths.add(req.url.path);
              seen.add(jsonDecode(req.body) as Map<String, dynamic>);
              return http.Response('{}', seen.length == 1 ? 503 : 200);
            }),
          )
          ..demoMode = false
          ..baseUrl = 'https://example.test';
    final c = PushController(store);
    try {
      await c.refresh();
      expect(c.registered, false);
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(
        c.registered,
        true,
        reason:
            'count=${seen.length} busy=${c.busy} perm=${c.permission} err=${c.error}',
      );
      expect(paths, ['/v1/push/installation', '/v1/push/installation']);
      expect(seen.length, 2);
      expect(seen.first, seen.last);
    } finally {
      c.dispose();
      messenger.setMockMethodCallHandler(PushController.channel, null);
      debugDefaultTargetPlatformOverride = null;
    }
    await tester.pump(const Duration(hours: 7));
    expect(seen.length, 2);
  });
}
