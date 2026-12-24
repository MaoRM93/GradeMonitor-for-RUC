/// 在修课程自动匹配与手动关联逻辑。
///
/// 只负责计算/整理 [InProgressCourse] 的匹配候选，不修改正式成绩数据。
library;

import '../../../core/utils/meta_separator.dart';
import '../../../providers/grades_provider.dart';
import '../../../views/progress/progress_core.dart';
import '../../../views/progress/progress_store.dart';
import 'course_matcher.dart';
import 'planning_snapshot.dart';
import 'planning_store.dart';

/// 培养方案内某个修读要求项的说明（用于下拉选择）。
class RequirementOption {
  const RequirementOption({required this.key, required this.module, required this.item, required this.credits});

  final String key;
  final String module;
  final String item;
  final double credits;

  String get label => joinMeta([item, module, '要求 ${_fmtCredits(credits)} 学分']);

  @override
  bool operator ==(Object other) => other is RequirementOption && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

String _fmtCredits(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

/// 生成修读要求项下拉选项（与 progressModules(major) 保持一致，含“形势与政策”拆分项，按 key 去重）。
List<RequirementOption> requirementOptions(PlanMajor major) {
  final seen = <String>{};
  final out = <RequirementOption>[];
  for (final module in progressModules(major)) {
    for (final item in module.items) {
      final key = itemKey(module.name, item.name);
      if (!seen.add(key)) continue;
      out.add(RequirementOption(key: key, module: module.name, item: item.name, credits: item.credits));
    }
  }
  return out;
}

/// 在修课程匹配结果。
class MatchResult {
  const MatchResult({
    this.requirementId,
    this.candidates = const <String>[],
    this.status = CourseMatchStatus.unmatched,
    this.source = CourseMatchSource.none,
    this.reason = '',
    this.detail,
  });

  /// 唯一且可信的匹配结果；为 null 表示未匹配、存在多候选或需要确认。
  final String? requirementId;

  /// 命中同一归一化名称的所有候选 key。
  final List<String> candidates;

  final CourseMatchStatus status;
  final CourseMatchSource source;
  final String reason;
  final CourseMatchResult? detail;

  bool get ambiguous => requirementId == null && candidates.length > 1;
  bool get unmatched => requirementId == null && candidates.isEmpty;
  bool get needsConfirmation =>
      requirementId == null &&
      (status == CourseMatchStatus.ambiguous ||
          status == CourseMatchStatus.conflict ||
          status == CourseMatchStatus.conditional);
}

/// 自动匹配在修课程到修读要求项。
///
/// 与正式成绩 [computeProgress] 共享同一套 [matchCourse] 优先级和冲突处理：
/// 用户自定义规则、专业特殊规则、专业专属课程目录、公共课程目录、无条件
/// 修读要求、课程类别/子项名精确匹配、历史成绩类别均生效。多候选、来源冲突、
/// 条件认定或无明确匹配时不自动归类，留待用户手动选择。
MatchResult matchRequirementForCourse({
  required String name,
  String? category,
  required PlanMajor major,
  Map<String, String> officialCategoryByName = const <String, String>{},
  List<CustomRule> rules = const <CustomRule>[],
  bool enforceSpecialRules = true,
}) {
  final result = matchCourse(
    major: major,
    name: name,
    category: category ?? '',
    officialCategoryByName: officialCategoryByName,
    rules: rules,
    matchItemNameDirectly: true,
    enforceSpecialRules: enforceSpecialRules,
  );
  return MatchResult(
    requirementId: result.requirementId,
    candidates: result.candidates,
    status: result.status,
    source: result.source,
    reason: result.reason,
    detail: result,
  );
}

/// 对在修课程重新做自动匹配（保留手动关联、预计计入与模拟成绩）。
InProgressCourse applyAutoMatch(
  InProgressCourse course,
  PlanMajor major, {
  Map<String, String> officialCategoryByName = const <String, String>{},
  List<CustomRule> rules = const <CustomRule>[],
}) {
  final result = matchRequirementForCourse(
    name: course.name,
    category: course.category,
    major: major,
    officialCategoryByName: officialCategoryByName,
    rules: rules,
  );
  return course.copyWith(matchedRequirementId: result.requirementId);
}

/// 正式成绩出现后，可继承到正式进度的人工归属。
class InheritedManualLink {
  const InheritedManualLink({
    required this.officialKth,
    required this.requirementKey,
    this.unlinked = false,
  });

  final String officialKth;
  final String requirementKey;

  /// 为 true 表示用户在在修期间明确选择“不计入”，出分后应继承为待归类/不计入。
  final bool unlinked;
}

bool _semestersCompatible(String courseSemester, String gradeSemester) {
  final cs = courseSemester.trim();
  final gs = gradeSemester.trim();
  if (cs.isEmpty || gs.isEmpty) return false;
  return cs == gs;
}

class _InheritedCandidate {
  const _InheritedCandidate({
    required this.link,
    required this.updatedAtMs,
    this.cleared = false,
  });

  final InheritedManualLink link;
  final int? updatedAtMs;
  final bool cleared;
}

/// 查找在修期间被用户手动关联（或手动不计入）、现已出正式成绩的课程，返回可继承的人工归属。
///
/// 安全约束：
/// - 若存在精确 `kth` 一致的正式成绩，仅继承该条记录；
/// - 否则先筛选学期一致且编号不冲突的候选，仅在唯一命中 1 条正式成绩时继承；
/// - 对临时本地编号（非可靠官方编号），缺失学期属于证据不足，禁止仅凭同名修改历史成绩；
/// - 同一正式成绩对应多个在修人工决定时，采用最近一次 `manualUpdatedAtMs` 决定；
///   若时间戳相同或缺失且决定冲突，则放弃自动继承以避免顺序依赖。
List<InheritedManualLink> inheritableManualLinks({
  required Iterable<InProgressCourse> courses,
  required Iterable<GradeCourse> grades,
}) {
  final formalByKth = <String, GradeCourse>{};
  final formalByTitle = <String, List<GradeCourse>>{};
  for (final grade in grades) {
    final kth = grade.kth.trim();
    if (kth.isNotEmpty) {
      formalByKth[kth] = grade;
    }
    final norm = normalizeCourseTitle(grade.kcname);
    if (norm.isEmpty) continue;
    formalByTitle.putIfAbsent(norm, () => <GradeCourse>[]).add(grade);
  }
  final candidatesByOfficialKth = <String, List<_InheritedCandidate>>{};
  void record(
    String officialKth,
    InheritedManualLink link,
    int? updatedAtMs, {
    bool cleared = false,
  }) {
    candidatesByOfficialKth
        .putIfAbsent(officialKth, () => <_InheritedCandidate>[])
        .add(_InheritedCandidate(
          link: link,
          updatedAtMs: updatedAtMs,
          cleared: cleared,
        ));
  }

  for (final course in courses) {
    final isUnlinked = course.manualUnlinked;
    final isCleared =
        !course.manuallyLinked && !isUnlinked && course.manualUpdatedAtMs != null;
    if (!course.manuallyLinked && !isUnlinked && !isCleared) continue;
    final key =
        (isUnlinked || isCleared) ? '' : course.manualRequirementId!.trim();
    if (!isUnlinked && !isCleared && key.isEmpty) continue;
    final kth = course.kth.trim();
    final reliableCourseKth = isReliableOfficialKth(kth);
    if (reliableCourseKth && formalByKth.containsKey(kth)) {
      record(
        kth,
        InheritedManualLink(
          officialKth: kth,
          requirementKey: key,
          unlinked: isUnlinked,
        ),
        course.manualUpdatedAtMs,
        cleared: isCleared,
      );
      continue;
    }
    final matches = formalByTitle[normalizeCourseTitle(course.name)];
    if (matches == null || matches.isEmpty) continue;
    final compatible = matches.where((grade) {
      final gradeKth = grade.kth.trim();
      if (reliableCourseKth && isReliableOfficialKth(gradeKth) && kth != gradeKth) {
        return false;
      }
      if (!reliableCourseKth && !_semestersCompatible(course.semester, grade.xnxq)) {
        return false;
      }
      return true;
    }).toList();
    if (compatible.length != 1) continue;
    final only = compatible.first;
    record(
      only.kth,
      InheritedManualLink(
        officialKth: only.kth,
        requirementKey: key,
        unlinked: isUnlinked,
      ),
      course.manualUpdatedAtMs,
      cleared: isCleared,
    );
  }

  final out = <InheritedManualLink>[];
  for (final entry in candidatesByOfficialKth.entries) {
    final list = entry.value;
    if (list.length == 1) {
      if (!list.first.cleared) out.add(list.first.link);
      continue;
    }
    // 多个在修记录指向同一条正式成绩时，优先取时间戳最新的决定。
    var maxTs = -1;
    final winners = <_InheritedCandidate>[];
    for (final c in list) {
      final ts = c.updatedAtMs ?? -1;
      if (ts > maxTs) {
        maxTs = ts;
        winners
          ..clear()
          ..add(c);
      } else if (ts == maxTs) {
        winners.add(c);
      }
    }
    final first = winners.first;
    final allSame = winners.every(
      (w) =>
          w.cleared == first.cleared &&
          w.link.unlinked == first.link.unlinked &&
          w.link.requirementKey == first.link.requirementKey,
    );
    if (allSame && !first.cleared) {
      out.add(first.link);
    }
  }
  return out;
}

/// 校验手动关联目标是否存在于当前方案的修读要求项中。
bool isValidRequirementKey(PlanMajor major, String key) {
  for (final option in requirementOptions(major)) {
    if (option.key == key) return true;
  }
  return false;
}

/// 在修课程服务：所有操作都是纯函数式的，返回新的 [PlanningOverlay]。
///
/// 不读写正式成绩、不触发通知、不改动 computeProgress。
class InProgressService {
  const InProgressService._();

  static PlanningOverlay addCourse(
    PlanningOverlay overlay,
    InProgressCourse course, {
    PlanMajor? major,
    Map<String, String> officialCategoryByName = const <String, String>{},
    List<CustomRule> rules = const <CustomRule>[],
  }) {
    final normalized = major == null
        ? course
        : applyAutoMatch(
            course,
            major,
            officialCategoryByName: officialCategoryByName,
            rules: rules,
          );
    return overlay.upsert(normalized);
  }

  static PlanningOverlay removeCourse(PlanningOverlay overlay, String kth) =>
      overlay.remove(kth);

  /// 手动关联到指定修读要求项；key 为 null/空串时显式标记为手动不计入（避免自动回弹）；
  /// key 不在方案中时清除手动关联。
  static PlanningOverlay link(PlanningOverlay overlay, String kth, String? requirementKey, {PlanMajor? major}) {
    final key = requirementKey?.trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (key == null || key.isEmpty) {
      return overlay.update(
        kth,
        (c) => c.copyWith(
          manualRequirementId: null,
          manualUnlinked: true,
          manualUpdatedAtMs: nowMs,
        ),
      );
    }
    final valid = major == null || isValidRequirementKey(major, key);
    return overlay.update(kth, (c) {
      if (!valid) {
        return c.copyWith(
          manualRequirementId: null,
          manualUnlinked: false,
          manualUpdatedAtMs: nowMs,
        );
      }
      return c.copyWith(
        manualRequirementId: key,
        manualUnlinked: false,
        manualUpdatedAtMs: nowMs,
      );
    });
  }

  static PlanningOverlay clearManualLink(PlanningOverlay overlay, String kth) =>
      overlay.clearManualLink(kth);

  static PlanningOverlay setExpectedCount(PlanningOverlay overlay, String kth, bool expected) =>
      overlay.update(kth, (c) => c.copyWith(expectedCount: expected));

  static PlanningOverlay setSimulatedGrade(PlanningOverlay overlay, String kth, String grade) =>
      overlay.update(kth, (c) => c.copyWith(simulatedGrade: grade.trim()));

  /// 用培养方案刷新所有课程的自动匹配结果，保留用户手动设置。
  static PlanningOverlay rematch(
    PlanningOverlay overlay,
    PlanMajor major, {
    Map<String, String> officialCategoryByName = const <String, String>{},
    List<CustomRule> rules = const <CustomRule>[],
  }) =>
      PlanningOverlay(
        courses: overlay.courses
            .map(
              (c) => applyAutoMatch(
                c,
                major,
                officialCategoryByName: officialCategoryByName,
                rules: rules,
              ),
            )
            .toList(),
      );
}
