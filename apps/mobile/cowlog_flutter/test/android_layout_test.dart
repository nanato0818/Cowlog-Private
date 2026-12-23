import 'package:cowlog_flutter/main.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final size in [
    const Size(320, 640),
    const Size(412, 880),
    const Size(740, 360),
  ]) {
    testWidgets('Android $size のタブと個体詳細', (tester) async {
      final view = tester.view;
      view.devicePixelRatio = 1;
      view.physicalSize = size;
      view.padding = const FakeViewPadding(top: 24, bottom: 24);
      tester.platformDispatcher.textScaleFactorTestValue = size.width == 320
          ? 1.4
          : 1.0;
      addTearDown(() {
        view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      SharedPreferences.setMockInitialValues({});
      final store = AppStore()..dashboard = DemoData.dashboard();
      await tester.pumpWidget(CowlogApp(store: store));
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull);
      }

      await settle();
      for (final tab in ['設定', '牧草状況', '個別確認']) {
        await tester.tap(find.text(tab).hitTestable().first);
        await settle();
      }
      await Scrollable.ensureVisible(
        tester.element(find.text('こむぎ').first),
        alignment: .28,
      );
      await settle();
      await tester.tap(find.text('こむぎ').hitTestable().first);
      await settle();
      await tester.tap(find.text('個体情報').hitTestable().first);
      await settle();
      await tester.pumpWidget(const SizedBox());
      await settle();
    });
  }
}
