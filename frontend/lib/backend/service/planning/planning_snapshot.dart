/// 学业规划预计数据模型与纯计算。
///
/// 重要边界：本文件只做“预计 / 模拟”，绝不修改正式成绩、正式进度或绩点算法。
/// 在修课程只影响 [PlanningEstimate.expectedAdditionalCredits] 等预计字段，
/// 正式已获学分始终等于 [ProgressResult.earned]。
library;

import '../../../providers/grades_provider.dart';
import '../../../views/progress/progress_core.dart';

/// 判断 kth 是否为来自教务的可靠课程/教学班编号。
///
/// 手动添加（`manual-...`）和课表兜底（`tt-...`）生成的临时本地 ID 不能用于
/// 跨出分/跨学期的官方身份冲突判断。
bool isReliableOfficialKth(String kth) {
  final id = kth.trim();
  if (id.isEmpty) return false;
  if (id.startsWith('manual-') || id.startsWith('tt-')) return false;
  return true;
}

/// 一门在修课程（独立存储，不属于成绩单数据）。
///
/// [matchedRequirementId] 是按课程类别/名称自动匹配到的修读要求项 key，
/// 可能为 null（未匹配或多候选不确定）。[manualRequirementId] 是用户手动
/// 关联的目标，优先级高于自动匹配。两者都是 `模块/子项` 形式的 key。
/// [manualUnlinked] 表示用户显式选择“未匹配（不计入）”，优先级与手动关联
/// 相同，自动重新匹配时不得覆盖。
class InProgressCourse {
  const InProgressCourse({
    required this.kth,
    required this.name,
    required this.credit,
    this.semester = '',
    this.category = '',
    this.matchedRequirementId,
    this.manualRequirementId,
    this.manualUnlinked = false,
    this.manualUpdatedAtMs,
    this.expectedCount = true,
    this.simulatedGrade = '',
  });

  final String kth;
  final String name;
  final double credit;
  final String semester;

  /// 课程类别（如“通识必修课”），用于自动匹配修读要求项。
  final String category;

  final String? matchedRequirementId;
  final String? manualRequirementId;

  /// 用户显式选择“未匹配（不计入）”。为 true 时不采用自动匹配结果。
  final bool manualUnlinked;

  /// 用户最后一次手动修改归属（或手动不计入）的时间戳（毫秒）。
  final int? manualUpdatedAtMs;
  final bool expectedCount;

  /// 模拟成绩原文（百分制、等级制等）。只保存在独立存储中。
  final String simulatedGrade;

  static const Object _unset = Object();

  /// 实际用于预计进度的目标：手动关联优先，手动不计入次之。
  String? get requirementId {
    if (manualUnlinked) return null;
    final manual = manualRequirementId?.trim();
    if (manual != null && manual.isNotEmpty) return manual;
    final auto = matchedRequirementId?.trim();
    if (auto != null && auto.isNotEmpty) return auto;
    return null;
  }

  bool get manuallyLinked =>
      !manualUnlinked && (manualRequirementId?.trim().isNotEmpty ?? false);

  /// 没有手动关联、没有手动不计入，也没有自动匹配结果，等待用户手动关联。
  bool get needsManualLink => !manuallyLinked && !manualUnlinked && !_hasAutoMatch;

  bool get _hasAutoMatch =>
      (matchedRequirementId?.trim().isNotEmpty ?? false);

  /// 预计计入时的有效模拟绩点；无效或 P/F 等不计绩点的成绩返回 null。
  double? get simulatedGpa => parseSimulatedGpa(simulatedGrade);

  InProgressCourse copyWith({
    String? kth,
    String? name,
    double? credit,
    String? semester,
    String? category,
    Object? matchedRequirementId = _unset,
    Object? manualRequirementId = _unset,
    bool? manualUnlinked,
    Object? manualUpdatedAtMs = _unset,
    bool? expectedCount,
    String? simulatedGrade,
  }) {
    return InProgressCourse(
      kth: kth ?? this.kth,
      name: name ?? this.name,
      credit: credit ?? this.credit,
      semester: semester ?? this.semester,
      category: category ?? this.category,
      matchedRequirementId: identical(matchedRequirementId, _unset)
          ? this.matchedRequirementId
          : matchedRequirementId as String?,
      manualRequirementId: identical(manualRequirementId, _unset)
          ? this.manualRequirementId
          : manualRequirementId as String?,
      manualUnlinked: manualUnlinked ?? this.manualUnlinked,
      manualUpdatedAtMs: identical(manualUpdatedAtMs, _unset)
          ? this.manualUpdatedAtMs
          : manualUpdatedAtMs as int?,
      expectedCount: expectedCount ?? this.expectedCount,
      simulatedGrade: simulatedGrade ?? this.simulatedGrade,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kth': kth,
        'name': name,
        'credit': credit,
        'semester': semester,
        'category': category,
        'matchedRequirementId': matchedRequirementId,
        'manualRequirementId': manualRequirementId,
        'manualUnlinked': manualUnlinked,
        'manualUpdatedAtMs': manualUpdatedAtMs,
        'expectedCount': expectedCount,
        'simulatedGrade': simulatedGrade,
      };

  static InProgressCourse? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kth = (raw['kth'] ?? '').toString().trim();
    final name = (raw['name'] ?? '').toString().trim();
    if (kth.isEmpty || name.isEmpty) return null;
    final creditRaw = raw['credit'];
    final credit = creditRaw is num
        ? creditRaw.toDouble()
        : double.tryParse((creditRaw ?? '').toString().trim());
    if (credit == null || credit.isNaN || credit.isInfinite || credit < 0) {
      return null;
    }
    String? opt(Object? v) {
      final s = (v ?? '').toString().trim();
      return s.isEmpty ? null : s;
    }
    return InProgressCourse(
      kth: kth,
      name: name,
      credit: credit,
      semester: (raw['semester'] ?? '').toString().trim(),
      category: (raw['category'] ?? '').toString().trim(),
      matchedRequirementId: opt(raw['matchedRequirementId']),
      manualRequirementId: opt(raw['manualRequirementId']),
      manualUnlinked: raw['manualUnlinked'] == true,
      manualUpdatedAtMs: raw['manualUpdatedAtMs'] is num
          ? (raw['manualUpdatedAtMs'] as num).toInt()
          : int.tryParse((raw['manualUpdatedAtMs'] ?? '').toString().trim()),
      expectedCount: raw['expectedCount'] is bool
          ? raw['expectedCount'] as bool
          : true,
      simulatedGrade: (raw['simulatedGrade'] ?? '').toString().trim(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is InProgressCourse &&
      other.kth == kth &&
      other.name == name &&
      other.credit == credit &&
      other.semester == semester &&
      other.category == category &&
      other.matchedRequirementId == matchedRequirementId &&
      other.manualRequirementId == manualRequirementId &&
      other.manualUnlinked == manualUnlinked &&
      other.manualUpdatedAtMs == manualUpdatedAtMs &&
      other.expectedCount == expectedCount &&
      other.simulatedGrade == simulatedGrade;

  @override
  int get hashCode => Object.hash(kth, name, credit, semester, category,
      matchedRequirementId, manualRequirementId, manualUnlinked,
      manualUpdatedAtMs, expectedCount, simulatedGrade);

  @override
  String toString() =>
      'InProgressCourse(kth: $kth, name: $name, credit: $credit, semester: $semester, '
      'matchedRequirementId: $matchedRequirementId, manualRequirementId: $manualRequirementId, '
      'manualUnlinked: $manualUnlinked, expectedCount: $expectedCount, simulatedGrade: $simulatedGrade)';
}

/// 模拟成绩解析结果。仅用于独立的模拟展示，不参与正式绩点计算。
class SimulatedGradeValue {
  const SimulatedGradeValue({this.gpa, this.score});

  /// 4.0 制模拟绩点；P/F 等不计绩点的成绩为 null。
  final double? gpa;

  /// 百分制分数（若输入为百分制）；等级制为 null。
  final double? score;
}

const Map<String, double> _letterGpa = <String, double>{
  'A+': 4.0,
  'A': 4.0,
  'A-': 3.7,
  'B+': 3.3,
  'B': 3.0,
  'B-': 2.7,
  'C+': 2.3,
  'C': 2.0,
  'C-': 1.7,
  'D+': 1.3,
  'D': 1.0,
  'F': 0.0,
};

const Map<String, double> _levelGpa = <String, double>{
  '优秀': 4.0,
  '良好': 3.0,
  '中等': 2.0,
  '及格': 1.0,
  '不及格': 0.0,
};

/// 解析模拟成绩：支持百分制（0-100）或等级（A/A-/B+…/优秀/良好/…）。
///
/// 百分制换算仅用于模拟展示（常见 4.0 制分段），与正式绩点算法无关。
/// P / 合格 / 通过 等不计绩点的成绩返回 [SimulatedGradeValue] 且 gpa 为 null。
/// 无法识别时返回 null。
SimulatedGradeValue? parseSimulatedGradeValue(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final upper = text.toUpperCase();
  if (upper == 'P' || text == '合格' || text == '通过' || text == '免修') {
    return const SimulatedGradeValue();
  }
  final letter = _letterGpa[upper];
  if (letter != null) return SimulatedGradeValue(gpa: letter);
  final level = _levelGpa[text];
  if (level != null) return SimulatedGradeValue(gpa: level);
  // 百分制：允许 88 / 88.5，0..100。不解析带有其他字符的内容。
  final numeric = double.tryParse(text);
  if (numeric == null || numeric.isNaN || numeric.isInfinite) return null;
  if (numeric < 0 || numeric > 100) return null;
  return SimulatedGradeValue(gpa: _percentToGpa(numeric), score: numeric);
}

/// 模拟用百分制到 4.0 制绩点的换算。
double _percentToGpa(double score) {
  if (score >= 90) return 4.0;
  if (score >= 85) return 3.7;
  if (score >= 82) return 3.3;
  if (score >= 78) return 3.0;
  if (score >= 75) return 2.7;
  if (score >= 72) return 2.3;
  if (score >= 68) return 2.0;
  if (score >= 64) return 1.5;
  if (score >= 60) return 1.0;
  return 0.0;
}

/// 返回模拟绩点；无效输入或 P/F 等不计绩点返回 null。
double? parseSimulatedGpa(String raw) => parseSimulatedGradeValue(raw)?.gpa;

/// 预计进度结果：与正式 [ProgressResult] 完全分离。
class PlanningEstimate {
  const PlanningEstimate({
    required this.officialEarned,
    required this.officialRequired,
    required this.officialRatio,
    required this.expectedAdditionalCredits,
    required this.inProgressCount,
    required this.inProgressCredits,
    required this.includedCount,
    required this.pendingLinkCount,
    required this.simulatedCredits,
    required this.simulatedGpa,
    this.expectedByItem = const <String, double>{},
  });

  /// 正式已获学分（原样保留，不含任何在修或模拟数据）。
  final double officialEarned;
  final double officialRequired;
  final double officialRatio;

  /// 在修课程预计额外计入的学分（逐项受修读要求剩余学分上限约束）。
  final double expectedAdditionalCredits;

  final int inProgressCount;
  final double inProgressCredits;

  /// 预计计入且成功对应到有效修读要求项的在修课程门数。
  final int includedCount;

  /// 开启预计计入但尚未有效关联到修读要求项、需要手动关联的门数。
  final int pendingLinkCount;

  /// 参与模拟 GPA 的学分总和。
  final double simulatedCredits;

  /// 独立模拟 GPA（4.0 制）；没有可计算成绩时为 null。
  final double? simulatedGpa;

  /// 各修读要求项预计额外计入的学分（key 与 [ItemProgress.key] 一致）。
  final Map<String, double> expectedByItem;

  double get expectedEarned => officialEarned + expectedAdditionalCredits;

  double get expectedRatio {
    if (officialRequired <= 0) return 1;
    return (expectedEarned / officialRequired).clamp(0.0, 1.0).toDouble();
  }

  double? get simulatedGpaRounded {
    final g = simulatedGpa;
    return g == null ? null : (g * 100).roundToDouble() / 100;
  }
}

/// 基于正式进度与独立在修课程列表计算预计值。纯函数，不改动任何入参。
///
/// 规则：
/// - 正式已获学分直接取 [ProgressResult.earned]；
/// - 一门在修课程仅在 [InProgressCourse.expectedCount] 为 true 且其
///   [InProgressCourse.requirementId] 能在当前方案的修读要求项中找到时才计入预计；
/// - 每项计入不超过该子项剩余要求学分（要求 - 正式已获），计数为 false 的模块
///   （countsTowardOverall == false）不增加预计；
/// - 同一子项多门在修课程按列表顺序占用剩余额度；
/// - 模拟 GPA 仅由填了有效模拟成绩的在修课程加权计算，与正式绩点无关。
PlanningEstimate computePlanningEstimate({
  required ProgressResult official,
  required List<InProgressCourse> courses,
  List<GradeCourse> allGrades = const <GradeCourse>[],
}) {
  final itemByKey = <String, ItemProgress>{
    for (final item in official.allItems) item.key: item,
  };
  final moduleTotals = <String, bool>{
    for (final m in official.modules) m.module.name: m.module.countsTowardOverall,
  };
  // 已出正式成绩（非不及格）的课程不再由在修预测重复计入；
  // 传入 [allGrades] 时基于全部原始正式成绩去重（包含待归类/冲突/已排除记录），
  // 避免未归类或已排除的正式成绩通过预测重新计入。
  // 若双方都有非空编号且不同，视为不同课程，不被同名规则误删。
  final officialPassedIds = <String>{};
  final officialPassedNames = <String>{};
  final officialPassedEmptyIdNames = <String>{};
  final officialPassedSemestersByName = <String, Set<String>>{};
  final Iterable<GradeCourse> dedupSource = allGrades.isNotEmpty
      ? allGrades
      : official.allItems.expand((item) => item.courses);
  for (final grade in dedupSource) {
    if (isCourseFailed(grade)) continue;
    final id = grade.kth.trim();
    final name = normalizeCourseTitle(grade.kcname);
    if (isReliableOfficialKth(id)) {
      officialPassedIds.add(id);
    } else if (name.isNotEmpty) {
      officialPassedEmptyIdNames.add(name);
    }
    if (name.isNotEmpty) {
      officialPassedNames.add(name);
      final sem = grade.xnxq.trim();
      if (sem.isNotEmpty) {
        officialPassedSemestersByName.putIfAbsent(name, () => <String>{}).add(sem);
      }
    }
  }
  bool coveredByOfficial(InProgressCourse course) {
    final id = course.kth.trim();
    final reliable = isReliableOfficialKth(id);
    if (reliable && officialPassedIds.contains(id)) return true;
    final name = normalizeCourseTitle(course.name);
    if (name.isEmpty) return false;
    if (!reliable) {
      if (!officialPassedNames.contains(name)) return false;
      final courseSem = course.semester.trim();
      final gradeSems = officialPassedSemestersByName[name];
      if (courseSem.isEmpty || gradeSems == null || gradeSems.isEmpty) {
        return false;
      }
      return gradeSems.contains(courseSem);
    }
    return officialPassedEmptyIdNames.contains(name);
  }
  // 每项剩余可预计额度（按正式 earned 计算）。
  final remaining = <String, double>{
    for (final item in official.allItems)
      item.key: (item.required - item.earned).clamp(0.0, double.infinity).toDouble(),
  };
  final expectedByItem = <String, double>{};
  var additional = 0.0;
  var includedCount = 0;
  var pendingLinkCount = 0;
  var inProgressCount = 0;
  var inProgressCredits = 0.0;
  var simulatedCredits = 0.0;
  var simulatedWeighted = 0.0;
  var simulatedWeight = 0.0;

  for (final course in courses) {
    if (coveredByOfficial(course)) continue;
    final credit = course.credit.isFinite && course.credit > 0 ? course.credit : 0.0;
    inProgressCount++;
    inProgressCredits += credit;

    final gpa = course.simulatedGpa;
    if (course.expectedCount && gpa != null && gpa.isFinite && credit > 0) {
      simulatedWeight += credit;
      simulatedWeighted += gpa * credit;
      simulatedCredits += credit;
    }

    if (!course.expectedCount) continue;
    final key = course.requirementId;
    final item = key == null ? null : itemByKey[key];
    if (item == null) {
      pendingLinkCount++;
      continue;
    }
    includedCount++;
    if (credit <= 0) continue;
    final counts = moduleTotals[item.module.name] ?? true;
    if (!counts) continue;
    final left = remaining[key!] ?? 0.0;
    if (left <= 0) continue;
    final take = credit < left ? credit : left;
    remaining[key] = left - take;
    expectedByItem[key] = (expectedByItem[key] ?? 0.0) + take;
    additional += take;
  }

  return PlanningEstimate(
    officialEarned: official.earned,
    officialRequired: official.required,
    officialRatio: official.ratio,
    expectedAdditionalCredits: additional,
    inProgressCount: inProgressCount,
    inProgressCredits: inProgressCredits,
    includedCount: includedCount,
    pendingLinkCount: pendingLinkCount,
    simulatedCredits: simulatedCredits,
    simulatedGpa: simulatedWeight > 0 ? simulatedWeighted / simulatedWeight : null,
    expectedByItem: Map<String, double>.unmodifiable(expectedByItem),
  );
}
