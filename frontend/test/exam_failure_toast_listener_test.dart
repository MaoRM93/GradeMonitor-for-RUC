import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/exam_schedule_service.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/widgets/exam_failure_toast_listener.dart';
import 'package:grademonitor/widgets/toast_host.dart';

import 'support/test_storage_isolation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('exam_failure_toast_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    ExamScheduleService.instance.resetForTest();
    FeatureGateService.instance.states.value = <String, bool>{};
  });

  tearDown(() {
    ExamScheduleService.instance.resetForTest();
    FeatureGateService.instance.states.value = <String, bool>{};
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  testWidgets('用户未打开课表时，应用级监听仍只提示一次失败原因', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: toastNavigatorKey,
        home: const ExamFailureToastListener(
          child: Scaffold(body: Text('首页')),
        ),
      ),
    );
    await tester.pump();

    ExamScheduleService.instance.failureNotice.value = const ExamFailureNotice(
      seq: 1,
      message: '考试日程获取失败：请求超时',
    );
    await tester.pump();
    expect(find.text('考试日程获取失败：请求超时'), findsOneWidget);

    // 同一 seq 不应重复提示
    ExamScheduleService.instance.failureNotice.value = const ExamFailureNotice(
      seq: 1,
      message: '考试日程获取失败：请求超时',
    );
    await tester.pump();
    expect(find.text('考试日程获取失败：请求超时'), findsOneWidget);

    // 等待 Toast 自动消失，避免残留计时器
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('检测 Flag 关闭时不弹出失败提示', (tester) async {
    FeatureGateService.instance.states.value = <String, bool>{
      FeatureGateService.flag1119ExamScheduleDetect: false,
    };
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: toastNavigatorKey,
        home: const ExamFailureToastListener(
          child: Scaffold(body: Text('首页')),
        ),
      ),
    );
    await tester.pump();

    ExamScheduleService.instance.failureNotice.value = const ExamFailureNotice(
      seq: 1,
      message: '考试日程获取失败：请求超时',
    );
    await tester.pump();
    expect(find.text('考试日程获取失败：请求超时'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

