import 'dart:async';
import 'dart:convert';
import 'package:cowlog_flutter/services/member.dart';
import 'package:cowlog_flutter/services/push_revocation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'logout drains the existing push write and blocks a new registration',
    () async {
      final member = Member('test', 'mock');
      final pending = Completer<void>();
      final write = member.syncPush(() => pending.future);
      var done = false;
      final logout = member.beginLogout().then((_) {
        done = true;
      });
      await member.syncPush(() async {
        fail('registration after sign-out');
      });
      expect(done, isFalse);
      pending.complete();
      await Future.wait([write, logout]);
      expect(done, isTrue);
      member.close();
    },
  );
  for (final code in [
    'TooManyRequestsException',
    'InternalErrorException',
    'NotAuthorizedException',
    'UserNotFoundException',
  ]) {
    test('restore $code', () async {
      FlutterSecureStorage.setMockInitialValues({
        Cognito.key: jsonEncode({'email': 'test', 'refresh': 'mock'}),
      });
      await http.runWithClient(
        () async {
          if (code == 'TooManyRequestsException' ||
              code == 'InternalErrorException') {
            await expectLater(Cognito.restore(), throwsA(isA<SignInError>()));
            expect(await Cognito.vault.read(key: Cognito.key), isNotNull);
          } else {
            expect(await Cognito.restore(), isNull);
            expect(await Cognito.vault.read(key: Cognito.key), isNull);
          }
        },
        () => MockClient(
          (r) async => http.Response(jsonEncode({'__type': code}), 400),
        ),
      );
    });
  }
  test('offline removal retries only the previous installation', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final id = 'a' * 32;
    final secret = await PushRevocation.prepare('old', id);
    expect(secret, hasLength(64));
    expect(await PushRevocation.prepare('old', id), secret);
    final fresh = await PushRevocation.prepare('new', 'b' * 32);
    final statuses = [503, 200];
    var count = 0;
    await http.runWithClient(
      () async {
        await PushRevocation.retry();
        await PushRevocation.retry();
        await PushRevocation.retry();
      },
      () => MockClient((r) async {
        expect(r.url.path, '/v1/push/revoke');
        expect(r.headers['Authorization'], 'Bearer old:$id:$secret');
        return http.Response('{"accepted":true}', statuses[count++]);
      }),
    );
    expect(count, 2);
    expect(await PushRevocation.prepare('new', 'b' * 32), fresh);
  });
}
