import 'dart:async';
import 'dart:convert';

import 'package:cowlog_flutter/services/member.dart';
import 'package:cowlog_flutter/state/app_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _SlowFarm extends Member {
  _SlowFarm() : super('test', '') {
    scope = 'test/user';
  }
  final dashboardResponse = Completer<http.Response>();
  final chartRequested = Completer<void>();
  final chart = Completer<Map<String, dynamic>>();
  int requests = 0;

  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) {
    requests++;
    return dashboardResponse.future;
  }

  @override
  Future<Map<String, dynamic>> api(
    String path, {
    Map<String, dynamic>? body,
    bool deleting = false,
  }) {
    chartRequested.complete();
    return chart.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Demo startup matches full histories across midnight and outages', () {
    for (final hour in [0, 2, 9, 16, 23]) {
      final now = DateTime.utc(2026, 12, 16, hour - 9, 1);
      final dashboard = DemoData.dashboard(asOf: now);
      for (final cow in dashboard.cows) {
        final records = [
          for (final day in [15, 16])
            ...DemoData.history(
              cowId: cow.id,
              date: DateTime(2026, 12, day),
              asOf: now,
            ).measurements,
        ];
        expect(cow.latestMeasuredAt, records.last.measuredAt);
        final fix = cow.id == 'demo-4'
            ? null
            : records.where((m) => m.hasUsableCoordinate).lastOrNull;
        expect(cow.latestPosition?.latitude, fix?.latitude);
        expect(cow.latestPosition?.longitude, fix?.longitude);
        expect(cow.latestPosition?.accuracyM, fix?.gpsAccuracyM);
        final window = records.where(
          (m) => m.measuredAt.isAfter(now.subtract(const Duration(hours: 2))),
        );
        final coverage = window.fold(0, (v, m) => v + m.coverageSeconds);
        final active = window.fold(0, (v, m) => v + m.activitySeconds);
        expect(
          cow.activityRatio,
          coverage == 0 || cow.id == 'demo-4' || cow.id == 'demo-5'
              ? null
              : active / coverage,
        );
      }
    }
  });
  test(
    'Fresh dashboard opens before slow profile sync, without a second fetch',
    () async {
      SharedPreferences.setMockInitialValues({});
      final farm = _SlowFarm();
      addTearDown(farm.close);
      final store = AppStore(httpClient: farm)..demoMode = false;
      String? visible;
      final loading = store.initialize(
        onDashboardReady: () {
          visible = store.dashboard?.cows.single.id;
        },
      );
      await Future<void>.delayed(Duration.zero);
      expect(visible, isNull);
      farm.dashboardResponse.complete(
        http.Response(
          jsonEncode({
            'generated_at': '2026-12-15T10:00:00Z',
            'cows': [
              {
                'id': 'test',
                'name': 'cow',
                'number': '0199',
                'status': 'normal',
                'profile_version': 2,
                'has_chart': true,
              },
            ],
          }),
          200,
        ),
      );
      await farm.chartRequested.future.timeout(const Duration(seconds: 3));
      expect(visible, 'test');
      expect(store.isLoading, isTrue);
      final repeated = store.refresh();
      farm.chart.complete({'version': 2, 'records': []});
      await Future.wait([loading, repeated]);
      expect(farm.requests, 1);
      expect(store.isLoading, isFalse);
      expect(store.errorMessage, isNull);
    },
  );
}
