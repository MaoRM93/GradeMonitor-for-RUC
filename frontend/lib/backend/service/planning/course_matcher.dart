/// 统一的课程匹配引擎（纯 Dart，无 UI 依赖）。
///
/// 供正式成绩进度计算（`computeProgress`）与在修课程预测（`matchRequirementForCourse`）
/// 共同使用，确保同一门课程在修读期间与出分后遵循一致的匹配规则与优先级。
///
/// 自动匹配不再“先命中先返回”：先收集所有可靠来源的候选归属，只有所有来源指向
/// 同一子项、且不存在条件认定/替代/排除语义时才自动归类；否则保留候选并交由用户确认。
library;

import '../../../views/progress/progress_core.dart';
import '../../../views/progress/progress_store.dart';

/// 课程匹配的来源。
enum CourseMatchSource {
  excluded,
  unclassified,
  manualOverride,
  customRuleCourseName,
  customRuleCategory,
  specialRule,
  majorCatalog,
  curriculumCatalog,
  requirementNote,
  categoryExact,
  itemNameExact,
  officialHistory,
  none,
}

/// 课程匹配的结果状态。
enum CourseMatchStatus {
  autoMatched,
  manual,
  ambiguous,
  conflict,
  conditional,
  unmatched,
  excluded,
  unclassified,
}

/// 单条匹配依据，供结果追溯和界面展示。
class CourseMatchEvidence {
  const CourseMatchEvidence({
    required this.source,
    this.requirementIds = const <String>[],
    this.reason = '',
  });

  final CourseMatchSource source;
  final List<String> requirementIds;
  final String reason;
}

/// 单门课程的匹配结果（带可追溯的来源与候选列表）。
class CourseMatchResult {
  const CourseMatchResult({
    this.requirementId,
    this.status = CourseMatchStatus.unmatched,
    this.source = CourseMatchSource.none,
    this.candidates = const <String>[],
    this.reason = '',
    this.evidence = const <CourseMatchEvidence>[],
  });

  /// 唯一且可信的归属子项 key（`模块/子项`）；为 null 表示未自动归类。
  final String? requirementId;

  final CourseMatchStatus status;
  final CourseMatchSource source;

  /// 所有候选子项 key（按来源优先级去重）。
  final List<String> candidates;

  /// 面向界面的简短匹配依据说明。
  final String reason;

  /// 参与本次判断的全部来源与依据。
  final List<CourseMatchEvidence> evidence;

  bool get ambiguous =>
      requirementId == null &&
      (status == CourseMatchStatus.ambiguous || candidates.length > 1);
  bool get unmatched => requirementId == null && candidates.isEmpty;
  bool get hasConflict => status == CourseMatchStatus.conflict;
  bool get isConditional => status == CourseMatchStatus.conditional;
  bool get needsConfirmation =>
      status == CourseMatchStatus.ambiguous ||
      status == CourseMatchStatus.conflict ||
      status == CourseMatchStatus.conditional;
  bool get isManual =>
      status == CourseMatchStatus.manual ||
      status == CourseMatchStatus.excluded ||
      status == CourseMatchStatus.unclassified;
}

final RegExp _planNoteCourseRe = RegExp(r'《([^》]+)》');

/// 出现以下语义时，该《课程名》不能作为无条件自动归类依据。
final RegExp _conditionalContextRe = RegExp(
  r'转专业|转入|仅限|经学院认定|经认定|可认定|认定为|认定|替代|替换|冲抵|顶替|'
  r'免修|建议用|任选|自选|选择|从.{0,40}中|除.{0,40}外|'
  r'例如|如：|包括但不限于|不再修读|不得重复|不允许重复',
);

/// 明确排除/否定该课程的语义，不推荐到对应子项。
final RegExp _negativeContextRe = RegExp(
  r'不包括|不含|不再修读|不得重复|不允许重复|不计入|不得计入|不予认定|不得认定',
);

/// 截取《课程名》所在的局部子句（按句号、分号、逗号、换行切分；冒号保留以便
/// “例如”等前缀与后面的课程名处于同一子句）。
String _clauseAround(String note, int matchStart, int matchEnd) {
  bool isBoundary(String ch) =>
      ch == '。' || ch == '；' || ch == ';' || ch == '，' || ch == ',' || ch == '\n';
  var start = 0;
  for (var i = matchStart - 1; i >= 0; i--) {
    if (isBoundary(note[i])) {
      start = i + 1;
      break;
    }
  }
  var end = note.length;
  for (var i = matchEnd; i < note.length; i++) {
    if (isBoundary(note[i])) {
      end = i;
      break;
    }
  }
  return note.substring(start, end);
}

/// 按培养方案缓存的匹配索引，避免每次匹配都遍历全部模块和修读要求。
class PlanMatchIndex {
  PlanMatchIndex._({
    required this.validKeys,
    required this.byItemName,
    required this.byStrictItemName,
    required this.byCourseTitle,
    required this.conditionalCourseTitles,
    required this.rejectedByCourse,
    required this.itemCredits,
  });

  final Set<String> validKeys;
  final Map<String, List<String>> byItemName;
  final Map<String, List<String>> byStrictItemName;
  final Map<String, List<String>> byCourseTitle;
  final Map<String, List<String>> conditionalCourseTitles;

  /// 课程名 -> 明确排除该课程的子项 key 列表（修读要求否定语境）。
  final Map<String, List<String>> rejectedByCourse;

  final Map<String, double> itemCredits;

  static final Expando<PlanMatchIndex> _cache = Expando<PlanMatchIndex>();

  /// 获取或构建指定 [PlanMajor] 的匹配索引。
  static PlanMatchIndex of(PlanMajor major) {
    final cached = _cache[major];
    if (cached != null) return cached;

    final validKeys = <String>{};
    final byItemName = <String, List<String>>{};
    final byStrictItemName = <String, List<String>>{};
    final byCourseTitle = <String, List<String>>{};
    final conditionalCourseTitles = <String, List<String>>{};
    final rejectedByCourse = <String, List<String>>{};
    final itemCredits = <String, double>{};

    void addUnique(Map<String, List<String>> map, String key, String target) {
      final list = map.putIfAbsent(key, () => <String>[]);
      if (!list.contains(target)) list.add(target);
    }

    for (final module in progressModules(major)) {
      for (final item in module.items) {
        final key = itemKey(module.name, item.name);
        validKeys.add(key);
        itemCredits[key] = item.credits;
        final norm = normalizeCategory(item.name);
        if (norm.isNotEmpty) {
          addUnique(byItemName, norm, key);
        }
        final strictNorm = normalizeCourseTitle(item.name);
        if (strictNorm.isNotEmpty) {
          addUnique(byStrictItemName, strictNorm, key);
        }
        if (item.note.isNotEmpty) {
          for (final match in _planNoteCourseRe.allMatches(item.note)) {
            final courseNorm = normalizeCourseTitle(match.group(1) ?? '');
            if (courseNorm.isEmpty) continue;
            final clause = _clauseAround(item.note, match.start, match.end);
            if (_negativeContextRe.hasMatch(clause)) {
              addUnique(rejectedByCourse, courseNorm, key);
            } else if (_conditionalContextRe.hasMatch(clause)) {
              addUnique(conditionalCourseTitles, courseNorm, key);
            } else {
              addUnique(byCourseTitle, courseNorm, key);
            }
          }
        }
      }
    }

    final built = PlanMatchIndex._(
      validKeys: validKeys,
      byItemName: byItemName,
      byStrictItemName: byStrictItemName,
      byCourseTitle: byCourseTitle,
      conditionalCourseTitles: conditionalCourseTitles,
      rejectedByCourse: rejectedByCourse,
      itemCredits: itemCredits,
    );
    _cache[major] = built;
    return built;
  }

  List<String>? lookupByCategory(String raw) {
    final norm = normalizeCategory(raw);
    if (norm.isEmpty) return null;
    final hits = byItemName[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList(growable: false);
  }

  List<String>? lookupByStrictItemName(String raw) {
    final norm = normalizeCourseTitle(raw);
    if (norm.isEmpty) return null;
    final hits = byStrictItemName[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList(growable: false);
  }

  List<String>? lookupByCourseTitle(String raw) {
    final norm = normalizeCourseTitle(raw);
    if (norm.isEmpty) return null;
    final hits = byCourseTitle[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList(growable: false);
  }

  List<String>? lookupConditionalCourseTitle(String raw) {
    final norm = normalizeCourseTitle(raw);
    if (norm.isEmpty) return null;
    final hits = conditionalCourseTitles[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList(growable: false);
  }

  List<String>? lookupRejectedForCourse(String raw) {
    final norm = normalizeCourseTitle(raw);
    if (norm.isEmpty) return null;
    final hits = rejectedByCourse[norm];
    if (hits == null || hits.isEmpty) return null;
    return hits.toSet().toList(growable: false);
  }
}

/// 统一的课程匹配入口。
///
/// 优先级：
/// 1. 用户排除 / 取消归类；
/// 2. 用户手动指定（[overrideKey]）；
/// 3. 用户自定义规则（课程名严格匹配 -> 类别名归一化匹配）；
/// 4. 专业特殊规则（如马克思主义理论专业的思政实践课、形势与政策）；
/// 5. 自动证据收集：专业专属目录、公共目录、无条件修读要求、课程类别、
///    课程名与子项名精确匹配、历史成绩类别；
/// 6. 所有自动证据必须指向同一子项、且不存在条件认定/否定语境，否则返回
///    `ambiguous` / `conflict` / `conditional` 并保留候选，不强制归类。
///
/// [matchItemNameDirectly] 与 [enforceSpecialRules] 默认一致开启，调用方不再
/// 因正式成绩/在修课程而使用两套不同规则。
CourseMatchResult matchCourse({
  required PlanMajor major,
  required String name,
  String category = '',
  String? overrideKey,
  bool isExcluded = false,
  bool isUnclassified = false,
  List<CustomRule> rules = const <CustomRule>[],
  Map<String, String> officialCategoryByName = const <String, String>{},
  bool matchItemNameDirectly = true,
  bool enforceSpecialRules = true,
}) {
  if (isExcluded) {
    return const CourseMatchResult(
      status: CourseMatchStatus.excluded,
      source: CourseMatchSource.excluded,
      reason: '已排除课程',
    );
  }
  if (isUnclassified) {
    return const CourseMatchResult(
      status: CourseMatchStatus.unclassified,
      source: CourseMatchSource.unclassified,
      reason: '已取消归类',
    );
  }

  final index = PlanMatchIndex.of(major);

  // 2. 用户手动指定
  if (overrideKey != null &&
      overrideKey.isNotEmpty &&
      index.validKeys.contains(overrideKey)) {
    return CourseMatchResult(
      requirementId: overrideKey,
      status: CourseMatchStatus.manual,
      source: CourseMatchSource.manualOverride,
      candidates: <String>[overrideKey],
      reason: '已手动指定',
      evidence: <CourseMatchEvidence>[
        CourseMatchEvidence(
          source: CourseMatchSource.manualOverride,
          requirementIds: <String>[overrideKey],
          reason: '已手动指定',
        ),
      ],
    );
  }

  // 3. 用户自定义规则（课程名严格归一，兼容旧规则）
  final normCourse = normalizeCourseTitle(name);
  final normCat = normalizeCategory(category);
  if (rules.isNotEmpty) {
    for (final rule in rules) {
      if (!index.validKeys.contains(rule.right)) continue;
      final ruleTitle = normalizeCourseTitle(rule.left);
      if (ruleTitle.isNotEmpty && ruleTitle == normCourse) {
        return CourseMatchResult(
          requirementId: rule.right,
          status: CourseMatchStatus.manual,
          source: CourseMatchSource.customRuleCourseName,
          candidates: <String>[rule.right],
          reason: '根据自定义规则归类',
          evidence: <CourseMatchEvidence>[
            CourseMatchEvidence(
              source: CourseMatchSource.customRuleCourseName,
              requirementIds: <String>[rule.right],
              reason: '根据自定义规则归类',
            ),
          ],
        );
      }
    }
    for (final rule in rules) {
      if (!index.validKeys.contains(rule.right)) continue;
      final ruleCat = normalizeCategory(rule.left);
      if (ruleCat.isNotEmpty && ruleCat == normCat) {
        return CourseMatchResult(
          requirementId: rule.right,
          status: CourseMatchStatus.manual,
          source: CourseMatchSource.customRuleCategory,
          candidates: <String>[rule.right],
          reason: '根据自定义规则归类',
          evidence: <CourseMatchEvidence>[
            CourseMatchEvidence(
              source: CourseMatchSource.customRuleCategory,
              requirementIds: <String>[rule.right],
              reason: '根据自定义规则归类',
            ),
          ],
        );
      }
    }
  }

  // 4. 专业特殊规则
  if (enforceSpecialRules) {
    final nameNorm = normalizeCategory(name);
    final isIdeologicalPractice = nameNorm == normalizeCategory('思政实践课');
    final isSituationAndPolicy =
        nameNorm == normalizeCategory('形势与政策') ||
        normCat == normalizeCategory('形势与政策');
    if (isSituationAndPolicy ||
        (major.name == '马克思主义理论' && isIdeologicalPractice)) {
      return const CourseMatchResult(
        status: CourseMatchStatus.unmatched,
        source: CourseMatchSource.specialRule,
        reason: '需按专业特殊规则或人工确认处理',
      );
    }
  }

  // 5. 收集所有自动来源的证据（不再命中即返回，避免掩盖来源冲突）。
  final evidences = <CourseMatchEvidence>[];
  final seenEvidence = <String>{};

  void addEvidence(
    CourseMatchSource source,
    Iterable<String>? keys,
    String reason,
  ) {
    if (keys == null) return;
    final valid = <String>[];
    for (final key in keys) {
      if (index.validKeys.contains(key) && !valid.contains(key)) {
        valid.add(key);
      }
    }
    if (valid.isEmpty) return;
    final signature = '${source.name}:${valid.join('|')}';
    if (!seenEvidence.add(signature)) return;
    evidences.add(
      CourseMatchEvidence(
        source: source,
        requirementIds: List<String>.unmodifiable(valid),
        reason: reason,
      ),
    );
  }

  // 专业专属课程映射（scoped / courses）
  if (normCourse.isNotEmpty && major.majorCatalogCandidates.isNotEmpty) {
    addEvidence(
      CourseMatchSource.majorCatalog,
      major.majorCatalogCandidates[normCourse],
      '根据本专业专属课程映射自动归类',
    );
  }
  // 培养方案公共课程目录
  if (normCourse.isNotEmpty && major.catalogCandidates.isNotEmpty) {
    addEvidence(
      CourseMatchSource.curriculumCatalog,
      major.catalogCandidates[normCourse],
      '根据本专业培养方案自动归类',
    );
  }
  // 兼容手工构造 / 旧数据的单一 courseCategories
  if (normCourse.isNotEmpty &&
      major.catalogCandidates.isEmpty &&
      major.majorCatalogCandidates.isEmpty) {
    final catalogHit = major.courseCategories[normCourse];
    if (catalogHit != null) {
      addEvidence(
        CourseMatchSource.curriculumCatalog,
        <String>[catalogHit],
        '根据本专业培养方案自动归类',
      );
    }
  }

  // 修读要求中明确且无条件的《课程名》
  addEvidence(
    CourseMatchSource.requirementNote,
    index.lookupByCourseTitle(name),
    '根据培养方案修读要求自动归类',
  );

  // 课程名直接等于子项名（严格归一化，避免误合并括号/分级）
  if (matchItemNameDirectly) {
    addEvidence(
      CourseMatchSource.itemNameExact,
      index.lookupByStrictItemName(name),
      '根据课程名称匹配培养方案子项',
    );
  }

  // 教务/课表课程类别精确匹配
  addEvidence(
    CourseMatchSource.categoryExact,
    index.lookupByCategory(category),
    '根据课程类别自动归类',
  );

  // 历史正式成绩中同名课程的类别（在修课程使用）
  if (normCourse.isNotEmpty && officialCategoryByName.isNotEmpty) {
    final officialCat = officialCategoryByName[normCourse];
    if (officialCat != null && officialCat.trim().isNotEmpty) {
      addEvidence(
        CourseMatchSource.officialHistory,
        index.lookupByCategory(officialCat),
        '根据历史成绩类别自动归类',
      );
    }
  }

  final rejected = index.lookupRejectedForCourse(name) ?? const <String>[];
  final conditional =
      index.lookupConditionalCourseTitle(name) ?? const <String>[];

  final autoKeys = <String>[];
  for (final ev in evidences) {
    for (final key in ev.requirementIds) {
      // 修读要求明确排除的归属不再作为自动候选。
      if (rejected.contains(key)) continue;
      if (!autoKeys.contains(key)) autoKeys.add(key);
    }
  }
  final conditionalAll = <String>[
    for (final key in conditional)
      if (!rejected.contains(key) && index.validKeys.contains(key)) key,
  ];
  final conditionalKeys = <String>[
    for (final key in conditionalAll)
      if (!autoKeys.contains(key)) key,
  ];

  if (autoKeys.isEmpty && conditionalKeys.isEmpty) {
    if (rejected.isNotEmpty) {
      return const CourseMatchResult(
        status: CourseMatchStatus.unmatched,
        source: CourseMatchSource.requirementNote,
        reason: '修读要求明确排除或限制了该课程，请手动确认',
      );
    }
    return const CourseMatchResult();
  }

  if (autoKeys.isEmpty) {
    return CourseMatchResult(
      status: CourseMatchStatus.conditional,
      source: CourseMatchSource.requirementNote,
      candidates: List<String>.unmodifiable(conditionalKeys),
      reason: '修读要求存在特定认定条件，请手动确认',
      evidence: const <CourseMatchEvidence>[
        CourseMatchEvidence(
          source: CourseMatchSource.requirementNote,
          reason: '修读要求存在特定认定条件',
        ),
      ],
    );
  }

  if (conditionalAll.isNotEmpty) {
    final union = <String>[...autoKeys, ...conditionalKeys];
    if (autoKeys.length == 1 && union.length == 1) {
      return CourseMatchResult(
        status: CourseMatchStatus.conditional,
        source: CourseMatchSource.requirementNote,
        candidates: List<String>.unmodifiable(union),
        reason: '修读要求存在特定认定条件，请手动确认',
        evidence: List<CourseMatchEvidence>.unmodifiable(evidences),
      );
    }
    return CourseMatchResult(
      status: CourseMatchStatus.conflict,
      source: CourseMatchSource.requirementNote,
      candidates: List<String>.unmodifiable(union),
      reason: '课程目录与修读要求存在冲突或认定条件，请手动确认',
      evidence: List<CourseMatchEvidence>.unmodifiable(evidences),
    );
  }

  if (autoKeys.length > 1) {
    final contributingSources = <CourseMatchSource>{};
    for (final ev in evidences) {
      if (ev.requirementIds.any(autoKeys.contains)) {
        contributingSources.add(ev.source);
      }
    }
    final isConflict = contributingSources.length > 1;
    return CourseMatchResult(
      status: isConflict
          ? CourseMatchStatus.conflict
          : CourseMatchStatus.ambiguous,
      source: evidences.first.source,
      candidates: List<String>.unmodifiable(autoKeys),
      reason: isConflict
          ? '多个来源给出了不同归属，请手动确认'
          : '存在多个候选归属，请手动确认',
      evidence: List<CourseMatchEvidence>.unmodifiable(evidences),
    );
  }

  final winner = autoKeys.single;
  final primary = evidences.firstWhere(
    (ev) => ev.requirementIds.contains(winner),
  );
  return CourseMatchResult(
    requirementId: winner,
    status: CourseMatchStatus.autoMatched,
    source: primary.source,
    candidates: <String>[winner],
    reason: primary.reason,
    evidence: List<CourseMatchEvidence>.unmodifiable(evidences),
  );
}
