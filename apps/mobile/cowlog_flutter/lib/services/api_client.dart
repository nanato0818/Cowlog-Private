import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';

class ApiException implements Exception {
  const ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract interface class ScopedClient implements http.Client {
  String get scope;
}

class ApiClient {
  ApiClient({required this.baseUrl, required this.token, this.httpClient});
  final http.Client? httpClient;
  bool usedCache = false;
  final String baseUrl;
  final String token;

  String _cacheKey(Uri uri) {
    final client = httpClient;
    final scope = client is ScopedClient ? '${client.scope}:' : '';
    return 'cowlog_cache:$scope$uri';
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final configuredUrl = baseUrl.trim();
    final normalizedUrl = configuredUrl.endsWith('/')
        ? configuredUrl
        : '$configuredUrl/';
    final root = Uri.tryParse(normalizedUrl);
    if (root == null || root.host.isEmpty) {
      throw const ApiException('接続先URLを確認してください');
    }
    if (root.scheme.toLowerCase() != 'https') {
      throw const ApiException('HTTPSの接続先を指定してください');
    }
    if (token.isEmpty) {
      throw const ApiException('閲覧用トークンを設定してください');
    }
    return root.resolve(path).replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String>? query,
    bool persist = true,
  ]) async {
    usedCache = false;
    final uri = _uri(path, query);
    final key = _cacheKey(uri);
    final prefs = await SharedPreferences.getInstance();
    try {
      final response =
          await (httpClient?.get(
                    uri,
                    headers: {'Authorization': 'Bearer $token'},
                  ) ??
                  http.get(uri, headers: {'Authorization': 'Bearer $token'}))
              .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw ApiException('サーバーが応答できませんでした（${response.statusCode}）');
      }
      final body = utf8.decode(response.bodyBytes);
      final data = jsonDecode(body) as Map<String, dynamic>;
      // Validate before persisting.
      if (path == 'v1/dashboard') {
        Dashboard.fromJson(data);
      } else {
        CowHistory.fromJson(data);
      }
      if (persist) {
        await prefs.setString(key, body);
        await _trackHistoryKey(prefs, key);
      }
      return data;
    } on ApiException {
      rethrow;
    } catch (_) {
      final cached = prefs.getString(key);
      if (cached == null) rethrow;
      usedCache = true;
      return jsonDecode(cached) as Map<String, dynamic>;
    }
  }

  Future<void> registerPush(Map<String, dynamic> registration) async {
    final uri = _uri('v1/push/installation');
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
    final body = jsonEncode(registration);
    final response =
        await (httpClient?.put(uri, headers: headers, body: body) ??
                http.put(uri, headers: headers, body: body))
            .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw ApiException('通知設定を保存できませんでした（${response.statusCode}）');
    }
  }

  Future<void> testPush(String installation) async {
    final uri = _uri('v1/push/test');
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
    final body = jsonEncode({'installation': installation});
    final response =
        await (httpClient?.post(uri, headers: headers, body: body) ??
                http.post(uri, headers: headers, body: body))
            .timeout(const Duration(seconds: 20));
    if (response.statusCode == 429) {
      throw const ApiException('30秒ほど待ってから再度お試しください。');
    }
    if (response.statusCode != 200) {
      throw const ApiException('テスト通知を送信できませんでした。');
    }
  }

  static const _orderKey = 'cowlog_cache_order';
  static const maxHistoryCacheEntries = 60;

  /// Remember write order of history cache keys and evict the oldest beyond the cap.
  Future<void> _trackHistoryKey(SharedPreferences prefs, String key) async {
    if (!key.contains('/history')) return;
    final order = [...(prefs.getStringList(_orderKey) ?? <String>[])];
    // Adopt history entries cached before tracking existed (treated as oldest).
    final known = order.toSet();
    final legacy = prefs.getKeys().where(
      (k) =>
          k.startsWith('cowlog_cache:') &&
          k.contains('/history') &&
          !known.contains(k),
    );
    order.insertAll(0, legacy.where((k) => k != key));
    order.remove(key);
    order.add(key);
    while (order.length > maxHistoryCacheEntries) {
      await prefs.remove(order.removeAt(0));
    }
    await prefs.setStringList(_orderKey, order);
  }

  // Registry and writes never fall back to cache: stale mappings must not be edited.
  Future<List<Collar>> collars() async {
    final response =
        await (httpClient?.get(
                  _uri('v1/collars'),
                  headers: {'Authorization': 'Bearer $token'},
                ) ??
                http.get(
                  _uri('v1/collars'),
                  headers: {'Authorization': 'Bearer $token'},
                ))
            .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw ApiException('首輪一覧を取得できません（${response.statusCode}）');
    }
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    return (data['collars'] as List)
        .map((j) => Collar.fromJson(j as Map<String, dynamic>))
        .toList();
  }

  Future<DateTime> startRecording(Cow cow, String manageToken) async {
    final client = httpClient ?? http.Client();
    try {
      final response = await client
          .put(
            _uri(
              'v1/collars/${Uri.encodeComponent(cow.deviceId!)}/recording-start',
            ),
            headers: {
              'Authorization': 'Bearer $manageToken',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'number': cow.number}),
          )
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw ApiException(
          response.statusCode == 409
              ? '首輪の登録番号が変わりました。再読み込みしてください。'
              : '開始を確認できません。接続してもう一度お試しください。',
        );
      }
      final result = jsonDecode(utf8.decode(response.bodyBytes));
      if (result['device_id'] != cow.deviceId) {
        throw const ApiException('首輪を確認できません。');
      }
      return DateTime.parse(result['recording_started_at'] as String);
    } finally {
      if (httpClient == null) client.close();
    }
  }

  Future<void> createCollar(
    String deviceId,
    String number,
    CowStyle style,
    String manageToken,
  ) async {
    if (manageToken.isEmpty) throw const ApiException('登録の権限がありません');
    final client = httpClient ?? http.Client();
    late http.Response response;
    try {
      response = await client
          .post(
            _uri('v1/collars'),
            headers: {
              'Authorization': 'Bearer $manageToken',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'device_id': deviceId,
              'number': number,
              'cow_style': style.name,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } finally {
      if (httpClient == null) client.close();
    }
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw ApiException(switch (response.statusCode) {
        409 => '首輪IDまたは番号は使用中です',
        401 || 403 => '登録の権限がありません',
        400 => '入力を確認してください',
        _ => '登録できませんでした',
      });
    }
    final result = jsonDecode(utf8.decode(response.bodyBytes));
    if (result['device_id'] != deviceId ||
        result['number'] != number ||
        result['cow_style'] != style.name ||
        result['saved_to'] != 'server') {
      throw const ApiException('登録結果を確認できません');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cacheKey(_uri('v1/dashboard')));
  }

  Future<void> setNumber(
    Collar collar,
    String number,
    String manageToken, {
    CowStyle? style,
  }) async {
    if (manageToken.isEmpty) throw const ApiException('番号設定の権限がありません');
    final client = httpClient ?? http.Client();
    late http.Response response;
    try {
      response = await client
          .put(
            _uri('v1/collars/${Uri.encodeComponent(collar.deviceId)}/number'),
            headers: {
              'Authorization': 'Bearer $manageToken',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'number': number,
              'expected_number': collar.number,
              if (style != null) 'cow_style': style.name,
              if (style != null) 'expected_style': collar.style.name,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } finally {
      if (httpClient == null) client.close();
    }
    if (response.statusCode != 200) {
      throw ApiException(switch (response.statusCode) {
        409 => '番号が使用中、または別の端末で変更されています。一覧を更新してください',
        401 || 403 => '番号設定の権限がありません',
        404 => '首輪が見つかりません。一覧を更新してください',
        400 => '番号は半角数字1〜12桁で入力してください',
        _ => '保存できませんでした（${response.statusCode}）',
      });
    }
    final result = jsonDecode(utf8.decode(response.bodyBytes));
    if (result['device_id'] != collar.deviceId ||
        result['number'] != number ||
        result['saved_to'] != 'server' ||
        (style != null && result['cow_style'] != style.name)) {
      throw const ApiException('保存結果を確認できません。一覧を更新してください');
    }
    final prefs = await SharedPreferences.getInstance();
    // Invalidate only this deployment's dashboard, otherwise offline reads can
    // resurrect the old number immediately after a successful edit.
    await prefs.remove(_cacheKey(_uri('v1/dashboard')));
  }

  Future<Dashboard> dashboard() async =>
      Dashboard.fromJson(await _get('v1/dashboard'));
  Future<CowHistory> history({
    required String cowId,
    required String date,
    bool persist = true,
  }) async => CowHistory.fromJson(
    await _get('v1/cows/${Uri.encodeComponent(cowId)}/history', {
      'date': date,
    }, persist),
  );

  /// Pages are deliberately kept out of the daily history cache.
  Stream<List<Measurement>> completedHistory({
    required String cowId,
    required String before,
  }) async* {
    final client = httpClient ?? http.Client();
    try {
      String? cursor;
      do {
        final response = await client
            .get(
              _uri('v1/cows/${Uri.encodeComponent(cowId)}/history-range', {
                'before': before,
                'cursor': ?cursor,
              }),
              headers: {'Authorization': 'Bearer $token'},
            )
            .timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) {
          throw ApiException('集計用の履歴を取得できません（${response.statusCode}）');
        }
        final data =
            jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        if (data['cow_id'] != cowId) {
          throw const ApiException('別の個体の履歴を受信しました');
        }
        final next = data['next_cursor'] as String?;
        if (next != null && (next.isEmpty || next == cursor)) {
          throw const ApiException('履歴を最後まで取得できません');
        }
        final rows = data['measurements'] as List<dynamic>;
        yield [
          for (final row in rows)
            Measurement.fromJson(row as Map<String, dynamic>),
        ];
        cursor = next;
      } while (cursor != null);
    } finally {
      if (httpClient == null) client.close();
    }
  }
}
