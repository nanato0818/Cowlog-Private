import 'package:cowlog_flutter/farm_map.dart';
import 'package:cowlog_flutter/screens/pasture_screen.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('牧草の期間とリセット時刻は端末に保存し、実データとデモを分ける', () async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime.utc(2026, 12, 11, 5, 30);
    final demo = AppStore(clock: () => now)..demoMode = true;
    final live = AppStore()..demoMode = false;
    expect(demo.pastureDays, 0);
    await live.setPastureDays(30);
    await demo.setPastureDays(7);
    await demo.resetPasture();
    final reopened = AppStore()..demoMode = true;
    await reopened.initialize();
    expect(reopened.pastureDays, 7);
    expect(reopened.pastureResetAt, now);
    expect(live.pastureDays, 30);
    expect(live.pastureResetAt, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((key) => key.endsWith('.reset')), [
      'cowlog.pasture.demo.reset',
    ]);
  });

  testWidgets('pasture map limits panning and zooming out on a phone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = AppStore();
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PastureScreen(store: store, active: true)),
      ),
    );
    final controller = tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!;
    controller.move(FarmMap.cameraWindow.northEast, 3);
    await tester.pump();
    final camera = controller.camera;
    final northwest = camera.screenOffsetToLatLng(Offset.zero);
    final southeast = camera.screenOffsetToLatLng(
      camera.nonRotatedSize.bottomRight(Offset.zero),
    );
    final window = FarmMap.cameraWindow;
    expect(northwest.latitude, lessThanOrEqualTo(window.north + .000001));
    expect(southeast.longitude, lessThanOrEqualTo(window.east + .000001));
    expect(southeast.latitude, greaterThanOrEqualTo(window.south - .000001));
    expect(northwest.longitude, greaterThanOrEqualTo(window.west - .000001));
  });

  testWidgets('switching pasture overlays preserves camera and selection', (
    tester,
  ) async {
    final store = AppStore()..dashboard = DemoData.dashboard();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PastureScreen(store: store, active: true)),
      ),
    );
    await tester.pump();
    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    final point = FarmMap.areas.last.labelPosition;
    map.options.onTap!(TapPosition(Offset.zero, Offset.zero), point);
    await tester.pump();
    expect(find.textContaining('区画5'), findsOneWidget);
    final context = tester.element(find.byType(PolygonLayer));
    final camera = MapCamera.of(context);
    await tester.tap(find.text('足あと'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('区画5'), findsOneWidget);
    expect(MapCamera.of(context).center, camera.center);
    expect(MapCamera.of(context).zoom, camera.zoom);
  });
}
