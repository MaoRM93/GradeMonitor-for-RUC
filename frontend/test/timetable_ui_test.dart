import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/providers/timetable_provider.dart';
import 'package:grademonitor/views/timetable/timetable.dart';
import 'package:path/path.dart' as p;

/// 构造固定周次的测试快照（2026-2027-1，周一 2026-09-07）。
TimetableSnapshot buildSnapshot({
  DateTime? weekStart,
  List<TimetableCourse>? courses,
  bool confirmedEmpty = false,
  int teachingWeekCount = 16,
}) {
  final ws = weekStart ?? DateTime.utc(2026, 9, 7);
  return TimetableSnapshot(
    semesterId: '2026-2027-1',
    semesterName: '2026-2027-1',
    courses: courses ??
        <TimetableCourse>[
          makeCourse(id: 'a', name: '数据结构', weekday: 1, startHour: 8, startMinute: 0, endHour: 9, endMinute: 40, weeks: {1, 2, 3, 4}, teacher: '张老师', classroom: '立德403', kkgl: 'kk-a', pkgl: 'pk-a'),
          makeCourse(id: 'b', name: '高等数学', weekday: 3, startHour: 10, startMinute: 10, endHour: 11, endMinute: 55, weeks: {1, 3, 5}, teacher: '王老师', classroom: '明德301', kkgl: 'kk-b', pkgl: 'pk-b'),
          makeCourse(id: 'c', name: '数据结构', weekday: 5, startHour: 14, startMinute: 0, endHour: 15, endMinute: 40, weeks: {1, 2}, teacher: '李老师', classroom: '国学馆', kkgl: 'kk-c', pkgl: 'pk-c'),
        ],
    fetchedAt: wallDateTime(2026, 9, 7, 7, 30),
    confirmedEmpty: confirmedEmpty,
    weekStartDate: ws,
    teachingWeekCount: teachingWeekCount,
  );
}

TimetableCourse makeCourse({
  required String id,
  String name = '课程',
  int weekday = 1,
  int startHour = 8,
  int startMinute = 0,
  int endHour = 9,
  int endMinute = 40,
  Set<int>? weeks,
  String teacher = '',
  String classroom = '',
  String campus = '',
  String status = '正常',
  String kkgl = '',
  String pkgl = '',
  List<int> sections = const <int>[1, 2],
  String note = '',
  DateTime? explicitDate,
  String assistant = '',
  String credit = '',
  String courseType = '',
  List<String> attachments = const <String>[],
  DateTime? weekStart,
}) {
  final ws = weekStart ?? DateTime.utc(2026, 9, 7);
  final date = explicitDate ?? (weekday >= 1 && weekday <= 7 ? addDays(ws, weekday - 1) : ws);
  return TimetableCourse(
    id: pkgl.isNotEmpty ? pkgl : id,
    pkgl004id: pkgl,
    kkgl004id: kkgl.isNotEmpty ? kkgl : 'kk-$id',
    rawId: id,
    kcName: name,
    ktmcName: '$name 01班',
    teacher: teacher,
    assistant: assistant,
    weekday: weekday,
    sections: sections,
    startTime: wallDateTime(date.year, date.month, date.day, startHour, startMinute),
    endTime: wallDateTime(date.year, date.month, date.day, endHour, endMinute),
    explicitDate: explicitDate,
    weeks: weeks ?? {1, 2, 3, 4, 5, 6, 7, 8},
    weekText: '1-8周',
    campus: campus,
    classroom: classroom,
    statusText: status,
    note: note,
    credit: credit,
    courseType: courseType,
    attachments: attachments,
  );
}

class TestHarness {
  final Directory tmp;
  final TimetableStorage storage;
  final TimetableController controller;

  TestHarness(this.tmp, this.storage, this.controller);

  static TestHarness create({
    required String account,
    required TimetableSnapshot? snapshot,
    DateTime Function()? clock,
    List<TimetableOverlayItem> overlays = const <TimetableOverlayItem>[],
  }) {
    final tmp = Directory.systemTemp.createTempSync('timetable_ui_');
    final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
    if (snapshot != null) {
      storage.saveEntry(
        account,
        snapshot.semesterId,
        TimetableCacheEntry(
          snapshot: snapshot,
          baselineEstablished: true,
          baselineWasEmpty: snapshot.confirmedEmpty && snapshot.courses.isEmpty,
          lastRefreshAt: snapshot.fetchedAt,
        ),
      );
    }
    final controller = TimetableController(
      storage: storage,
      clock: clock ?? () => DateTime.utc(2026, 9, 9, 2, 0), // 北京时间周三 10:00
      overlayLoader: overlays.isEmpty ? null : () => overlays,
    );
    return TestHarness(tmp, storage, controller);
  }

  Future<void> init(String account) async {
    await controller.initialize(account: account);
  }

  bool _disposed = false;
  Future<void> dispose() async {
    if (!_disposed) {
      _disposed = true;
      try {
        controller.dispose();
      } catch (_) {}
    }
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }
}

Widget wrapSection({
  required TimetableController controller,
  bool dark = false,
  bool fullscreen = false,
  double width = 1280,
  double height = 800,
  Widget? section,
  ListOverride? overrides,
}) {
  final media = MediaQueryData(
    size: Size(width, height),
    devicePixelRatio: 1,
    padding: EdgeInsets.zero,
    textScaler: TextScaler.noScaling,
  );
  return ProviderScope(
    overrides: [
      timetableControllerProvider.overrideWith((ref) => controller),
      if (overrides != null) ...overrides.values,
    ],
    child: MaterialApp(
      theme: dark ? AppTheme.darkThemeFor(ThemePreset.classicBlue) : AppTheme.lightThemeFor(ThemePreset.classicBlue),
      home: MediaQuery(
        data: media,
        child: Scaffold(
          body: SizedBox(width: width, height: height, child: section ?? TimetableSection(isFullscreen: fullscreen)),
        ),
      ),
    ),
  );
}

class ListOverride {
  final List<Override> values;
  const ListOverride(this.values);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // 测试只用临时文件，绝不写入真实偏好。
    UiPrefsService.debugFilePath = p.join(Directory.systemTemp.path, 'timetable_ui_prefs_${pid}.json');
  });

  setUp(() async {
    await UiPrefsService.writePref('timetable_view_mode', 'week');
    await UiPrefsService.writeBoolPref('timetable_show_weekend', true);
    await UiPrefsService.writeBoolPref('timetable_show_non_current', false);
    await UiPrefsService.writeBoolPref('timetable_show_lectures', true);
  });

  tearDownAll(() {
    final f = File(UiPrefsService.debugFilePath!);
    if (f.existsSync()) f.deleteSync();
    UiPrefsService.debugFilePath = null;
  });

  group('TimetableController', () {
    test('读取缓存、切周、回今天、切换模式持久化', () async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      expect(h.controller.state.initialized, isTrue);
      expect(h.controller.state.snapshot, isNotNull);
      expect(h.controller.state.snapshot!.courses.length, 3);
      expect(h.controller.state.selectedWeek, 1);
      h.controller.nextWeek();
      expect(h.controller.state.selectedWeek, 2);
      h.controller.previousWeek();
      expect(h.controller.state.selectedWeek, 1);
      // 回今天：2026-09-09 周三 → 第 1 周
      h.controller.nextWeek();
      h.controller.nextWeek();
      expect(h.controller.state.selectedWeek, 3);
      h.controller.goToday();
      expect(h.controller.state.selectedWeek, 1);
      // 视图模式默认桌面 week，切换 day 并写偏好
      expect(h.controller.state.viewMode, TimetableViewMode.week);
      h.controller.setViewMode(TimetableViewMode.day);
      expect(h.controller.state.viewMode, TimetableViewMode.day);
      expect(UiPrefsService.readPref('timetable_view_mode'), 'day');
      final restored = TimetableController(storage: h.storage, clock: () => DateTime.utc(2026, 9, 9, 2, 0));
      addTearDown(restored.dispose);
      expect(restored.state.viewMode, TimetableViewMode.day);
      // 周末/非本周/讲座开关
      expect(h.controller.state.showWeekend, isTrue);
      h.controller.toggleWeekend();
      expect(h.controller.state.showWeekend, isFalse);
      h.controller.toggleNonCurrentWeek();
      expect(h.controller.state.showNonCurrentWeek, isTrue);
      h.controller.toggleLectures();
      expect(h.controller.state.showLectures, isFalse);
    });

    test('切换账号清空旧状态不串页；重新选择学期读缓存', () async {
      final snapA = buildSnapshot();
      final snapB = buildSnapshot(courses: [
        makeCourse(id: 'z', name: 'B账号专属课', weekday: 2, teacher: '赵老师'),
      ], weekStart: DateTime.utc(2026, 9, 7));
      final h = TestHarness.create(account: 'userA', snapshot: snapA);
      addTearDown(h.dispose);
      h.storage.saveEntry('userB', snapB.semesterId, TimetableCacheEntry(snapshot: snapB, baselineEstablished: true, lastRefreshAt: snapB.fetchedAt));
      await h.init('userA');
      expect(h.controller.state.snapshot!.courses.first.kcName, '数据结构');
      await h.controller.switchAccount('userB');
      expect(h.controller.state.account, 'userB');
      expect(h.controller.state.snapshot!.courses.single.kcName, 'B账号专属课');
      expect(h.controller.state.snapshot!.courses.any((c) => c.kcName == '数据结构'), isFalse);
      await h.controller.switchAccount('userUnknown');
      expect(h.controller.state.snapshot, isNull);
      expect(h.controller.state.customItems, isEmpty);
    });

    test('自定义日程增改删与叠加', () async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      final start = wallDateTime(2026, 9, 7, 9, 0);
      h.controller.addCustomItem(title: '值班', start: start, end: start.add(const Duration(hours: 1)), location: '办公室');
      expect(h.controller.state.customItems.length, 1);
      expect(h.controller.state.overlays.any((o) => o.isCustom && o.title == '值班'), isTrue);
      final item = h.controller.state.customItems.single;
      h.controller.saveCustomItem(item.copyWith(title: '值班（改）'));
      expect(h.controller.state.customItems.single.title, '值班（改）');
      h.controller.deleteCustomItem(item.id);
      expect(h.controller.state.customItems, isEmpty);
      expect(h.storage.loadCustomItems('userA'), isEmpty);
    });

    test('无仓库时 refresh 不发网络请求、错误仅提示', () async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      await h.controller.refresh();
      expect(h.controller.state.error, '未登录');
      expect(h.controller.state.snapshot!.courses.length, 3);
    });
  });

  group('周视图与日视图渲染', () {
    testWidgets('桌面首页一屏展示整周纯文本课表', (tester) async {
      const width = 1000.0;
      const height = 340.0;
      await tester.binding.setSurfaceSize(const Size(width, height));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final courses = [
        for (var day = 1; day <= 7; day++)
          for (var session = 0; session < 5; session++)
            makeCourse(id: '$day-$session', name: '课程 $day-$session', weekday: day, weeks: {1}),
      ];
      final harness = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(harness.dispose);
      await harness.init('userA');
      await tester.pumpWidget(wrapSection(
        controller: harness.controller, width: width, height: height,
        section: const TimetableSection(plainTable: true),
      ));
      await tester.pumpAndSettle();
      final table = tester.getRect(find.byType(Table));
      expect(table.right, lessThanOrEqualTo(width));
      expect(table.bottom, lessThanOrEqualTo(height));
      expect(find.textContaining('课程 7-4'), findsOneWidget);
      expect(find.byType(CourseBlock), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('移动首页从当天开始，窄屏七天全部可点', (tester) async {
      const width = 320.0;
      await tester.binding.setSurfaceSize(const Size(width, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final harness = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(harness.dispose);
      await harness.init('userA');
      await tester.pumpWidget(wrapSection(
        controller: harness.controller, width: width, height: 720,
        section: const TimetableSection(daily: true),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(TimetableDayView), findsOneWidget);
      expect(find.byType(Table), findsNothing);
      expect(find.textContaining('2026-09-09'), findsNothing);
      expect(find.text('高等数学'), findsOneWidget);
      final days = [
        for (var i = 0; i < 7; i++)
          tester.getRect(find.byKey(ValueKey('timetable-weekday-$i'))),
      ];
      expect(days.first.left, greaterThanOrEqualTo(0));
      expect(days.last.right, lessThanOrEqualTo(width));
      expect(days.map((day) => day.top).toSet(), hasLength(1));
      await tester.tap(find.byKey(const ValueKey('timetable-weekday-6')));
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-09-13'), findsNothing);
      expect(find.text('高等数学'), findsNothing);
      expect(find.text('当日无课'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏课表操作同一行，课程与工具栏共用外层滚动', (tester) async {
      const width = 288.0;
      await tester.binding.setSurfaceSize(const Size(width, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final courses = List.generate(10, (i) =>
          makeCourse(id: 'w$i', name: '第 $i 门课', weekday: 3, weeks: {1}));
      final harness = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(harness.dispose);
      await harness.init('userA');
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(wrapSection(
        controller: harness.controller,
        width: width,
        height: 400,
        section: SingleChildScrollView(
          controller: scroll,
          child: const TimetableSection(daily: true, scrollWithParent: true),
        ),
      ));
      await tester.pumpAndSettle();
      final semester = find.byTooltip('选择学期');
      final add = find.byTooltip('添加日程');
      final week = find.text('第1周');
      final refresh = find.byTooltip('刷新课表');
      expect(tester.getCenter(semester).dy, closeTo(tester.getCenter(week).dy, 2));
      expect(tester.getCenter(add).dy, closeTo(tester.getCenter(week).dy, 2));
      expect(tester.getCenter(week).dy, closeTo(tester.getCenter(refresh).dy, 2));
      expect(tester.getCenter(week).dx, lessThan(tester.getCenter(semester).dx));
      expect(tester.getCenter(semester).dx, lessThan(tester.getCenter(add).dx));
      expect(tester.getCenter(add).dx, lessThan(tester.getCenter(refresh).dx));

      expect(find.text('26秋'), findsNothing);
      await tester.tap(semester);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(harness.controller.state.semesters.first.name), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      await tester.drag(week, const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.drag(find.text('第 0 门课'), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('桌面默认周视图渲染工具栏、课程块与无溢出', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 1280, height: 800));
      await tester.pumpAndSettle();
      expect(find.byType(TimetableSection), findsOneWidget);
      expect(find.byType(TimetableGrid), findsOneWidget);
      expect(find.text('数据结构'), findsWidgets);
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('第 1 周'), findsOneWidget);
      expect(find.byTooltip('上一周'), findsOneWidget);
      expect(find.byTooltip('下一周'), findsOneWidget);
      expect(find.byTooltip('回到今天'), findsOneWidget);
      expect(find.byTooltip('刷新课表'), findsOneWidget);
      expect(find.byTooltip('更多'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
      expect(find.byIcon(Icons.today_rounded), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('工具栏三按钮：上周/下周/今天联动周次', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.selectWeek(3);
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 1280, height: 800));
      await tester.pumpAndSettle();
      expect(find.text('第 3 周'), findsOneWidget);
      await tester.tap(find.byTooltip('上一周'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 2);
      expect(find.text('第 2 周'), findsOneWidget);
      await tester.tap(find.byTooltip('下一周'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 3);
      await tester.tap(find.byTooltip('回到今天'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 1);
      expect(find.text('第 1 周'), findsOneWidget);
    });

    testWidgets('点击课程块弹出详情弹层（含教学班/周次/教师/助教/教室）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final course = makeCourse(
        id: 'a', name: '数据结构', weekday: 1, startHour: 8, startMinute: 0, endHour: 9, endMinute: 40,
        teacher: '张老师', classroom: '立德403', assistant: '李助教', campus: '中关村校区',
        note: '带电脑', credit: '4.0', courseType: '必修', attachments: ['讲义.pdf'], weeks: {1, 2, 3}, sections: [1, 2],
      );
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: [course]));
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 1280, height: 800));
      await tester.pumpAndSettle();
      expect(find.byType(CourseBlock), findsOneWidget);
      await tester.tap(find.byType(CourseBlock));
      await tester.pumpAndSettle();
      expect(find.byType(CourseDetailSheet), findsOneWidget);
      expect(find.text('教学班'), findsOneWidget);
      expect(find.textContaining('数据结构 01班'), findsOneWidget);
      expect(find.text('周次'), findsOneWidget);
      expect(find.textContaining('本次 '), findsNothing);
      final sheetMaterial = tester.widget<Material>(
        find.descendant(of: find.byType(CourseDetailSheet), matching: find.byType(Material)).first,
      );
      expect(sheetMaterial.type, MaterialType.transparency);
      final labelCenterY = tester.getCenter(find.text('教学班')).dy;
      final valueCenterY = tester.getCenter(find.textContaining('数据结构 01班')).dy;
      expect((labelCenterY - valueCenterY).abs(), lessThanOrEqualTo(1.5));
      expect(find.text('张老师'), findsWidgets);
      expect(find.text('李助教'), findsOneWidget);
      expect(find.textContaining('中关村校区'), findsWidgets);
      expect(find.textContaining('立德403'), findsWidgets);
      expect(find.text('备注'), findsOneWidget);
      expect(find.text('带电脑'), findsOneWidget);
      expect(find.text('课程资料'), findsOneWidget);
      expect(find.text('讲义.pdf'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(CourseDetailSheet), findsNothing);
    });

    testWidgets('停课删除线与补课角标', (tester) async {
      final courses = [
        makeCourse(id: 's', name: '停课课程', weekday: 1, status: '停课', weeks: {1}),
        makeCourse(id: 'm', name: '补课课程', weekday: 2, status: '补课', weeks: {1}),
      ];
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('停课'), findsOneWidget);
      expect(find.text('补'), findsOneWidget);
      final cancelledText = tester.widget<Text>(find.text('停课课程'));
      expect(cancelledText.style?.decoration, TextDecoration.lineThrough);
    });

    testWidgets('非本周课程被过滤，开启显示后淡化显示', (tester) async {
      final courses = [
        makeCourse(id: 'a', name: '本周课程', weekday: 1, weeks: {1}),
        makeCourse(id: 'b', name: '非本周课程', weekday: 2, weeks: {5}),
      ];
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('非本周课程'), findsNothing);
      await tester.binding.runAsync(() async => h.controller.toggleNonCurrentWeek());
      await tester.pumpAndSettle();
      expect(find.text('非本周课程'), findsOneWidget);
      expect(find.byType(Opacity), findsWidgets);
    });

    testWidgets('窄屏默认日视图无溢出；可切周视图并记住', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.setViewMode(TimetableViewMode.day);
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 700));
      await tester.pumpAndSettle();
      expect(find.byType(TimetableDayView), findsOneWidget);
      expect(find.byType(TimetableGrid), findsNothing);
      expect(find.text('高等数学'), findsWidgets);
      expect(find.text('今日无课'), findsNothing);
      // 切换到周视图：窄屏滚动周视图仍无溢出
      await tester.binding.runAsync(() async => h.controller.setViewMode(TimetableViewMode.week));
      await tester.pumpAndSettle();
      expect(find.byType(TimetableGrid), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('今日无课空态给出简洁文案', (tester) async {
      final h = TestHarness.create(
        account: 'userA',
        snapshot: buildSnapshot(courses: [makeCourse(id: 'a', name: '周一课', weekday: 1, weeks: {1})]),
      );
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.setViewMode(TimetableViewMode.day);
      // 时钟周三 10:00，本周周三无课（周三课程不在 weeks）
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 700));
      await tester.pumpAndSettle();
      expect(find.textContaining('无课'), findsWidgets);
    });

    testWidgets('深色模式渲染不报错', (tester) async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller, dark: true));
      await tester.pumpAndSettle();
      expect(find.text('数据结构'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('空状态（无数据）渲染且不报错', (tester) async {
      final h = TestHarness.create(account: '', snapshot: null);
      addTearDown(h.dispose);
      await h.init('');
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('登录后查看课表'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('周末有课时即使关闭显示周末也不静默隐藏', (tester) async {
      final courses = [
        makeCourse(id: 'w', name: '周六实验', weekday: 6, weeks: {1}),
      ];
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.binding.runAsync(() async => h.controller.toggleWeekend());
      expect(h.controller.state.showWeekend, isFalse);
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('周六实验'), findsOneWidget);
    });

    testWidgets('全屏状态隐藏非课表元素并显示退出全屏', (tester) async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      var toggled = 0;
      await tester.binding.runAsync(() async {});
      await tester.pumpWidget(wrapSection(
        controller: h.controller,
        section: TimetableSection(isFullscreen: true, onToggleFullscreen: () => toggled++),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('退出全屏'), findsOneWidget);
      await tester.tap(find.text('退出全屏'));
      await tester.pumpAndSettle();
      expect(toggled, 1);
    });

    testWidgets('自定义日程对话框支持日期与时间分行及 1-16 周多选并按周次展开', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.setViewMode(TimetableViewMode.day);
      final start = wallDateTime(2026, 9, 9, 19, 0); // 第1周周三
      await tester.binding.runAsync(() async {
        h.controller.addCustomItem(
          title: '社团值班',
          start: start,
          end: start.add(const Duration(hours: 1)),
          location: '学生活动中心',
          weeks: const <int>[1, 3],
        );
      });
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 780));
      await tester.pumpAndSettle();
      expect(find.text('社团值班'), findsOneWidget);
      expect(find.text('学生活动中心'), findsOneWidget);
      // 切换到第 2 周不显示，第 3 周（周三）显示
      h.controller.selectWeek(2);
      await tester.pumpAndSettle();
      await tester.tap(find.text('周三'));
      await tester.pumpAndSettle();
      expect(find.text('社团值班'), findsNothing);
      h.controller.selectWeek(3);
      await tester.pumpAndSettle();
      await tester.tap(find.text('周三'));
      await tester.pumpAndSettle();
      expect(find.text('社团值班'), findsOneWidget);
      // 打开对话框：验证日期与时间分两行显示，且含单周/双周/全选与 1-16 周按钮
      await tester.tap(find.byTooltip('添加日程'));
      await tester.pumpAndSettle();
      expect(find.byType(CustomScheduleDialog), findsOneWidget);
      final dateRect = tester.getRect(find.byKey(const ValueKey('custom-schedule-date-button')));
      final startRect = tester.getRect(find.byKey(const ValueKey('custom-schedule-start-button')));
      expect(startRect.top, greaterThan(dateRect.bottom));
      expect(find.byKey(const ValueKey('custom-schedule-weeks-odd')), findsOneWidget);
      expect(find.byKey(const ValueKey('custom-schedule-weeks-even')), findsOneWidget);
      expect(find.byKey(const ValueKey('custom-schedule-weeks-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('custom-schedule-week-16')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('custom-schedule-weeks-odd')));
      await tester.pump();
      expect(find.text('单周（1–15 周）'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, '隔周讨论');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final saved = h.controller.state.customItems.where((e) => e.title == '隔周讨论').single;
      expect(saved.weeks, <int>[1, 3, 5, 7, 9, 11, 13, 15]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('活动叠加在日视图中显示，可通过 overlays 注入', (tester) async {
      final h = TestHarness.create(
        account: 'userA',
        snapshot: buildSnapshot(courses: []),
        overlays: [
          TimetableOverlayItem(
            id: 'act-1',
            title: '形势与政策讲座',
            start: wallDateTime(2026, 9, 9, 14, 0),
            end: wallDateTime(2026, 9, 9, 16, 0),
            location: '逸夫会堂',
          ),
        ],
      );
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.setViewMode(TimetableViewMode.day);
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 700));
      await tester.pumpAndSettle();
      expect(find.text('形势与政策讲座'), findsOneWidget);
      expect(find.text('逸夫会堂'), findsOneWidget);
    });

    testWidgets('移动端日视图课程卡无框线且隐藏“上课”标签', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final courses = [
        makeCourse(id: 'c1', name: '生态文明与可持续发展', weekday: 3, status: '上课', weeks: {1}),
      ];
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.setViewMode(TimetableViewMode.day);
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 700));
      await tester.pumpAndSettle();

      expect(find.text('生态文明与可持续发展'), findsOneWidget);
      expect(find.text('上课'), findsNothing);
      final dayView = find.byType(TimetableDayView);
      final borderedContainers = find.descendant(
        of: dayView,
        matching: find.byWidgetPredicate((w) {
          if (w is! Container || w.decoration is! BoxDecoration) return false;
          final d = w.decoration! as BoxDecoration;
          return d.border != null;
        }),
      );
      expect(borderedContainers, findsNothing);
      expect(find.descendant(of: dayView, matching: find.textContaining('第1')), findsNothing);
      expect(find.descendant(of: dayView, matching: find.textContaining('节')), findsNothing);
      expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);
      final startTimeWidget = tester.widget<Text>(find.text('08:00'));
      final endTimeWidget = tester.widget<Text>(find.text('09:40'));
      expect(startTimeWidget.style?.fontSize, endTimeWidget.style?.fontSize);
      expect(tester.takeException(), isNull);
    });

    testWidgets('选择学期默认隐藏寒暑假学期，开启设置开关后恢复显示', (tester) async {
      AppPrefsStorage.debugFilePath = p.join(Directory.systemTemp.path, 'tt_vac_prefs_${pid}.json');
      AppPrefsStorage.reload();
      AppPrefsStorage.write(AppPrefsStorage.timetableShowVacationSemesters, false);
      addTearDown(() {
        AppPrefsStorage.write(AppPrefsStorage.timetableShowVacationSemesters, false);
      });

      const semesters = <Semester>[
        Semester(id: '2026-2027-1', name: '2026-2027学年第一学期'),
        Semester(id: '2026-2027-w', name: '2026-2027学年寒假'),
        Semester(id: '2026-2027-2', name: '2026-2027学年第二学期'),
        Semester(id: '2026-2027-s', name: '2026-2027学年暑假'),
      ];
      expect(
        visibleTimetableSemesters(semesters).map((s) => s.name).toList(),
        <String>['2026-2027学年第一学期', '2026-2027学年第二学期'],
      );
      AppPrefsStorage.write(AppPrefsStorage.timetableShowVacationSemesters, true);
      expect(visibleTimetableSemesters(semesters).length, 4);
    });
  });
}
