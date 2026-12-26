import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/exam_schedule_service.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/timetable_provider.dart';
import 'package:grademonitor/views/timetable/timetable.dart';
import 'package:path/path.dart' as p;

import 'support/test_storage_isolation.dart';

Map<String, dynamic> _batchResponse() => {
      'errorCode': 'success',
      'data': {
        'items': [
          {
            'id': 'final-1',
            'jczy013id': '2026-2027-1',
            'kslb_name': '期末',
            'ksmc_name': '期末考试',
          },
        ],
      },
    };

Map<String, dynamic> _scheduleResponse(List<Map<String, dynamic>> records) => {
      'errorCode': 'success',
      'data': [
        {
          'sjjdcode': '14-1',
          'sjjdname': '第十四周上午',
          'xq3': records,
        },
      ],
    };

TimetableSnapshot _snapshot() => TimetableSnapshot(
      semesterId: '2026-2027-1',
      semesterName: '2026-2027-1',
      courses: const <TimetableCourse>[],
      fetchedAt: wallDateTime(2026, 9, 7, 7, 30),
      confirmedEmpty: true,
      weekStartDate: wallDateTime(2026, 9, 7, 0, 0),
      teachingWeekCount: 16,
    );

Future<void> _seedExamData(String account) async {
  final svc = ExamScheduleService.instance;
  svc.resetForTest();
  CacheStorage.setActiveAccount(account);
  svc.testFlagChecker = (_) => true;
  svc.testNotifier = (title, body) async {};
  svc.testTransport = ExamFetchTransport((url, body, session) async {
    if (url == ExamScheduleService.batchEndpoint) {
      return _batchResponse();
    }
    return _scheduleResponse([
      {
        'id': 'exam-1',
        'kcbh': 'MATH101',
        'kth': '01',
        'kc_name': '微积分CⅠ',
        'kskssj': '2026-12-09 08:00',
        'ksrq': '2026-12-09',
        'kcmc_name': '公学一楼202',
        'skls_name': '刘双',
        'ksccmc_name': '12月9日周三上午第1场',
        'jczy013id': '2026-2027-1',
      },
    ]);
  });
  final res = await svc.maybeAutoFetch(
    account: account,
    semesterId: '2026-2027-1',
    currentWeek: 14,
    nowWall: DateTime(2026, 12, 9, 9, 0),
  );
  if (res.status != ExamFetchStatus.ok) {
    throw StateError('seed exam failed: ${res.status}');
  }
  // 清内存保留磁盘缓存，模拟 UI 从本地缓存读取。
  svc.resetForTest();
}

Widget _wrapSection(TimetableController controller) {
  const width = 1280.0;
  const height = 800.0;
  final media = MediaQueryData(
    size: const Size(width, height),
    devicePixelRatio: 1,
    padding: EdgeInsets.zero,
    textScaler: TextScaler.noScaling,
  );
  return ProviderScope(
    overrides: [
      timetableControllerProvider.overrideWith((ref) => controller),
    ],
    child: MaterialApp(
      theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
      home: MediaQuery(
        data: media,
        child: Scaffold(
          body: SizedBox(
            width: width,
            height: height,
            child: const TimetableSection(isFullscreen: true),
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('exam_schedule_ui_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    UiPrefsService.debugFilePath = p.join(tempDir.path, 'ui_prefs.json');
    await UiPrefsService.writePref('timetable_view_mode', 'week');
    await UiPrefsService.writePref('timetable_weekend_display', 'auto');
    await UiPrefsService.writeBoolPref('timetable_show_non_current', false);
    await UiPrefsService.writeBoolPref('timetable_show_lectures', true);
    FeatureGateService.instance.states.value = <String, bool>{};
  });

  tearDown(() {
    ExamScheduleService.instance.resetForTest();
    FeatureGateService.instance.states.value = <String, bool>{};
    UiPrefsService.debugFilePath = null;
    CacheStorage.setActiveAccount(null);
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<TimetableController> makeController(String account) async {
    final storage = TimetableStorage(rootDir: p.join(tempDir.path, 'timetable'));
    storage.saveEntry(
      account,
      '2026-2027-1',
      TimetableCacheEntry(
        snapshot: _snapshot(),
        baselineEstablished: true,
        baselineWasEmpty: true,
        lastRefreshAt: wallDateTime(2026, 9, 7, 7, 30),
      ),
    );
    final controller = TimetableController(
      storage: storage,
      clock: () => DateTime.utc(2026, 12, 9, 2, 0), // 北京时间周三 10:00（第 14 周）
    );
    await controller.initialize(account: account);
    return controller;
  }

  testWidgets('Flag-1120 实时控制考试显示，Flag-1119 独立；关闭显示不清空缓存', (tester) async {
    await _seedExamData('userA');
    final controller = await makeController('userA');
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1119ExamScheduleDetect: true,
      FeatureGateService.flag1120ExamScheduleDisplay: true,
    };

    await tester.pumpWidget(_wrapSection(controller));
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsWidgets);

    // 关闭显示 Flag：立即隐藏
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1119ExamScheduleDetect: true,
      FeatureGateService.flag1120ExamScheduleDisplay: false,
    };
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsNothing);

    // 关闭检测但开启显示：已有缓存继续显示
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1119ExamScheduleDetect: false,
      FeatureGateService.flag1120ExamScheduleDisplay: true,
    };
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsWidgets);

    // 再关闭显示并确认缓存仍在
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1119ExamScheduleDetect: false,
      FeatureGateService.flag1120ExamScheduleDisplay: false,
    };
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsNothing);
    expect(
      ExamScheduleService.instance
          .itemsForSemester('2026-2027-1', account: 'userA')
          .length,
      1,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });


  testWidgets('上学期登记的缓考按考试日期显示在下学期开学前两周', (tester) async {
    await _seedExamData('userA');
    final controller = await makeController('userA');
    final next = TimetableSnapshot(
      semesterId: '2026-2027-2',
      semesterName: '2026-2027-2',
      courses: const <TimetableCourse>[],
      fetchedAt: DateTime.utc(2026, 12, 1),
      weekStartDate: DateTime.utc(2026, 12, 21),
      teachingWeekCount: 16,
    );
    controller.storage.saveEntry('userA', next.semesterId, TimetableCacheEntry(
      snapshot: next, baselineEstablished: true, baselineWasEmpty: true,
      lastRefreshAt: next.fetchedAt,
    ));
    controller.selectExamDate(DateTime.utc(2026, 12, 9), '2026-2027-1');
    expect(controller.state.selectedSemesterId, next.semesterId);
    expect(controller.state.displayWeek, -2);
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1120ExamScheduleDisplay: true,
    };
    await tester.pumpWidget(_wrapSection(controller));
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('关闭讲座开关后，考试日程仍独立显示', (tester) async {
    await _seedExamData('userA');
    final controller = await makeController('userA');
    controller.toggleLectures();
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1119ExamScheduleDetect: true,
      FeatureGateService.flag1120ExamScheduleDisplay: true,
    };
    await tester.pumpWidget(_wrapSection(controller));
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('点击考试叠加卡片仅展示开始时间，不展示结束时间', (tester) async {
    await _seedExamData('userA');
    final controller = await makeController('userA');
    FeatureGateService.instance.states.value = {
      FeatureGateService.flag1119ExamScheduleDetect: true,
      FeatureGateService.flag1120ExamScheduleDisplay: true,
    };
    await tester.pumpWidget(_wrapSection(controller));
    await tester.pump();

    await tester.tap(find.text('微积分CⅠ').first);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(
        of: dialog,
        matching: find.textContaining('开始时间：2026-12-09 08:00'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('结束时间')),
      findsNothing,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('09:00')),
      findsNothing,
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('无结束时间的考试在日视图不展示箭头与占位结束时间', (tester) async {
    expect(ExamScheduleService.blockProductionNotifier, isTrue);
    final overlay = TimetableOverlayItem(
      id: 'exam-math',
      kind: 'exam',
      title: '微积分CⅠ',
      start: wallDateTime(2026, 12, 9, 8, 0),
      end: wallDateTime(2026, 12, 9, 8, 0),
      layoutMinutes: 60,
      hideEndTime: true,
      location: '公学一楼202',
      note: '教师：刘双',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 800,
            child: TimetableDayView(
              snapshot: _snapshot(),
              week: 14,
              nowWall: wallDateTime(2026, 12, 9, 10, 0),
              overlays: [overlay],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('微积分CⅠ'), findsOneWidget);
    expect(find.text('08:00'), findsOneWidget);
    expect(find.text('09:00'), findsNothing);
    expect(find.textContaining('结束'), findsNothing);
    expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);
  });
}
