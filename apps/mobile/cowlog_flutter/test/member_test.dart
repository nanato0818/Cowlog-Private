import 'package:cowlog_flutter/services/member.dart';
import 'package:cowlog_flutter/services/api_client.dart';
import 'package:cowlog_flutter/screens/member_login.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'reject destinations outside the member API before authentication',
    () async {
      final m = Member('member@example.invalid', 'invalid');
      for (final url in [
        'https://example.invalid/mobile/v1/session',
        'http://example.invalid/v1/dashboard',
      ]) {
        await expectLater(m.get(Uri.parse(url)), throwsA(isA<ApiException>()));
      }
      m.close();
    },
  );
  test('different members have independent local profile scopes', () {
    final a = Member('a', '')..scope = 'one/a';
    final b = Member('b', '')..scope = 'one/b';
    expect(
      AppStore(httpClient: a).localScope,
      isNot(AppStore(httpClient: b).localScope),
    );
    a.close();
    b.close();
  });
  testWidgets('guest entry and password reset work without a logged-in user', (
    tester,
  ) async {
    var guest = false;
    await tester.pumpWidget(
      MaterialApp(
        home: MemberLogin(
          onLogin: (_) async => fail('unexpected login'),
          onDemo: () => guest = true,
        ),
      ),
    );
    await tester.tap(find.text('パスワードを忘れた場合'));
    await tester.pumpAndSettle();
    expect(find.text('確認コードを送信'), findsWidgets);
    await tester.tap(find.text('ログインに戻る'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('デモモードで試す'));
    await tester.tap(find.text('デモモードで試す'));
    expect(guest, isTrue);
  });
}
