import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/planning/in_progress_service.dart';
import 'package:grademonitor/backend/service/planning/planning_snapshot.dart';
import 'package:grademonitor/backend/service/planning/planning_store.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/views/progress/progress_core.dart';

PlanMajor _major() => const PlanMajor(
  name: '测试专业',
  total: 12,
  modules: [
    PlanModule(
      name: '专业模块',
      credits: 8,
      items: [
        PlanItem(name: '专业核心课', credits: 5),
        PlanItem(name: '专业选修课', credits: 3),
      ],
    ),
    PlanModule(
      name: '通识模块',
      credits: 4,
      items: [
        PlanItem(name: '数学', credits: 2),
        PlanItem(name: '大学英语', credits: 2),
      ],
    ),
  ],
);

GradeCourse _g({String kth = 'g1', String name = '专业核心甲', String xf = '3', String category = '专业核心课'}) =>
    GradeCourse(kth: kth, kcname: name, xf: xf, kclbname: category, zcj: '90');

InProgressCourse _ip({
  String kth = 'p1',
  String name = '专业核心乙',
  double credit = 2,
  String? manual,
  String? matched,
  bool expected = true,
  String grade = '',
}) => InProgressCourse(
  kth: kth,
  name: name,
  credit: credit,
  semester: '2024-2025-1',
  matchedRequirementId: matched,
  manualRequirementId: manual,
  expectedCount: expected,
  simulatedGrade: grade,
);

ProgressResult _official({List<GradeCourse>? grades}) {
  final major = _major();
  return computeProgress(
    major: major,
    grades: grades ?? [_g()],
    overrides: const {},
    manual: const {},
  );
}

void main() {
  test('在修与模拟绝不计入正式已获学分与 ProgressResult.earned', () {
    final official = _official();
    final earned = official.earned;
    expect(earned, 3);
    final estimate = computePlanningEstimate(
      official: official,
      courses: [
        _ip(manual: '专业模块/专业核心课', credit: 2, grade: '95'),
        _ip(kth: 'p2', manual: '通识模块/数学', credit: 2, grade: 'A'),
      ],
    );
    expect(official.earned, earned, reason: '正式统计保持不变');
    expect(estimate.officialEarned, earned);
    expect(estimate.officialRequired, 12);
    expect(estimate.officialRatio, earned / 12);
    expect(estimate.inProgressCount, 2);
    expect(estimate.inProgressCredits, 4);
    expect(estimate.includedCount, 2);
    expect(estimate.expectedAdditionalCredits, 4);
    expect(estimate.expectedEarned, earned + 4);
    expect(estimate.pendingLinkCount, 0);
    expect(estimate.expectedByItem['专业模块/专业核心课'], 2);
  });

  test('仅估计：未关联、多候选、不预计计入、关闭计入的模块都不增加预计学分', () {
    final official = _official();
    final estimate = computePlanningEstimate(
      official: official,
      courses: [
        _ip(kth: 'unlinked', name: '陌生课程', credit: 4),
        _ip(kth: 'off', manual: '专业模块/专业核心课', credit: 2, expected: false),
        _ip(kth: 'badkey', manual: '不存在/子项', credit: 2),
      ],
    );
    expect(estimate.officialEarned, 3);
    expect(estimate.inProgressCount, 3);
    expect(estimate.inProgressCredits, 8);
    expect(estimate.expectedAdditionalCredits, 0);
    expect(estimate.includedCount, 0);
    expect(estimate.pendingLinkCount, 2);
    expect(estimate.expectedEarned, 3);
  });

  test('预计计入受子项剩余额度与培养方案总上限约束，不虚高超过要求', () {
    final official = _official();
    final estimate = computePlanningEstimate(
      official: official,
      courses: [
        _ip(kth: 'p1', manual: '专业模块/专业核心课', credit: 4),
        _ip(kth: 'p2', manual: '专业模块/专业核心课', credit: 4),
        _ip(kth: 'p3', manual: '通识模块/数学', credit: 10),
      ],
    );
    // 专业核心课正式 3/5，剩余额度 2；数学要求 2。
    expect(estimate.expectedByItem['专业模块/专业核心课'], 2);
    expect(estimate.expectedByItem['通识模块/数学'], 2);
    expect(estimate.expectedAdditionalCredits, 4);
    expect(estimate.expectedEarned, 7);
    expect(estimate.expectedEarned, lessThanOrEqualTo(official.required));
  });

  test('非总学分门类不增加预计学分', () {
    final major = const PlanMajor(name: '含单列模块', total: 5, modules: [
      PlanModule(name: '专业模块', credits: 5, items: [PlanItem(name: '专业核心课', credits: 5)]),
      PlanModule(name: '单列核验', credits: 2, countsTowardOverall: false, items: [PlanItem(name: '单列项', credits: 2)]),
    ]);
    final official = computeProgress(major: major, grades: [_g()], overrides: const {}, manual: const {});
    final estimate = computePlanningEstimate(
      official: official,
      courses: [_ip(manual: '单列核验/单列项', credit: 2)],
    );
    expect(estimate.expectedAdditionalCredits, 0);
    expect(estimate.expectedEarned, official.earned);
  });

  test('模拟绩点仅由带有效模拟成绩的在修课程按学分加权，无正式依赖', () {
    final official = _official();
    final estimate = computePlanningEstimate(
      official: official,
      courses: [
        _ip(kth: 'p1', credit: 3, grade: 'B+'), // 3.3
        _ip(kth: 'p2', credit: 1, grade: '85'), // 3.7
        _ip(kth: 'p3', credit: 2, grade: ''),
        _ip(kth: 'p4', credit: 2, grade: '合格'),
        _ip(kth: 'p5', credit: 2, grade: '乱七八糟'),
        _ip(kth: 'p6', credit: 2, grade: '59'), // 0.0 也计入
      ],
    );
    final expectedGpa = (3.3 * 3 + 3.7 * 1 + 0.0 * 2) / (3 + 1 + 2);
    expect(estimate.simulatedGpa, closeTo(expectedGpa, 1e-9));
    expect(estimate.simulatedCredits, 6);
    expect(estimate.simulatedGpaRounded, closeTo((expectedGpa * 100).round() / 100, 1e-9));
    expect(estimate.officialEarned, official.earned);
    final empty = computePlanningEstimate(official: official, courses: [_ip(grade: '')]);
    expect(empty.simulatedGpa, isNull);
    expect(empty.simulatedGpaRounded, isNull);
  });

  test('模拟成绩解析覆盖等级/百分制/合格/非法输入', () {
    expect(parseSimulatedGpa('A+'), 4.0);
    expect(parseSimulatedGpa('a-'), 3.7);
    expect(parseSimulatedGpa('B+'), 3.3);
    expect(parseSimulatedGpa('C-'), 1.7);
    expect(parseSimulatedGpa('优秀'), 4.0);
    expect(parseSimulatedGpa('良好'), 3.0);
    expect(parseSimulatedGpa('中等'), 2.0);
    expect(parseSimulatedGpa('及格'), 1.0);
    expect(parseSimulatedGpa('不及格'), 0.0);
    expect(parseSimulatedGpa('95'), 4.0);
    final v = parseSimulatedGradeValue('88.5');
    expect(v!.score, 88.5);
    expect(v.gpa, 3.7);
    expect(parseSimulatedGradeValue('59')!.gpa, 0.0);
    expect(parseSimulatedGradeValue('P')!.gpa, isNull);
    expect(parseSimulatedGradeValue('P')!.score, isNull);
    expect(parseSimulatedGradeValue('合格')!.gpa, isNull);
    expect(parseSimulatedGradeValue(''), isNull);
    expect(parseSimulatedGradeValue('101'), isNull);
    expect(parseSimulatedGradeValue('-1'), isNull);
    expect(parseSimulatedGradeValue('NaN'), isNull);
    expect(parseSimulatedGradeValue('abc'), isNull);
  });

  test('自动匹配仅在唯一命中时给结果：按名称优先、再按类别；多候选与未知为待手动关联', () {
    final major = _major();
    final byName = matchRequirementForCourse(name: '专业核心课', major: major);
    expect(byName.requirementId, '专业模块/专业核心课');
    final byCat = matchRequirementForCourse(name: '某门课', category: '大学英语', major: major);
    expect(byCat.requirementId, '通识模块/大学英语');
    final none = matchRequirementForCourse(name: '无关课程', category: '不存在类别', major: major);
    expect(none.unmatched, isTrue);
    expect(none.requirementId, isNull);
    final ambiguousMajor = const PlanMajor(name: '重名', total: 4, modules: [
      PlanModule(name: 'A', credits: 2, items: [PlanItem(name: '实践', credits: 2)]),
      PlanModule(name: 'B', credits: 2, items: [PlanItem(name: '实践', credits: 2)]),
    ]);
    final amb = matchRequirementForCourse(name: '实践', major: ambiguousMajor);
    expect(amb.ambiguous, isTrue);
    expect(amb.requirementId, isNull);
    expect(amb.candidates.length, 2);
    final applied = applyAutoMatch(_ip(name: '专业核心课'), major);
    expect(applied.matchedRequirementId, '专业模块/专业核心课');
    expect(applyAutoMatch(applied, major).manualRequirementId, isNull);
  });

  test('手动关联保存与清除、预计计入开关、模拟成绩服务链路', () {
    final major = _major();
    var overlay = PlanningOverlay();
    overlay = InProgressService.addCourse(overlay, _ip(kth: 'p1', name: '某课程', credit: 2), major: major);
    expect(overlay.byKth('p1')!.matchedRequirementId, isNull);
    expect(overlay.byKth('p1')!.needsManualLink, isTrue);
    overlay = InProgressService.link(overlay, 'p1', '通识模块/数学', major: major);
    expect(overlay.byKth('p1')!.manualRequirementId, '通识模块/数学');
    expect(overlay.byKth('p1')!.requirementId, '通识模块/数学');
    expect(overlay.byKth('p1')!.needsManualLink, isFalse);
    // 非法 key 清除手动关联（回到自动匹配结果，这里没有自动匹配）
    overlay = InProgressService.link(overlay, 'p1', '不存在/项', major: major);
    expect(overlay.byKth('p1')!.manualRequirementId, isNull);
    // null 显式选择“未匹配（不计入）”，优先级等同手动关联，不再等待自动匹配
    overlay = InProgressService.link(overlay, 'p1', null, major: major);
    expect(overlay.byKth('p1')!.manualRequirementId, isNull);
    expect(overlay.byKth('p1')!.manualUnlinked, isTrue);
    expect(overlay.byKth('p1')!.requirementId, isNull);
    expect(overlay.byKth('p1')!.needsManualLink, isFalse);
    // 第二次手动关联 → 清空自动匹配后手动结果保留
    overlay = InProgressService.link(overlay, 'p1', '专业模块/专业选修课', major: major);
    expect(overlay.byKth('p1')!.requirementId, '专业模块/专业选修课');
    overlay = InProgressService.rematch(overlay, major);
    expect(overlay.byKth('p1')!.manualRequirementId, '专业模块/专业选修课');
    overlay = InProgressService.clearManualLink(overlay, 'p1');
    expect(overlay.byKth('p1')!.manualRequirementId, isNull);
    overlay = InProgressService.setExpectedCount(overlay, 'p1', false);
    expect(computePlanningEstimate(official: _official(), courses: overlay.courses).expectedAdditionalCredits, 0);
    overlay = InProgressService.setExpectedCount(overlay, 'p1', true);
    overlay = InProgressService.setSimulatedGrade(overlay, 'p1', '  92 ');
    expect(overlay.byKth('p1')!.simulatedGrade, '92');
    overlay = InProgressService.setSimulatedGrade(overlay, 'p1', '   ');
    expect(overlay.byKth('p1')!.simulatedGrade, '');
    expect(InProgressService.removeCourse(overlay, 'p1').isEmpty, isTrue);
  });

  test('requireOptions 去重且标签不含 U+00B7', () {
    final options = requirementOptions(_major());
    expect(options.map((o) => o.key), ['专业模块/专业核心课', '专业模块/专业选修课', '通识模块/数学', '通识模块/大学英语']);
    for (final o in options) {
      expect(o.label, isNot(contains('\u00B7')));
    }
    expect(isValidRequirementKey(_major(), '通识模块/数学'), isTrue);
    expect(isValidRequirementKey(_major(), '通识模块/不存在'), isFalse);
  });

  test('CurriculumPlan.fromJson 解析课程体系表目录，并限定于所选专业（含大小写空格宽容）', () {
    final plan = CurriculumPlan.fromJson({
      'years': {
        '2025': {
          'catalogs': [
            {
              '习近平外交思想概论': '思想政治理论课',
              '中国历史人文地理': '专业选修课',
            },
            {
              '习近平外交思想概论': '思想政治理论课',
            },
          ],
          'majors': [
            {
              'name': '金融学',
              'total': 10,
              'catalog': 1,
              'scoped': {'金融衍生工具': '专业核心课'},
              'modules': [
                {
                  'name': '立本模块',
                  'credits': 6,
                  'items': [
                    {'name': '思想政治理论课', 'credits': 6, 'note': ''},
                  ],
                },
                {
                  'name': '专业模块',
                  'credits': 4,
                  'items': [
                    {'name': '专业核心课', 'credits': 4, 'note': ''},
                  ],
                },
              ],
            },
          ],
        },
      },
    });
    final finance = plan.years['2025']!.single;
    expect(matchRequirementForCourse(name: '习近平外交思想概论', major: finance).requirementId, '立本模块/思想政治理论课');
    expect(matchRequirementForCourse(name: ' 金融衍生工具 ', major: finance).requirementId, '专业模块/专业核心课');
    expect(matchRequirementForCourse(name: '中国历史人文地理', major: finance).requirementId, isNull);
  });
}