import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/planning/in_progress_service.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/views/progress/policy_points.dart';
import 'package:grademonitor/views/progress/progress_core.dart';
import 'package:grademonitor/views/progress/progress_page.dart';
import 'package:grademonitor/views/progress/progress_store.dart';

class _FakeGrades extends GradesNotifier {
  _FakeGrades(List<GradeCourse> list) : super(ApiClient()) {
    state = AsyncValue.data(list);
  }
  @override
  Future<void> fetchGrades() async {}
}

class _FakeSettings extends SettingsNotifier {
  _FakeSettings() : super(ApiClient()) {
    state = const AppSettings(username: '2024200000');
  }
}

List<GradeCourse> _grades() {
  final raw = File('test/fixtures/grades_52.json').readAsStringSync();
  return (jsonDecode(raw) as List)
      .map((e) => GradeCourse.fromJson(e as Map<String, dynamic>))
      .toList();
}

CurriculumPlan _plan() {
  final raw = File('assets/curricula/curriculum_plan.json').readAsStringSync();
  return CurriculumPlan.fromJson(jsonDecode(raw));
}

PlanMajor _major(CurriculumPlan plan, String year, String name) =>
    plan.years[year]!.firstWhere((m) => m.name == name);

void main() {
  setUpAll(() {
    // 偏好落盘改到临时文件：测试不许污染真实用户的 ui_prefs.json。
    final dir = Directory.systemTemp.createTempSync('gm_progress_test');
    UiPrefsService.debugFilePath = '${dir.path}/ui_prefs.json';
  });

  test('普通方案跨列、合并行与旧归类键', () {
    final plan = _plan();
    for (final year in ['2025', '2026']) {
      final items = _major(plan, year, '哲学').modules[1].items;
      expect(items.singleWhere((i) => i.name == '专业核心课').credits, 22);
    }
    final ad = _major(plan, '2026', '广告学').modules.first;
    expect(ad.name, '立本模块');
    expect(ad.items.first.name, '思政课');
    expect(_major(plan, '2024', '劳动经济学').total, 142);
    expect(_major(plan, '2024', '应用心理学').modules.last.credits, 10);
    final ru = _major(plan, '2024', '俄语').modules.first.items;
    expect(ru.take(2).map((i) => i.credits), [21, 6]);
    final state = ProgressState.fromJson({
      'overrides': {'a': '思立本模块/思想政治理论课'},
      'manual': {'专业模块/毕业论文': true},
    });
    expect(state.overrides['a'], '立本模块/思政课');
    expect(state.manual['创新训练与科学研究/毕业论文'], true);
  });

  test('培养方案数据覆盖三个年级且专业齐全', () {
    final plan = _plan();
    expect(plan.gradeList, containsAll(<String>['2024', '2025', '2026']));
    for (final year in plan.gradeList) {
      expect(plan.years[year]!.length, greaterThan(50));
      for (final major in plan.years[year]!) {
        expect(major.total, greaterThan(0));
      }
    }
  });

  test('普通金融学与中法学院金融学独立核算', () {
    final plan = _plan();
    Map<String, double> credits(String year, String name) {
      final module = _major(
        plan,
        year,
        name,
      ).modules.singleWhere((m) => m.name == '专业模块');
      return {for (final item in module.items) item.name: item.credits};
    }

    expect(credits('2025', '金融学'), {
      '部类共同课': 31,
      '部类基础课': 6,
      '专业核心课': 16,
      '专业选修课': 15,
    });
    expect(credits('2026', '金融学')['部类共同课'], 29);
    for (final year in ['2025', '2026']) {
      expect(credits(year, '金融学（中法学院）')['专业基础课'], 24);
      expect(credits(year, '会计学')['部类共同课'], 12);
      expect(credits(year, '数学与应用数学')['部类基础课'], 4);
    }
  });

  test('马理论三届总学分与模块学分正确', () {
    final plan = _plan();
    expect(_major(plan, '2024', '马克思主义理论').total, 140);
    expect(_major(plan, '2025', '马克思主义理论').total, 126);
    expect(_major(plan, '2026', '马克思主义理论').total, 130);
    final modules2025 = _major(plan, '2025', '马克思主义理论').modules;
    expect(modules2025.map((m) => m.name), contains('立本模块'));
    expect(modules2025.map((m) => m.name), contains('卓越模块'));
  });

  test('同名类别自动归类，异名类别一律进未归类', () {
    final plan = _plan();
    final grades = _grades();
    final result = computeProgress(
      major: _major(plan, '2024', '马克思主义理论'),
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    // 默认策略是“全字匹配，宁可漏判不可错判”：成绩单里的类别名与培养方案
    // 子项名不同名时不得猜，必须留在未归类里等用户确认或开高级分类。
    expect(result.earned, greaterThan(50));
    final core = result.modules
        .expand((m) => m.items)
        .firstWhere((i) => i.item.name == '专业核心课');
    expect(core.courses.length, greaterThan(10));
    // 落位 + 未归类必须等于成绩单总数，一门课不能既算进又待归类。
    final placed = result.allItems.fold<int>(
      0,
      (sum, item) => sum + item.courses.length,
    );
    expect(placed + result.unmatched.length, grades.length);
    // 未归类的只能是通识侧那些方案里没有同名子项的类别。
    const looseCategories = <String>{
      '科研与实践环节',
      '新生研讨课',
      '心理健康教育',
      '美育课程',
      '暑期学校',
      '通识核心课',
    };
    for (final course in result.unmatched) {
      expect(
        looseCategories,
        contains(course.kclbname),
        reason: '${course.kcname} 的类别 ${course.kclbname} 不该落空',
      );
    }
  });

  test('用户指定类别优先于自动匹配', () {
    final plan = _plan();
    final grades = _grades();
    final first = grades.first;
    final result = computeProgress(
      major: _major(plan, '2024', '马克思主义理论'),
      grades: grades,
      overrides: <String, String>{first.kth: '专业模块/专业核心课'},
      manual: const <String, bool>{},
    );
    expect(result.assigned[first.kth], '专业模块/专业核心课');
  });

  test('人工排除的课程不参与计算，但仍留在成绩单里', () {
    final plan = _plan();
    final grades = _grades();
    final major = _major(plan, '2024', '马克思主义理论');
    final base = computeProgress(
      major: major,
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final core = base.modules
        .expand((m) => m.items)
        .firstWhere((i) => i.item.name == '专业核心课');
    final target = core.courses.first;
    final after = computeProgress(
      major: major,
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
      excluded: <String, bool>{target.kth: true},
    );
    // 排除只影响累加：这门课不再进任何子项，单独落进 excluded。
    expect(after.assigned.containsKey(target.kth), isFalse);
    expect(after.excluded.map((c) => c.kth), contains(target.kth));
    expect(
      after.allItems.fold<int>(0, (sum, i) => sum + i.courses.length) +
          after.unmatched.length +
          after.excluded.length,
      grades.length,
    );
    expect(after.earned, lessThan(base.earned));
  });

  test('取消归类的课程回到待归类，自动规则不再抢回去', () {
    final plan = _plan();
    final grades = _grades();
    final major = _major(plan, '2024', '马克思主义理论');
    final base = computeProgress(
      major: major,
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final core = base.modules
        .expand((m) => m.items)
        .firstWhere((i) => i.item.name == '专业核心课');
    final target = core.courses.first;
    final after = computeProgress(
      major: major,
      grades: grades,
      overrides: const <String, String>{},
      manual: const <String, bool>{},
      unclassified: <String, bool>{target.kth: true},
    );
    expect(after.assigned.containsKey(target.kth), isFalse);
    expect(after.unmatched.map((c) => c.kth), contains(target.kth));
    // 排除与取消归类都是人工决定，压过 overrides。
    final override = computeProgress(
      major: major,
      grades: grades,
      overrides: <String, String>{target.kth: '专业模块/专业核心课'},
      manual: const <String, bool>{},
      unclassified: <String, bool>{target.kth: true},
    );
    expect(override.unmatched.map((c) => c.kth), contains(target.kth));
  });

  test('排除与取消归类随进度状态一起持久化', () {
    final state = ProgressState(
      overrides: <String, String>{'1': '专业模块/专业核心课'},
      manual: <String, bool>{'专业模块/专业实习': true},
      excluded: <String, bool>{'2': true},
      unclassified: <String, bool>{'3': true},
      note: '备注',
    );
    final restored = ProgressState.fromJson(
      jsonDecode(jsonEncode(state.toJson())) as Map<String, dynamic>,
    );
    expect(restored.excluded, <String, bool>{'2': true});
    expect(restored.unclassified, <String, bool>{'3': true});
    expect(restored.overrides, state.overrides);
    expect(restored.note, '备注');
    // 旧版本存档里没有这两个字段时必须安全退化为空表。
    final legacy = ProgressState.fromJson(<String, dynamic>{
      'overrides': <String, String>{},
      'manual': <String, bool>{},
      'rules': <dynamic>[],
      'note': '',
    });
    expect(legacy.excluded, isEmpty);
    expect(legacy.unclassified, isEmpty);
  });

  test('实践项勾选后计为已完成', () {
    final plan = _plan();
    final major = _major(plan, '2024', '马克思主义理论');
    final before = computeProgress(
      major: major,
      grades: const <GradeCourse>[],
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final after = computeProgress(
      major: major,
      grades: const <GradeCourse>[],
      overrides: const <String, String>{},
      manual: <String, bool>{'创新训练与科学研究/专业实习': true},
    );
    expect(after.earned - before.earned, 4);
  });

  test('形势与政策从思政理论课拆出，由讲座和研讨共同确认 2 学分', () {
    final major = _major(_plan(), '2024', '马克思主义理论');
    final base = computeProgress(
      major: major,
      grades: const <GradeCourse>[],
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final checked = computeProgress(
      major: major,
      grades: const <GradeCourse>[],
      overrides: const <String, String>{},
      manual: const <String, bool>{
        '通识模块/形势与政策/形势与政策讲座': true,
        '通识模块/形势与政策/形势与政策研讨': true,
      },
    );
    final category = checked.allItems.firstWhere(
      (item) => item.item.name == '形势与政策',
    );
    final thoughtTheory = checked.allItems.firstWhere(
      (item) => item.item.name == '思想政治理论课',
    );
    expect(category.satisfied, isTrue);
    expect(category.earned, 2);
    expect(thoughtTheory.required, 0);
    expect(checked.earned - base.earned, 2);
  });

  test('思政实践课只默认归类到非马理论专业的思想政治理论课', () {
    const practice = GradeCourse(
      kth: 'practice',
      kcname: '思政实践课',
      xf: '2',
      kclbname: '思想政治理论课',
      zcj: '61',
      zcjname1: 'P',
    );
    final plan = _plan();
    final marxism = computeProgress(
      major: _major(plan, '2024', '马克思主义理论'),
      grades: const <GradeCourse>[practice],
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final philosophy = computeProgress(
      major: _major(plan, '2024', '哲学'),
      grades: const <GradeCourse>[practice],
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    expect(marxism.unmatched.map((course) => course.kth), contains('practice'));
    expect(philosophy.assigned['practice'], '通识模块/思想政治理论课');
  });

  test('三届全部专业都能算出进度且不抛异常', () {
    final plan = _plan();
    final grades = _grades();
    var count = 0;
    for (final year in plan.gradeList) {
      final majors = plan.years[year]!;
      expect(majors, isNotEmpty, reason: '$year 没有专业');
      for (final major in majors) {
        final result = computeProgress(
          major: major,
          grades: grades,
          overrides: const <String, String>{},
          manual: const <String, bool>{},
        );
        expect(result.required, greaterThan(0), reason: '$year ${major.name}');
        expect(result.ratio.isNaN, isFalse, reason: '$year ${major.name}');
        // 同一门课只能落进一个子项，不能既计入又算待归类。
        final placed = result.allItems.fold<int>(
          0,
          (sum, item) => sum + item.courses.length,
        );
        expect(
          placed + result.unmatched.length,
          grades.length,
          reason: '$year ${major.name}',
        );
        count++;
      }
    }
    expect(count, greaterThan(200));
  });

  test('不及格课程不计学分，重修通过后覆盖旧记录', () {
    const failed = GradeCourse(
      kth: '1',
      kcname: '高等数学',
      xf: '3',
      zcj: '52',
      zcjname1: '52',
    );
    const failGrade = GradeCourse(
      kth: '2',
      kcname: '大学物理',
      xf: '2',
      zcj: '40',
      zcjname1: 'F',
    );
    const passed = GradeCourse(
      kth: '3',
      kcname: '高等数学',
      xf: '3',
      zcj: '81',
      zcjname1: '81',
    );
    // P/F 课通过时学校给的 zcj 是 61，不能当成不及格。
    const pf = GradeCourse(
      kth: '4',
      kcname: '新生研讨课',
      xf: '1',
      zcj: '61',
      zcjname1: 'P',
    );

    expect(isCourseFailed(failed), isTrue);
    expect(isCourseFailed(failGrade), isTrue);
    expect(isCourseFailed(passed), isFalse);
    expect(isCourseFailed(pf), isFalse);
    expect(courseCredits(failed), 0);
    expect(courseCredits(passed), 3);

    // 高等数学挂了一次又修过：旧记录被覆盖，只留通过的那条。
    final kept = dropCoveredFailures(<GradeCourse>[failed, failGrade, passed]);
    expect(kept.length, 2);
    expect(kept.any((c) => c.kth == '1'), isFalse);
    expect(kept.any((c) => c.kth == '2'), isTrue);
  });

  test('不及格课程不会让模块进度虚高', () {
    final plan = _plan();
    final major = _major(plan, '2024', '马克思主义理论');
    const good = GradeCourse(
      kth: '1',
      kcname: '思想道德与法治',
      xf: '3',
      kclbname: '思想政治理论课',
      zcj: '90',
      zcjname1: '90',
    );
    const bad = GradeCourse(
      kth: '2',
      kcname: '中国近现代史纲要',
      xf: '3',
      kclbname: '思想政治理论课',
      zcj: '45',
      zcjname1: '45',
    );
    final result = computeProgress(
      major: major,
      grades: const <GradeCourse>[good, bad],
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final item = result.allItems.firstWhere((i) => i.item.name == '思想政治理论课');
    expect(item.courses.length, 2);
    // 两门各 3 学分，挂掉的那门只算 0。
    expect(item.earned, 3);
  });

  test('超额归类课程保留实际学分，但模块只计到子项上限', () {
    final plan = _plan();
    final major = _major(plan, '2025', '马克思主义理论');
    const first = GradeCourse(
      kth: 'beauty-1',
      kcname: '美育课程甲',
      xf: '2',
      kclbname: '美育课程',
      zcj: '80',
      zcjname1: '80',
    );
    const second = GradeCourse(
      kth: 'beauty-2',
      kcname: '美育实践',
      xf: '1',
      kclbname: '美育课程',
      zcj: '61',
      zcjname1: 'P',
    );
    final result = computeProgress(
      major: major,
      grades: const <GradeCourse>[first, second],
      overrides: const <String, String>{},
      manual: const <String, bool>{},
    );
    final beauty = result.allItems.firstWhere(
      (item) => item.item.name == '美育课程',
    );
    expect(beauty.earned, 3);
    expect(beauty.countedCredits, 2);
    expect(beauty.excessCredits, 1);
  });

  testWidgets('未选专业时不出进度数据，只提示先选专业', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => CurriculumPlan.load());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gradesProvider.overrideWith((ref) => _FakeGrades(_grades())),
          settingsProvider.overrideWith((ref) => _FakeSettings()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: ProgressPage()),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('修读进度'), findsOneWidget);
    expect(find.text('先选择专业，再查看修读进度'), findsOneWidget);
    expect(find.text('通识模块'), findsNothing);
    // 合规提示常驻；另外两则页首通知仍允许用户按需关闭。
    expect(find.text('不再显示'), findsNWidgets(2));
  });

  testWidgets('修读进度页可渲染并显示专业与模块', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 预热资源缓存：rootBundle 读盘在测试环境不会随 pump 推进，
    // 先走真实异步把 JSON 读进来，页面首帧就能直接命中缓存。
    await tester.runAsync(() async {
      await CurriculumPlan.load();
      // 页面刻意不替用户挑专业，这里模拟“上次已选过马理论”。
      await ProgressStore.saveMajor('2024', '马克思主义理论');
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gradesProvider.overrideWith((ref) => _FakeGrades(_grades())),
          settingsProvider.overrideWith((ref) => _FakeSettings()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: ProgressPage()),
        ),
      ),
    );
    // 页面首帧在加载资源，CircularProgressIndicator 是无限动画，
    // 用 pumpAndSettle 会一直等下去，这里按固定节拍推进到数据就位。
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('修读进度'), findsOneWidget);
    expect(find.text('马克思主义理论'), findsWidgets);
    expect(find.text('通识模块'), findsWidgets);
    expect(find.text('专业模块'), findsWidgets);
    // 待归类分组必须出现在页面上，供用户手工归类。
    expect(find.text('待归类课程'), findsOneWidget);

    final gates = FeatureGateService.instance;
    final original = Map<String, bool>.of(gates.states.value);
    addTearDown(() => gates.states.value = original);
    gates.applyLocalProgressFlags({
      FeatureGateService.flag1100CareerHours: false,
      FeatureGateService.flag1101PolicyPoints: false,
    });
    await tester.pump();
    expect(find.text('形势与政策讲座'), findsOneWidget);
    expect(find.text('形势与政策研讨'), findsOneWidget);
    expect(find.text('积分待查询，要求获得80积分'), findsNothing);

    gates.applyLocalProgressFlags({
      FeatureGateService.flag1100CareerHours: true,
      FeatureGateService.flag1101PolicyPoints: true,
    });
    await tester.pump();
    expect(find.text('积分待查询，要求获得80积分'), findsNWidgets(2));
    // 已去除查询按钮，仅保留手动确认
    expect(find.widgetWithText(TextButton, '查询'), findsNothing);
    expect(find.text('我已手动确认'), findsOneWidget);

    // 活动积分查到结果后自动同步填入形势与政策
    final prevPrefs = AppPrefsStorage.debugFilePath;
    final tmp = Directory.systemTemp.createTempSync('pp_sync_test_');
    AppPrefsStorage.debugFilePath = '${tmp.path}/prefs.json';
    AppPrefsStorage.reload();
    addTearDown(() {
      PolicyPoints.setCacheForTesting('2024200000', null);
      AppPrefsStorage.debugFilePath = prevPrefs;
      AppPrefsStorage.reload();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    PolicyPoints.setCacheForTesting('2024200000', (lecture: 48, seminar: 36));
    await tester.pump();
    expect(find.text('已获得48积分，要求获得80积分'), findsOneWidget);
    expect(find.text('已获得36积分，要求获得80积分'), findsOneWidget);
  });
  test('2025/2026 级拔尖创新及双学位培养方案已纳入且独立核算', () {
    final plan = _plan();
    expect(plan.years['2024']!.length, 126);
    expect(plan.years['2025']!.length, 114);
    expect(plan.years['2026']!.length, 121);

    final philosophy25 = _major(plan, '2025', '哲学拔尖人才班');
    expect(philosophy25.total, 124);
    expect(philosophy25.modules.map((m) => m.name), ['立本模块', '专业模块', '卓越模块']);
    expect(
      philosophy25.courseCategories[normalizeCourseTitle('大学英语听说Ⅱ')],
      '立本模块/公共外语课',
    );

    // 同一项目两个方向独立成方案，学分互不覆盖。
    final smart25 = _major(plan, '2025', '数据计算及应用拔尖人才班（智能科学）');
    final data25 = _major(plan, '2025', '数据计算及应用拔尖人才班（数据智能）');
    expect(smart25.total, 149);
    expect(data25.total, 149);
    Map<String, double> professional(PlanMajor m) => {
      for (final it in m.modules.singleWhere((x) => x.name == '专业模块').items)
        it.name: it.credits,
    };
    expect(professional(smart25)['专业核心课'], 46);
    expect(professional(smart25)['专业选修课'], 16);
    expect(professional(data25)['专业核心课'], 44);
    expect(professional(data25)['专业选修课'], 18);

    // 历史学类两个方向沿用同一套课程目录，但培养要求分别核算。
    final history25 = _major(plan, '2025', '历史学类拔尖人才班·历史学（含世界史）');
    final archaeology25 = _major(plan, '2025', '历史学类拔尖人才班·考古学');
    expect(history25.total, 135);
    expect(archaeology25.total, 135);
    expect(history25.modules.singleWhere((m) => m.name == '卓越模块').credits, 14);
    expect(
      archaeology25.modules.singleWhere((m) => m.name == '卓越模块').credits,
      22,
    );

    // 2026 级按第一外语分叉的项目独立核算。
    final lawEn = _major(plan, '2026', '“涉外法治”创新人才班（英语）');
    final lawOther = _major(plan, '2026', '“涉外法治”创新人才班（非通用语种）');
    expect(lawEn.total, 168);
    expect(lawOther.total, 172);
    expect(professional(lawEn)['专业核心课'], 64);
    expect(professional(lawEn)['专业选修课'], 24);
    expect(professional(lawOther)['专业核心课'], 74);
    expect(professional(lawOther)['专业选修课'], 20);

    final globalEn = _major(plan, '2026', '“全球治理”创新人才班（英语）');
    final globalOther = _major(plan, '2026', '“全球治理”创新人才班（非通用语种）');
    expect(globalEn.total, 154);
    expect(globalOther.total, 154);
    expect(professional(globalEn)['专业核心课'], 72);
    expect(professional(globalEn)['专业选修课'], 24);
    expect(professional(globalOther)['专业核心课'], 82);
    expect(professional(globalOther)['专业选修课'], 16);

    // 国际学生项目曾把相邻行学分粘成“216”，应按原文计 2 学分。
    final intl = _major(plan, '2026', '中意美三学位管理学战略人才班（国际学生）');
    expect(intl.total, 129);
    final intlItems = {
      for (final mod in intl.modules)
        for (final it in mod.items) it.name: it.credits,
    };
    expect(intlItems['中国概况课程'], 2);
    expect(intlItems['汉语类课程'], 16);

    // 新增方案每门子项都不重名，且模块与总学分闭合。
    final baseNames = <String>{
      for (final y in ['2024', '2025', '2026'])
        for (final m in _plan().years[y]!)
          if (!m.name.contains('拔尖') &&
              !m.name.contains('创新人才班') &&
              !m.name.contains('战略人才班'))
            m.name,
    };
    for (final year in ['2025', '2026']) {
      for (final major in plan.years[year]!) {
        if (baseNames.contains(major.name)) continue;
        expect(major.modules, isNotEmpty);
        expect(
          major.total,
          closeTo(major.modules.fold<double>(0, (s, m) => s + m.credits), 0.01),
        );
        final keys = <String>{};
        for (final mod in major.modules) {
          expect(
            mod.credits,
            closeTo(mod.items.fold<double>(0, (s, it) => s + it.credits), 0.01),
            reason: '${major.name}/${mod.name}',
          );
          for (final it in mod.items) {
            expect(
              keys.add('${mod.name}/${it.name}'),
              isTrue,
              reason: '${major.name}/${mod.name}/${it.name}',
            );
          }
        }
      }
    }
  });

  test('拔尖方案课程体系映射修复后在修课程可精准匹配', () {
    final plan = _plan();
    final philosophy25 = _major(plan, '2025', '哲学拔尖人才班');
    expect(
      matchRequirementForCourse(
        name: '大学英语听说Ⅱ',
        major: philosophy25,
      ).requirementId,
      '立本模块/公共外语课',
    );
    expect(
      matchRequirementForCourse(
        name: '学术研究与写作',
        major: philosophy25,
      ).requirementId,
      '卓越模块/专业特色创新训练',
    );
    final history25 = _major(plan, '2025', '历史学类拔尖人才班·历史学（含世界史）');
    expect(
      matchRequirementForCourse(
        name: '中国历史人文地理',
        major: history25,
      ).requirementId,
      '专业模块/专业选修课',
    );
  });

  test('课程体系小节标题与外文课程不能被归入错误子项', () {
    final plan = _plan();
    final english24 = _major(plan, '2024', '英语');
    expect(
      matchRequirementForCourse(name: '英语演讲', major: english24).requirementId,
      '通识模块/公共外语课',
    );
    expect(
      matchRequirementForCourse(name: '大学英语综合A', major: english24).requirementId,
      '通识模块/公共外语课',
    );

    final frenchMajor25 = _major(plan, '2025', '数学与应用数学（中法学院）');
    expect(
      matchRequirementForCourse(
        name: '人工智能与数据技术基础',
        major: frenchMajor25,
      ).requirementId,
      '立本模块/人工智能与数据技术平台课',
    );
    expect(frenchMajor25.courseCategories.containsKey('学分'), isFalse);

    final news25 = _major(plan, '2025', '国际新闻传播战略人才班');
    expect(
      matchRequirementForCourse(
        name: '人工智能与数据技术基础',
        major: news25,
      ).requirementId,
      '立本模块/人工智能与数据技术平台课',
    );
    expect(news25.courseCategories.containsKey('学分'), isFalse);

    final finance25 = _major(plan, '2025', '金融学');
    expect(
      matchRequirementForCourse(name: '英语演讲', major: finance25).requirementId,
      '立本模块/公共外语课',
    );
  });

  test('拔尖方案成绩单归类支持 2025 传统思政与 2026 思政课拆分', () {
    final plan = _plan();
    final p25 = _major(plan, '2025', '哲学拔尖人才班');
    final r25 = computeProgress(
      major: p25,
      grades: [
        GradeCourse(
          kth: 'a1',
          kcname: '思想道德与法治',
          xf: '3',
          kclbname: '思想政治理论课',
          zcj: '90',
        ),
        GradeCourse(
          kth: 'a2',
          kcname: '专业核心课示例',
          xf: '4',
          kclbname: '专业核心课',
          zcj: '90',
        ),
      ],
      overrides: const {},
      manual: const {},
    );
    expect(r25.earned, 7);
    expect(r25.unmatched, isEmpty);

    final p26 = _major(plan, '2026', '哲学拔尖人才班');
    final r26 = computeProgress(
      major: p26,
      grades: [
        GradeCourse(
          kth: 'b1',
          kcname: '习近平新时代中国特色社会主义思想概论',
          xf: '3',
          kclbname: '思政课',
          zcj: '90',
        ),
        GradeCourse(
          kth: 'b2',
          kcname: '专业核心课示例',
          xf: '4',
          kclbname: '专业核心课',
          zcj: '90',
        ),
      ],
      overrides: const {},
      manual: const {},
    );
    expect(r26.earned, 7);
    expect(r26.unmatched, isEmpty);
    final politics = r26.allItems.firstWhere((it) => it.item.name == '思政课');
    expect(politics.required, 12); // 14 学分中拆出形势与政策 2 学分
    expect(politics.courses.single.kth, 'b1');
    final current = r26.allItems.firstWhere((it) => it.item.name == '形势与政策');
    expect(current.required, 2);
    expect(current.courses, isEmpty);
  });

  test('2024 级拔尖创新及双学位方案已纳入并兼容四大模块', () {
    final plan = _plan();
    final philosophy = _major(plan, '2024', '哲学强基班');
    expect(philosophy.total, 129);
    expect(philosophy.modules.map((m) => m.name).toList(), [
      '通识模块',
      '专业模块',
      '创新训练与科学研究',
      '素质拓展与发展指导',
    ]);
    double itemCredits(PlanMajor major, String module, String item) => major
        .modules
        .firstWhere((m) => m.name == module)
        .items
        .firstWhere((i) => i.name == item)
        .credits;
    expect(itemCredits(philosophy, '通识模块', '公共外语'), 6);
    expect(itemCredits(philosophy, '通识模块', '通识课程群'), 9);
    expect(itemCredits(philosophy, '专业模块', '学科基础课'), 32);
    expect(itemCredits(philosophy, '创新训练与科学研究', '专业实习'), 4);

    // 表格合并单元格导致的连写子项名应被正确拆分并归属正确模块。
    final physics = _major(plan, '2024', '物理学拔尖班（含严济慈物理学英才班）');
    expect(physics.total, 158);
    expect(itemCredits(physics, '创新训练与科学研究', '研究训练'), 2);
    expect(itemCredits(physics, '创新训练与科学研究', '科研实践训练'), 6);
    expect(itemCredits(physics, '创新训练与科学研究', '毕业论文'), 4);
    expect(itemCredits(physics, '素质拓展与发展指导', '公共选修课'), 2);
    expect(itemCredits(physics, '素质拓展与发展指导', '军事课'), 4);
    expect(itemCredits(physics, '素质拓展与发展指导', '志愿服务'), 2);

    final chemistry = _major(plan, '2024', '化学拔尖班');
    expect(chemistry.total, 150);
    expect(itemCredits(chemistry, '通识模块', '思想政治理论课'), 21);
    expect(itemCredits(chemistry, '通识模块', '通识课程群'), 12);
    expect(itemCredits(chemistry, '通识模块', '公共外语'), 6);

    final bigData = _major(plan, '2024', '“大数据技术—农林经济管理”双学士学位复合型人才培养项目');
    expect(bigData.total, 167);
    expect(itemCredits(bigData, '创新训练与科学研究', '“卓越三农”综合训练'), 4);
    expect(itemCredits(bigData, '素质拓展与发展指导', '公共选修课'), 2);
    expect(itemCredits(bigData, '素质拓展与发展指导', '军事课'), 4);

    final statAdmin = _major(plan, '2024', '“统计—公共管理”双学士学位复合型人才培养项目');
    expect(statAdmin.total, 169);
    expect(itemCredits(statAdmin, '专业模块', '部类共同课'), 20);
    expect(itemCredits(statAdmin, '专业模块', '部类基础课'), 35);
    expect(itemCredits(statAdmin, '通识模块', '公共外语'), 6);

    final worldHistory = _major(plan, '2024', '历史学类强基班·世界史专业方向');
    expect(worldHistory.total, 139);
    expect(itemCredits(worldHistory, '通识模块', '数据与信息技术平台课'), 2);
    expect(itemCredits(worldHistory, '通识模块', '通识课程群'), 9);

    // 本研贯通培养模块单独核验，不计入本科总学分。
    final turing = _major(plan, '2024', '图灵计算机拔尖班');
    expect(turing.total, 156);
    final postgraduate = turing.modules.firstWhere((m) => m.name == '本研贯通培养模块');
    expect(postgraduate.countsTowardOverall, isFalse);
    final result = computeProgress(
      major: turing,
      grades: [
        GradeCourse(
          kth: 't1',
          kcname: '本研贯通课程',
          xf: '4',
          kclbname: '本研贯通课',
          zcj: '90',
        ),
        GradeCourse(
          kth: 't2',
          kcname: '专业核心课示例',
          xf: '4',
          kclbname: '专业核心课',
          zcj: '90',
        ),
      ],
      overrides: const <String, String>{'t1': '本研贯通培养模块/本研贯通课'},
      manual: const <String, bool>{},
    );
    expect(result.earned, 4);
    expect(
      result.allItems
          .firstWhere((it) => it.item.name == '本研贯通课')
          .courses
          .single
          .kth,
      't1',
    );
  });
}
