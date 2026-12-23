import 'package:cowlog_flutter/activity_summary.dart' show farmToday;
import 'package:cowlog_flutter/app_theme.dart';
import 'package:cowlog_flutter/main.dart';
import 'package:cowlog_flutter/farm_map.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/screens/dashboard_screen.dart';
import 'package:cowlog_flutter/screens/detail_screen.dart';
import 'package:cowlog_flutter/screens/root_screen.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:cowlog_flutter/widgets/collar_battery.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The map status markers keep animating after the screen settles.
Future<void> _finishHomeTransitions(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets(
    'Collar battery changes colors at the remaining charge thresholds',
    (tester) async {
      for (final (charge, color) in [
        (51, AppColors.batteryGreen),
        (50, AppColors.batteryYellow),
        (21, AppColors.batteryYellow),
        (20, AppColors.batteryRed),
        (0, AppColors.batteryRed),
        (null, AppColors.muted),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Center(child: CollarBattery(percentage: charge)),
          ),
        );
        final glyph = find.descendant(
          of: find.byType(CollarBattery),
          matching: find.byType(CustomPaint),
        );
        final outline = charge != null && charge <= 20
            ? AppColors.batteryRed
            : AppColors.muted;
        final drawing = paints
          ..rrect(color: outline)
          ..rrect(color: outline, style: PaintingStyle.stroke);
        if (charge != null && charge > 0) drawing.rrect(color: color);
        expect(glyph, drawing);
        expect(find.text(charge == null ? '—' : '$charge%'), findsOneWidget);
      }
    },
  );

  testWidgets(
    'Map settings persist and farm information uses the current herd',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final store = AppStore()..dashboard = DemoData.dashboard();
      await tester.pumpWidget(CowlogApp(store: store));
      await _finishHomeTransitions(tester);
      await tester.tap(find.text('設定'));
      await _finishHomeTransitions(tester);
      await Scrollable.ensureVisible(
        tester.element(find.text('選択した牛のみ')),
        alignment: .5,
      );
      await tester.pump();
      await tester.tap(find.text('選択した牛のみ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('すべて表示'));
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.text('近くの牛をまとめて表示')),
        alignment: .5,
      );
      await tester.pump();
      await tester.tap(find.text('近くの牛をまとめて表示'));
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('cowlog.demo.map.allNames'), true);
      expect(prefs.getBool('cowlog.demo.map.groupNearby'), false);
      await Scrollable.ensureVisible(
        tester.element(find.text('醍醐牧場')),
        alignment: .5,
      );
      await tester.pump();
      await tester.tap(find.text('醍醐牧場'));
      await tester.pumpAndSettle();
      expect(find.text('${store.dashboard!.cows.length}頭'), findsOneWidget);
      expect(find.text('2区画'), findsOneWidget);
    },
  );

  testWidgets('Cowlog shows its main navigation', (tester) async {
    await tester.pumpWidget(CowlogApp(store: AppStore()));

    expect(find.text('個別確認'), findsOneWidget);
    expect(find.text('牧草状況'), findsOneWidget);
    expect(find.text('設定'), findsOneWidget);
    expect(
      find.image(const AssetImage('assets/images/cow_tab.png')),
      findsOneWidget,
    );
    expect(find.byIcon(CupertinoIcons.gear_alt), findsOneWidget);
  });

  testWidgets('refreshed layout keeps the main flows usable on a phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = AppStore()..dashboard = DemoData.dashboard();
    await tester.pumpWidget(CowlogApp(store: store, refreshUi: true));
    await _finishHomeTransitions(tester);
    expect(find.byKey(const ValueKey('home-map')), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d+分前$')), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.gear_alt), findsOneWidget);

    final navigation = find.byKey(const ValueKey('app-navigation'));
    Future<void> openTab(String label) async {
      await tester.tap(
        find.descendant(of: navigation, matching: find.text(label)),
      );
      await tester.pumpAndSettle();
    }

    await tester.tap(
      find.descendant(of: navigation, matching: find.text('個別確認')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    expect(find.byKey(const ValueKey('lens-trail')), findsOneWidget);
    expect(
      tester.widget<RawMagnifier>(find.byType(RawMagnifier)).size.height,
      greaterThan(tester.getSize(navigation).height),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(
      find.byKey(const ValueKey('dashboard-status-filters')),
      findsOneWidget,
    );
    expect(find.text('牛の一覧'), findsNothing);
    expect(find.text('位置あり'), findsNothing);
    expect(find.byTooltip('位置・経路'), findsNothing);
    expect(find.byType(CowCard), findsWidgets);

    await openTab('牧草状況');
    expect(find.byKey(const ValueKey('farm-clear-aerial')), findsOneWidget);
    expect(find.text('牧草が減った可能性'), findsOneWidget);
    final legend = tester.getRect(find.byKey(const ValueKey('pasture-legend')));
    expect(
      tester.getTopLeft(navigation).dy - legend.bottom,
      inInclusiveRange(6, 18),
    );
    final pastureMap = tester.widget<FlutterMap>(
      find.byType(FlutterMap).hitTestable(),
    );
    final camera = pastureMap.mapController!.camera;
    for (final point in FarmMap.boundary) {
      expect(camera.latLngToScreenOffset(point).dy, lessThan(legend.top - 8));
    }

    await openTab('設定');
    expect(find.text('通知を試す'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, '首輪の電池残量'),
          )
          .value,
      isTrue,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('アプリ情報')),
      alignment: .5,
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(ListTile, 'アプリ情報'));
    await tester.pumpAndSettle();
    expect(find.text('航空写真：国土地理院'), findsOneWidget);
    expect(find.text('地図：© OpenStreetMap contributors'), findsOneWidget);
    expect(find.text('オープンソースライセンス'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byTooltip('首輪を追加'), findsNothing);

    await tester.tap(
      find.descendant(of: navigation, matching: find.text('ホーム')),
    );
    await _finishHomeTransitions(tester);
    final details = find.byTooltip('詳細を見る').hitTestable();
    await tester.tap(details);
    await tester.pumpAndSettle();
    expect(find.byType(DetailScreen), findsOneWidget);
    expect(find.text('いつもより体を動かす時間が短くなっています。'), findsOneWidget);
    expect(find.text('判定の理由'), findsOneWidget);
    final today = farmToday();
    await tester.tap(find.text('${today.month}月${today.day}日'));
    await tester.pumpAndSettle();
    expect(find.text('日付を選ぶ'), findsOneWidget);
    await tester.tap(find.byTooltip('閉じる'));
    await tester.pumpAndSettle();

    final fullscreen = find.byTooltip('全画面');
    await tester.scrollUntilVisible(
      fullscreen,
      240,
      scrollable: find.descendant(
        of: find.byType(DetailScreen),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      ),
    );
    await Scrollable.ensureVisible(tester.element(fullscreen), alignment: .5);
    await tester.pumpAndSettle();
    const clearAerial = ValueKey('farm-clear-aerial');
    expect(find.byKey(clearAerial), findsOneWidget);
    expect(find.text('航空写真'), findsNothing);
    expect(find.text('7日間の活動率'), findsNothing);
    final slider = find.byType(Slider);
    tester.widget<Slider>(slider).onChanged!(1);
    await tester.pump();

    await tester.tap(fullscreen);
    await tester.pumpAndSettle();
    expect(find.byType(RouteMapScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(RouteMapScreen),
        matching: find.byKey(clearAerial),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('地図に切り替え'), findsNothing);
    expect(find.text('測位時刻'), findsOneWidget);
    expect(tester.widget<Slider>(slider).value, 1);
    expect(find.text(FarmDate.format(farmToday())), findsOneWidget);
    expect(find.text('累計距離'), findsOneWidget);
    tester.widget<Slider>(slider).onChanged!(0);
    await tester.pump();
    expect(find.text('0 m'), findsOneWidget);
    tester.widget<Slider>(slider).onChanged!(2);
    await tester.pump();
    final routeNumber = find.descendant(
      of: find.byType(RouteMapScreen),
      matching: find.text(store.dashboard!.cows.first.displayName),
    );
    expect(
      tester.renderObject<RenderParagraph>(routeNumber).didExceedMaxLines,
      isFalse,
    );
    await tester.tap(find.byTooltip('戻る'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(slider).value, 2);
    final reportScroll = Scrollable.of(tester.element(slider));
    reportScroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    await tester.tap(find.text('前日'));
    await tester.pumpAndSettle();
    expect(find.text('判定の理由'), findsNothing);
    expect(find.text('いつもより体を動かす時間が短くなっています。'), findsNothing);
    final yesterday = DateUtils.addDaysToDate(today, -1);
    expect(find.text('${yesterday.month}月${yesterday.day}日'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'refreshed status filters fit a narrow layout at large text sizes',
    (tester) async {
      tester.view
        ..physicalSize = const Size(320, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = AppStore()..dashboard = DemoData.dashboard();
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => CowlogUi(
            refreshed: true,
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
          ),
          home: DashboardScreen(store: store),
        ),
      );

      final filters = find.byKey(const ValueKey('dashboard-status-filters'));
      final pills = find.descendant(of: filters, matching: find.byType(Pill));
      final bounds = tester.getRect(filters).inflate(.01);
      for (final element in pills.evaluate()) {
        final pill = tester.getRect(find.byWidget(element.widget));
        expect(bounds.contains(pill.topLeft), isTrue);
        expect(bounds.contains(pill.bottomRight), isTrue);
      }
      final dataMissing = find.descendant(
        of: filters,
        matching: find.text('データ不足 1'),
      );
      expect(dataMissing, findsOneWidget);
      expect(
        tester.getTopLeft(dataMissing).dy,
        greaterThan(tester.getTopLeft(pills.first).dy),
      );
      await tester.tap(dataMissing);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byType(CowCard),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(CowCard), findsOneWidget);
      expect(
        tester.widget<CowCard>(find.byType(CowCard)).cow.status,
        CowStatus.insufficient,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  final nav = find.byKey(const ValueKey('app-navigation'));
  Finder tab(String label) =>
      find.descendant(of: nav, matching: find.text(label));

  testWidgets('The glass lens stretches on the way from home to collars', (
    tester,
  ) async {
    await tester.pumpWidget(CowlogApp(store: AppStore()));
    final target = tester.getCenter(tab('設定'));
    final start = tester.getCenter(tab('ホーム'));

    await tester.tapAt(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final glass = tester.widget<RawMagnifier>(find.byType(RawMagnifier));
    final middle = tester.getCenter(find.byType(RawMagnifier));
    expect(glass.magnificationScale, greaterThan(1.15));
    expect(glass.size.height, greaterThan(tester.getSize(nav).height));
    expect(find.byKey(const ValueKey('lens-trail')), findsOneWidget);
    expect(middle.dx, greaterThan(start.dx));
    expect(middle.dx, lessThan(target.dx));

    await tester.pumpAndSettle();
    expect(find.byType(RawMagnifier), findsNothing);
    expect(find.byKey(const ValueKey('lens-trail')), findsNothing);
    expect(find.byKey(const ValueKey('tab-3')), findsOneWidget);
  });

  testWidgets('Switching back mid-flight keeps the glass lens in place', (
    tester,
  ) async {
    await tester.pumpWidget(CowlogApp(store: AppStore()));
    await tester.tap(tab('設定'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 95));
    final lens = find.byType(RawMagnifier);
    final before = tester.getRect(lens);

    await tester.tap(tab('ホーム'));
    await tester.pump();
    expect(tester.getRect(lens).center.dx, closeTo(before.center.dx, 1));
    await _finishHomeTransitions(tester);
    expect(lens, findsNothing);
    final home = tester.widget<Offstage>(find.byKey(const ValueKey('tab-0')));
    expect(home.offstage, isFalse);
  });

  testWidgets('Cancelling a tab drag settles the lens on the current page', (
    tester,
  ) async {
    await tester.pumpWidget(CowlogApp(store: AppStore()));
    final drag = await tester.startGesture(tester.getCenter(tab('ホーム')));
    await drag.moveBy(const Offset(50, 0));
    await drag.moveBy(const Offset(120, 0));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(RawMagnifier), findsOneWidget);

    await drag.cancel();
    await _finishHomeTransitions(tester);
    expect(find.byType(RawMagnifier), findsNothing);
    expect(find.byKey(const ValueKey('tab-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab-1')), findsNothing);
  });

  testWidgets(
    'Reduced motion keeps tab selection instant at large text sizes',
    (tester) async {
      tester.view
        ..physicalSize = const Size(320, 720)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: RootScreen(store: AppStore()),
        ),
      );
      final point = tester.getCenter(tab('設定'));
      final gesture = await tester.startGesture(point);
      await tester.pump(const Duration(milliseconds: 70));
      expect(find.byType(RawMagnifier), findsNothing);

      await gesture.up();
      await tester.pump();
      expect(find.byKey(const ValueKey('tab-3')), findsOneWidget);
      final home = tester.widget<Offstage>(find.byKey(const ValueKey('tab-0')));
      expect(home.offstage, isTrue);
      expect(find.text('iPhoneの通知設定'), findsNothing);
      expect(find.text('要確認').hitTestable(), findsOneWidget);
      expect(find.byType(RawMagnifier), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Rapid tab changes show only the last selected page', (
    tester,
  ) async {
    await tester.pumpWidget(CowlogApp(store: AppStore()));
    for (final (name, index) in [
      ('設定', 3),
      ('個別確認', 1),
      ('牧草状況', 2),
      ('設定', 3),
    ]) {
      await tester.tap(tab(name));
      await tester.pump();
      for (final stage in tester.widgetList<Offstage>(
        find.byType(Offstage, skipOffstage: false),
      )) {
        if (stage.key is ValueKey<String> &&
            (stage.key as ValueKey<String>).value.startsWith('tab-')) {
          expect(stage.offstage, stage.key != ValueKey('tab-$index'));
        }
      }
    }
    await tester.pumpAndSettle();
  });

  testWidgets('Report turns can cancel, advance, and go back', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ActivityStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);
    final cows = store.dashboard!.cows;
    final index = cows.indexWhere((cow) => cow.displayName == 'こむぎ');
    final next = cows[(index + 1) % cows.length];
    final handle = find.byKey(const ValueKey('activity-sheet-handle'));
    await tester.timedDrag(
      handle,
      const Offset(52, 0),
      const Duration(milliseconds: 450),
    );
    await _finishHomeTransitions(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('report-front')),
        matching: find.text('こむぎ'),
      ),
      findsOneWidget,
    );
    await tester.timedDrag(
      handle,
      const Offset(160, 0),
      const Duration(milliseconds: 450),
    );
    await _finishHomeTransitions(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('report-front')),
        matching: find.text(next.displayName),
      ),
      findsOneWidget,
    );
    await tester.timedDrag(
      handle,
      const Offset(-160, 0),
      const Duration(milliseconds: 450),
    );
    await _finishHomeTransitions(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('report-front')),
        matching: find.text('こむぎ'),
      ),
      findsOneWidget,
    );
    final page = tester.getRect(find.byKey(const ValueKey('report-front')));
    await tester.timedDragFrom(
      page.bottomLeft + const Offset(90, -12),
      const Offset(78, -95),
      const Duration(milliseconds: 600),
    );
    await _finishHomeTransitions(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('report-front')),
        matching: find.text(next.displayName),
      ),
      findsOneWidget,
    );
    await tester.drag(handle, const Offset(0, -405));
    await _finishHomeTransitions(tester);
    final expandedPage = tester.getRect(
      find.byKey(const ValueKey('report-front')),
    );
    expect(expandedPage.height, greaterThan(400));
    await tester.tap(
      find.byKey(const ValueKey('activity-hour-0')).hitTestable(),
    );
    await _finishHomeTransitions(tester);
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('report-front')),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(position.pixels, greaterThan(0));
    await tester.timedDragFrom(
      expandedPage.center,
      const Offset(160, 0),
      const Duration(milliseconds: 450),
    );
    await _finishHomeTransitions(tester);
    final afterNext = cows[(index + 2) % cows.length];
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('report-front')),
        matching: find.text(afterNext.displayName),
      ),
      findsOneWidget,
    );
    expect(tester.getTopLeft(handle).dy, closeTo(expandedPage.top, .01));
  });

  testWidgets('Home search filters cows and opens the selected report', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ActivityStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);

    final paper = find.byKey(const ValueKey('report-front'));
    final compactSize = tester.getSize(paper);
    final cow = store.dashboard!.cows.firstWhere(
      (cow) => cow.status == CowStatus.normal && cow.latestPosition != null,
    );
    await tester.tap(find.byTooltip('牛を探す'));
    await _finishHomeTransitions(tester);
    await tester.enterText(find.byType(TextField), '該当なし');
    await tester.pump();
    expect(find.text('該当する牛が見つかりません'), findsOneWidget);
    await tester.enterText(find.byType(TextField), cow.displayName);
    await tester.pump();
    final bounce = find.byKey(ValueKey('home-pin-bounce-${cow.id}'));
    await tester.tap(find.widgetWithText(ListTile, cow.displayName));
    await tester.pump();
    expect(bounce, findsNothing);

    for (var step = 0; step < 30 && bounce.evaluate().isEmpty; step++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(bounce, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 150));
    expect(
      tester.widget<Transform>(bounce).transform.getTranslation().y,
      lessThan(-2),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      tester.widget<Transform>(bounce).transform.getTranslation().y,
      closeTo(0, .001),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      tester.widget<Transform>(bounce).transform.getTranslation().y,
      closeTo(0, .001),
    );
    expect(find.byType(TextField), findsNothing);
    expect(tester.getSize(paper), compactSize);
    expect(find.byKey(const ValueKey('home-daily-note')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('report-front')),
        matching: find.text(cow.displayName),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Home notifications show cows with active issues', (
    tester,
  ) async {
    final store = _ActivityStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);

    await tester.tap(find.byTooltip('通知'));
    await _finishHomeTransitions(tester);
    final issues = store.dashboard!.cows.where(
      (cow) => cow.status == CowStatus.check || cow.status.isDataProblem,
    );
    expect(issues, isNotEmpty);
    for (final cow in issues) {
      expect(find.textContaining('${cow.displayName} · '), findsOneWidget);
    }
    final normal = store.dashboard!.cows.firstWhere(
      (cow) => cow.status == CowStatus.normal,
    );
    expect(find.textContaining('${normal.displayName} · '), findsNothing);
  });

  testWidgets(
    'GPS-only check shows the primary observation and each measured reason',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _ActivityStore();
      addTearDown(store.dispose);
      final original = store.dashboard!;
      final first = original.cows.first;
      final cow = Cow.fromJson({
        'id': first.id,
        'name': first.name,
        'status': 'check',
        'activity_ratio': .25,
        'activity_check': false,
        'gps_reasons': [
          {'summary': '牧区外で測位されています。', 'detail': '境界の外で3回測位されました。'},
          {'summary': '群れから離れています。', 'detail': '40分間、他の牛と100m以上離れていました。'},
        ],
      });
      store.dashboard = Dashboard(
        generatedAt: original.generatedAt,
        cows: [cow, ...original.cows.skip(1)],
      );
      await tester.pumpWidget(CowlogApp(store: store));
      await _finishHomeTransitions(tester);
      expect(find.text('牧区外で測位されています。'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('activity-sheet-handle')));
      await _finishHomeTransitions(tester);
      expect(find.text('境界の外で3回測位されました。'), findsOneWidget);
      expect(find.textContaining('40分間、他の牛'), findsOneWidget);
      expect(find.textContaining('直近2時間の活動率は'), findsNothing);
    },
  );

  testWidgets('Map home expands to show the suggested cow activity', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ActivityStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);

    expect(find.text('全8頭'), findsNothing);
    expect(find.text('要確認1頭'), findsNothing);
    expect(find.text('位置なし1頭'), findsNothing);
    expect(find.text('DEMO'), findsNothing);
    expect(find.text('出典：国土地理院'), findsNothing);
    expect(find.text('こむぎ'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('最近更新した位置')), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('更新が止まっている位置')), findsWidgets);
    for (final cow in store.dashboard!.cows) {
      final pin = find.byKey(ValueKey('home-pin-${cow.id}'));
      expect(
        pin,
        cow.latestPosition?.isUsable == true ? findsOneWidget : findsNothing,
      );
      final status = find.byKey(ValueKey('home-pin-status-${cow.id}'));
      final position = cow.latestPosition;
      final animates =
          position != null &&
          position.isUsable &&
          (cow.id == store.dashboard!.cows.first.id ||
              position.isStaleAt(DateTime.now()));
      expect(status, animates ? findsOneWidget : findsNothing);
    }
    expect(find.byKey(const ValueKey('activity-sheet-handle')), findsOneWidget);
    expect(find.textContaining('最終測位'), findsNothing);
    final elapsed = find.byKey(const ValueKey('home-fix-age'));
    expect(elapsed, findsOneWidget);
    expect(tester.widget<Text>(elapsed).data, matches(r'^\d+分前$'));
    expect(
      tester.getTopLeft(elapsed).dy,
      lessThan(tester.getTopLeft(find.text('こむぎ')).dy),
    );
    final card = tester.getRect(find.byKey(const ValueKey('report-front')));
    final tabs = tester.getRect(find.byKey(const ValueKey('app-navigation')));
    expect(tabs.top - card.bottom, inInclusiveRange(7, 10));
    expect(
      tester.getSize(find.byKey(const ValueKey('report-front'))).height,
      lessThan(112),
    );
    final tag = find.text(store.dashboard!.cows.first.number!);
    expect(
      tester.getTopLeft(tag).dx,
      greaterThan(tester.getTopRight(find.text('こむぎ')).dx),
    );
    expect(find.text('時間帯別'), findsNothing);
    // The cover loads today's data once for its optional activity note.
    expect(store.requested, [store.dashboard!.cows.first.id]);
    expect(find.byKey(const ValueKey('home-daily-note')), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('activity-sheet-handle')),
      const Offset(0, -405),
    );
    await _finishHomeTransitions(tester);
    expect(
      find
          .descendant(
            of: find.byKey(const ValueKey('sheet-activity')),
            matching: find.text('25%'),
          )
          .hitTestable(),
      findsOneWidget,
    );
    expect(find.text('判定の理由'), findsOneWidget);
    final cow = store.dashboard!.cows.first;
    String percent(double ratio) =>
        (ratio * 100).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    final usual = percent(cow.activityComparison!.ratio);
    final recent = percent(cow.activityRatio!);
    expect(
      find.text('普段、この時間帯の活動率は$usual%ですが、直近2時間は$recent%でした。'),
      findsOneWidget,
    );
    expect(find.text('今日の活動率'), findsOneWidget);
    expect(find.text('今日の移動距離'), findsOneWidget);
    final distance = find.byKey(const ValueKey('sheet-distance'));
    final battery = find.byKey(const ValueKey('sheet-battery'));
    expect(distance, findsOneWidget);
    expect(battery, findsOneWidget);
    expect(
      tester.getTopLeft(battery).dy,
      greaterThan(tester.getCenter(find.text('時間帯別')).dy),
    );
    final activity = find.byKey(const ValueKey('sheet-activity'));
    expect(
      tester.getCenter(distance).dx,
      greaterThan(tester.getCenter(activity).dx),
    );
    expect(
      tester.getCenter(distance).dy,
      closeTo(tester.getCenter(activity).dy, 1),
    );

    expect(store.requested.toSet(), {store.dashboard!.cows.first.id});
    expect(store.requested.length, 1);
    final bar = find.byKey(const ValueKey('activity-hour-0'));
    await tester.ensureVisible(bar);
    await _finishHomeTransitions(tester);
    await tester.tap(bar.hitTestable());
    await _finishHomeTransitions(tester);
    expect(find.text('0時台　活動率 25%'), findsOneWidget);
    expect(find.text('平均'), findsNothing);
  });

  testWidgets('Home keeps every camera edge inside the pasture window', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ActivityStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);
    final home = find.byKey(const ValueKey('home-map'));
    final map = tester.widget<FlutterMap>(home);
    final controller = map.mapController!;
    final window = (map.options.cameraConstraint as ContainCamera).bounds;
    void expectInside() {
      final camera = controller.camera;
      final corners = [
        camera.screenOffsetToLatLng(Offset.zero),
        camera.screenOffsetToLatLng(
          camera.nonRotatedSize.bottomRight(Offset.zero),
        ),
      ];
      for (final corner in corners) {
        expect(
          corner.latitude,
          inInclusiveRange(window.south - .000001, window.north + .000001),
        );
        expect(
          corner.longitude,
          inInclusiveRange(window.west - .000001, window.east + .000001),
        );
      }
    }

    expectInside();
    final cardTop = tester
        .getTopLeft(find.byKey(const ValueKey('report-front')))
        .dy;
    for (final point in FarmMap.boundary) {
      expect(
        controller.camera.latLngToScreenOffset(point).dy,
        lessThan(cardTop - 8),
      );
    }
    for (final corner in [window.northWest, window.southEast]) {
      controller.move(corner, 19);
      expectInside();
      controller.move(corner, 1);
      expectInside();
    }
    tester.view.physicalSize = const Size(874, 402);
    await _finishHomeTransitions(tester);
    expectInside();
  });

  testWidgets('Home replays only the selected cow and can skip or close', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = _ActivityStore(withRoute: true);
    addTearDown(store.dispose);
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);
    final routeButton = find.byKey(const ValueKey('home-show-route'));
    final homeMap = tester.element(find.byKey(const ValueKey('home-map')));
    final paper = find.byKey(const ValueKey('activity-sheet-handle'));
    final routeMarker = find.byKey(const ValueKey('home-route-marker'));
    final otherPin = find.byKey(
      ValueKey('home-pin-${store.dashboard!.cows[1].id}'),
    );
    expect(otherPin, findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('activity-sheet-handle')),
      const Offset(0, -405),
    );
    await _finishHomeTransitions(tester);
    await tester.pump();
    expect(
      tester.getTopLeft(routeButton).dy,
      greaterThan(
        tester.getBottomLeft(find.byKey(const ValueKey('sheet-battery'))).dy,
      ),
    );
    final paperTop = tester.getTopLeft(paper).dy;
    await tester.tap(routeButton.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getTopLeft(paper).dy, greaterThan(paperTop));
    expect(routeMarker, findsNothing);
    expect(otherPin, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(
      tester.element(find.byKey(const ValueKey('home-map'))),
      same(homeMap),
    );
    expect(paper, findsNothing);
    expect(otherPin, findsNothing);
    expect(routeMarker, findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('累計 0 m'), findsOneWidget);

    final routes = find.byType(PolylineLayer);
    expect(tester.widget<PolylineLayer>(routes).polylines, isEmpty);

    await tester.pump(const Duration(seconds: 2));
    final partial = tester.widget<PolylineLayer>(routes).polylines.single;
    expect(find.text('累計 0 m'), findsNothing);
    final skip = find.text('スキップ');
    expect(skip, findsOneWidget);
    await tester.tap(skip);
    await tester.pump();
    final full = tester.widget<PolylineLayer>(routes).polylines.single;
    expect(full.points.first, partial.points.first);
    expect(
      full.points.last.longitude,
      greaterThan(partial.points.last.longitude),
    );
    expect(skip, findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'経路時刻 00:\d{2}、累計距離')),
      findsOneWidget,
    );
    expect(find.textContaining('累計 '), findsOneWidget);

    final close = find.text('全頭に戻る');
    await tester.tap(close);
    await _finishHomeTransitions(tester);
    expect(otherPin, findsOneWidget);
    expect(routes, findsNothing);
    expect(find.textContaining('累計 '), findsNothing);
    expect(tester.getTopLeft(paper).dy, closeTo(paperTop, .01));

    await tester.tap(routeButton.hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 4900));
    expect(skip, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 120));
    expect(skip, findsNothing);
    expect(
      tester.widget<PolylineLayer>(routes).polylines.single.points,
      full.points,
    );
  });

  for (final clustered in [false, true]) {
    testWidgets(
      clustered
          ? 'Map herd selection opens the herd paper and then a cow report'
          : 'Map marker turns to the cow report',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(402, 874);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final store = _ActivityStore();
        addTearDown(store.dispose);
        final dashboard = store.dashboard!;
        final firstCow = dashboard.cows.firstWhere(
          (cow) => cow.latestPosition?.isUsable == true,
        );
        final secondCow = Cow(
          id: 'nearby-cow',
          name: 'みるく',
          deviceId: null,
          status: CowStatus.normal,
          reason: '',
          latestPosition: clustered
              ? firstCow.latestPosition
              : dashboard.cows[1].latestPosition,
        );
        store.dashboard = Dashboard(
          generatedAt: dashboard.generatedAt,
          cows: [firstCow, secondCow],
        );
        await tester.pumpWidget(CowlogApp(store: store));
        await _finishHomeTransitions(tester);

        final marker = find.byKey(
          clustered
              ? ValueKey('home-herd-${firstCow.id}')
              : ValueKey('home-pin-${secondCow.id}'),
        );
        await tester.tap(marker.hitTestable());
        if (clustered) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.text('この群れ · 2頭'), findsOneWidget);
          await tester.tap(
            find.widgetWithText(ActionChip, secondCow.displayName),
          );
        }
        if (!clustered) {
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          final front = find.byKey(const ValueKey('report-front'));
          expect(
            find.descendant(
              of: front,
              matching: find.text(firstCow.displayName),
            ),
            findsOneWidget,
          );
          expect(find.text(secondCow.displayName), findsOneWidget);
        }
        await _finishHomeTransitions(tester);
        await _finishHomeTransitions(tester);
        expect(find.byType(DetailScreen), findsNothing);
        final name = find.descendant(
          of: find.byKey(const ValueKey('report-front')),
          matching: find.text(secondCow.displayName),
        );
        expect(name, findsOneWidget);
        expect(find.text(firstCow.displayName), findsNothing);

        await tester.tap(name);
        await tester.pumpAndSettle();
        final detail = tester.widget<DetailScreen>(find.byType(DetailScreen));
        expect(detail.cow.id, secondCow.id);
        await tester.pageBack();
        await _finishHomeTransitions(tester);
        expect(find.byKey(const ValueKey('home-map')), findsOneWidget);
        expect(find.text('この群れ · 2頭'), findsNothing);
      },
    );
  }

  testWidgets('A cow without GPS remains available in the priority list', (
    tester,
  ) async {
    final store = _ActivityStore();
    addTearDown(store.dispose);
    final dashboard = store.dashboard!;
    const missing = Cow(
      id: 'no-position',
      name: '0099',
      deviceId: 'unreported',
      status: CowStatus.check,
      reason: '',
      profile: CowProfile(
        herdNumber: '0099',
        breed: '',
        birthDate: '',
        individualNumber: '0000000099',
      ),
    );
    store.dashboard = Dashboard(
      generatedAt: dashboard.generatedAt,
      cows: [
        ...dashboard.cows.where((cow) => cow.latestPosition?.isUsable == true),
        missing,
      ],
    );
    await tester.pumpWidget(CowlogApp(store: store));
    await _finishHomeTransitions(tester);

    expect(find.byKey(const ValueKey('home-pin-no-position')), findsNothing);
    await tester.tap(find.text('個別確認'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), missing.displayNumber);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(CowCard, missing.displayNumber), findsOneWidget);
    await tester.enterText(find.byType(TextField), '0000000099');
    await tester.pumpAndSettle();

    final card = find.widgetWithText(CowCard, missing.displayNumber);
    expect(card.hitTestable(), findsOneWidget);
    await tester.tap(card);
    await tester.pumpAndSettle();
    final detail = tester.widget<DetailScreen>(find.byType(DetailScreen));
    expect(detail.cow.id, missing.id);
  });

  testWidgets('Map home opens activity with reduced motion', (tester) async {
    final store = _ActivityStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: RootScreen(store: store),
      ),
    );
    final status = find.byWidgetPredicate(
      (widget) => widget.key.toString().contains('home-pin-status-'),
    );
    expect(status, findsNothing);
    await tester.tap(find.byKey(const ValueKey('activity-sheet-handle')));
    await tester.pumpAndSettle();
    expect(
      find
          .descendant(
            of: find.byKey(const ValueKey('sheet-activity')),
            matching: find.text('25%'),
          )
          .hitTestable(),
      findsOneWidget,
    );
  });
}

class _ActivityStore extends AppStore {
  final requested = <String>[];
  final bool withRoute;

  _ActivityStore({this.withRoute = false}) {
    final demo = DemoData.dashboard();
    // Keep marker coverage independent of the demo playback time and clustering.
    const pinLocations = [
      (33.49942, 132.67398),
      (33.50240, 132.67257),
      (33.50269, 132.67356),
      (33.50016, 132.67182),
      (33.50088, 132.67620),
      (33.49708, 132.67270),
      (33.49816, 132.67293),
      (33.49865, 132.67505),
    ];
    dashboard = Dashboard(
      generatedAt: demo.generatedAt,
      cows: [
        for (final (index, cow) in demo.cows.indexed)
          Cow(
            id: cow.id,
            name: cow.name,
            number: cow.number,
            style: cow.style,
            deviceId: cow.deviceId,
            status: cow.status,
            reason: cow.reason,
            latestMeasuredAt: cow.latestMeasuredAt,
            batteryPercent: cow.batteryPercent,
            activityRatio: cow.activityRatio,
            activityComparison: cow.activityComparison,
            latestPosition: switch (cow.latestPosition) {
              final fix? => CowPosition(
                latitude: pinLocations[index].$1,
                longitude: pinLocations[index].$2,
                measuredAt: fix.measuredAt,
                accuracyM: fix.accuracyM,
              ),
              null => null,
            },
          ),
      ],
    );
  }

  @override
  Future<CowHistory> history(
    String cowId,
    DateTime date, {
    bool force = false,
    bool retainRaw = true,
  }) async {
    if (date == farmToday()) requested.add(cowId);
    final end = DateTime.utc(
      date.year,
      date.month,
      date.day + 1,
    ).subtract(const Duration(hours: 9));
    final start = end.subtract(const Duration(days: 1));
    final elapsed = DateTime.now().difference(start);
    const sampleWindow = Duration(minutes: 15);
    final routeTime = elapsed < sampleWindow ? elapsed : sampleWindow;
    return CowHistory(
      cowId: cowId,
      date: FarmDate.format(date),
      measurements: [
        if (withRoute)
          for (var i = 0; i < 3; i++)
            Measurement(
              measuredAt: start.add(routeTime * (i / 3)),
              latitude: 33.4994 + i * .0001,
              gpsAccuracyM: 8,
              longitude: 132.6740 + i * .0002,
              activitySeconds: 0,
              coverageSeconds: 0,
              intervalSeconds: 0,
            ),
        Measurement(
          measuredAt: end,
          activitySeconds: cowId == dashboard!.cows.first.id ? 21600 : 64800,
          coverageSeconds: 86400,
          intervalSeconds: 86400,
        ),
      ],
    );
  }
}
