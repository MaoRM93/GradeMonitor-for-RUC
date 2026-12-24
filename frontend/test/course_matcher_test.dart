import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/planning/course_matcher.dart';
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
  });
}

void main() {

  group('dropCoveredFailures strict course title matching', () {
    test('does not drop 上册 failure when only 下册 passed', () {
      final failUpper = _course(
        kth: '1',
        name: '西方哲学史（上）',
        zcj: '55',
        zcjname1: 'F',
      );
      final passLower = _course(
        kth: '2',
        name: '西方哲学史（下）',
        zcj: '88',
        zcjname1: 'A-',
      );
      final result = dropCoveredFailures(<GradeCourse>[failUpper, passLower]);
      expect(result.map((c) => c.kth), containsAll(<String>['1', '2']));
    });

    test('drops failure when exact same course passed (full/half-width parens)', () {
      final fail = _course(
        kth: '1',
        name: '高等数学(一)',
        zcj: '50',
        zcjname1: 'F',
      );
      final pass = _course(
        kth: '2',
        name: '高等数学（一）',
        zcj: '80',
        zcjname1: 'B',
      );
      final result = dropCoveredFailures(<GradeCourse>[fail, pass]);
      expect(result.map((c) => c.kth), <String>['2']);
    });
  });

  group('unified CourseMatcher engine', () {
    final major = PlanMajor(
      name: '哲学',
      total: 100,
      modules: const <PlanModule>[
        PlanModule(
          name: '专业模块',
          credits: 60,
          items: <PlanItem>[
            PlanItem(
              name: '专业核心课',
              credits: 40,
              note: '完成必修课程《学术研究与写作》。通过转专业方式转入本专业的学生，《校雠学》可认定为专业核心课。',
            ),
            PlanItem(
              name: '专业选修课',
              credits: 20,
              note: '以《大数据分析》替代部分课程时需学院认定。',
            ),
          ],
        ),
      ],
      courseCategories: <String, String>{
        normalizeCourseTitle('马克思主义哲学发展史'): '专业模块/专业核心课',
      },
    );

    test('formal grades use major.courseCategories when kclbname differs', () {
      final course = _course(
        kth: 'c1',
        name: '马克思主义哲学发展史',
        category: '其他未知类别',
      );
      final result = computeProgress(
        major: major,
        grades: <GradeCourse>[course],
        overrides: const <String, String>{},
        manual: const <String, bool>{},
      );
      expect(result.assigned['c1'], '专业模块/专业核心课');
      expect(
        result.matchDetails['c1']?.source,
        CourseMatchSource.curriculumCatalog,
      );
    });

    test('unconditional note course is auto-matched', () {
      final res = matchCourse(major: major, name: '学术研究与写作');
      expect(res.requirementId, '专业模块/专业核心课');
      expect(res.source, CourseMatchSource.requirementNote);
      expect(res.status, CourseMatchStatus.autoMatched);
    });

    test('conditional transfer-student course is NOT auto-matched', () {
      final res = matchCourse(major: major, name: '校雠学');
      expect(res.requirementId, isNull);
      expect(res.status, CourseMatchStatus.conditional);
      expect(res.candidates, contains('专业模块/专业核心课'));
    });

    test('replacement course in note is NOT auto-matched', () {
      final res = matchCourse(major: major, name: '大数据分析');
      expect(res.requirementId, isNull);
      expect(res.status, CourseMatchStatus.conditional);
      expect(res.candidates, contains('专业模块/专业选修课'));
    });

    test('manual override, excluded, unclassified keep highest priority', () {
      final c1 = _course(kth: '1', name: '马克思主义哲学发展史');
      final c2 = _course(kth: '2', name: '学术研究与写作');
      final c3 = _course(kth: '3', name: '学术研究与写作');
      final result = computeProgress(
        major: major,
        grades: <GradeCourse>[c1, c2, c3],
        overrides: const <String, String>{'1': '专业模块/专业选修课'},
        manual: const <String, bool>{},
        excluded: const <String, bool>{'2': true},
        unclassified: const <String, bool>{'3': true},
        rules: const <CustomRule>[],
      );
      expect(result.assigned['1'], '专业模块/专业选修课');
      expect(result.matchDetails['1']?.source, CourseMatchSource.manualOverride);
      expect(result.excluded.map((c) => c.kth), <String>['2']);
      expect(result.unmatched.map((c) => c.kth), <String>['3']);
    });
  });
}
