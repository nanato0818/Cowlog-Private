import 'package:cowlog_flutter/activity_summary.dart';
import 'package:cowlog_flutter/app_theme.dart';
import 'package:cowlog_flutter/cow_profile_book.dart';
import 'package:cowlog_flutter/models.dart';
import 'package:cowlog_flutter/screens/dashboard_screen.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:cowlog_flutter/widgets/cow_activity_sheet.dart';
import 'package:flutter/cupertino.dart' show CupertinoDatePicker;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Cow profile edits and daily measurements survive reopening', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view
      ..physicalSize = const Size(430, 980)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cow = DemoData.dashboard().cows.first;
    final store = AppStore()
      ..demoMode = true
      ..dashboard = Dashboard(generatedAt: DateTime.now(), cows: [cow]);
    addTearDown(store.dispose);
    await tester.pumpWidget(MaterialApp(home: DashboardScreen(store: store)));
    await tester.tap(find.byType(CowCard));
    await tester.pumpAndSettle();

    expect(find.byTooltip('更新'), findsNothing);
    expect(find.widgetWithText(AppBar, '活動履歴'), findsNothing);
    final report = find.byType(DatedCowActivityReport);
    expect(tester.widget<DatedCowActivityReport>(report).today, isTrue);
    expect(
      find.descendant(of: report, matching: find.text('首輪の電池')),
      findsNothing,
    );
    final today = farmToday();
    final previous = DateUtils.addDaysToDate(today, -1);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '翌日'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('前日'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final stampedDate = find.widgetWithText(
      TextButton,
      '${previous.month}月${previous.day}日',
    );
    Color? stampColor() => tester
        .widget<TextButton>(stampedDate)
        .style
        ?.backgroundColor
        ?.resolve({});
    expect(stampColor(), isNot(AppColors.surfaceHigh));
    await tester.pumpAndSettle();
    expect(stampColor(), AppColors.surfaceHigh);
    final previousReport = tester.widget<DatedCowActivityReport>(report);
    expect(previousReport.today, isFalse);
    expect(farmToday(previousReport.lastFix), previous);
    expect(
      find.descendant(of: report, matching: find.text(cow.displayName)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: report, matching: find.byType(CowStatusSticker)),
      findsNothing,
    );

    await tester.tap(find.text('翌日'));
    await tester.pumpAndSettle();
    expect(tester.widget<DatedCowActivityReport>(report).today, isTrue);

    final older = DateUtils.addDaysToDate(today, -4);
    await tester.tap(find.text('${today.month}月${today.day}日'));
    await tester.pumpAndSettle();
    if (older.month != today.month) {
      await tester.tap(find.text('${today.year}年${today.month}月'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('${older.year}年${older.month}月'));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.textContaining('${older.month}月${older.day}日（'));
    await tester.pumpAndSettle();
    expect(find.text('${older.month}月${older.day}日'), findsOneWidget);
    expect(
      farmToday(tester.widget<DatedCowActivityReport>(report).lastFix),
      older,
    );

    final averageButton = find.descendant(
      of: find.byType(AppBar),
      matching: find.text('これまでの平均'),
    );
    await tester.tap(averageButton);
    await tester.pumpAndSettle();
    expect(find.text('平均活動率'), findsOneWidget);
    expect(find.text('平均移動距離'), findsOneWidget);
    expect(find.text('時間帯別の平均'), findsOneWidget);
    expect(find.text('30日分'), findsOneWidget);
    await tester.tap(find.byTooltip('閉じる'));
    await tester.pumpAndSettle();
    expect(find.text('${older.month}月${older.day}日'), findsOneWidget);

    await tester.tap(find.text('個体情報'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('牛の写真を変更'));
    await tester.pumpAndSettle();
    expect(find.text('写真を撮る'), findsOneWidget);
    expect(find.text('ライブラリから選ぶ'), findsOneWidget);
    Navigator.pop(tester.element(find.text('写真を撮る')));
    await tester.pumpAndSettle();
    final profileName = find.text(cow.displayName).first;
    expect(find.widgetWithText(AppBar, cow.displayName), findsNothing);
    expect(
      tester.getTopLeft(profileName).dy,
      greaterThan(tester.getBottomLeft(find.text('個体情報')).dy),
    );
    await tester.tap(find.text('編集'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, '名前'), 'こむぎ試作');
    Future<void> select(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await select(find.widgetWithText(ListTile, '品種'));
    await select(find.widgetWithText(ListTile, '褐毛和種'));
    await select(find.widgetWithText(ListTile, '生年月日'));
    tester
        .widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker))
        .onDateTimeChanged(DateTime(2022, 4, 18));
    await select(find.text('決定'));
    await select(find.widgetWithText(ChoiceChip, '茶色'));
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('記録を追加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, '乳量'), '21.5');
    await tester.enterText(find.widgetWithText(TextFormField, '体重'), '510');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final row = find.widgetWithText(ListTile, FarmDate.format(farmToday()));
    await tester.ensureVisible(row);
    expect(find.text('21.5 L'), findsOneWidget);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, '乳量'), '22');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(CowCard, 'こむぎ試作'), findsOneWidget);
    final reloaded = CowProfileBook('demo');
    addTearDown(reloaded.dispose);
    await reloaded.load();
    final entry = reloaded.entry(cow.id);
    expect(entry.value(cow, CowProfileField.name), 'こむぎ試作');
    expect(entry.value(cow, CowProfileField.breed), '褐毛和種');
    expect(entry.value(cow, CowProfileField.birthDate), '2022-04-18');
    expect(entry.iconStyle, CowStyle.brown);
    expect(entry.records.single.values, {
      CowMetric.milk: 22,
      CowMetric.weight: 510,
    });
  });
}
