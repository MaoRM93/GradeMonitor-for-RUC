import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/planning/course_matcher.dart';
import 'package:grademonitor/backend/service/planning/in_progress_service.dart';
import 'package:grademonitor/backend/service/planning/planning_snapshot.dart';
import 'package:grademonitor/backend/service/planning/planning_store.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/views/progress/progress_core.dart';
import 'package:grademonitor/views/progress/progress_store.dart';

GradeCourse _course({
  required String kth,
  required String name,
  String category = '',
  String xf = '3',
  String zcj = '85',
  String zcjname1 = 'A',
  String jczy010id = '',
}) {
  return GradeCourse.fromJson(<String, dynamic>{
    'kth': kth,
    'kcname': name,
    'kclbname': category,
    'kcxzname': '必修',
    'xf': xf,
    'zcj': zcj,
    'zcjname1': zcjname1,
    'jd': '3.7',
    'sfxk': '',
    'jczy010id': jczy010id,
  });
}

CurriculumPlan _realPlan() {
  final raw = File('assets/curricula/curriculum_plan.json').readAsStringSync();
  return CurriculumPlan.fromJson(jsonDecode(raw));
}

PlanMajor _major(CurriculumPlan plan, String year, String name) =>
    plan.years[year]!.firstWhere((m) => m.name == name);

void main() {
  group('多来源冲突与多候选处理', () {
    test('专业专属目录与公共目录冲突时返回 conflict 而不自动归类', () {
      final major = PlanMajor(
        name: '测试',
        total: 40,
        modules: const <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 40,
            items: <PlanItem>[
              PlanItem(name: '专业核心课', credits: 20),
              PlanItem(name: '专业选修课', credits: 20),
            ],
          ),
        ],
        catalogCandidates: <String, List<String>>{
          normalizeCourseTitle('冲突课程'): <String>['专业模块/专业核心课'],
        },
        majorCatalogCandidates: <String, List<String>>{
          normalizeCourseTitle('冲突课程'): <String>['专业模块/专业选修课'],
        },
      );
      final res = matchCourse(
        major: major,
        name: '冲突课程',
        category: '专业核心课',
      );
      expect(res.requirementId, isNull);
      expect(res.status, CourseMatchStatus.conflict);
      expect(res.candidates, containsAll(<String>[
        '专业模块/专业核心课',
        '专业模块/专业选修课',
      ]));
      expect(res.evidence.length, greaterThanOrEqualTo(2));
    });

    test('同一来源多个候选返回 ambiguous', () {
      final major = PlanMajor(
        name: '测试',
        total: 4,
        modules: const <PlanModule>[
          PlanModule(
            name: 'A',
            credits: 2,
            items: <PlanItem>[PlanItem(name: '实践', credits: 2)],
          ),
          PlanModule(
            name: 'B',
            credits: 2,
            items: <PlanItem>[PlanItem(name: '实践', credits: 2)],
          ),
        ],
      );
      final res = matchCourse(major: major, name: '实践');
      expect(res.requirementId, isNull);
      expect(res.status, CourseMatchStatus.ambiguous);
      expect(res.candidates.length, 2);
    });

    test('正式成绩多候选不再按剩余学分或顺序强制分配', () {
      final major = PlanMajor(
        name: '测试',
        total: 8,
        modules: const <PlanModule>[
          PlanModule(
            name: 'A',
            credits: 4,
            items: <PlanItem>[PlanItem(name: '实践', credits: 4)],
          ),
          PlanModule(
            name: 'B',
            credits: 4,
            items: <PlanItem>[PlanItem(name: '实践', credits: 4)],
          ),
        ],
        catalogCandidates: <String, List<String>>{
          normalizeCourseTitle('实践'): <String>['A/实践', 'B/实践'],
        },
      );
      final g1 = _course(kth: '1', name: '实践', category: '实践');
      final g2 = _course(kth: '2', name: '实践', category: '实践');
      final forward = computeProgress(
        major: major,
        grades: <GradeCourse>[g1, g2],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      final reverse = computeProgress(
        major: major,
        grades: <GradeCourse>[g2, g1],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      expect(forward.assigned, isEmpty);
      expect(reverse.assigned, isEmpty);
      expect(forward.unmatched.length, 2);
      expect(reverse.unmatched.length, 2);
      expect(forward.matchDetails['1']?.status, CourseMatchStatus.conflict);
      expect(forward.matchDetails['2']?.status, CourseMatchStatus.conflict);
    });
  });

  group('真实培养方案修读要求语义', () {
    final plan = _realPlan();

    test('2025 数字经济《大数据分析》目录与替换条件冲突，不自动归类', () {
      final major = _major(plan, '2025', '数字经济');
      final res = matchRequirementForCourse(
        name: '大数据分析',
        category: '专业选修课',
        major: major,
      );
      expect(res.requirementId, isNull);
      expect(res.needsConfirmation, isTrue);
      expect(res.candidates, containsAll(<String>[
        '专业模块/专业选修课',
        '立本模块/人工智能与数据技术平台课',
      ]));
    });

    test('2026 数字经济《大数据分析》含建议用/替代语义，不自动归类', () {
      final major = _major(plan, '2026', '数字经济');
      final res = matchRequirementForCourse(
        name: '大数据分析',
        major: major,
      );
      expect(res.requirementId, isNull);
      expect(res.needsConfirmation, isTrue);
      expect(res.candidates, containsAll(<String>[
        '专业模块/专业选修课',
        '立本模块/人工智能与数据技术平台课',
      ]));
    });

    test('2025 中国古典学《校雠学》转专业条件不被类别绕过', () {
      final major = _major(plan, '2025', '中国古典学');
      final res = matchRequirementForCourse(
        name: '校雠学',
        category: '专业核心课',
        major: major,
      );
      expect(res.requirementId, isNull);
      expect(res.needsConfirmation, isTrue);
      expect(res.candidates, <String>['专业模块/专业核心课']);
      // 专业核心课模块并不存在“部类基础课”子项，目录中的无效归属不应被模糊匹配。
      expect(
        major.catalogCandidates[normalizeCourseTitle('校雠学')],
        isNull,
      );
    });

    test('2024 哲学上下册目录映射均保留且按专业限定', () {
      final major = _major(plan, '2024', '哲学');
      final upper = matchRequirementForCourse(
        name: '西方哲学史（上）',
        major: major,
      );
      final lower = matchRequirementForCourse(
        name: '西方哲学史（下）',
        major: major,
      );
      expect(upper.requirementId, '专业模块/专业核心课');
      expect(lower.requirementId, '专业模块/专业核心课');
      expect(upper.source, CourseMatchSource.majorCatalog);
    });

    test('否定语境不把课程推荐到对应子项', () {
      final major = PlanMajor(
        name: '测试',
        total: 10,
        modules: const <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[
              PlanItem(
                name: '专业核心课',
                credits: 10,
                note: '本模块不包括《体育舞蹈》。',
              ),
            ],
          ),
        ],
        catalogCandidates: <String, List<String>>{
          normalizeCourseTitle('体育舞蹈'): <String>['专业模块/专业核心课'],
        },
      );
      final res = matchCourse(major: major, name: '体育舞蹈');
      expect(res.requirementId, isNull);
      expect(res.candidates, isEmpty);
      expect(res.reason, contains('排除'));
    });

    test('条件认定与目录指向同一子项时仍返回 conditional', () {
      final major = PlanMajor(
        name: '测试',
        total: 10,
        modules: const <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[
              PlanItem(
                name: '专业核心课',
                credits: 10,
                note: '通过转专业方式转入本专业的学生，《校雠学》可认定为专业核心课。',
              ),
            ],
          ),
        ],
        majorCatalogCandidates: <String, List<String>>{
          normalizeCourseTitle('校雠学'): <String>['专业模块/专业核心课'],
        },
      );
      final res = matchCourse(
        major: major,
        name: '校雠学',
        category: '专业核心课',
      );
      expect(res.requirementId, isNull);
      expect(res.status, CourseMatchStatus.conditional);
      expect(res.candidates, <String>['专业模块/专业核心课']);
    });
  });

  group('正式成绩与在修课程统一匹配', () {
    test('同一课程在正式与在修入口得到相同归属与来源', () {
      final plan = _realPlan();
      final major = _major(plan, '2024', '哲学');
      final grade = _course(
        kth: 'g1',
        name: '西方哲学史（上）',
        category: '其他未知类别',
      );
      final formal = computeProgress(
        major: major,
        grades: <GradeCourse>[grade],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      final inProgress = matchRequirementForCourse(
        name: grade.kcname,
        category: grade.kclbname,
        major: major,
      );
      expect(formal.assigned['g1'], '专业模块/专业核心课');
      expect(inProgress.requirementId, formal.assigned['g1']);
      expect(inProgress.source, formal.matchDetails['g1']?.source);
    });

    test('在修课程同样应用自定义规则与专业特殊规则', () {
      final plan = _realPlan();
      final major = _major(plan, '2026', '哲学');
      final byRule = matchRequirementForCourse(
        name: '跨学院课程',
        major: major,
        rules: const <CustomRule>[
          CustomRule(left: '跨学院课程', right: '专业模块/专业选修课'),
        ],
      );
      expect(byRule.requirementId, '专业模块/专业选修课');
      expect(byRule.source, CourseMatchSource.customRuleCourseName);

      final policy = matchRequirementForCourse(
        name: '形势与政策',
        major: major,
      );
      expect(policy.requirementId, isNull);
      expect(policy.source, CourseMatchSource.specialRule);
    });

    test('自定义课程名规则严格区分上下册', () {
      final major = PlanMajor(
        name: '测试',
        total: 20,
        modules: const <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 20,
            items: <PlanItem>[
              PlanItem(name: '专业核心课', credits: 10),
              PlanItem(name: '专业选修课', credits: 10),
            ],
          ),
        ],
      );
      const rules = <CustomRule>[
        CustomRule(left: '西方哲学史（上）', right: '专业模块/专业选修课'),
      ];
      final upper = matchCourse(
        major: major,
        name: '西方哲学史（上）',
        rules: rules,
      );
      expect(upper.requirementId, '专业模块/专业选修课');
      final lower = matchCourse(
        major: major,
        name: '西方哲学史（下）',
        rules: rules,
      );
      expect(lower.requirementId, isNull);
    });

    test('重修身份优先使用 jczy010id，缺编号时才严格按课程名', () {
      final failA = _course(
        kth: '1',
        name: '高等数学（一）',
        zcj: '50',
        zcjname1: 'F',
        jczy010id: 'ID-A',
      );
      final passB = _course(
        kth: '2',
        name: '高等数学（一）',
        zcj: '85',
        jczy010id: 'ID-B',
      );
      final kept = dropCoveredFailures(<GradeCourse>[failA, passB]);
      expect(kept.map((c) => c.kth), containsAll(<String>['1', '2']));

      final failNoId = _course(
        kth: '3',
        name: '高等数学(二)',
        zcj: '50',
        zcjname1: 'F',
      );
      final passNoId = _course(
        kth: '4',
        name: '高等数学（二）',
        zcj: '85',
      );
      final dropped = dropCoveredFailures(<GradeCourse>[failNoId, passNoId]);
      expect(dropped.map((c) => c.kth), <String>['4']);
    });
  });

  group('培养方案数据与学分状态回归', () {
    test('2024 伦理学专业核心课/专业选修课学分拆分后模块总分闭合', () {
      final plan = _realPlan();
      final major = _major(plan, '2024', '伦理学');
      const items = <String, double>{
        '专业核心课': 26,
        '专业选修课': 13,
      };
      for (final entry in items.entries) {
        final item = major.modules
            .expand((m) => m.items)
            .firstWhere((it) => it.name == entry.key);
        expect(item.credits, entry.value, reason: entry.key);
      }
      final module = major.modules.firstWhere((m) => m.name == '专业模块');
      expect(module.credits, 71);
      expect(major.total, 129);
    });

    test('零学分但仍写明学分要求的条项不直接判定已满足', () {
      final plan = _realPlan();
      final major = _major(plan, '2024', '会计学');
      final fullEnglish = major.modules
          .expand((m) => m.items)
          .firstWhere((it) => it.name == '全英文课程');
      expect(fullEnglish.credits, 0);
      final progress = computeProgress(
        major: major,
        grades: const <GradeCourse>[],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      final item = progress.allItems.firstWhere(
        (i) => i.item.name == '全英文课程',
      );
      expect(item.satisfied, isFalse);
      expect(item.ratio, 0);
    });

    test('全部培养方案可构建索引，目录候选均指向有效子项且跨专业不串味', () {
      final plan = _realPlan();
      var count = 0;
      for (final year in plan.gradeList) {
        for (final major in plan.years[year]!) {
          count++;
          final index = PlanMatchIndex.of(major);
          for (final map in <Map<String, List<String>>>[
            major.catalogCandidates,
            major.majorCatalogCandidates,
          ]) {
            for (final entry in map.entries) {
              expect(entry.key, isNotEmpty);
              for (final key in entry.value) {
                expect(
                  index.validKeys,
                  contains(key),
                  reason: '$year ${major.name}: ${entry.key} -> $key',
                );
              }
            }
          }
          final empty = computeProgress(
            major: major,
            grades: const <GradeCourse>[],
            overrides: const <String, String>{},
            manual: const <String, bool>{},
          );
          expect(empty.required, greaterThan(0), reason: '$year ${major.name}');
        }
      }
      expect(count, 361);
    });
  });

  group('预计进度去重与人工归属继承', () {
    final major = PlanMajor(
      name: '测试',
      total: 6,
      modules: const <PlanModule>[
        PlanModule(
          name: '专业模块',
          credits: 6,
          items: <PlanItem>[PlanItem(name: '专业核心课', credits: 6)],
        ),
      ],
    );

    test('正式成绩通过后同课程在修不再重复计入预测', () {
      final passed = _course(
        kth: 'g1',
        name: '课程A',
        category: '专业核心课',
        xf: '3',
      );
      final official = computeProgress(
        major: major,
        grades: <GradeCourse>[passed],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      const inProgress = InProgressCourse(
        kth: 'g1',
        name: '课程A',
        credit: 3,
        matchedRequirementId: '专业模块/专业核心课',
      );
      final estimate = computePlanningEstimate(
        official: official,
        courses: const <InProgressCourse>[inProgress],
      );
      expect(estimate.expectedAdditionalCredits, 0);
      expect(estimate.includedCount, 0);
    });

    test('正式成绩不及格时同名在修课程仍作为重修计入预测', () {
      final failed = _course(
        kth: 'g1',
        name: '课程A',
        category: '专业核心课',
        xf: '3',
        zcj: '50',
        zcjname1: 'F',
      );
      final official = computeProgress(
        major: major,
        grades: <GradeCourse>[failed],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      const inProgress = InProgressCourse(
        kth: 'ip1',
        name: '课程A',
        credit: 3,
        matchedRequirementId: '专业模块/专业核心课',
      );
      final estimate = computePlanningEstimate(
        official: official,
        courses: const <InProgressCourse>[inProgress],
      );
      expect(estimate.expectedAdditionalCredits, 3);
      expect(estimate.includedCount, 1);
    });

    test('在修人工归属只在同一严格课程名出分后继承', () {
      const inProgress = InProgressCourse(
        kth: '',
        name: '西方哲学史（上）',
        semester: '2026-2027-1',
        credit: 3,
        manualRequirementId: '专业模块/专业核心课',
      );
      final other = GradeCourse(
        kth: 'g1',
        kcname: '西方哲学史（下）',
        xnxq: '2026-2027-1',
        xf: '3',
        zcj: '88',
      );
      expect(
        inheritableManualLinks(
          courses: const <InProgressCourse>[inProgress],
          grades: <GradeCourse>[other],
        ),
        isEmpty,
      );
      final same = GradeCourse(
        kth: 'g2',
        kcname: '西方哲学史(上)',
        xnxq: '2026-2027-1',
        xf: '3',
        zcj: '88',
      );
      final links = inheritableManualLinks(
        courses: const <InProgressCourse>[inProgress],
        grades: <GradeCourse>[same],
      );
      expect(links.single.officialKth, 'g2');
      expect(links.single.requirementKey, '专业模块/专业核心课');
    });

    test('多条同名历史成绩不得批量继承人工归属，但精确 kth 可继承', () {
      const inProgressNoIdMatch = InProgressCourse(
        kth: 'ip-new',
        name: '学术讲座',
        credit: 1,
        manualRequirementId: '专业模块/专业选修课',
      );
      final h1 = _course(kth: 'g-y1', name: '学术讲座');
      final h2 = _course(kth: 'g-y2', name: '学术讲座');
      expect(
        inheritableManualLinks(
          courses: const <InProgressCourse>[inProgressNoIdMatch],
          grades: <GradeCourse>[h1, h2],
        ),
        isEmpty,
      );

      const inProgressExactId = InProgressCourse(
        kth: 'g-y2',
        name: '学术讲座',
        credit: 1,
        manualRequirementId: '专业模块/专业选修课',
      );
      final exactLinks = inheritableManualLinks(
        courses: const <InProgressCourse>[inProgressExactId],
        grades: <GradeCourse>[h1, h2],
      );
      expect(exactLinks.length, 1);
      expect(exactLinks.single.officialKth, 'g-y2');
    });

    test('同名不同编号的在修课程不被历史正式成绩误去重', () {
      const major = PlanMajor(
        name: '测试专业',
        total: 10,
        modules: <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[PlanItem(name: '专业核心课', credits: 10)],
          ),
        ],
      );
      final passed = _course(kth: 'g-1', name: '专题研讨', xf: '2', category: '专业核心课');
      final official = computeProgress(
        major: major,
        grades: <GradeCourse>[passed],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      const otherSeminar = InProgressCourse(
        kth: 'ip-2',
        name: '专题研讨',
        credit: 2,
        matchedRequirementId: '专业模块/专业核心课',
      );
      final estimate = computePlanningEstimate(
        official: official,
        courses: const <InProgressCourse>[otherSeminar],
        allGrades: <GradeCourse>[passed],
      );
      expect(estimate.expectedAdditionalCredits, 2);
      expect(estimate.includedCount, 1);
    });

    test('已排除或待归类的正式成绩通过 allGrades 阻止重复预测', () {
      const major = PlanMajor(
        name: '测试专业',
        total: 10,
        modules: <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[PlanItem(name: '专业核心课', credits: 10)],
          ),
        ],
      );
      final excluded = _course(kth: 'g-ex', name: '已排除课程', xf: '2', category: '专业核心课');
      final official = computeProgress(
        major: major,
        grades: <GradeCourse>[excluded],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
        excluded: const <String, bool>{'g-ex': true},
      );
      const inProgress = InProgressCourse(
        kth: 'g-ex',
        name: '已排除课程',
        credit: 2,
        matchedRequirementId: '专业模块/专业核心课',
      );
      final estimate = computePlanningEstimate(
        official: official,
        courses: const <InProgressCourse>[inProgress],
        allGrades: <GradeCourse>[excluded],
      );
      expect(estimate.expectedAdditionalCredits, 0);
      expect(estimate.includedCount, 0);
    });

    test('课程名直接匹配子项使用严格归一化，不误合并括号', () {
      const major = PlanMajor(
        name: '测试专业',
        total: 10,
        modules: <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[PlanItem(name: '专业核心课（上）', credits: 10)],
          ),
        ],
      );
      final diff = matchCourse(
        major: major,
        name: '专业核心课（下）',
        matchItemNameDirectly: true,
      );
      expect(diff.requirementId, isNull);
      final same = matchCourse(
        major: major,
        name: '专业核心课(上)',
        matchItemNameDirectly: true,
      );
      expect(same.requirementId, '专业模块/专业核心课（上）');
    });

    test('在修课程手动选择不计入后，重新匹配和序列化仍保持不计入', () {
      const major = PlanMajor(
        name: '测试专业',
        total: 10,
        modules: <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[PlanItem(name: '专业核心课', credits: 10)],
          ),
        ],
      );
      final overlay = PlanningOverlay(
        courses: const <InProgressCourse>[
          InProgressCourse(
            kth: 'K-MANUAL-UNLINK',
            name: '专业核心课',
            credit: 3,
            category: '专业核心课',
            matchedRequirementId: '专业模块/专业核心课',
          ),
        ],
      );
      final unlinked = InProgressService.link(
        overlay,
        'K-MANUAL-UNLINK',
        null,
        major: major,
      );
      expect(unlinked.byKth('K-MANUAL-UNLINK')!.manualUnlinked, isTrue);
      expect(unlinked.byKth('K-MANUAL-UNLINK')!.requirementId, isNull);

      final rematched = InProgressService.rematch(unlinked, major);
      expect(rematched.byKth('K-MANUAL-UNLINK')!.manualUnlinked, isTrue);
      expect(rematched.byKth('K-MANUAL-UNLINK')!.requirementId, isNull);

      final roundtrip = PlanningOverlay.fromJson(rematched.toJson());
      expect(roundtrip.byKth('K-MANUAL-UNLINK')!.manualUnlinked, isTrue);
      expect(roundtrip.byKth('K-MANUAL-UNLINK')!.requirementId, isNull);

      final restored = InProgressService.clearManualLink(
        roundtrip,
        'K-MANUAL-UNLINK',
      );
      expect(restored.byKth('K-MANUAL-UNLINK')!.manualUnlinked, isFalse);
      expect(
        restored.byKth('K-MANUAL-UNLINK')!.requirementId,
        '专业模块/专业核心课',
      );
    });

    test('临时本地编号不作为官方课程身份冲突依据，缺失学期禁止仅凭同名继承', () {
      expect(isReliableOfficialKth('manual-123-456'), isFalse);
      expect(isReliableOfficialKth('tt-20261-789'), isFalse);
      expect(isReliableOfficialKth('202610012345'), isTrue);

      final grade = GradeCourse(
        kth: '2026100999',
        kcname: '数字经济学',
        xnxq: '2026-2027-1',
        xf: '2',
        zcj: '88',
        kclbname: '专业选修课',
      );
      // 缺失学期属于证据不足，不得仅凭同名修改历史成绩。
      expect(
        inheritableManualLinks(
          courses: const <InProgressCourse>[
            InProgressCourse(
              kth: 'manual-999-111',
              name: '数字经济学',
              credit: 2,
              manualRequirementId: '专业模块/专业选修课',
            ),
          ],
          grades: <GradeCourse>[grade],
        ),
        isEmpty,
      );
      // 学期一致时可正常继承。
      final links = inheritableManualLinks(
        courses: const <InProgressCourse>[
          InProgressCourse(
            kth: 'manual-999-111',
            name: '数字经济学',
            semester: '2026-2027-1',
            credit: 2,
            manualRequirementId: '专业模块/专业选修课',
          ),
        ],
        grades: <GradeCourse>[grade],
      );
      expect(links.length, 1);
      expect(links.first.officialKth, '2026100999');
    });

    test('ProgressState 持久化 inheritHandled 标记', () {
      final state = ProgressState(
        inheritHandled: <String, bool>{'K-RESTORED': true},
      );
      final restored = ProgressState.fromJson(state.toJson());
      expect(restored.inheritHandled['K-RESTORED'], isTrue);
    });

    test('手动不计入决定在正式出分后也会继承为 unlinked', () {
      const unlinkedCourse = InProgressCourse(
        kth: '2026100555',
        name: '通识选修测试',
        credit: 2,
        manualUnlinked: true,
      );
      final grade = _course(kth: '2026100555', name: '通识选修测试', category: '通识课程');
      final links = inheritableManualLinks(
        courses: const <InProgressCourse>[unlinkedCourse],
        grades: <GradeCourse>[grade],
      );
      expect(links.length, 1);
      expect(links.single.officialKth, '2026100555');
      expect(links.single.unlinked, isTrue);
      expect(links.single.requirementKey, isEmpty);
    });

    test('临时本地编号课程不会跨学期继承或被历史成绩误去重', () {
      final historicalGrade = GradeCourse(
        kth: '2024100888',
        kcname: '专题研讨',
        xnxq: '2024-2025-1',
        xf: '2',
        zcj: '90',
        kclbname: '专业选修课',
      );
      const laterTempCourse = InProgressCourse(
        kth: 'manual-888-111',
        name: '专题研讨',
        semester: '2026-2027-1',
        credit: 2,
        manualRequirementId: '专业模块/专业选修课',
      );
      expect(
        inheritableManualLinks(
          courses: const <InProgressCourse>[laterTempCourse],
          grades: <GradeCourse>[historicalGrade],
        ),
        isEmpty,
      );

      const sameSemesterTempCourse = InProgressCourse(
        kth: 'manual-888-222',
        name: '专题研讨',
        semester: '2024-2025-1',
        credit: 2,
        manualRequirementId: '专业模块/专业选修课',
      );
      final sameLinks = inheritableManualLinks(
        courses: const <InProgressCourse>[sameSemesterTempCourse],
        grades: <GradeCourse>[historicalGrade],
      );
      expect(sameLinks.length, 1);
      expect(sameLinks.single.officialKth, '2024100888');

      const major = PlanMajor(
        name: '测试专业',
        total: 10,
        modules: <PlanModule>[
          PlanModule(
            name: '专业模块',
            credits: 10,
            items: <PlanItem>[PlanItem(name: '专业选修课', credits: 10)],
          ),
        ],
      );
      final official = computeProgress(
        major: major,
        grades: <GradeCourse>[historicalGrade],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      final estimate = computePlanningEstimate(
        official: official,
        courses: const <InProgressCourse>[laterTempCourse],
        allGrades: <GradeCourse>[historicalGrade],
      );
      expect(estimate.inProgressCount, 1);
      expect(estimate.expectedAdditionalCredits, 2);
    });

    test('多条同名历史成绩中通过学期唯一定位后继承', () {
      final g1 = GradeCourse(
        kth: '20241001',
        kcname: '专题研讨',
        xnxq: '2024-2025-1',
        xf: '2',
        zcj: '88',
        kclbname: '通识课程',
      );
      final g2 = GradeCourse(
        kth: '20261002',
        kcname: '专题研讨',
        xnxq: '2026-2027-1',
        xf: '2',
        zcj: '92',
        kclbname: '专业选修课',
      );
      const course = InProgressCourse(
        kth: 'manual-seminar-2026',
        name: '专题研讨',
        semester: '2026-2027-1',
        credit: 2,
        manualRequirementId: '专业模块/专业选修课',
      );
      final links = inheritableManualLinks(
        courses: const <InProgressCourse>[course],
        grades: <GradeCourse>[g1, g2],
      );
      expect(links.length, 1);
      expect(links.single.officialKth, '20261002');
      expect(links.single.requirementKey, '专业模块/专业选修课');
    });

    test('同一正式成绩对应多个在修人工决定时采用最后一次操作', () {
      final grade = GradeCourse(
        kth: '2026100777',
        kcname: '数据科学导论',
        xnxq: '2026-2027-1',
        xf: '2',
        zcj: '90',
        kclbname: '专业选修课',
      );
      const earlier = InProgressCourse(
        kth: 'manual-ds-1',
        name: '数据科学导论',
        semester: '2026-2027-1',
        credit: 2,
        manualRequirementId: '专业模块/专业选修课',
        manualUpdatedAtMs: 1000,
      );
      const later = InProgressCourse(
        kth: '2026100777',
        name: '数据科学导论',
        semester: '2026-2027-1',
        credit: 2,
        manualUnlinked: true,
        manualUpdatedAtMs: 2000,
      );
      // 无论列表顺序如何，均应采纳 manualUpdatedAtMs 更新的“不计入”决定。
      final links1 = inheritableManualLinks(
        courses: const <InProgressCourse>[earlier, later],
        grades: <GradeCourse>[grade],
      );
      final links2 = inheritableManualLinks(
        courses: const <InProgressCourse>[later, earlier],
        grades: <GradeCourse>[grade],
      );
      expect(links1.length, 1);
      expect(links1.single.unlinked, isTrue);
      expect(links2.length, 1);
      expect(links2.single.unlinked, isTrue);
    });

    test('恢复自动匹配作为明确人工决定参与时间比较，更新的恢复决定阻止旧决定继承', () {
      final grade = GradeCourse(
        kth: '2026100900',
        kcname: '机器学习导论',
        xnxq: '2026-2027-1',
        xf: '2',
        zcj: '92',
        kclbname: '专业选修课',
      );
      const earlierManual = InProgressCourse(
        kth: 'manual-ml-1',
        name: '机器学习导论',
        semester: '2026-2027-1',
        credit: 2,
        manualRequirementId: '专业模块/专业选修课',
        manualUpdatedAtMs: 1000,
      );
      const laterCleared = InProgressCourse(
        kth: '2026100900',
        name: '机器学习导论',
        semester: '2026-2027-1',
        credit: 2,
        manualUpdatedAtMs: 2000,
      );
      expect(
        inheritableManualLinks(
          courses: const <InProgressCourse>[earlierManual, laterCleared],
          grades: <GradeCourse>[grade],
        ),
        isEmpty,
      );
      expect(
        inheritableManualLinks(
          courses: const <InProgressCourse>[laterCleared, earlierManual],
          grades: <GradeCourse>[grade],
        ),
        isEmpty,
      );

      // clearManualLink 会写入 manualUpdatedAtMs。
      final overlay = PlanningOverlay(courses: const <InProgressCourse>[
        InProgressCourse(
          kth: '2026100900',
          name: '机器学习导论',
          semester: '2026-2027-1',
          credit: 2,
          manualRequirementId: '专业模块/专业选修课',
          manualUpdatedAtMs: 1000,
        ),
      ]).clearManualLink('2026100900');
      expect(overlay.byKth('2026100900')!.manualUpdatedAtMs, isNotNull);
      expect(overlay.byKth('2026100900')!.manualUpdatedAtMs! > 1000, isTrue);
    });
  });
}
