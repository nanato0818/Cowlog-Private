import 'dart:async';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import '../app_config.dart';
import 'api_client.dart';

class SignInError implements Exception {
  const SignInError(this.code);
  final String code;
  bool get permanent =>
      code == 'NotAuthorizedException' || code == 'UserNotFoundException';
}

class Cognito {
  static const vault = FlutterSecureStorage();
  static const key = 'cowlog.member.v1.${AppConfig.clientId}';
  static Future<Map<String, dynamic>> call(
    String op,
    Map<String, dynamic> args,
  ) async {
    final response = await http
        .post(
          Uri.https('cognito-idp.${AppConfig.region}.amazonaws.com', '/'),
          headers: {
            'Content-Type': 'application/x-amz-json-1.1',
            'X-Amz-Target': 'AWSCognitoIdentityProviderService.$op',
          },
          body: jsonEncode({'ClientId': AppConfig.clientId, ...args}),
        )
        .timeout(const Duration(seconds: 15));
    final result =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw SignInError(
        (result['__type'] ?? 'Unknown').toString().split('#').last,
      );
    }
    return result;
  }

  static Future<Member?> restore() async {
    final raw = await vault.read(key: key);
    if (raw == null) return null;
    final saved = jsonDecode(raw);
    final member = Member(saved['email'], saved['refresh']);
    try {
      await member.verify();
      return member;
    } on SignInError catch (e) {
      member.close();
      if (!e.permanent) rethrow;
      await vault.delete(key: key);
      return null;
    }
  }
}

/// A client belongs to one login only. Keep short-lived credentials in memory.
class Member extends http.BaseClient implements ScopedClient {
  Member(this.email, this.refresh);
  final String email, refresh;
  final _client = http.Client();
  String _access = '';
  @override
  late String scope;
  bool review = false;
  bool deleted = false;
  bool signingOut = false;
  Future<void>? _pushWrite;

  Future<void> syncPush(Future<void> Function() write) async {
    if (signingOut) return;
    final done = Completer<void>();
    _pushWrite = done.future;
    try {
      await write();
    } finally {
      done.complete();
      _pushWrite = null;
    }
  }

  Future<void> beginLogout() async {
    signingOut = true;
    onExpired = null;
    await _pushWrite?.timeout(const Duration(seconds: 4), onTimeout: () {});
  }

  Future<Map<String, dynamic>> api(
    String path, {
    Map<String, dynamic>? body,
    bool deleting = false,
  }) async {
    final uri = Uri.parse(AppConfig.apiUrl).resolve(path);
    final response =
        await (body == null
                ? get(uri)
                : deleting
                ? post(
                    uri,
                    headers: {'Content-Type': 'application/json'},
                    body: jsonEncode(body),
                  )
                : put(
                    uri,
                    headers: {'Content-Type': 'application/json'},
                    body: jsonEncode(body),
                  ))
            .timeout(const Duration(seconds: 25));
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode != 200) {
      throw FormatException(data['error'] ?? '接続できませんでした');
    }
    return data;
  }

  Future<void> deleteAccount() async {
    final result = await api(
      'v1/account/delete',
      deleting: true,
      body: {'sub': scope.split('/').last, 'confirm': 'DELETE'},
    );
    if (result['deleted'] != true) throw const ApiException('削除できませんでした');
    deleted = true;
  }

  DateTime _until = DateTime(0);
  Future<void>? _refreshing;
  void Function()? onExpired;
  bool _closed = false;

  Future<void> _renew() async {
    final data = await Cognito.call('InitiateAuth', {
      'AuthFlow': 'REFRESH_TOKEN_AUTH',
      'AuthParameters': {'REFRESH_TOKEN': refresh},
    });
    accept(data['AuthenticationResult']);
  }

  void accept(Map<String, dynamic> result) {
    _access = result['AccessToken'];
    _until = DateTime.now().add(
      Duration(seconds: (result['ExpiresIn'] as int) - 60),
    );
  }

  Future<void> verify() async {
    final r = await get(
      Uri.parse(AppConfig.apiUrl).resolve('v1/session'),
    ).timeout(const Duration(seconds: 20));
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw const SignInError('NotAuthorizedException');
    }
    if (r.statusCode != 200) throw const ApiException('接続できません');
    final data = jsonDecode(r.body);
    review = data['review'] == true;
    scope = '${data["farm"]}/${data["sub"]}';
  }

  Future<void> save() => Cognito.vault.write(
    key: Cognito.key,
    value: jsonEncode({'email': email, 'refresh': refresh}),
  );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final root = Uri.parse(AppConfig.apiUrl);
    if (_closed ||
        root.scheme != 'https' ||
        request.url.origin != root.origin ||
        !request.url.path.startsWith(root.path)) {
      throw const ApiException('接続先を確認してください');
    }
    if (DateTime.now().isAfter(_until)) {
      try {
        await (_refreshing ??= _renew().whenComplete(() => _refreshing = null));
      } on SignInError catch (e) {
        if (e.permanent) {
          onExpired?.call();
        }
        rethrow;
      }
    }
    if (_closed) throw const ApiException('ログアウトしました');
    request.followRedirects = false;
    request.headers['Authorization'] = 'Bearer $_access';
    final r = await _client.send(request);
    if (r.statusCode == 401 || r.statusCode == 403) onExpired?.call();
    return r;
  }

  Future<void> revoke() async {
    await Cognito.call('RevokeToken', {'Token': refresh});
  }

  @override
  void close() {
    _closed = true;
    onExpired = null;
    _access = '';
    _client.close();
  }
}
