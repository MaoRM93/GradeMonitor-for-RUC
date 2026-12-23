/// 在修课程自动匹配与手动关联逻辑。
///
/// 只负责计算/整理 [InProgressCourse] 的匹配候选，不修改正式成绩数据。
library;

import '../../../core/utils/meta_separator.dart';
import '../../../views/progress/progress_core.dart';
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
  const MatchResult({this.requirementId, this.candidates = const <String>[]});

  /// 唯一且可信的匹配结果；为 null 表示未匹配或存在多候选。
  final String? requirementId;

  /// 命中同一归一化名称的所有候选 key。
  final List<String> candidates;

  bool get ambiguous => requirementId == null && candidates.length > 1;
  bool get unmatched => requirementId == null && candidates.isEmpty;
}

final RegExp _planNoteCourseRe = RegExp(r'《([^》]+)》');

/// 自动匹配在修课程到修读要求项。
///
/// 匹配优先级：
/// 1) 课程名与培养方案子项名归一化全字匹配；
/// 2) 课程名与培养方案各子项修读要求（`《课程名》`）精确匹配（仅接受唯一候选）；
/// 3) 课程名与所选专业 [major]“一、课程体系”内完整课程名的类别映射精确匹配（允许大小写与空格差异）；
/// 4) 课表返回类别 / 正式成绩中同名课程的类别与子项名归一化全字匹配。
/// 多候选或无明确匹配时不给自动结果，留待用户手动选择。
MatchResult matchRequirementForCourse({
  required String name,
  String? category,
  required PlanMajor major,
  Map<String, String> officialCategoryByName = const <String, String>{},
}) {
  final validKeys = <String>{};
  final byName = <String, List<String>>{};
  final byCourseTitle = <String, List<String>>{};
  for (final module in progressModules(major)) {
    for (final item in module.items) {
      final key = itemKey(module.name, item.name);
      validKeys.add(key);
      final norm = normalizeCategory(item.name);
      if (norm.isNotEmpty) {
        byName.putIfAbsent(norm, () => <String>[]).add(key);
      }
      for (final match in _planNoteCourseRe.allMatches(item.note)) {
        final courseNorm = normalizeCourseTitle(match.group(1) ?? '');
        if (courseNorm.isNotEmpty) {
          byCourseTitle.putIfAbsent(courseNorm, () => <String>[]).add(key);
        }
      }
    }
  }
  List<String>? lookupByCategory(String raw) {
    final norm = normalizeCategory(raw);
    if (norm.isEmpty) return null;
    final hits = byName[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList();
  }

  List<String>? lookupByCourseTitle(String raw) {
    final norm = normalizeCourseTitle(raw);
    if (norm.isEmpty) return null;
    final hits = byCourseTitle[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList();
  }

  final normName = normalizeCourseTitle(name);
  List<String>? hits = lookupByCategory(name);
  // 培养方案修读要求里明确写出的《课程名》比课程体系表的归类更可信，
  // 先于课程体系映射使用，避免课程体系表某一节标题识别失败时把课程归错。
  hits ??= lookupByCourseTitle(name);
  if (hits == null && normName.isNotEmpty) {
    final catalogHit = major.courseCategories[normName];
    if (catalogHit != null && validKeys.contains(catalogHit)) {
      hits = <String>[catalogHit];
    }
  }
  hits ??= lookupByCategory(category ?? '');
  if (hits == null && normName.isNotEmpty) {
    final officialCat = officialCategoryByName[normName];
    if (officialCat != null && officialCat.trim().isNotEmpty) {
      hits = lookupByCategory(officialCat);
    }
  }
  if (hits == null) return const MatchResult();
  if (hits.length == 1) return MatchResult(requirementId: hits.first, candidates: List.unmodifiable(hits));
  return MatchResult(candidates: List.unmodifiable(hits));
}

/// 对在修课程重新做自动匹配（保留手动关联、预计计入与模拟成绩）。
InProgressCourse applyAutoMatch(
  InProgressCourse course,
  PlanMajor major, {
  Map<String, String> officialCategoryByName = const <String, String>{},
}) {
  final result = matchRequirementForCourse(
    name: course.name,
    category: course.category,
    major: major,
    officialCategoryByName: officialCategoryByName,
  );
  return course.copyWith(matchedRequirementId: result.requirementId);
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
  }) {
    final normalized = major == null
        ? course
        : applyAutoMatch(
            course,
            major,
            officialCategoryByName: officialCategoryByName,
          );
    return overlay.upsert(normalized);
  }

  static PlanningOverlay removeCourse(PlanningOverlay overlay, String kth) =>
      overlay.remove(kth);

  /// 手动关联到指定修读要求项；key 为 null/空串时显式取消关联（同时清空自动匹配，避免回弹）；
  /// key 不在方案中时清除手动关联。
  static PlanningOverlay link(PlanningOverlay overlay, String kth, String? requirementKey, {PlanMajor? major}) {
    final key = requirementKey?.trim();
    if (key == null || key.isEmpty) {
      return overlay.update(
        kth,
        (c) => c.copyWith(manualRequirementId: null, matchedRequirementId: null),
      );
    }
    final valid = major == null || isValidRequirementKey(major, key);
    return overlay.update(kth, (c) {
      if (!valid) return c.copyWith(manualRequirementId: null);
      return c.copyWith(manualRequirementId: key);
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
  }) =>
      PlanningOverlay(
        courses: overlay.courses
            .map(
              (c) => applyAutoMatch(
                c,
                major,
                officialCategoryByName: officialCategoryByName,
              ),
            )
            .toList(),
      );
}
