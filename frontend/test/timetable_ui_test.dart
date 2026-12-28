import 'dart:io';
import 'package:grademonitor/backend/service/timetable/holiday_calendar_service.dart';

import 'package:flutter/gestures.dart' show kSecondaryMouseButton, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/core/service/nav_signal.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/utils/semester_order.dart';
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

  Future<void> dispose() async {
    // controller 由 ProviderScope 在组件树卸载时释放；此处不再手动 dispose，
    // 否则下一个测试 runApp 卸载旧树时会二次 dispose 抛出 StateError。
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
    await UiPrefsService.writePref('timetable_weekend_display', 'auto');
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
      // 周末显示策略 / 非本周 / 讲座开关
      expect(h.controller.state.weekendDisplay, WeekendDisplay.auto);
      h.controller.setWeekendDisplay(WeekendDisplay.never);
      expect(h.controller.state.weekendDisplay, WeekendDisplay.never);
      expect(UiPrefsService.readPref('timetable_weekend_display'), 'never');
      h.controller.setWeekendDisplay(WeekendDisplay.auto);
      h.controller.toggleNonCurrentWeek();
      expect(h.controller.state.showNonCurrentWeek, isTrue);
      h.controller.toggleLectures();
      expect(h.controller.state.showLectures, isFalse);
    });

    test('旧周末开关迁移为三态策略：true → auto，false → never', () async {
      // 清空新键（空串按"未设置"处理），让迁移逻辑读旧布尔键。
      await UiPrefsService.writePref('timetable_weekend_display', '');
      await UiPrefsService.writeBoolPref('timetable_show_weekend', true);
      final on = TimetableController(
        storage: const TimetableStorage(),
        clock: () => DateTime.utc(2026, 9, 9, 2, 0),
      );
      addTearDown(on.dispose);
      expect(on.state.weekendDisplay, WeekendDisplay.auto);
      expect(UiPrefsService.readPref('timetable_weekend_display'), 'auto');

      await UiPrefsService.writePref('timetable_weekend_display', '');
      await UiPrefsService.writeBoolPref('timetable_show_weekend', false);
      final off = TimetableController(
        storage: const TimetableStorage(),
        clock: () => DateTime.utc(2026, 9, 9, 2, 0),
      );
      addTearDown(off.dispose);
      expect(off.state.weekendDisplay, WeekendDisplay.never);
      expect(UiPrefsService.readPref('timetable_weekend_display'), 'never');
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
    for (final density in TimetableDensity.values) {
      testWidgets('$density 桌面右键菜单确认后才添加，按可见列和节次预填', (tester) async {
        final added = <(DateTime, TimeOfDay, TimeOfDay)>[];
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: TimetableGrid(
          snapshot: buildSnapshot(courses: const []),
          week: 1,
          nowWall: DateTime.utc(2026, 9, 7),
          visibleDays: const [1, 3],
          density: density,
          onEmptyCellTap: (date, start, end) => added.add((date, start, end)),
        ))));
        final compact = density == TimetableDensity.compact;
        final point = compact
            ? tester.getCenter(find.byKey(const ValueKey('slot-1-600')))
            : const Offset(600, kWeekGridColumnHeaderHeight + 150);
        await tester.tapAt(point, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(added, isEmpty);
        expect(find.text('添加日程'), findsNothing);
        for (final cancel in [true, false]) {
          await tester.tapAt(point, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
          await tester.pumpAndSettle();
          expect(find.text('添加日程'), findsOneWidget);
          expect(added, isEmpty);
          if (cancel) {
            await tester.tapAt(const Offset(5, 5));
          } else {
            await tester.tap(find.text('添加日程'));
          }
          await tester.pumpAndSettle();
        }
        expect(added.single, (
          DateTime.utc(2026, 9, 9),
          TimeOfDay(hour: 10, minute: compact ? 0 : 10),
          TimeOfDay(hour: 11, minute: compact ? 30 : 55),
        ));
      });

      testWidgets('$density 节假日角标随配置更新', (tester) async {
        final calendar = HolidayCalendarService.instance;
        addTearDown(calendar.resetForTest);
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: TimetableGrid(
          snapshot: buildSnapshot(),
          week: 1,
          nowWall: DateTime.utc(2026, 9, 7),
          density: density,
        ))));
        calendar.loadFromJsonString(
          '{"entries":[{"date":"2026-09-07","name":"假期","type":"holiday"}]}',
        );
        await tester.pump();
        expect(find.text('休'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$density 同一天六条日程全部显示，含第五条考试', (tester) async {
        final day = DateTime.utc(2026, 9, 7);
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: TimetableGrid(
              snapshot: buildSnapshot(courses: const []),
              week: 1,
              nowWall: day,
              density: density,
              overlays: [
                for (var i = 0; i < 6; i++)
                  TimetableOverlayItem(
                    id: 'item$i',
                    title: '日程$i',
                    kind: i == 4 ? 'exam' : 'custom',
                    start: day.add(Duration(hours: 8 + i * 2)),
                    end: day.add(Duration(hours: (i == 4 ? 8 : 9) + i * 2)),
                    layoutMinutes: i == 4 ? 60 : null,
                    hideEndTime: i == 4,
                  ),
              ],
            ),
          ),
        ));
        for (var i = 0; i < 6; i++) {
          expect(find.text('日程$i'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('桌面首页一屏展示整周紧凑课表', (tester) async {
      const width = 1000.0;
      const height = 340.0;
      await tester.binding.setSurfaceSize(const Size(width, height));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final courses = [
        for (var day = 1; day <= 7; day++)
          makeCourse(
            id: 'd$day',
            name: '课程 $day',
            weekday: day,
            startHour: 8 + day,
            endHour: 9 + day,
            weeks: {1},
          ),
      ];
      final harness = TestHarness.create(account: 'userA', snapshot: buildSnapshot(courses: courses));
      addTearDown(harness.dispose);
      await harness.init('userA');
      await tester.pumpWidget(wrapSection(
        controller: harness.controller, width: width, height: height,
        section: const TimetableSection(plainTable: true),
      ));
      await tester.pumpAndSettle();
      // 旧版细线表格已废弃，首页改用与整页一致的课程色块。
      expect(find.byType(Table), findsNothing);
      expect(find.byType(CourseBlock), findsNWidgets(7));
      for (final block in find.byType(CourseBlock).evaluate()) {
        final rect = tester.getRect(find.byWidget(block.widget));
        expect(rect.right, lessThanOrEqualTo(width));
        expect(rect.left, greaterThanOrEqualTo(0));
      }
      // 周末有课，auto 策略下七天全显示
      expect(find.text('周六'), findsOneWidget);
      expect(find.text('周日'), findsOneWidget);
      Finder cell(int day, int minute) => find.byKey(ValueKey('slot-$day-$minute'));
      final first = tester.getRect(cell(0, 480));
      expect(tester.getRect(cell(1, 480)).left - first.right, closeTo(AppShape.gapInner, .01));
      expect(tester.getRect(cell(0, 600)).top - first.bottom, closeTo(AppShape.gapInner, .01));
      final box = tester.widget<DecoratedBox>(cell(0, 480));
      expect((box.decoration as BoxDecoration).borderRadius, BorderRadius.circular(AppShape.cornerSmall));
      await tester.tap(find.text('新建日程'));
      await tester.pumpAndSettle();
      expect(find.byType(CustomScheduleDialog), findsOneWidget);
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
          makeCourse(id: 'w$i', name: '第 $i 门课', weekday: 3, startHour: 8+i, endHour: 9+i, weeks: {1}));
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
      final refresh = find.byTooltip('从教务系统同步课表');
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
      expect(find.text('本周'), findsOneWidget);
      expect(find.byTooltip('上一周'), findsOneWidget);
      expect(find.byTooltip('下一周'), findsOneWidget);
      expect(find.byTooltip('从教务系统同步课表'), findsOneWidget);
      expect(find.byTooltip('视图'), findsOneWidget);
      // 已在本周时不出现"回到本周"
      expect(find.byTooltip('回到本周'), findsNothing);
      expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
      expect(find.byIcon(Icons.calendar_today_rounded), findsOneWidget);
      expect(find.byIcon(Icons.sync_rounded), findsOneWidget);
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
      expect(find.text('本周'), findsNothing);
      expect(find.byTooltip('回到本周'), findsOneWidget);
      await tester.tap(find.byTooltip('上一周'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 2);
      expect(find.text('第 2 周'), findsOneWidget);
      await tester.tap(find.byTooltip('下一周'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 3);
      await tester.tap(find.byTooltip('回到本周'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 1);
      expect(find.text('第 1 周'), findsOneWidget);
      expect(find.byTooltip('回到本周'), findsNothing);
      expect(find.text('本周'), findsOneWidget);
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
      expect(find.text('今天似乎没有日程安排'), findsNothing);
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
      expect(find.text('今天似乎没有日程安排'), findsOneWidget);
      await tester.pumpWidget(wrapSection(controller: h.controller, dark: true, width: 390, height: 700));
      await tester.pumpAndSettle();
      expect(find.text('今天似乎没有日程安排'), findsOneWidget);
      expect(tester.takeException(), isNull);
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

    testWidgets('周末无课时自动隐藏', (tester) async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('周五'), findsOneWidget);
      expect(find.text('周六'), findsNothing);
      expect(find.text('周日'), findsNothing);
      expect(find.byType(CourseBlock), findsNWidgets(3));
    });

    testWidgets('仅周六有课时只补出周六', (tester) async {
      final h = TestHarness.create(
        account: 'userA',
        snapshot: buildSnapshot(courses: [
          makeCourse(id: 'w', name: '周六实验', weekday: 6, weeks: {1}),
        ]),
      );
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('周六'), findsOneWidget);
      expect(find.text('周日'), findsNothing);
      expect(find.text('周六实验'), findsOneWidget);
    });

    testWidgets('今天在周日且无课时同样隐藏周日列', (tester) async {
      final h = TestHarness.create(
        account: 'userA',
        snapshot: buildSnapshot(courses: [
          makeCourse(id: 'a', name: '周一课', weekday: 1, weeks: {1}),
        ]),
        // 北京时间 2026-09-13 周日 10:00
        clock: () => DateTime.utc(2026, 9, 13, 2, 0),
      );
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('周日'), findsNothing);
      expect(find.text('周六'), findsNothing);
    });

    testWidgets('周末策略选择始终隐藏后不再补出周末列', (tester) async {
      final h = TestHarness.create(
        account: 'userA',
        snapshot: buildSnapshot(courses: [
          makeCourse(id: 'w', name: '周六实验', weekday: 6, weeks: {1}),
        ]),
      );
      addTearDown(h.dispose);
      await h.init('userA');
      await tester.binding.runAsync(
        () async => h.controller.setWeekendDisplay(WeekendDisplay.never),
      );
      await tester.pumpWidget(wrapSection(controller: h.controller));
      await tester.pumpAndSettle();
      expect(find.text('周六'), findsNothing);
      expect(find.text('周六实验'), findsNothing);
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
      await tester.tap(find.byTooltip('视图'));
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

    testWidgets('选择学期的选项独立着色，确认后才切换', (tester) async {
      String? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: TimetableToolbar(
          compact: true,
          state: TimetableState(
            selectedSemesterId: 'a',
            semesters: const [
              Semester(id: 'a', name: '秋季学期'),
              Semester(id: 'b', name: '春季学期'),
            ],
          ),
          onSelectSemester: (value) => result = value,
          onPreviousWeek: () {},
          onNextWeek: () {},
          onToday: () {},
          onRefresh: () {},
        )),
      ));
      await tester.tap(find.byTooltip('选择学期'));
      await tester.pumpAndSettle();
      final tiles = find.byType(ListTile);
      final cs = Theme.of(tester.element(tiles.first)).colorScheme;
      Color? fill(int index) => tester.widget<Material>(
        find.ancestor(of: tiles.at(index), matching: find.byType(Material)).first,
      ).color;
      expect(fill(0), cs.secondaryContainer);
      expect(fill(1), cs.surface);
      await tester.tap(tiles.last);
      await tester.pumpAndSettle();
      expect(fill(0), cs.surface);
      expect(fill(1), cs.secondaryContainer);
      expect(result, isNull);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(result, 'b');
    });

    testWidgets('学期选择弹窗隐藏寒暑假学期且保留国际小学期', (tester) async {
      AppPrefsStorage.debugFilePath = p.join(
        Directory.systemTemp.path,
        'tt_vac_dialog_${pid}.json',
      );
      AppPrefsStorage.reload();
      AppPrefsStorage.write(
        AppPrefsStorage.timetableShowVacationSemesters,
        false,
      );
      addTearDown(() {
        AppPrefsStorage.write(
          AppPrefsStorage.timetableShowVacationSemesters,
          false,
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimetableToolbar(
              compact: true,
              state: TimetableState(
                selectedSemesterId: '2026-2027-1',
                semesters: const [
                  Semester(id: '2026-2027-1', name: '2026-2027学年秋季学期'),
                  Semester(id: '2026-2027-w', name: '2026-2027学年寒假'),
                  Semester(id: '2026-2027-3', name: '2026-2027学年国际小学期'),
                  Semester(id: '2026-2027-s', name: '2026-2027学年暑假'),
                  Semester(id: '2026-2027-2', name: '2026-2027学年春季学期'),
                ],
              ),
              onSelectSemester: (_) {},
              onPreviousWeek: () {},
              onNextWeek: () {},
              onToday: () {},
              onRefresh: () {},
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('选择学期'));
      await tester.pumpAndSettle();
      expect(find.text('2026-2027学年寒假'), findsNothing);
      expect(find.text('2026-2027学年暑假'), findsNothing);
      expect(find.text('2026-2027学年国际小学期'), findsOneWidget);
      expect(find.text('2026-2027学年秋季学期'), findsOneWidget);
      expect(find.text('2026-2027学年春季学期'), findsOneWidget);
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

      const legacySemesters = <Semester>[
        Semester(id: '2021-2022-1', name: '2021-2022学年秋季学期'),
        Semester(id: '2020-2021-2', name: '2020-2021学年春季学期'),
        Semester(id: '2020-2021-1', name: '2020-2021学年秋季学期'),
        Semester(id: '2019-2020-3', name: '2019-2020学年国际小学期'),
      ];
      expect(
        visibleTimetableSemesters(legacySemesters).map((s) => s.id).toList(),
        <String>['2021-2022-1'],
      );
    });

    testWidgets('移动端日视图新增日程卡片风格与课程完全一致，无多余文案和设计', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final course = makeCourse(
        id: 'c1',
        name: '高等数学',
        weekday: 3,
        startHour: 8,
        startMinute: 0,
        endHour: 9,
        endMinute: 40,
        classroom: '明德301',
        weeks: {1},
      );
      final h = TestHarness.create(
        account: 'userA',
        snapshot: buildSnapshot(courses: [course]),
        // 2026-09-09 周三 北京时间 10:00（覆盖日程进行中状态）
        clock: () => DateTime.utc(2026, 9, 9, 2, 0),
      );
      addTearDown(h.dispose);
      await h.init('userA');
      h.controller.setViewMode(TimetableViewMode.day);
      await tester.binding.runAsync(() async {
        h.controller.addCustomItem(
          title: '小组讨论',
          start: wallDateTime(2026, 9, 9, 9, 50),
          end: wallDateTime(2026, 9, 9, 11, 20),
          location: '图书馆研讨室',
          weeks: const <int>[1],
        );
      });
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 700));
      await tester.pumpAndSettle();

      final dayView = find.byType(TimetableDayView);
      expect(find.descendant(of: dayView, matching: find.text('小组讨论')), findsOneWidget);
      expect(find.descendant(of: dayView, matching: find.text('图书馆研讨室')), findsOneWidget);
      // 不得出现日程图标、“进行中”徽标或装饰边框
      expect(find.descendant(of: dayView, matching: find.byIcon(Icons.event_note_rounded)), findsNothing);
      expect(find.descendant(of: dayView, matching: find.text('进行中')), findsNothing);
      final borderedContainers = find.descendant(
        of: dayView,
        matching: find.byWidgetPredicate((w) {
          if (w is! Container || w.decoration is! BoxDecoration) return false;
          return (w.decoration! as BoxDecoration).border != null;
        }),
      );
      expect(borderedContainers, findsNothing);

      // 与课程卡片一致的纵向时间箭头与地点图标
      expect(find.descendant(of: dayView, matching: find.byIcon(Icons.arrow_downward_rounded)), findsNWidgets(2));
      expect(find.descendant(of: dayView, matching: find.byIcon(Icons.location_on_outlined)), findsNWidgets(2));
      expect(find.descendant(of: dayView, matching: find.text('09:50')), findsOneWidget);
      expect(find.descendant(of: dayView, matching: find.text('11:20')), findsOneWidget);

      // 卡片外层 Material 圆角与课程卡完全一致（14）
      final materials = tester.widgetList<Material>(
        find.descendant(of: dayView, matching: find.byType(Material)),
      ).where((m) => m.borderRadius == BorderRadius.circular(14)).toList();
      expect(materials.length, 2);

      // 先查看详情，再进入编辑
      await tester.tap(find.text('小组讨论'));
      await tester.pumpAndSettle();
      expect(find.byType(CustomScheduleDetailSheet), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('custom_schedule_detail_edit_button')));
      await tester.pumpAndSettle();
      expect(find.byType(CustomScheduleDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('日视图切换日期或切到其他学期后，回到今天会回到今天与当前学期，且弹出菜单启用抗锯齿裁剪', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      // 预先缓存另一学期与有序学期列表
      h.storage.saveSemesters('userA', const [
        Semester(id: '2025-2026-1', name: '2025-2026学年秋季学期'),
        Semester(id: '2025-2026-3', name: '2025-2026学年国际小学期'),
        Semester(id: '2025-2026-2', name: '2025-2026学年春季学期'),
        Semester(id: '2026-2027-1', name: '2026-2027学年秋季学期'),
      ]);
      h.storage.saveEntry(
        'userA',
        '2025-2026-2',
        TimetableCacheEntry(
          snapshot: TimetableSnapshot(
            semesterId: '2025-2026-2',
            semesterName: '2025-2026学年春季学期',
            courses: const <TimetableCourse>[],
            fetchedAt: DateTime.utc(2026, 3, 1),
            confirmedEmpty: true,
            weekStartDate: DateTime.utc(2026, 3, 2),
            teachingWeekCount: 16,
          ),
        ),
      );
      await h.init('userA');

      // 合并后学期列表严格遵循：新学年在上、每学年国际小学期 > 春季 > 秋季
      expect(
        h.controller.state.semesters.map((s) => s.id).toList(),
        <String>['2026-2027-1', '2025-2026-3', '2025-2026-2', '2025-2026-1'],
      );
      expect(
        SemesterOrder.sortDesc(const [
          '2024-2025学年秋季学期',
          '2025-2026学年秋季学期',
          '2024-2025学年国际小学期',
          '2025-2026学年国际小学期',
          '2024-2025学年春季学期',
          '2025-2026学年春季学期',
        ]),
        <String>[
          '2025-2026学年国际小学期',
          '2025-2026学年春季学期',
          '2025-2026学年秋季学期',
          '2024-2025学年国际小学期',
          '2024-2025学年春季学期',
          '2024-2025学年秋季学期',
        ],
      );

      h.controller.setViewMode(TimetableViewMode.day);
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 760));
      await tester.pumpAndSettle();

      // 工具栏所有 PopupMenuButton 均配置 Clip.antiAlias 防止点按高亮溢出圆角
      for (final menu in tester.widgetList<PopupMenuButton<String>>(find.byType(PopupMenuButton<String>))) {
        expect(menu.clipBehavior, Clip.antiAlias);
      }

      // 今天是 2026-09-09（周三，索引 2）；点选周一（索引 0）后仍停留在第 1 周
      expect(find.text('高等数学'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('timetable-weekday-0')));
      await tester.pumpAndSettle();
      expect(find.text('数据结构'), findsOneWidget);
      expect(find.text('高等数学'), findsNothing);

      // 在当前周内点“回到今天”，日视图必须跳回周三（今天）
      await tester.tap(find.byTooltip('回到今天'));
      await tester.pumpAndSettle();
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('数据结构'), findsNothing);

      // 切换到旧学期后点“回到今天”，应切回包含今天的当前学期及第 1 周
      h.controller.selectSemester('2025-2026-2');
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedSemesterId, '2025-2026-2');
      await tester.tap(find.byTooltip('回到今天'));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedSemesterId, '2026-2027-1');
      expect(h.controller.state.selectedWeek, 1);
      expect(find.text('高等数学'), findsOneWidget);
    });

    test('以校历第一周周一为界，翻周、今天和考试通知进入新学期', () async {
      final base = DateTime.utc(2027, 2, 15);
      var now = DateTime.utc(2027, 2, 14, 3);
      final h = TestHarness.create(
        account: 'userA', snapshot: buildSnapshot(), clock: () => now,
      );
      addTearDown(h.dispose);
      final next = buildSnapshot(weekStart: base, courses: [
        makeCourse(id: 'later', weekday: 1, weeks: {3}, weekStart: base),
        makeCourse(id: 'cancel', status: '停课', weeks: {1}, weekStart: base),
        makeCourse(id: 'first', weekday: 4, weeks: {4, 2}, weekStart: base),
      ]).copyWith(semesterId: '2026-2027-2', semesterName: '春季学期');
      h.storage.saveEntry('userA', next.semesterId, TimetableCacheEntry(snapshot: next));
      await h.init('userA');
      final c = h.controller;
      expect(c.state.selectedSemesterId, '2026-2027-1');
      expect(c.state.snapshot!.mondayOfWeek(c.state.selectedWeek), base.subtract(const Duration(days: 7)));
      c.nextWeek();
      expect(c.state.selectedSemesterId, next.semesterId);
      expect(c.state.displayWeek, 1);
      expect(c.state.snapshot!.mondayOfWeek(c.state.selectedWeek), base);
      expect(c.state.selectedWeek, 1);
      c.previousWeek();
      expect(c.state.displayWeek, -1);
      c.nextWeek();
      expect(c.state.displayWeek, 1);
      now = DateTime.utc(2027, 2, 15, 1);
      c.selectSemester('2026-2027-1');
      expect(c.state.snapshot!.mondayOfWeek(c.state.selectedWeek), base.subtract(const Duration(days: 7)));
      c.goToday();
      expect(c.state.selectedSemesterId, next.semesterId);
      expect(c.state.displayWeek, 1);
      c.selectExamDate(now, '2026-2027-1');
      expect(c.state.selectedSemesterId, next.semesterId);
      expect(c.state.displayWeek, 1);
    });

    testWidgets('点击考试通知可定位到教学周结束后的考试周', (tester) async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      CacheStorage.setActiveAccount('userA');
      addTearDown(() => CacheStorage.setActiveAccount(null));
      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 844));
      await tester.pumpAndSettle();
      requestScheduleDeepLink(const ScheduleDeepLinkTarget(
        route: 'exam', id: '2026-2027-1', dateIso: '2026-12-29',
      ));
      await tester.pumpAndSettle();
      expect(h.controller.state.selectedWeek, 17);
      expect(find.text('K1'), findsOneWidget);
      h.controller.nextWeek();
      await tester.pumpAndSettle();
      expect(find.text('K2'), findsOneWidget);
      expect(h.controller.state.selectedWeek, 18);
      h.controller.previousWeek();
      expect(h.controller.state.selectedWeek, 17);
      for (final (iso, label) in [
        ('2027-01-05', 18),
        ('2026-09-01', -1),
        ('2026-08-25', -2),
      ]) {
        requestScheduleDeepLink(ScheduleDeepLinkTarget(
          route: 'exam', id: '2026-2027-1', dateIso: iso,
        ));
        await tester.pumpAndSettle();
        expect(h.controller.state.displayWeek, label);
        final monday = h.controller.state.snapshot!.mondayOfWeek(h.controller.state.selectedWeek)!;
        expect(DateTime.parse('${iso}T00:00:00Z').difference(monday).inDays, 1);
      }
      h.controller.nextWeek();
      expect(h.controller.state.displayWeek, -1);
      h.controller.nextWeek();
      expect(h.controller.state.displayWeek, 1);
      h.controller.previousWeek();
      expect(h.controller.state.displayWeek, -1);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('从桌面小组件深链点击自定义日程先打开查看弹层，点编辑后进入编辑框', (tester) async {
      final h = TestHarness.create(account: 'userA', snapshot: buildSnapshot());
      addTearDown(h.dispose);
      await h.init('userA');
      final custom = CustomScheduleItem(
        id: 'custom_dl_1',
        title: '组会汇报',
        start: DateTime(2026, 9, 9, 15, 0),
        end: DateTime(2026, 9, 9, 16, 30),
        location: '明德楼402',
        note: '准备 PPT',
      );
      h.controller.saveCustomItem(custom);

      // 深链消费要求已登录账号，桌面小组件场景下账号由启动流程写入。
      CacheStorage.setActiveAccount('userA');
      addTearDown(() => CacheStorage.setActiveAccount(null));

      await tester.pumpWidget(wrapSection(controller: h.controller, width: 390, height: 844));
      await tester.pumpAndSettle();

      requestScheduleDeepLink(
        const ScheduleDeepLinkTarget(
          route: 'custom',
          id: 'custom_dl_1',
          dateIso: '2026-09-09',
          teachingWeek: 1,
        ),
      );
      await tester.pumpAndSettle();

      // 先弹出只读查看弹层（复用课程详情结构），不直接进入编辑框
      expect(find.byType(CustomScheduleDetailSheet), findsOneWidget);
      expect(find.byType(CustomScheduleDialog), findsNothing);
      expect(find.text('日期'), findsOneWidget);
      expect(find.text('时间'), findsOneWidget);
      expect(find.descendant(of: find.byType(CustomScheduleDetailSheet), matching: find.text('明德楼402')), findsOneWidget);
      expect(find.text('准备 PPT'), findsOneWidget);
      expect(find.byKey(const ValueKey('custom_schedule_detail_edit_button')), findsOneWidget);

      // 点击“编辑”按钮后关闭查看弹层并打开编辑对话框
      await tester.tap(find.byKey(const ValueKey('custom_schedule_detail_edit_button')));
      await tester.pumpAndSettle();
      expect(find.byType(CustomScheduleDetailSheet), findsNothing);
      expect(find.byType(CustomScheduleDialog), findsOneWidget);
      expect(find.text('编辑日程'), findsOneWidget);
    });
  });
}
