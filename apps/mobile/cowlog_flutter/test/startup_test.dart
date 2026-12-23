import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cowlog_flutter/screens/startup_screen.dart';

void main() {
  testWidgets('Startup plays the walk and wave before releasing the app', (
    tester,
  ) async {
    const cow = AssetImage('assets/images/startup_cow.png');
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);
    await tester.runAsync(() => precacheImage(cow, context));
    await tester.pumpWidget(
      const MaterialApp(home: StartupScreen(child: Text('app-ready'))),
    );
    await tester.pump();
    expect(find.bySemanticsLabel('読み込み中'), findsOneWidget);
    expect(find.text('app-ready').hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 1160));
    expect(find.bySemanticsLabel('読み込み中'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.bySemanticsLabel('読み込み中'), findsNothing);
    expect(find.text('app-ready').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(find.bySemanticsLabel('読み込み中'), findsNothing);
  });
  testWidgets('Slow authentication keeps walking until the data is ready', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    final context = tester.element(find.byType(SizedBox).last);
    await tester.runAsync(
      () => precacheImage(
        const AssetImage('assets/images/startup_cow.png'),
        context,
      ),
    );
    Widget app(bool ready) => MaterialApp(
      home: StartupScreen(ready: ready, child: const Text('loaded')),
    );
    await tester.pumpWidget(app(false));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(find.bySemanticsLabel('読み込み中'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('loaded'), findsNothing);
    await tester.pumpWidget(app(true));
    await tester.pump(const Duration(milliseconds: 980));
    final element = tester.element(find.text('loaded'));
    expect(find.text('loaded').hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.element(find.text('loaded')), same(element));
    expect(find.text('loaded').hitTestable(), findsOneWidget);
  });

  testWidgets('Reduced motion waits for the same readiness signal', (
    tester,
  ) async {
    Widget app(bool ready) => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: StartupScreen(ready: ready, child: const Text('ready')),
      ),
    );
    await tester.pumpWidget(app(false));
    expect(find.text('ready'), findsNothing);
    await tester.pumpWidget(app(true));
    expect(find.text('ready').hitTestable(), findsOneWidget);
  });
  testWidgets('Reduced motion bypasses the long startup transition', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: StartupScreen(child: Text('app-ready')),
        ),
      ),
    );
    expect(find.bySemanticsLabel('読み込み中'), findsNothing);
    expect(find.text('app-ready').hitTestable(), findsOneWidget);
  });
}
