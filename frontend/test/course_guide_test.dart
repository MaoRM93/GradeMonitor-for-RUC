import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/network/websocket_service.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/providers/monitor_provider.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/views/dashboard/dashboard_page.dart';
import 'package:grademonitor/views/progress/progress_page.dart';
import 'package:grademonitor/widgets/course_guide_dialog.dart';

class _SilentWs extends WebSocketService {
  @override
  void connect() {}
}

class _FakeMonitor extends MonitorNotifier {
  _FakeMonitor() : super(ApiClient()) {
    state = const MonitorStatus(totalQueries: 10);
  }
  @override
  Future<void> fetchStatus() async {}
}

class _FakeRank extends RankNotifier {
  _FakeRank() : super(ApiClient()) {
    state = const AsyncValue.data(
      RankData(pjxfjd: '3.75', bjpm: '5', pm: '18', countnum: '40'),
    );
  }
  @override
  Future<void> fetchRank() async {}
}

class _FakeGrades extends GradesNotifier {
  _FakeGrades() : super(ApiClient()) {
    state = const AsyncValue.data([]);
  }
  @override
  Future<void> fetchGrades() async {}
}

class _FakeSettings extends SettingsNotifier {
  _FakeSettings() : super(ApiClient()) {
    state = const AppSettings(username: '2024200000');
  }
  @override
  Future<void> fetchSettings() async {}
}

class _StubAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.contains('latest-change')) {
      return ResponseBody.fromString(
        jsonEncode({'change': null}),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString('{}', 404);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('gm_course_guide_test_');
    UiPrefsService.debugFilePath = '${tempDir.path}/ui_prefs.json';
  });

  tearDownAll(() {
    UiPrefsService.debugFilePath = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  tearDown(() {
    FeatureGateService.instance.applyLocal({
      FeatureGateService.flag1005DashboardCourseGuide: true,
      FeatureGateService.flag1102ProgressCourseGuide: true,
      FeatureGateService.flag1024Curriculum: true,
    });
  });

  testWidgets('选课指南弹窗严格仅展示指定文案，点击链接触发对应 URL，点“好”关闭', (tester) async {
    final launched = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Center(
            child: CourseGuideButton(
              urlLauncher: (url) async {
                launched.add(url);
                return true;
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('选课指南'));
    await tester.pumpAndSettle();

    final dialogFinder = find.byType(Dialog);
    expect(dialogFinder, findsOneWidget);

    final dialogTexts = tester
        .widgetList<Text>(
          find.descendant(of: dialogFinder, matching: find.byType(Text)),
        )
        .map((t) => t.data)
        .toList();
    expect(dialogTexts, <String>[
      '查看选课指南',
      '共享文档副本',
      'RUCourse 内网',
      'RUCourse 校外',
      '选课指南由其建立者独立运营，与本程序、本程序开发者无关。开发者不对这些内容作出任何质量承诺与责任承担。',
      '好',
    ]);

    await tester.tap(find.text('共享文档副本'));
    await tester.pump();
    await tester.tap(find.text('RUCourse 内网'));
    await tester.pump();
    await tester.tap(find.text('RUCourse 校外'));
    await tester.pump();

    expect(launched, [
      'https://mrm593-my.sharepoint.com/:x:/g/personal/admin_mrm593_onmicrosoft_com/cQqd1ERrnZVtT61jjehz7EQYEgUDY5DAO4yAESchzNpMzVZ9Kw',
      CourseGuideLinks.campusUrl,
      CourseGuideLinks.offCampusUrl,
    ]);

    await tester.tap(find.widgetWithText(FilledButton, '好'));
    await tester.pumpAndSettle();
    expect(dialogFinder, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('仪表板入口由 Flag-1005 独立控制，不受 Flag-1102 影响', (tester) async {
    final api = ApiClient();
    api.dio.httpClientAdapter = _StubAdapter();

    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          webSocketProvider.overrideWithValue(_SilentWs()),
          monitorProvider.overrideWith((_) => _FakeMonitor()),
          rankProvider.overrideWith((_) => _FakeRank()),
          gradesProvider.overrideWith((_) => _FakeGrades()),
          settingsProvider.overrideWith((_) => _FakeSettings()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const DashboardPage(),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('选课指南'), findsOneWidget);

    // 仅关闭进度页 Flag-1102：仪表板入口保持可见
    FeatureGateService.instance.applyLocal({
      FeatureGateService.flag1102ProgressCourseGuide: false,
    });
    await tester.pump();
    expect(find.text('选课指南'), findsOneWidget);

    // 关闭仪表板 Flag-1005：仪表板入口静默隐藏
    FeatureGateService.instance.applyLocal({
      FeatureGateService.flag1005DashboardCourseGuide: false,
    });
    await tester.pump();
    expect(find.text('选课指南'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('修读进度入口由 Flag-1102 独立控制，关闭首页 Flag-1005 后仍保留', (tester) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 模拟选课结束后关停首页入口，只保留进度页入口
    FeatureGateService.instance.applyLocal({
      FeatureGateService.flag1005DashboardCourseGuide: false,
      FeatureGateService.flag1102ProgressCourseGuide: true,
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gradesProvider.overrideWith((_) => _FakeGrades()),
          settingsProvider.overrideWith((_) => _FakeSettings()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const ProgressPage(),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('选课指南'), findsOneWidget);

    // 单独关闭进度页 Flag-1102：进度页入口静默隐藏
    FeatureGateService.instance.applyLocal({
      FeatureGateService.flag1102ProgressCourseGuide: false,
    });
    await tester.pump();
    expect(find.text('选课指南'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
