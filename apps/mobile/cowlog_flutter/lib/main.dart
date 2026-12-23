import 'dart:async';
import 'package:flutter/cupertino.dart'
    show CupertinoPageTransitionsBuilder, CupertinoThemeData;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_config.dart';
import 'services/member.dart';
import 'services/push_revocation.dart';
import 'screens/member_login.dart';
import 'screens/root_screen.dart';
import 'screens/startup_screen.dart';
import 'state/app_store.dart';
import 'app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CowlogSession());
}

class CowlogSession extends StatefulWidget {
  const CowlogSession({super.key});
  @override
  State<CowlogSession> createState() => _CowlogSessionState();
}

class _CowlogSessionState extends State<CowlogSession> {
  AppStore? current;
  SharedPreferences? _prefs;
  SharedPreferences get preferences => _prefs!;
  bool nativeTabs = false;
  int startup = 0;
  bool waiting = true, switching = false;
  String? notice;

  @override
  void initState() {
    super.initState();
    unawaited(restore());
  }

  Future<void> clearCache() async {
    final prefs = preferences;
    for (final key in prefs.getKeys().where(
      (k) => k.startsWith('cowlog_cache') || k == 'cowlog_build_scope',
    )) {
      await prefs.remove(key);
    }
  }

  Future<void> _prepareLocal() async {
    _prefs = await SharedPreferences.getInstance();
    await clearCache();
  }

  Future<Member?> _restoreMember() async {
    final restoring = await Cognito.vault.containsKey(key: Cognito.key);
    final member = await Cognito.restore();
    if (restoring && member == null) await PushRevocation.detach();
    return member;
  }

  Future<void> restore() async {
    try {
      unawaited(PushRevocation.retry());
      // Start authentication while preparing local state. Never open a farm
      // before both session verification and the previous cache purge finish.
      final (member, tabs, _, _) = await (
        _restoreMember(),
        NativeCowlogTabs.isSupported().catchError((_) => false),
        _prepareLocal(),
        Cognito.vault.delete(key: 'cowlog_build_token'),
      ).wait;
      nativeTabs = tabs;
      if (!mounted) return;
      if (member != null) {
        open(member);
        return;
      }
      if (AppConfig.demoMode || preferences.getBool('cowlog.guest') == true) {
        open(null);
        return;
      }
    } catch (_) {
      notice = '自動ログインできませんでした。接続をご確認ください。';
    }
    if (mounted) setState(() => waiting = false);
  }

  void open(Member? member) {
    final store = AppStore(httpClient: member)
      ..demoMode = member == null || member.review;
    member?.onExpired = () {
      if (current == store) unawaited(leave(expired: true));
    };
    store.logout = () => leave();
    setState(() {
      if (!waiting) startup++;
      current = store;
      waiting = true;
      notice = null;
    });
    unawaited(_initialize(store));
  }

  Future<void> _initialize(AppStore store) async {
    void reveal() {
      if (mounted && current == store && !switching && waiting) {
        setState(() => waiting = false);
      }
    }

    try {
      await store.initialize(onDashboardReady: reveal);
    } catch (_) {
      store.errorMessage = '初期データを取得できませんでした。再読み込みしてください。';
    } finally {
      reveal();
    }
  }

  Future<void> login(Member member) async {
    await clearCache();
    await preferences.remove('cowlog.guest');
    await member.save();
    if (mounted) open(member);
  }

  Future<void> leave({bool expired = false, bool demo = false}) async {
    if (switching) return;
    switching = true;
    final old = current;
    final member = old?.member;
    try {
      if (member != null) {
        await member.beginLogout();
        final id = preferences.getString('cowlog.push.${old!.localScope}.id');
        if (!expired && !member.deleted && !member.review && id != null) {
          try {
            await old
                .registerPush({
                  'installation': id,
                  'check': false,
                  'communication': false,
                  'battery': false,
                })
                .timeout(const Duration(seconds: 5));
          } catch (_) {
            notice = '通知の解除を確認できませんでした。';
          }
        }
        if (!member.review) {
          try {
            await PushRevocation.detach();
            await preferences.remove('cowlog.push.${old.localScope}.id');
          } catch (_) {
            notice = '通知の解除を確認できませんでした。';
          }
        }
        if (member.deleted) {
          try {
            await old.profileBook.clearLocal();
            for (final key in preferences.getKeys().where(
              (k) => k.contains(old.localScope),
            )) {
              await preferences.remove(key);
            }
          } catch (_) {
            notice = 'アカウントを削除しました。端末のキャッシュを確認してください。';
          }
        }
        member.close();
        await Cognito.vault.delete(key: Cognito.key);
        if (!expired && !member.deleted) {
          unawaited(member.revoke().catchError((Object _) {}));
        }
        await clearCache();
      }
      await preferences.setBool('cowlog.guest', demo);
      if (!mounted) return;
      if (demo) {
        open(null);
      } else {
        setState(() {
          current = null;
          waiting = false;
          if (expired) notice = 'ログインの有効期限が切れました。';
        });
      }
    } finally {
      switching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = current;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: StartupScreen(
        key: ValueKey(startup),
        ready: !waiting,
        child: store != null
            ? CowlogApp(
                key: ObjectKey(store),
                store: store,
                onDemoMode: (demo) => leave(demo: demo),
                nativeTabs: nativeTabs,
              )
            : MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: ThemeData(
                  colorScheme: ColorScheme.fromSeed(
                    seedColor: AppColors.accent,
                  ),
                ),
                home: _prefs == null
                    ? Scaffold(
                        body: Center(
                          child: TextButton(
                            onPressed: () {
                              setState(() {
                                waiting = true;
                                startup++;
                              });
                              unawaited(restore());
                            },
                            child: const Text('設定を読み込めませんでした。再試行'),
                          ),
                        ),
                      )
                    : MemberLogin(
                        onLogin: login,
                        onDemo: () => leave(demo: true),
                        notice: notice,
                      ),
              ),
      ),
    );
  }
}

class CowlogApp extends StatelessWidget {
  const CowlogApp({
    super.key,
    required this.store,
    this.showStartup = false,
    this.onDemoMode,
    this.refreshUi = false,
    this.nativeTabs = false,
  });
  final AppStore store;
  final Future<void> Function(bool)? onDemoMode;
  final bool showStartup;
  final bool refreshUi;
  final bool nativeTabs;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Cowlog',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      cupertinoOverrideTheme: const CupertinoThemeData(
        primaryColor: AppColors.accent,
        primaryContrastingColor: Colors.black,
      ),
      colorScheme: const ColorScheme.light(
        primary: AppColors.accent,
        primaryContainer: AppColors.surfaceHigh,
        onPrimaryContainer: AppColors.ink,
        onPrimary: Colors.black,
        secondary: AppColors.accent,
        secondaryContainer: AppColors.surfaceHigh,
        onSecondaryContainer: AppColors.ink,
        tertiary: AppColors.accent,
        onTertiary: Colors.black,
        onSecondary: Colors.black,
        error: AppColors.accent,
        onError: Colors.black,
        errorContainer: AppColors.surfaceHigh,
        onErrorContainer: AppColors.ink,
        surface: AppColors.surface,
        onSurface: AppColors.ink,
        outline: AppColors.line,
        surfaceTint: Colors.transparent,
      ),
      scaffoldBackgroundColor: refreshUi
          ? AppColors.refreshCanvas
          : AppColors.background,
      splashFactory: NoSplash.splashFactory,
      highlightColor: const Color(0x0f000000),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: refreshUi
            ? AppColors.refreshCanvas
            : AppColors.background,
        foregroundColor: AppColors.ink,
        surfaceTintColor: Colors.transparent,
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: AppColors.ink,
          fontFeatures: tabularFigures,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: refreshUi ? 0 : 3,
        shadowColor: const Color(0x14000000),
        color: AppColors.surface,
        margin: const EdgeInsets.symmetric(vertical: 5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(refreshUi ? 22 : 28),
          side: refreshUi
              ? const BorderSide(color: AppColors.refreshDivider)
              : BorderSide.none,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: refreshUi ? AppColors.surface : AppColors.surfaceHigh,
        hintStyle: const TextStyle(color: AppColors.muted),
        prefixIconColor: AppColors.muted,
        errorStyle: const TextStyle(color: AppColors.ink),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: refreshUi
              ? const BorderSide(color: AppColors.refreshDivider)
              : BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: AppColors.accent, width: 1),
        ),
      ),
      sliderTheme: const SliderThemeData(
        activeTrackColor: AppColors.accent,
        inactiveTrackColor: AppColors.surfaceHigh,
        thumbColor: Colors.white,
        overlayColor: AppColors.controlOverlay,
        trackHeight: 4,
        activeTickMarkColor: Colors.transparent,
        inactiveTickMarkColor: Colors.transparent,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.accent,
        linearTrackColor: AppColors.surfaceHigh,
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: AppColors.ink),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(99),
          ),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      dividerColor: AppColors.line,
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: refreshUi
            ? AppColors.refreshCanvas
            : AppColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: refreshUi
            ? const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              )
            : null,
      ),
      datePickerTheme: refreshUi
          ? const DatePickerThemeData(
              backgroundColor: AppColors.surface,
              headerBackgroundColor: AppColors.refreshCanvas,
              todayBorder: BorderSide(color: AppColors.accent),
            )
          : null,
      dialogTheme: const DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: const SnackBarThemeData(
        backgroundColor: AppColors.ink,
        contentTextStyle: TextStyle(color: AppColors.onInk),
      ),
      // Apple の文字サイズの規則（Human Interface Guidelines の Dynamic Type 既定値）。
      // iOS では Flutter が San Francisco（日本語はヒラギノ）を使う。
      textTheme: const TextTheme(
        displayLarge: TextStyle(
          fontSize: 34,
          fontWeight: FontWeight.w700,
          letterSpacing: .4,
        ), // Large Title
        headlineMedium: TextStyle(
          fontSize: 28,
          fontWeight: FontWeight.w700,
          letterSpacing: .38,
        ), // Title 1
        headlineSmall: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -.26,
        ), // Title 2
        titleLarge: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          letterSpacing: -.45,
        ), // Title 3
        titleMedium: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: -.43,
        ), // Headline
        bodyLarge: TextStyle(fontSize: 17, letterSpacing: -.43), // Body
        bodyMedium: TextStyle(fontSize: 15, letterSpacing: -.23), // Subheadline
        bodySmall: TextStyle(
          color: AppColors.muted,
          fontSize: 13,
          letterSpacing: -.08,
        ), // Footnote
        labelLarge: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: -.31,
        ), // Callout
        labelMedium: TextStyle(fontSize: 12), // Caption 1
        labelSmall: TextStyle(fontSize: 11, letterSpacing: .06), // Caption 2
      ),
    ),
    builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: CowlogUi(refreshed: refreshUi, child: child!),
    ),
    home: showStartup
        ? StartupScreen(
            child: RootScreen(
              store: store,
              nativeTabs: nativeTabs,
              onDemoMode: onDemoMode,
            ),
          )
        : RootScreen(
            store: store,
            nativeTabs: nativeTabs,
            onDemoMode: onDemoMode,
          ),
  );
}
