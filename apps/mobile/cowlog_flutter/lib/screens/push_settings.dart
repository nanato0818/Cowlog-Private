import 'dart:async';
import 'privacy.dart';
import '../widgets/cow_activity_sheet.dart' show PaperRulePainter;
import 'dart:math';

import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state/app_store.dart';
import '../app_theme.dart';
import '../farm_map.dart';
import '../services/api_client.dart';
import '../services/push_revocation.dart';

class PushController extends ChangeNotifier {
  PushController(this.store);
  final AppStore store;
  static const channel = MethodChannel('cowlog/push');
  bool check = false, communication = false, battery = true, busy = false;
  int permission = 0;
  String? error;
  bool _closed = false;
  bool registered = false;
  Timer? _syncTimer;
  int _failures = 0;

  // Only re-sync saved choices. Never repeat a test push or a failed user edit.
  void _scheduleSync(bool saved) {
    _syncTimer?.cancel();
    if (_closed || store.demoMode || store.member?.signingOut == true) return;
    if (saved) _failures = 0;
    if (!saved && _failures >= 5) return;
    final delay = saved
        ? const Duration(hours: 6)
        : Duration(seconds: const [5, 15, 60, 180, 600][_failures++]);
    _syncTimer = Timer(delay, refresh);
  }

  String? _retryCategory;
  bool? _retryValue;
  Future<void> retry() => _update(category: _retryCategory, value: _retryValue);
  bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);
  String get _prefix => 'cowlog.push.${store.localScope}.';
  void _changed() {
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _syncTimer?.cancel();
    super.dispose();
  }

  bool get canTest =>
      supported &&
      !store.demoMode &&
      !busy &&
      permission >= 2 &&
      (check || communication || battery);
  String? testFeedback;
  bool testing = false;
  Future<void> sendTest() async {
    if (!canTest) return;
    testing = true;
    testFeedback = null;
    await _update(test: true);
  }

  Future<void> refresh() => _update();
  Future<void> change(String category, bool value) =>
      _update(category: category, value: value);

  Future<void> _update({
    String? category,
    bool? value,
    bool test = false,
  }) async {
    if (_closed ||
        store.member?.signingOut == true ||
        !supported ||
        store.demoMode ||
        busy) {
      return;
    }
    _syncTimer?.cancel();
    if (category != null) _failures = 0;
    var synced = false;
    busy = true;
    _changed();
    try {
      final prefs = await SharedPreferences.getInstance();
      check = prefs.getBool('${_prefix}check') ?? false;
      communication = prefs.getBool('${_prefix}communication') ?? false;
      battery = prefs.getBool('${_prefix}battery') ?? true;
      permission = await channel.invokeMethod<int>('status') ?? 0;
      final nextCheck = category == 'check' ? value! : check;
      final nextCommunication = category == 'communication'
          ? value!
          : communication;
      final nextBattery = category == 'battery' ? value! : battery;
      if ((value == true || (category == null && battery)) && permission == 0) {
        await channel.invokeMethod<bool>('authorize');
        permission = await channel.invokeMethod<int>('status') ?? 0;
      }
      if ((value == true || test) && permission < 2) {
        throw const FormatException('端末の設定から通知を許可してください。');
      }
      if (category == null && !check && !communication && !battery) {
        registered = false;
        return;
      }
      final enabled = permission >= 2;
      String? token;
      if (enabled && (nextCheck || nextCommunication || nextBattery)) {
        token = await channel
            .invokeMethod<String>('register')
            .timeout(const Duration(seconds: 20), onTimeout: () => null);
        if (token == null) {
          throw const FormatException('端末の通知サービスに接続できませんでした。');
        }
      }
      final member = store.member;
      String? installation;
      Future<void> sync() async {
        if (_closed || member?.signingOut == true) return;
        var install = prefs.getString('${_prefix}id');
        if (install == null) {
          final random = Random.secure();
          final bytes = List.generate(16, (_) => random.nextInt(256));
          bytes[6] = (bytes[6] & 15) | 64;
          bytes[8] = (bytes[8] & 63) | 128;
          install = bytes
              .map((n) => n.toRadixString(16).padLeft(2, '0'))
              .join();
          await prefs.setString('${_prefix}id', install);
        }

        final environment = await channel.invokeMethod<String>('environment');
        if (_closed || member?.signingOut == true) return;
        final secret = member != null && token != null
            ? await PushRevocation.prepare(
                member.scope.split('/').last,
                install,
              )
            : null;
        if (_closed || member?.signingOut == true) return;
        installation = install;
        await store.registerPush({
          'revoke_secret': ?secret,
          'installation': install,
          'token': token,
          'environment': environment,
          'check': enabled && nextCheck,
          'communication': enabled && nextCommunication,
          'battery': enabled && nextBattery,
        });
      }

      if (member == null) {
        await sync();
      } else {
        await member.syncPush(sync);
      }
      if (installation == null || _closed || member?.signingOut == true) return;
      await prefs.setBool('${_prefix}check', nextCheck);
      await prefs.setBool('${_prefix}communication', nextCommunication);
      await prefs.setBool('${_prefix}battery', nextBattery);
      registered = token != null;
      synced = true;
      battery = nextBattery;
      check = nextCheck;
      communication = nextCommunication;
      error = null;
      _retryCategory = null;
      _retryValue = null;
      if (test) {
        await store.testPush(installation!);
        testFeedback = 'テスト通知の送信を受け付けました。';
      }
    } on ApiException catch (e) {
      if (test) {
        testFeedback = e.message;
      } else {
        error = e.message;
        _retryCategory = category;
        _retryValue = value;
      }
    } on FormatException catch (e) {
      _retryCategory = category;
      _retryValue = value;
      error = e.message;
    } catch (_) {
      _retryCategory = category;
      _retryValue = value;
      error = '通知設定を同期できませんでした。接続後に再試行してください。';
    } finally {
      if (synced && registered) {
        _scheduleSync(true);
      } else if (!synced &&
          category == null &&
          !test &&
          permission != 1 &&
          (check || communication || battery)) {
        registered = false;
        _scheduleSync(false);
      }
      testing = false;
      busy = false;
      _changed();
    }
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.label,
    required this.children,
    this.icon,
    this.trailing,
  });
  final IconData? icon;
  final Widget? trailing;
  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: AppColors.reportPaper,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: AppColors.line),
      boxShadow: const [
        BoxShadow(
          color: Color(0x09000000),
          blurRadius: 12,
          offset: Offset(0, 4),
        ),
      ],
    ),
    child: Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(15, 14, 12, 10),
              child: Row(
                children: [
                  if (icon != null) ...[
                    Icon(icon, color: AppColors.accent, size: 21),
                    const SizedBox(width: 9),
                  ],
                  Expanded(
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                        letterSpacing: -.35,
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: CustomPaint(
              size: Size(double.infinity, 1),
              painter: PaperRulePainter(),
            ),
          ),
          ListTileTheme(
            data: ListTileTheme.of(context).copyWith(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              titleTextStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
                color: AppColors.ink,
              ),
              subtitleTextStyle: Theme.of(context).textTheme.bodySmall,
              iconColor: AppColors.muted,
              minTileHeight: 52,
            ),
            child: Column(children: children),
          ),
        ],
      ),
    ),
  );
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
    required this.allNames,
    required this.groupNearby,
    required this.onNames,
    required this.onGrouping,
    this.onDemoMode,
  });
  final Future<void> Function(bool)? onDemoMode;
  final bool allNames, groupNearby;
  final ValueChanged<bool>? onNames, onGrouping;
  final PushController controller;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.background,
    child: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        children: [
          _NotificationSection(controller: controller),
          const SizedBox(height: 16),
          _SettingsGroup(
            label: '地図表示',
            icon: Icons.map_outlined,
            children: [
              ListTile(
                title: const Text('牛の名前'),
                trailing: PopupMenuButton<bool>(
                  enabled: onNames != null,
                  initialValue: allNames,
                  onSelected: onNames,
                  tooltip: '牛の名前の表示を変更',
                  itemBuilder: (_) => [
                    for (final all in [false, true])
                      CheckedPopupMenuItem(
                        value: all,
                        checked: allNames == all,
                        child: Text(all ? 'すべて表示' : '選択した牛のみ'),
                      ),
                  ],
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        allNames ? 'すべて表示' : '選択した牛のみ',
                        style: const TextStyle(
                          fontSize: 14,
                          color: AppColors.muted,
                        ),
                      ),
                      const Icon(Icons.unfold_more, size: 18),
                    ],
                  ),
                ),
              ),
              const Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: AppColors.line,
              ),
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                title: const Text('近くの牛をまとめて表示'),
                value: groupNearby,
                activeTrackColor: AppColors.accent,
                onChanged: onGrouping,
              ),
            ],
          ),
          const SizedBox(height: 16),
          _SettingsGroup(
            label: '牧場情報',
            icon: Icons.grass_rounded,
            children: [
              ListTile(
                title: const Text('牧草の集計をリセット'),
                trailing: const Icon(Icons.restart_alt_rounded),
                onTap: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (dialog) => AlertDialog(
                      title: const Text('牧草の集計をリセットしますか？'),
                      content: const Text(
                        'この端末では、これからの足あとで牧草状況を集計します。牛の活動履歴と移動経路は残ります。',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(dialog, false),
                          child: const Text('キャンセル'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(dialog, true),
                          child: const Text('リセット'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed != true || !context.mounted) return;
                  try {
                    await controller.store.resetPasture();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('牧草の集計をリセットしました')),
                      );
                    }
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('リセットを保存できませんでした')),
                      );
                    }
                  }
                },
              ),
              ListTile(
                title: const Text('醍醐牧場'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      backgroundColor: AppColors.background,
                      appBar: AppBar(title: const Text('牧場情報')),
                      body: AnimatedBuilder(
                        animation: controller.store,
                        builder: (_, _) {
                          final dashboard = controller.store.dashboard;
                          return ListView(
                            padding: const EdgeInsets.all(24),
                            children: [
                              _SettingsGroup(
                                label: '醍醐牧場',
                                children: [
                                  ListTile(
                                    title: const Text('登録頭数'),
                                    trailing: Text(
                                      dashboard == null
                                          ? '未取得'
                                          : '${dashboard.cows.length}頭',
                                    ),
                                  ),
                                  const Divider(
                                    height: 1,
                                    indent: 16,
                                    endIndent: 16,
                                    color: AppColors.line,
                                  ),
                                  ListTile(
                                    title: const Text('放牧区画数'),
                                    trailing: Text(
                                      "${FarmMap.areas.where((area) => area.use == '放牧地').length}区画",
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (controller.store.member != null) ...[
            _SettingsGroup(
              label: 'アカウント',
              icon: Icons.person_outline,
              children: [
                ListTile(
                  title: Text(controller.store.member!.email),
                  subtitle: Text(
                    '牧場  ${controller.store.member!.scope.split("/").first}',
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.logout_rounded),
                  title: const Text('ログアウト'),
                  onTap: controller.store.logout,
                ),
                ListTile(
                  leading: const Icon(
                    Icons.person_remove_outlined,
                    color: AppColors.accent,
                  ),
                  title: const Text(
                    'アカウントを削除',
                    style: TextStyle(color: AppColors.accent),
                  ),
                  onTap: () => _confirmDeletion(context, controller.store),
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          _SettingsGroup(
            label: 'このアプリについて',
            icon: Icons.info_outline_rounded,
            children: [
              const PrivacyLink(),
              const Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: AppColors.line,
              ),
              if (onDemoMode != null &&
                  controller.store.member?.review != true) ...[
                SwitchListTile.adaptive(
                  title: const Text('デモモード'),
                  subtitle: Text(
                    controller.store.demoMode
                        ? '発表用の牛と記録を表示します。'
                        : 'ログアウトしてデモを開きます。',
                  ),
                  value: controller.store.demoMode,
                  activeTrackColor: AppColors.accent,
                  onChanged: (value) async {
                    try {
                      await onDemoMode!(value);
                    } catch (_) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('設定を保存できませんでした。もう一度お試しください。'),
                          ),
                        );
                      }
                    }
                  },
                ),
                const Divider(
                  height: 1,
                  indent: 16,
                  endIndent: 16,
                  color: AppColors.line,
                ),
              ],
              ListTile(
                leading: const Icon(
                  Icons.info_outline_rounded,
                  color: AppColors.accent,
                ),
                title: const Text('アプリ情報'),
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.muted,
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        _AppInformation(demo: controller.store.demoMode),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

Future<void> _confirmDeletion(BuildContext context, AppStore store) async {
  final member = store.member!;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('アカウントを削除しますか？'),
      content: Text(
        '${member.email}\n\nログイン情報と通知登録を削除します。この操作は元に戻せません。再利用には招待が必要です。\n\n牧場で共有している牛の情報・写真・計測履歴は残ります。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('完全に削除'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final navigator = Navigator.of(context, rootNavigator: true);
  final progress = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(
      canPop: false,
      child: Center(child: CircularProgressIndicator()),
    ),
  );
  navigator.push(progress);
  try {
    await member.deleteAccount();
    await store.logout!();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('削除結果を確認できません。通信状態とログイン状態をご確認ください。')),
      );
    }
  } finally {
    if (progress.isActive) navigator.removeRoute(progress);
  }
}

class _AppInformation extends StatelessWidget {
  const _AppInformation({required this.demo});
  final bool demo;
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.background,
    appBar: AppBar(
      title: const Text('アプリ情報'),
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
    ),
    body: SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
        children: [
          _SettingsGroup(
            label: 'Cowlog',
            children: [
              ListTile(
                title: const Text('動作モード'),
                subtitle: Text(demo ? 'デモモード' : '実データモード'),
              ),
              const Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: AppColors.line,
              ),
              for (final source in const {
                '航空写真：国土地理院': 'https://maps.gsi.go.jp/development/ichiran.html',
                '地図：© OpenStreetMap contributors':
                    'https://www.openstreetmap.org/copyright',
              }.entries) ...[
                ListTile(
                  title: Text(source.key),
                  subtitle: source.key.startsWith('航空写真')
                      ? const Text('地理院タイルの色調を調整して表示')
                      : null,
                  trailing: const Icon(
                    Icons.open_in_new_rounded,
                    color: AppColors.muted,
                    size: 18,
                  ),
                  onTap: () async {
                    try {
                      if (await launchUrl(
                        Uri.parse(source.value),
                        mode: LaunchMode.externalApplication,
                      )) {
                        return;
                      }
                    } on Exception {
                      // Show the URL even if the system cannot open a browser.
                    }
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: SelectableText(
                            source.value,
                            style: const TextStyle(color: Colors.white),
                          ),
                        ),
                      );
                    }
                  },
                ),
                const Divider(
                  height: 1,
                  indent: 16,
                  endIndent: 16,
                  color: AppColors.line,
                ),
              ],
              ListTile(
                title: const Text('オープンソースライセンス'),
                trailing: const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.muted,
                ),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Cowlog',
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _NotificationSection extends StatelessWidget {
  const _NotificationSection({required this.controller});
  final PushController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final demo = c.store.demoMode;
      final editable = c.supported && !demo && !c.busy;
      final status = switch (c.permission) {
        0 => '未設定',
        1 => '未許可',
        _ =>
          c.registered
              ? '登録済み'
              : c.busy
              ? '同期中'
              : (c.check || c.communication || c.battery)
              ? '未登録'
              : 'オフ',
      };
      const divider = Divider(
        height: 1,
        indent: 16,
        endIndent: 16,
        color: AppColors.line,
      );
      Widget option(String title, String key, bool value) =>
          SwitchListTile.adaptive(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            title: Text(title),
            activeTrackColor: AppColors.accent,
            value: value,
            onChanged: editable ? (v) => c.change(key, v) : null,
          );
      final hint =
          c.testFeedback ??
          (demo
              ? 'デモモードではテスト通知を送信できません。'
              : !c.supported
              ? 'プッシュ通知はiPhoneとAndroidで利用できます。'
              : c.permission == 1
              ? '端末の設定で通知を許可してください。'
              : !(c.check || c.communication || c.battery)
              ? '通知を1つ以上オンにすると、この端末に送れます。'
              : '');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SettingsGroup(
            label: '通知',
            icon: Icons.notifications_none_rounded,
            trailing: !demo && c.supported
                ? TextButton.icon(
                    onPressed: () =>
                        PushController.channel.invokeMethod<void>('settings'),
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(Icons.open_in_new_rounded, size: 14),
                    label: Text(
                      status,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  )
                : null,
            children: [
              option('要確認', 'check', c.check),
              divider,
              option('通信途絶', 'communication', c.communication),
              divider,
              option('首輪の電池残量', 'battery', c.battery),
              divider,
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                enabled: c.canTest,
                leading: const Icon(Icons.send_outlined, size: 21),
                title: Text(c.testing ? '送信中…' : '通知を試す'),
                trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                onTap: c.canTest ? c.sendTest : null,
              ),
            ],
          ),
          if (hint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  hint,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: AppColors.muted),
                ),
              ),
            ),
          if (c.error != null) ...[
            Text(c.error!),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: editable ? c.retry : null,
                child: const Text('再試行'),
              ),
            ),
          ],
        ],
      );
    },
  );
}
