import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../app_config.dart';
import 'member.dart';

/// Only a device-scoped removal capability survives sign-out, never the JWT.
class PushRevocation {
  static const _current = 'cowlog.push.active.${AppConfig.clientId}';
  static const _pending = 'cowlog.push.remove.${AppConfig.clientId}.';
  static const channel = MethodChannel('cowlog/push');
  static Timer? _timer;

  static Future<String> prepare(String sub, String id) async {
    final prefix = '$sub:$id:';
    final old = await Cognito.vault.read(key: _current);
    if (old != null && old.startsWith(prefix)) {
      return old.substring(prefix.length);
    }
    if (old != null) await _queue(old);
    final random = Random.secure();
    final secret = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    await Cognito.vault.write(key: _current, value: '$prefix$secret');
    return secret;
  }

  static Future<void> _queue(String value) async {
    final id = value.split(':')[1];
    await Cognito.vault.write(key: '$_pending$id', value: value);
    await Cognito.vault.delete(key: _current);
  }

  static Future<void> detach() async {
    try {
      final value = await Cognito.vault.read(key: _current);
      if (value != null) await _queue(value);
    } finally {
      try {
        await channel
            .invokeMethod<void>('unregister')
            .timeout(const Duration(seconds: 3));
      } catch (_) {
        // Offline devices will retry server-side removal.
      }
      unawaited(retry());
    }
  }

  static Future<void> retry() async {
    _timer?.cancel();
    _timer = null;
    var failed = false;
    try {
      final all = await Cognito.vault.readAll();
      for (final entry in all.entries.where(
        (e) => e.key.startsWith(_pending),
      )) {
        try {
          final request =
              http.Request(
                  'POST',
                  Uri.parse(AppConfig.apiUrl).resolve('/v1/push/revoke'),
                )
                ..followRedirects = false
                ..headers['Authorization'] = 'Bearer ${entry.value}';
          final result = await http.Response.fromStream(
            await request.send().timeout(const Duration(seconds: 8)),
          );
          if (result.statusCode == 200 &&
              jsonDecode(result.body)['accepted'] == true) {
            if (await Cognito.vault.read(key: entry.key) == entry.value) {
              await Cognito.vault.delete(key: entry.key);
            }
          } else {
            failed = true;
          }
        } catch (_) {
          failed = true;
        }
      }
    } catch (_) {
      failed = true;
    }
    if (failed) {
      _timer ??= Timer(const Duration(minutes: 2), () {
        _timer = null;
        unawaited(retry());
      });
    }
  }
}
