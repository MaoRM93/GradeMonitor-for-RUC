import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/local_backend.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_service.dart';
import 'package:grademonitor/backend/service/activities/activity_transport.dart';
import 'package:grademonitor/backend/service/new_background_scheduler.dart';
import 'package:grademonitor/backend/service/planning/in_progress_service.dart';
import 'package:grademonitor/backend/service/planning/planning_snapshot.dart';
import 'package:grademonitor/backend/service/planning/planning_store.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/backend/storage/notification_center.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/providers/activities_provider.dart';
import 'package:grademonitor/providers/planning_provider.dart';
import 'package:grademonitor/providers/timetable_provider.dart';
import 'package:grademonitor/views/activities/activities_page.dart';
import 'package:grademonitor/views/activities/activity_detail_page.dart';
import 'package:grademonitor/views/progress/progress_core.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_audit_reg_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    NotificationCenter.debugFilePath = null;
    NewMonitorScheduler.instance.resetForTest();
  });

  tearDown(() async {
    await NewMonitorScheduler.instance.stop();
    NewMonitorScheduler.instance.clearRunner();
    NewMonitorScheduler.instance.resetForTest();
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('NewMonitorScheduler.start 不阻塞调用方，且 Flag-1111 不触发后台轮询', () async {
    expect(NewMonitorScheduler.taskGates, isNot(contains('Flag-1111')));
    expect(NewMonitorScheduler.taskGates, containsAll(<String>['Flag-1104', 'Flag-1107']));

    var runs = 0;
    NewMonitorScheduler.instance.setRunner(
      () async {
        runs++;
        return const Duration(hours: 2);
      },
      eligibility: () => true,
    );

    // 必须在毫秒级返回，绝不 await 无限循环导致启动/登录死锁。
    await NewMonitorScheduler.instance.start().timeout(const Duration(seconds: 2));
    expect(NewMonitorScheduler.instance.isRunning, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(runs, greaterThanOrEqualTo(1));
    await NewMonitorScheduler.instance.stop();
    expect(NewMonitorScheduler.instance.isRunning, isFalse);
  });

  test('CustomScheduleItem 反复保存加载不产生 +8 小时漂移，且 ICS UID 无闭包插值错误', () {
    final start = wallDateTime(2026, 12, 17, 9, 30);
    final end = wallDateTime(2026, 12, 17, 11, 0);
    var item = CustomScheduleItem(
      id: 'custom-1',
      title: '组会',
      start: start,
      end: end,
      location: '明德楼',
    );
    // 连续序列化/反序列化 3 轮，时间必须保持 09:30–11:00。
    for (var i = 0; i < 3; i++) {
      item = CustomScheduleItem.fromJson(item.toJson());
    }
    expect(item.start.hour, 9);
    expect(item.start.minute, 30);
    expect(item.end.hour, 11);
    expect(item.end.minute, 0);

    final snap = TimetableSnapshot(
      semesterId: '2026-2027-1',
      semesterName: '2026-2027-1',
      weekStartDate: wallDateTime(2026, 9, 7, 0, 0),
      teachingWeekCount: 16,
      courses: const <TimetableCourse>[],
      fetchedAt: wallDateTime(2026, 12, 17, 9, 0),
    );
    final ics = const TimetableIcsExporter(accountHash: 'acct1').export(
      snap,
      customItems: <CustomScheduleItem>[item],
      now: DateTime.utc(2026, 12, 17, 1, 0),
    );
    expect(ics, contains('UID:custom-acct1-custom-1@grademonitor'));
    expect(ics, isNot(contains('Closure:')));
  });

  test('TimetableController.refresh 在无缓存学期时不死锁，并能完成刷新', () async {
    final storage = TimetableStorage(rootDir: tempDir.path);
    final repo = TimetableRepository.fromFetch((path, body, session) async {
      if (path == pathFindSemesterList) {
        return <String, dynamic>{
          'errorCode': 'success',
          'data': [
            {'id': '2026-2027-1', 'name': '2026-2027学年第一学期'},
          ],
        };
      }
      if (path == pathSearchPlanList) {
        return <String, dynamic>{
          'errorCode': 'success',
          'data': [
            {'id': 'plan-1', 'name': '默认方案'},
          ],
        };
      }
      if (path == pathFindWeekCalendar) {
        return <String, dynamic>{
          'errorCode': 'success',
          'data': {
            'jxzllist': [
              {'zc': 1, 'xq': 1, 'rq': '2026-09-07'},
            ],
          },
        };
      }
      if (path == pathSearchOneXskbList) {
        return <String, dynamic>{
          'errorCode': 'success',
          'data': [
            {
              'pkgl004id': 'pk-1',
              'kkgl004id': 'CS101',
              'kc_name': '算法分析',
              'teachernames': '王老师',
              'pkzcmx': '1-16',
              'pksjmx': '1-2',
              'xq': '1',
              'djkssj': '08:00',
              'djjssj': '09:40',
            },
          ],
        };
      }
      return <String, dynamic>{'errorCode': 'success', 'data': <dynamic>[]};
    });

    final controller = TimetableController(
      storage: storage,
      repository: repo,
      clock: () => DateTime.utc(2026, 10, 1, 2, 0),
    );
    addTearDown(controller.dispose);
    await controller.initialize(account: '20240001');
    expect(controller.state.selectedSemesterId, isNull);
    await controller.refresh().timeout(const Duration(seconds: 3));
    expect(controller.state.refreshing, isFalse);
    expect(controller.state.selectedSemesterId, '2026-2027-1');
    expect(controller.state.snapshot?.courses, hasLength(1));
    expect(controller.state.snapshot?.courses.first.kcName, '算法分析');
  });

  test('parseWeeks 按逗号分段解析单双周，不互相抵消', () {
    expect(parseWeeks('1-8单周,10-16双周'), equals(<int>{1, 3, 5, 7, 10, 12, 14, 16}));
    expect(parseWeeks('1-4周,5-9单周'), equals(<int>{1, 2, 3, 4, 5, 7, 9}));
  });

  test('InProgressService 支持进度模块拆分、取消自动匹配关联与从课表导入', () {
    const major = PlanMajor(
      name: '计算机科学与技术',
      total: 10,
      modules: <PlanModule>[
        PlanModule(
          name: '思想政治理论课',
          credits: 8,
          items: <PlanItem>[PlanItem(name: '思想政治理论', credits: 8)],
        ),
        PlanModule(
          name: '专业教育',
          credits: 4,
          items: <PlanItem>[PlanItem(name: '专业核心课', credits: 4)],
        ),
      ],
    );
    final options = requirementOptions(major);
    expect(options.any((o) => o.item == '形势与政策'), isTrue);
    expect(options.firstWhere((o) => o.item == '思想政治理论').credits, 6);

    final matched = InProgressService.addCourse(
      PlanningOverlay(),
      const InProgressCourse(kth: 'c1', name: '专业核心课', credit: 3),
      major: major,
    );
    expect(matched.byKth('c1')?.requirementId, '专业教育/专业核心课');
    // 选择“未关联”必须真正取消关联，不回弹到自动匹配。
    final unlinked = InProgressService.link(matched, 'c1', null, major: major);
    expect(unlinked.byKth('c1')?.requirementId, isNull);

    final container = ProviderContainer(
      overrides: [planningStorageDirectoryProvider.overrideWithValue(tempDir.path)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(planningOverlayProvider.notifier);
    final snap = TimetableSnapshot(
      semesterId: '2026-2027-1',
      semesterName: '2026-2027-1',
      fetchedAt: wallDateTime(2026, 12, 17, 9, 0),
      courses: <TimetableCourse>[
        TimetableCourse(
          id: 't1',
          kkgl004id: 'CS101',
          kcName: '已出分课程',
          weekday: 1,
          startTime: wallDateTime(2026, 9, 7, 8, 0),
          endTime: wallDateTime(2026, 9, 7, 9, 40),
          credit: '3.0',
        ),
        TimetableCourse(
          id: 't2',
          kkgl004id: 'CS202',
          kcName: '操作系统',
          weekday: 2,
          startTime: wallDateTime(2026, 9, 8, 8, 0),
          endTime: wallDateTime(2026, 9, 8, 9, 40),
          credit: '4.0',
          courseType: '专业核心课',
        ),
      ],
    );
    final imported = notifier.importFromTimetable(
      snap,
      officialCourseNames: const <String>{'已出分课程'},
      major: major,
    );
    expect(imported, 1);
    final osCourse = container.read(planningOverlayProvider).courses.single;
    expect(osCourse.name, '操作系统');
    expect(osCourse.credit, 4.0);
    expect(osCourse.requirementId, '专业教育/专业核心课');
  });

  test('buildActivityPosterUri 保留 /campus 不重复拼接', () {
    final uri = buildActivityPosterUri('/campus/uploads/poster.jpg');
    expect(uri.toString(), 'https://xwzx.ruc.edu.cn/campus/uploads/poster.jpg');
    final rootUri = buildActivityPosterUri('/uploads/poster.jpg');
    expect(rootUri.toString(), 'https://xwzx.ruc.edu.cn/uploads/poster.jpg');
  });

  testWidgets('ActivitiesPage 默认不落入假演示数据、未选活动也可点扫码、详情剥离 HTML 标签', (tester) async {
    final svc = ActivityService(storeDir: tempDir.path, account: 'test-user');
    addTearDown(svc.close);
    var scannedAid = 'unset';
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: ActivitiesPage(
            service: svc,
            onScanQr: (aid) => scannedAid = aid,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 生产默认不自动回退假演示数据。
    expect(find.byKey(const ValueKey('activities-demo-badge')), findsNothing);
    // 即使未选中任何活动，点击顶部扫码按钮仍应触发回调。
    await tester.tap(find.byTooltip('扫码签到'));
    await tester.pump();
    expect(scannedAid, '');

    // 详情页正文不直接暴露原始 HTML 标签。
    final ctrl = ActivityController(service: svc);
    addTearDown(ctrl.dispose);
    const htmlActivity = SchoolActivity(
      aid: '999',
      name: '测试讲座',
      description: '<p>第一段内容</p><br><strong>加粗说明</strong>',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ActivityDetailContent(
              activity: htmlActivity,
              controller: ctrl,
              service: svc,
              onOpenOfficial: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('<p>'), findsNothing);
    expect(find.textContaining('第一段内容'), findsOneWidget);
    expect(find.textContaining('加粗说明'), findsOneWidget);
  });

  test('退出登录清理通知中心历史，不串号', () async {
    LocalBackend.instance.resetForTest();
    NotificationCenter.add(type: 'grades', title: 'A 的成绩', message: '高等数学 95');
    expect(NotificationCenter.load(), hasLength(1));
    await LocalBackend.instance.dispatch(method: 'POST', path: '/api/logout');
    expect(NotificationCenter.load(), isEmpty);
    expect(FeatureGatesStorage.defaultGates['Flag-1104'], isFalse);
  });
}
