import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/planning/in_progress_service.dart';
import 'package:grademonitor/backend/service/timetable/timetable_models.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/providers/planning_provider.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/providers/timetable_provider.dart';
import 'package:grademonitor/views/academic_planning/academic_planning_page.dart';
import 'package:grademonitor/views/progress/progress_core.dart';
import 'package:grademonitor/views/progress/progress_store.dart';

import 'support/test_storage_isolation.dart';

class _FakeGrades extends GradesNotifier {
  _FakeGrades(List<GradeCourse> list) : super(ApiClient()) {
    state = AsyncValue.data(list);
  }
  @override
  Future<void> fetchGrades() async {}
}

class _FakeSettings extends SettingsNotifier {
  _FakeSettings(String account) : super(ApiClient()) {
    state = AppSettings(username: account);
  }

  void switchAccount(String account) {
    state = AppSettings(username: account);
  }
}

List<GradeCourse> _grades() {
  final raw = File('test/fixtures/grades_52.json').readAsStringSync();
  return (jsonDecode(raw) as List)
      .map((e) => GradeCourse.fromJson(e as Map<String, dynamic>))
      .toList();
}

PlanMajor _major() {
  final raw = File('assets/curricula/curriculum_plan.json').readAsStringSync();
  final plan = CurriculumPlan.fromJson(jsonDecode(raw));
  return plan.years['2024']!.firstWhere((m) => m.name == '马克思主义理论');
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late Directory tempDir;
  late List<GradeCourse> grades;
  late _FakeSettings settings;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('gm_academic_planning_test');
    UiPrefsService.debugFilePath = '${tempDir.path}/ui_prefs.json';
    await CurriculumPlan.load();
    await ProgressStore.saveMajor('2024', '马克思主义理论');
  });

  setUp(() {
    TestStorageIsolation.install(dataDir: tempDir.path);
    grades = _grades();
    settings = _FakeSettings('2024200000');
  });

  tearDown(() {
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
  });

  tearDownAll(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpPage(WidgetTester tester, {Widget? page}) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gradesProvider.overrideWith((ref) => _FakeGrades(grades)),
          settingsProvider.overrideWith((ref) => settings),
          planningStorageDirectoryProvider.overrideWithValue(tempDir.path),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(body: page ?? const AcademicPlanningPage()),
        ),
      ),
    );
    await _settle(tester);
  }

  testWidgets('合并页标题与分段标签嵌入去重', (tester) async {
    await pumpPage(tester);
    expect(find.text('学业发展'), findsOneWidget);
    expect(find.text('修读进度'), findsOneWidget);
    expect(find.text('方案计算'), findsOneWidget);
    expect(find.text('马克思主义理论'), findsWidgets);
    expect(find.text('核心绩'), findsNothing);
  });

  testWidgets('切换标签保留两页状态', (tester) async {
    await pumpPage(tester);
    // 方案页：选中 811 后切走再切回，选择应保留。
    await tester.tap(find.text('方案计算'));
    await _settle(tester);
    expect(find.text('核心绩'), findsOneWidget);
    expect(find.text('请先选择计算方案（811 / 82）'), findsOneWidget);
    await tester.ensureVisible(find.text('811 政策'));
    await tester.tap(find.text('811 政策'));
    await _settle(tester);
    expect(find.text('请先选择计算方案（811 / 82）'), findsNothing);

    await tester.tap(find.text('修读进度'));
    await _settle(tester);
    expect(find.text('正在修读'), findsOneWidget);
    expect(find.text('正在修读 0门、0学分'), findsOneWidget);
    expect(find.text('核心绩'), findsNothing);

    await tester.tap(find.text('方案计算'));
    await _settle(tester);
    expect(find.text('请先选择计算方案（811 / 82）'), findsNothing);
  });

  testWidgets('关闭修读进度时隐藏标签栏只显示方案计算', (tester) async {
    final gates = FeatureGateService.instance;
    final original = Map<String, bool>.of(gates.states.value);
    addTearDown(() => gates.states.value = original);
    gates.states.value = {
      ...original,
      FeatureGateService.flag1025Progress: false,
    };
    await pumpPage(tester);
    expect(find.text('学业发展'), findsOneWidget);
    expect(find.text('修读进度'), findsNothing);
    expect(find.text('方案计算'), findsNothing);
    expect(find.text('正在修读'), findsNothing);
    expect(find.text('核心绩'), findsOneWidget);
  });

  testWidgets('Flag-1112 关闭时隐藏正在修读面板', (tester) async {
    final gates = FeatureGateService.instance;
    final original = Map<String, bool>.of(gates.states.value);
    addTearDown(() => gates.states.value = original);
    gates.states.value = {
      ...original,
      FeatureGateService.flag1112ForecastPlanning: false,
    };
    await pumpPage(tester);
    expect(find.text('正在修读'), findsNothing);
    expect(find.text('管理在修'), findsNothing);
    expect(find.text('马克思主义理论'), findsWidgets);
  });

  testWidgets('showScheme=false 时仅修读进度并隐藏标签栏', (tester) async {
    await pumpPage(tester, page: const AcademicPlanningPage(showScheme: false));
    expect(find.text('修读进度'), findsNothing);
    expect(find.text('方案计算'), findsNothing);
    expect(find.text('正在修读'), findsOneWidget);
  });

  testWidgets('showProgress=false 且 showScheme=false 时不显示内容', (tester) async {
    await pumpPage(
      tester,
      page: const AcademicPlanningPage(showProgress: false, showScheme: false),
    );
    expect(find.text('学业发展'), findsNothing);
    expect(find.text('核心绩'), findsNothing);
  });

  testWidgets('外部标签请求切换并被消费', (tester) async {
    addTearDown(() => academicPlanningTabRequest.value = null);
    await pumpPage(tester);
    academicPlanningTabRequest.value = AcademicPlanningTab.scheme;
    await _settle(tester);
    expect(academicPlanningTabRequest.value, isNull);
    expect(find.text('核心绩'), findsOneWidget);
  });

  testWidgets('在修课程模拟与手动关联只影响预计值', (tester) async {
    await pumpPage(tester);
    final major = _major();
    final official = computeProgress(
      major: major,
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final officialEarned = official.earned;
    final options = requirementOptions(major);
    // 选一个还有学分余额的要求项，便于断言预计再计入值。
    String? pickKey;
    RequirementOption? picked;
    for (final option in options) {
      final item = official.allItems.where((it) => it.key == option.key);
      if (item.isEmpty) continue;
      final remaining = item.first.required - item.first.earned;
      if (remaining > 0) {
        pickKey = option.key;
        picked = option;
        break;
      }
    }
    expect(pickKey, isNotNull);

    await tester.ensureVisible(find.text('管理在修'));
    await tester.tap(find.text('管理在修'));
    await _settle(tester);
    expect(find.text('正在修读'), findsNWidgets(2));
    expect(find.textContaining('独立保存，不会写入成绩单'), findsNothing);

    await tester.tap(find.text('添加在修课程'));
    await _settle(tester);
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    final fields = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(fields.at(0), '模拟在修课程');
    await tester.enterText(fields.at(1), '2');
    await tester.enterText(fields.at(2), 'manual-test');
    await tester.pump();
    await tester.tap(find.descendant(of: dialog, matching: find.text('保存')));
    await _settle(tester);
    expect(find.text('模拟在修课程'), findsWidgets);
    final courseCard = find.byKey(const ValueKey<String>('in-progress-manual-test'));
    expect(courseCard, findsOneWidget);
    expect(
      find.descendant(of: courseCard, matching: find.text('2 学分')),
      findsOneWidget,
    );
    expect(find.text('正在修读 1门、2学分'), findsOneWidget);
    expect(find.textContaining('未匹配，待手动关联'), findsNothing);
    expect(find.text('预计计入进度'), findsNothing);
    expect(find.textContaining('模拟成绩'), findsNothing);

    // 手动关联到选中的要求项；“匹配课程类别”不加粗。
    final labelFinder = find.descendant(of: courseCard, matching: find.text('匹配课程类别'));
    final renderedFontWeight =
        tester.widget<Text>(labelFinder).style?.fontWeight ??
        DefaultTextStyle.of(tester.element(labelFinder)).style.fontWeight;
    expect(renderedFontWeight, isNot(FontWeight.w600));
    expect(renderedFontWeight, isNot(FontWeight.w700));
    final pickerTrigger = find.byKey(const ValueKey('planning-category-picker-trigger'));
    expect(pickerTrigger, findsOneWidget);
    await tester.ensureVisible(pickerTrigger);
    await tester.tap(pickerTrigger);
    await _settle(tester);

    // 新弹窗标题为“归类”，带搜索按钮，不出现“要求”二字，且有浅色圆角选中与勾选图标。
    final pickerDialog = find.byType(Dialog);
    expect(pickerDialog, findsOneWidget);
    expect(find.descendant(of: pickerDialog, matching: find.text('归类')), findsOneWidget);
    expect(find.byKey(const ValueKey('category-picker-search-btn')), findsOneWidget);
    expect(find.descendant(of: pickerDialog, matching: find.textContaining('要求')), findsNothing);
    expect(find.descendant(of: pickerDialog, matching: find.text(picked!.module)), findsOneWidget);
    expect(find.descendant(of: pickerDialog, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
    final dialogHeight = tester.getSize(find.byKey(const ValueKey('category-picker-card'))).height;
    final viewHeight = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(dialogHeight, lessThanOrEqualTo(viewHeight * 0.75 + 0.5));

    // 即时搜索定位目标类别
    await tester.tap(find.byKey(const ValueKey('category-picker-search-btn')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('category-picker-search-field')),
      picked.item,
    );
    await _settle(tester);
    await tester.tap(find.descendant(of: pickerDialog, matching: find.text(picked.item)).last);
    await _settle(tester);
    expect(find.text('取消手动关联'), findsOneWidget);
    expect(find.text('免修与课程替代'), findsNothing);
    final remaining = official.allItems.where((it) => it.key == pickKey).first.required -
        official.allItems.where((it) => it.key == pickKey).first.earned;
    expect(remaining, greaterThan(0));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AcademicPlanningPage)),
    );
    expect(
      container.read(planningOverlayProvider).byKth('manual-test')?.requirementId,
      pickKey,
    );
    final unchanged = computeProgress(
      major: major,
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    expect(unchanged.earned, officialEarned);
    // 独立文件落在注入目录，正式成绩 fixture 未被改动。
    final overlayFiles = tempDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('planning_overlay_'))
        .toList();
    expect(overlayFiles, isNotEmpty);
    expect(File('test/fixtures/grades_52.json').existsSync(), isTrue);
    expect(File('${tempDir.path}/local_grades.json').existsSync(), isFalse);
  });

  testWidgets('切换账号重新加载各自的规划覆盖且互不串数据', (tester) async {
    await pumpPage(tester);
    await tester.ensureVisible(find.text('管理在修'));
    await tester.tap(find.text('管理在修'));
    await _settle(tester);
    await tester.tap(find.text('添加在修课程'));
    await _settle(tester);
    final dialog = find.byType(AlertDialog);
    final fields = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(fields.at(0), '账号甲在修课程');
    await tester.enterText(fields.at(1), '1.5');
    await tester.enterText(fields.at(2), 'acc-a-1');
    await tester.pump();
    await tester.tap(find.descendant(of: dialog, matching: find.text('保存')));
    await _settle(tester);
    expect(find.text('账号甲在修课程'), findsWidgets);

    settings.switchAccount('2024200001');
    await _settle(tester);
    expect(find.text('账号甲在修课程'), findsNothing);
    expect(find.text('正在修读 0门、0学分'), findsOneWidget);

    settings.switchAccount('2024200000');
    await _settle(tester);
    expect(find.text('账号甲在修课程'), findsWidgets);
  });

  testWidgets('预计进度从课表导入：当前学期无课回退上学期、按培养方案课程名匹配并默认模拟成绩为-', (tester) async {
    final major = _major();
    // 造一门培养方案里明确写有 《课程名》 的课程（优先从当前 major 的某个子项 note 里提取）。
    String? sampleCourseTitle;
    String? expectedKey;
    for (final mod in progressModules(major)) {
      for (final item in mod.items) {
        final m = RegExp(r'《([^》]+)》').firstMatch(item.note);
        if (m != null) {
          final title = m.group(1)!.trim();
          final res = matchRequirementForCourse(name: title, major: major);
          if (res.requirementId != null) {
            sampleCourseTitle = title;
            expectedKey = res.requirementId;
            break;
          }
        }
      }
      if (sampleCourseTitle != null) break;
    }
    expect(sampleCourseTitle, isNotNull);

    final storage = TimetableStorage(rootDir: '${tempDir.path}/tt_import');
    storage.saveSemesters('2024200000', const [
      Semester(id: '2026-2027-1', name: '2026-2027学年秋季学期'),
      Semester(id: '2025-2026-2', name: '2025-2026学年春季学期'),
    ]);
    // 当天（2026-12-17）所属学期 2026-2027-1 为空课表，上一学期 2025-2026-2 有课
    storage.saveEntry(
      '2024200000',
      '2026-2027-1',
      TimetableCacheEntry(
        snapshot: TimetableSnapshot(
          semesterId: '2026-2027-1',
          semesterName: '2026-2027学年秋季学期',
          courses: const [],
          fetchedAt: DateTime.utc(2026, 12, 17),
          confirmedEmpty: true,
        ),
      ),
    );
    storage.saveEntry(
      '2024200000',
      '2025-2026-2',
      TimetableCacheEntry(
        snapshot: TimetableSnapshot(
          semesterId: '2025-2026-2',
          semesterName: '2025-2026学年春季学期',
          courses: [
            TimetableCourse(
              id: 'c1',
              pkgl004id: 'pk-1',
              kkgl004id: 'kk-1',
              rawId: 'raw-1',
              kcName: sampleCourseTitle!,
              ktmcName: '${sampleCourseTitle}01班',
              teacher: '张老师',
              assistant: '',
              weekday: 1,
              sections: const [1, 2],
              startTime: DateTime.utc(2026, 3, 2, 0, 0),
              endTime: DateTime.utc(2026, 3, 2, 1, 40),
              explicitDate: null,
              weeks: const {1, 2},
              weekText: '1-2周',
              campus: '中关村',
              classroom: '教一',
              statusText: '正常',
              note: '',
            ),
            TimetableCourse(
              id: 'c2',
              pkgl004id: 'pk-2',
              kkgl004id: 'kk-2',
              rawId: 'raw-2',
              kcName: '跨学院自选专题课',
              ktmcName: '跨学院自选专题课01班',
              teacher: '李老师',
              assistant: '',
              weekday: 2,
              sections: const [3, 4],
              startTime: DateTime.utc(2026, 3, 3, 2, 0),
              endTime: DateTime.utc(2026, 3, 3, 3, 40),
              explicitDate: null,
              weeks: const {1, 2},
              weekText: '1-2周',
              campus: '中关村',
              classroom: '教二',
              statusText: '正常',
              note: '',
            ),
          ],
          fetchedAt: DateTime.utc(2026, 12, 17),
        ),
      ),
    );
    final ttCtrl = TimetableController(
      storage: storage,
      clock: () => DateTime.utc(2026, 12, 17, 6, 0),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          planningStorageDirectoryProvider.overrideWithValue(tempDir.path),
          gradesProvider.overrideWith((_) => _FakeGrades(const [])),
          settingsProvider.overrideWith((_) => settings),
          timetableControllerProvider.overrideWith((_) => ttCtrl),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: AcademicPlanningPage()),
        ),
      ),
    );
    await _settle(tester);

    await tester.ensureVisible(find.text('管理在修'));
    await tester.tap(find.text('管理在修'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('planning-import-timetable')));
    await _settle(tester);

    expect(find.text(sampleCourseTitle), findsOneWidget);
    expect(find.text('跨学院自选专题课'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('in-progress-kk-1')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('in-progress-kk-2')), findsOneWidget);
    expect(find.text('预计计入进度'), findsNothing);
    expect(find.textContaining('模拟成绩'), findsNothing);
    expect(find.text('暂无法识别该模拟成绩'), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AcademicPlanningPage)),
    );
    final importedCourses = container.read(planningOverlayProvider).courses;
    expect(importedCourses.firstWhere((c) => c.kth == 'kk-1').matchedRequirementId, expectedKey);
    expect(importedCourses.firstWhere((c) => c.kth == 'kk-2').matchedRequirementId, isNull);
  });

  test('真实培养方案课程体系表按所选专业精准自动匹配在修课程', () {
    final raw = File('assets/curricula/curriculum_plan.json').readAsStringSync();
    final plan = CurriculumPlan.fromJson(jsonDecode(raw));
    final finance25 = plan.years['2025']!.firstWhere((m) => m.name == '金融学');
    final history25 = plan.years['2025']!.firstWhere((m) => m.name == '历史学（含世界史）');

    expect(
      matchRequirementForCourse(name: '  习近平外交思想概论  ', major: finance25).requirementId,
      '立本模块/思想政治理论课',
    );
    expect(
      matchRequirementForCourse(name: '政治经济学原理a', major: finance25).requirementId,
      '专业模块/部类共同课',
    );
    expect(
      matchRequirementForCourse(name: '中国历史人文地理', major: finance25).requirementId,
      isNull,
    );
    expect(
      matchRequirementForCourse(name: '中国历史人文地理', major: history25).requirementId,
      '专业模块/专业选修课',
    );
  });
}
