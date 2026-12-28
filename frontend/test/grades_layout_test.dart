import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/core/utils/semester_order.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/views/grades/grades_page.dart';
import 'package:grademonitor/views/grades/semester_gpa_trend_chart.dart';

import 'support/test_storage_isolation.dart';

class _FakeGrades extends GradesNotifier {
  _FakeGrades(List<GradeCourse> list) : super(ApiClient()) {
    state = AsyncValue.data(list);
  }
  @override
  Future<void> fetchGrades() async {}
}

List<GradeCourse> _loadGrades() {
  final raw = File('test/fixtures/grades_52.json').readAsStringSync();
  return (jsonDecode(raw) as List)
      .map((e) => GradeCourse.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<void> _pumpPage(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        gradesProvider.overrideWith((ref) => _FakeGrades(_loadGrades())),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(body: GradesPage()),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 200));
}

Rect _rectOf(Element e) {
  final box = e.renderObject! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('gm_grade_ui_');
    TestStorageIsolation.install(dataDir: dir.path);
  });
  tearDown(() {
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    dir.deleteSync(recursive: true);
  });

  testWidgets('搜索仅改变课程列表，清除后恢复且复用趋势数据', (tester) async {
    await _pumpPage(tester, const Size(1440, 900));
    List<SemesterGpaPoint> points() => tester.widget<SemesterGpaTrendChart>(
      find.byType(SemesterGpaTrendChart),
    ).points;
    final before = points();
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'no-such-course-000');
    await tester.pump();
    expect(find.text('无匹配结果'), findsOneWidget);
    expect(points(), same(before));
    await tester.enterText(field, '');
    await tester.pump();
    expect(find.byType(DataTable), findsNWidgets(2));
    expect(points(), same(before));
  });

  testWidgets('默认窗口扣除侧栏后筛选栏仍为一行且输入框等高', (tester) async {
    await _pumpPage(tester, const Size(888, 720));
    Rect frame(String name) =>
        tester.getRect(find.byKey(ValueKey('grades-$name-frame')));
    final search = frame('search');
    final semester = frame('semester');
    final scope = frame('scope');
    final core = tester.getRect(find.textContaining('核心课数：'));
    expect(search.top, semester.top);
    expect(search.top, scope.top);
    expect(search.bottom, semester.bottom);
    expect(search.bottom, scope.bottom);
    expect(core.center.dy, closeTo(search.center.dy, 0.5));
    expect(core.left, greaterThan(scope.right));
    expect(core.right, lessThanOrEqualTo(888 - 28));
    expect(tester.takeException(), isNull);
  });

  testWidgets('表格铺满内容区、与统计卡对齐、无横向滚动', (tester) async {
    await _pumpPage(tester, const Size(1440, 900));

    final tables = find.byType(DataTable).evaluate().map(_rectOf).toList();
    expect(tables.length, 2, reason: '表头表 + 数据表');
    // 两表列宽必须一致，否则表头与数据列错位
    expect(tables[0].width, closeTo(tables[1].width, 0.01));

    final statsCard = _rectOf(
      find.byKey(const ValueKey('grades-compact-overview')).evaluate().first,
    );

    // 表格容器有 1px 边框，故表格比统计卡左右各内缩 1px 即为精确对齐
    expect(tables[0].left, closeTo(statsCard.left + 1, 1.01));
    expect(tables[0].right, closeTo(statsCard.right - 1, 1.01));
    // 铺满：表格宽度应等于内容区宽度 − 左右外边距 − 边框
    expect(tables[0].width, closeTo(1440 - 28 * 2 - 2, 1.01));

    // 正常窗口下不应出现横向滚动
    final hScroll = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
        )
        .evaluate();
    for (final e in hScroll) {
      final st = (e as StatefulElement).state as ScrollableState;
      expect(
        st.position.maxScrollExtent,
        closeTo(0, 0.01),
        reason: '正常窗口宽度下不应有横向滚动条',
      );
    }
  });

  for (final w in [1100.0, 1280.0, 1600.0, 1920.0, 2560.0]) {
    testWidgets('窗口宽 ${w.toInt()} 时表格精确铺满且与统计卡对齐', (tester) async {
      await _pumpPage(tester, Size(w, 900));
      final tables = find.byType(DataTable).evaluate().map(_rectOf).toList();
      expect(tables.length, 2);
      expect(tables[0].width, closeTo(tables[1].width, 0.01));
      final statsCard = _rectOf(
        find.byKey(const ValueKey('grades-compact-overview')).evaluate().first,
      );
      expect(tables[0].left, closeTo(statsCard.left + 1, 1.01));
      expect(tables[0].right, closeTo(statsCard.right - 1, 1.01));
      expect(tables[0].width, closeTo(w - 28 * 2 - 2, 1.01));
    });
  }

  testWidgets('各学期统计排除 PF 制课程，概览行已移除', (tester) async {
    await _pumpPage(tester, const Size(1440, 900));
    // 概览行（合计/PF 门数）已按设计要求移除，只保留各学期卡片
    expect(find.textContaining('按学期统计'), findsNothing);
    expect(find.textContaining('合计 52 门'), findsNothing);
    expect(find.textContaining('PF 6 门'), findsNothing);
    // 各学期口径（与教务 sumxf/pjxfjd 一致；PF 课程仍不计入 GPA）
    final points = tester.widget<SemesterGpaTrendChart>(
      find.byType(SemesterGpaTrendChart),
    ).points;
    final byTerm = {for (final point in points) point.term: point};
    final fall = byTerm['2025-2026学年秋季学期']!;
    expect(fall.count, 14);
    expect(fall.credits, 26);
    expect(fall.gpa, closeTo(98.4 / 26, 1e-9));
    expect(byTerm['2024-2025学年秋季学期']!.gpa, closeTo(66.4 / 19, 1e-9));
    expect(byTerm['2024-2025学年国际小学期']!.gpa, closeTo(3.70, 1e-9));
  });

  testWidgets('窄窗口下退回最小列宽并由横向滚动兜底', (tester) async {
    await _pumpPage(tester, const Size(760, 900));
    final tables = find.byType(DataTable).evaluate().map(_rectOf).toList();
    expect(tables.length, 2);
    expect(tables[0].width, closeTo(tables[1].width, 0.01));
    // 列宽被压到下限后仍超宽，此时允许横向滚动
    expect(tables[0].width, greaterThan(760 - 28 * 2 - 2 - 1));
  });

  testWidgets('PF 制课程不显示 1.0 绩点，显示绿色 P 与红色 F（不改原始字段）', (tester) async {
    final pfCourses = <GradeCourse>[
      const GradeCourse(
        kth: 'pf-pass',
        kcname: '军事技能训练',
        xf: '2.0',
        jd: '2.0',
        zcj: '通过',
        zcjname1: 'P',
        xnxq: '2025-2026学年秋季学期',
      ),
      const GradeCourse(
        kth: 'pf-fail',
        kcname: '游泳达标测试',
        xf: '1.5',
        jd: '0.0',
        zcj: '不通过',
        zcjname1: 'F',
        xnxq: '2025-2026学年秋季学期',
      ),
    ];

    for (final size in const [Size(390, 844), Size(1440, 900)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            gradesProvider.overrideWith((ref) => _FakeGrades(pfCourses)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const Scaffold(body: GradesPage()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('1.0'), findsNothing);
      final pText = tester.widget<Text>(find.text('P').first);
      final fText = tester.widget<Text>(find.text('F').first);
      expect(pText.style?.color, const Color(0xFF10B981));
      expect(fText.style?.color, const Color(0xFFEF4444));
    }
    expect(pfCourses.first.jd, '2.0');
  });

  testWidgets('成绩单默认按新学年在上、国际小学期>春季>秋季排列成绩与学期选项', (tester) async {
    final mixedCourses = <GradeCourse>[
      const GradeCourse(kth: 'c1', kcname: '旧秋课', xnxq: '2024-2025学年秋季学期', xf: '2', jd: '8', zcj: '90'),
      const GradeCourse(kth: 'c2', kcname: '旧春课', xnxq: '2024-2025学年春季学期', xf: '2', jd: '8', zcj: '90'),
      const GradeCourse(kth: 'c3', kcname: '旧小课', xnxq: '2024-2025学年国际小学期', xf: '1', jd: '4', zcj: '90'),
      const GradeCourse(kth: 'c4', kcname: '新秋课', xnxq: '2025-2026学年秋季学期', xf: '2', jd: '8', zcj: '90'),
      const GradeCourse(kth: 'c5', kcname: '新春课', xnxq: '2025-2026学年春季学期', xf: '2', jd: '8', zcj: '90'),
      const GradeCourse(kth: 'c6', kcname: '新小课', xnxq: '2025-2026学年国际小学期', xf: '1', jd: '4', zcj: '90'),
    ];

    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          gradesProvider.overrideWith((ref) => _FakeGrades(mixedCourses)),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(body: GradesPage()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    final orderedNames = ['新小课', '新春课', '新秋课', '旧小课', '旧春课', '旧秋课'];
    for (var i = 0; i < orderedNames.length - 1; i++) {
      final topY = tester.getTopLeft(find.text(orderedNames[i])).dy;
      final nextY = tester.getTopLeft(find.text(orderedNames[i + 1])).dy;
      expect(topY, lessThan(nextY), reason: '${orderedNames[i]} should appear above ${orderedNames[i + 1]}');
    }

    // 下拉选项也按相同顺序排列
    final dropdown = tester.widget<DropdownButton<String>>(find.byType(DropdownButton<String>).first);
    expect(
      dropdown.items!.map((e) => e.value).toList(),
      <String>[
        '全部',
        ...SemesterOrder.sortDesc(mixedCourses.map((c) => c.xnxq).toSet()),
      ],
    );
  });

  testWidgets('移动端整合概览、计算器入口、圆角统一与趋势图交互', (tester) async {
    await _pumpPage(tester, const Size(390, 844));
    await tester.pump(const Duration(milliseconds: 700));

    // 1. 单个大圆角概览容器，圆角严格复用 AppShape.outer
    final overviewContainer = tester.widget<Container>(
      find.byKey(const ValueKey('grades-compact-overview')),
    );
    expect(
      (overviewContainer.decoration as BoxDecoration).borderRadius,
      AppShape.outer,
    );

    // 2. 两列大数字 + 三列紧凑指标 + 趋势图存在
    expect(find.byKey(const ValueKey('grades-gpa-trend-chart')), findsOneWidget);
    expect(find.text('平均绩点'), findsOneWidget);
    expect(find.text('核心绩点'), findsOneWidget);
    expect(find.text('班级排名'), findsOneWidget);
    expect(find.text('专业排名'), findsOneWidget);
    expect(find.text('修读课程'), findsOneWidget);

    // 3. 原独立抽取计算卡片已移除，右上角出现计算器图标
    expect(find.text('抽取计算'), findsNothing);
    expect(find.byKey(const ValueKey('grades-calculator-button')), findsOneWidget);

    // 4. 搜索框与下拉框圆角统一为 AppShape.outer 且等高
    for (final name in ['search', 'semester', 'scope']) {
      final frame = tester.widget<Container>(
        find.byKey(ValueKey('grades-$name-frame')),
      );
      expect((frame.decoration as BoxDecoration).borderRadius, AppShape.outer);
    }
    final searchRect = tester.getRect(find.byKey(const ValueKey('grades-search-frame')));
    final semRect = tester.getRect(find.byKey(const ValueKey('grades-semester-frame')));
    final scopeRect = tester.getRect(find.byKey(const ValueKey('grades-scope-frame')));
    expect(searchRect.height, semRect.height);
    expect(semRect.height, scopeRect.height);

    // 5. 点击趋势图节点筛选，再次点击取消筛选
    final nodeFinder = find.byKey(
      const ValueKey('grades-trend-node-2025-2026学年秋季学期'),
    );
    await tester.ensureVisible(nodeFinder);
    await tester.tap(nodeFinder);
    await tester.pump();
    String selectedTerm() => tester.widget<SemesterGpaTrendChart>(
      find.byType(SemesterGpaTrendChart),
    ).selectedTerm;
    expect(selectedTerm(), '2025-2026学年秋季学期');

    await tester.tap(nodeFinder);
    await tester.pump();
    expect(selectedTerm(), '全部');

    // 6. 长按节点查看完整学期详情弹窗
    await tester.longPress(nodeFinder);
    await tester.pumpAndSettle();
    expect(find.text('计入学分'), findsOneWidget);
    expect(find.text('学期绩点'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    // 7. 滚回顶部后点击右上角计算器按钮打开抽取计算弹窗
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('grades-calculator-button')));
    await tester.pumpAndSettle();
    expect(find.text('抽取计算'), findsOneWidget);
    expect(find.text('选中学期均绩'), findsOneWidget);
    expect(find.text('核心课均绩'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('趋势图简称格式化与稳定纵轴映射', () {
    expect(SemesterGpaTrendChart.formatShortTerm('2024-2025学年秋季学期'), '24-25\n秋季');
    expect(SemesterGpaTrendChart.formatShortTerm('2024-2025学年春季学期'), '24-25\n春季');
    expect(SemesterGpaTrendChart.formatShortTerm('2024-2025学年国际小学期'), '国际\n小学期');

    final narrowRange = SemesterGpaTrendChart.computeYRange(const [
      SemesterGpaPoint(term: 'a', count: 5, credits: 10, gpa: 3.70),
      SemesterGpaPoint(term: 'b', count: 5, credits: 10, gpa: 3.75),
    ]);
    expect(narrowRange.max - narrowRange.min, closeTo(0.9, 0.01));
  });
}
