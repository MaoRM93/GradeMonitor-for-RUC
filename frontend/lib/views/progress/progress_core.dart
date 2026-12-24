import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../../backend/service/planning/course_matcher.dart';
import '../../core/service/feature_gate_service.dart';
import '../../providers/grades_provider.dart';
import 'progress_store.dart';

/// 培养方案修读要求的结构化数据（由 scripts/build_curriculum_plan.py 离线生成）。
///
/// 运行时不解析 PDF：后端与前端都不引入 PDF 依赖，这里只读构建产物
/// `assets/curricula/curriculum_plan.json`。
class PlanItem {
  const PlanItem({required this.name, required this.credits, this.note = ''});

  final String name;
  final double credits;

  /// 培养方案里这一项的修读要求原文（离线抽取时截断到 200 字）。
  /// 实践类子项（研究训练、专业实习、毕业论文…）靠这段文字说明怎么算完成。
  final String note;

  /// 只有确实写了要求的才值得显示：`必修`、`国际性学习课程〔4〕` 这类只是标注，
  /// 当要求展示反而占地方。
  String get requirement {
    var text = note.replaceAll(RegExp('人大|ruc', caseSensitive: false), '').trim();
    if (text.isEmpty) return '';
    // 方案原文用“▲”做条目符号、用“〔N〕”标注第 N 类/第 N 学期，都不是要求本身。
    text = text.replaceAll('▲', '').trim();
    final stripped = text.replaceAll(RegExp(r'〔[^〕]*〕'), '').trim();
    if (stripped.isEmpty) return '';
    if (stripped == name) return '';
    if (stripped == '必修' || stripped == '选修') return '';
    // “选修2学分课程”这类短标注也只说明修读性质，真正的修读要求都更长。
    if (stripped.length <= 10 &&
        (stripped.startsWith('必修') || stripped.startsWith('选修'))) {
      return '';
    }
    return text;
  }
}

class PlanModule {
  const PlanModule({
    required this.name,
    required this.credits,
    required this.items,
    this.countsTowardOverall = true,
  });

  final String name;
  final double credits;
  final List<PlanItem> items;

  /// 仅用于单独核验、不会重复计入培养方案总学分的门类。
  final bool countsTowardOverall;
}

class PlanMajor {
  const PlanMajor({
    required this.name,
    required this.total,
    required this.modules,
    this.courseCategories = const <String, String>{},
    this.catalogCandidates = const <String, List<String>>{},
    this.majorCatalogCandidates = const <String, List<String>>{},
    this.unresolvedCatalogEntries = const <String>[],
    this.year = '',
  });

  final String name;
  final double total;
  final List<PlanModule> modules;

  /// 课程体系表内的“归一化课程名 -> 模块/子项 key”精准映射。
  ///
  /// 保留为兼容入口；存在多候选时只保存第一个，匹配时应优先读取
  /// [catalogCandidates] / [majorCatalogCandidates]。
  final Map<String, String> courseCategories;

  /// 培养方案公共课程目录：归一化课程名 -> 全部候选子项 key。
  final Map<String, List<String>> catalogCandidates;

  /// 当前专业专属课程映射（`scoped` 与 `courses`）：归一化课程名 -> 全部候选 key。
  final Map<String, List<String>> majorCatalogCandidates;

  /// 无法解析到当前培养方案有效子项的目录条目（`课程名=>类别`），用于数据核验。
  final List<String> unresolvedCatalogEntries;

  /// 培养方案所属年级；手写测试方案可能为空。
  final String year;
}

class CurriculumPlan {
  const CurriculumPlan(this.years);

  /// 年级 -> 该年级全部专业
  final Map<String, List<PlanMajor>> years;

  static CurriculumPlan? _cache;

  static Future<CurriculumPlan> load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final raw = await rootBundle.loadString(
      'assets/curricula/curriculum_plan.json',
    );
    final plan = CurriculumPlan.fromJson(jsonDecode(raw));
    _cache = plan;
    return plan;
  }

  /// 从构建产物还原；测试可直接喂文件内容，不必走 rootBundle。
  static CurriculumPlan fromJson(Object? decoded) {
    final years = <String, List<PlanMajor>>{};
    if (decoded is Map && decoded['years'] is Map) {
      for (final entry in (decoded['years'] as Map).entries) {
        final majors = <PlanMajor>[];
        final year = entry.key.toString();
        final yearMap = entry.value is Map ? entry.value as Map : null;
        final catalogs = _parseCatalogs(yearMap?['catalogs']);
        final list = yearMap?['majors'];
        if (list is List) {
          for (final m in list) {
            if (m is! Map) continue;
            final modules = <PlanModule>[];
            final rawModules = m['modules'];
            if (rawModules is List) {
              for (final mod in rawModules) {
                if (mod is! Map) continue;
                final items = <PlanItem>[];
                final rawItems = mod['items'];
                if (rawItems is List) {
                  for (final it in rawItems) {
                    if (it is! Map) continue;
                    items.add(
                      PlanItem(
                        name: (it['name'] ?? '').toString(),
                        credits: _toDouble(it['credits']),
                        note: (it['note'] ?? '').toString(),
                      ),
                    );
                  }
                }
                modules.add(
                  PlanModule(
                    name: (mod['name'] ?? '').toString(),
                    credits: _toDouble(mod['credits']),
                    countsTowardOverall: mod['counts_toward_overall'] != false,
                    items: items,
                  ),
                );
              }
            }
            final baseMajor = PlanMajor(
              name: (m['name'] ?? '').toString(),
              total: _toDouble(m['total']),
              modules: modules,
            );
            final resolved = _resolveCourseCategories(
              major: baseMajor,
              year: year,
              catalogs: catalogs,
              catalogIndex: m['catalog'],
              rawScoped: m['scoped'],
              rawCourses: m['courses'],
            );
            majors.add(
              PlanMajor(
                name: baseMajor.name,
                total: baseMajor.total,
                modules: baseMajor.modules,
                courseCategories: resolved.primary,
                catalogCandidates: resolved.catalogCandidates,
                majorCatalogCandidates: resolved.majorCatalogCandidates,
                unresolvedCatalogEntries: resolved.unresolvedEntries,
                year: year,
              ),
            );
          }
        }
        years[entry.key.toString()] = majors;
      }
    }
    return CurriculumPlan(years);
  }

  List<String> get gradeList {
    final keys = years.keys.toList()..sort();
    return keys;
  }
}

double _toDouble(Object? raw) {
  if (raw is num) return raw.toDouble();
  return double.tryParse('${raw ?? ''}') ?? 0;
}

/// 课程名宽容归一：去全/半角空白、统一全角括号、转大写，供精确姓名匹配使用。
String normalizeCourseTitle(String raw) {
  var s = raw.replaceAll('\u3000', ' ').replaceAll(RegExp(r'\s+'), '');
  s = s.replaceAll('(', '（').replaceAll(')', '）');
  return s.toUpperCase();
}

/// 兼容旧目录格式（字符串值）与扩展格式（字符串数组值）。
List<String> _readCatalogCats(Object? raw) {
  if (raw is String) {
    final s = raw.trim();
    return s.isEmpty ? const <String>[] : <String>[s];
  }
  if (raw is List) {
    return <String>[
      for (final v in raw)
        if (v.toString().trim().isNotEmpty) v.toString().trim(),
    ];
  }
  return const <String>[];
}

List<Map<String, List<String>>> _parseCatalogs(Object? raw) {
  if (raw is! List) return const <Map<String, List<String>>>[];
  return raw.map((entry) {
    if (entry is! Map) return const <String, List<String>>{};
    final out = <String, List<String>>{};
    for (final kv in entry.entries) {
      final courseNorm = normalizeCourseTitle(kv.key.toString());
      final cats = _readCatalogCats(kv.value);
      if (courseNorm.isEmpty || cats.isEmpty) continue;
      final list = out.putIfAbsent(courseNorm, () => <String>[]);
      for (final cat in cats) {
        if (!list.contains(cat)) list.add(cat);
      }
    }
    return out;
  }).toList(growable: false);
}

class _CatalogResolution {
  const _CatalogResolution({
    required this.primary,
    required this.catalogCandidates,
    required this.majorCatalogCandidates,
    required this.unresolvedEntries,
  });

  final Map<String, String> primary;
  final Map<String, List<String>> catalogCandidates;
  final Map<String, List<String>> majorCatalogCandidates;
  final List<String> unresolvedEntries;
}

_CatalogResolution _resolveCourseCategories({
  required PlanMajor major,
  required String year,
  required List<Map<String, List<String>>> catalogs,
  Object? catalogIndex,
  Object? rawScoped,
  Object? rawCourses,
}) {
  final effective = progressModules(major);
  final validKeys = <String>{};
  final exactItems = <String, List<String>>{};
  for (final mod in effective) {
    for (final item in mod.items) {
      final key = itemKey(mod.name, item.name);
      validKeys.add(key);
      final itemNorm = normalizeCategory(item.name);
      if (itemNorm.isNotEmpty) {
        final hits = exactItems.putIfAbsent(itemNorm, () => <String>[]);
        if (!hits.contains(key)) hits.add(key);
      }
    }
  }

  final resolvedCatCache = <String, List<String>>{};
  List<String> resolveCat(String rawCat) {
    if (rawCat.isEmpty) return const <String>[];
    final cached = resolvedCatCache[rawCat];
    if (cached != null) return cached;

    List<String> result = const <String>[];
    if (validKeys.contains(rawCat)) {
      result = <String>[rawCat];
    } else {
      final norm = normalizeCategory(rawCat);
      final exact = norm.isEmpty ? null : exactItems[norm];
      if (exact != null && exact.isNotEmpty) {
        result = List<String>.of(exact);
      } else {
        // 仅在当前方案确有对应子项时启用少量经核验的年级别名，不做全局同义扩展。
        final aliases = _yearCatalogAliases(rawCat, year);
        for (final alias in aliases) {
          final aliasNorm = normalizeCategory(alias);
          if (aliasNorm.isEmpty) continue;
          final hits = exactItems[aliasNorm];
          if (hits != null && hits.isNotEmpty) {
            result = List<String>.of(hits);
            break;
          }
        }
      }
    }
    resolvedCatCache[rawCat] = result;
    return result;
  }

  final catalogCandidates = <String, List<String>>{};
  final majorCandidates = <String, List<String>>{};
  final unresolved = <String>[];

  void applyMap(Object? source, Map<String, List<String>> target) {
    if (source is! Map) return;
    for (final kv in source.entries) {
      final courseNorm = normalizeCourseTitle(kv.key.toString());
      if (courseNorm.isEmpty) continue;
      final cats = _readCatalogCats(kv.value);
      for (final rawCat in cats) {
        final resolved = resolveCat(rawCat);
        if (resolved.isEmpty) {
          final entry = '$courseNorm=>$rawCat';
          if (!unresolved.contains(entry)) unresolved.add(entry);
          continue;
        }
        final list = target.putIfAbsent(courseNorm, () => <String>[]);
        for (final key in resolved) {
          if (!list.contains(key)) list.add(key);
        }
      }
    }
  }

  if (catalogIndex is int &&
      catalogIndex >= 0 &&
      catalogIndex < catalogs.length) {
    applyMap(catalogs[catalogIndex], catalogCandidates);
  }
  applyMap(rawScoped, majorCandidates);
  applyMap(rawCourses, majorCandidates);

  // 兼容旧入口：按 公共目录 -> 专业专属 顺序取首个候选。
  final primary = <String, String>{};
  for (final map in <Map<String, List<String>>>[
    catalogCandidates,
    majorCandidates,
  ]) {
    for (final entry in map.entries) {
      if (entry.value.isEmpty) continue;
      primary[entry.key] = entry.value.first;
    }
  }

  return _CatalogResolution(
    primary: Map<String, String>.unmodifiable(primary),
    catalogCandidates: Map<String, List<String>>.unmodifiable(
      catalogCandidates.map(
        (k, v) => MapEntry(k, List<String>.unmodifiable(v)),
      ),
    ),
    majorCatalogCandidates: Map<String, List<String>>.unmodifiable(
      majorCandidates.map(
        (k, v) => MapEntry(k, List<String>.unmodifiable(v)),
      ),
    ),
    unresolvedEntries: List<String>.unmodifiable(unresolved),
  );
}

/// 经过培养方案核验的有限别名：必须由调用方确认本专业存在目标子项。
List<String> _yearCatalogAliases(String rawCat, String year) {
  switch (rawCat.trim()) {
    case '思政课':
    case '思想政治理论课':
      return const <String>['思政课', '思想政治理论课'];
    case '人工智能与数据技术平台课':
      return year == '2024'
          ? const <String>['数据与信息技术平台课']
          : const <String>[];
    case '数据与信息技术平台课':
      return year.isNotEmpty && year != '2024'
          ? const <String>['人工智能与数据技术平台课']
          : const <String>[];
    case '职业生涯教育':
      return year == '2024' ? const <String>['职业生涯规划'] : const <String>[];
    case '新生研讨课':
    case '美育课程':
    case '心理健康教育':
      return year == '2024'
          ? const <String>['通识课程群']
          : const <String>[];
    case '专业特色创新训练':
      return const <String>['专业特色创新训练（创研进阶课）', '专业特色创新训练（创研课）'];
  }
  return const <String>[];
}

/// 类别名的字面归一：只抹平**同一个词的不同写法**，不做同义猜测。
///
/// 允许的差异只有三种（用户明确认可"少一个课字不要紧"）：
///   1. 全角/半角括号、多余空白；
///   2. 末尾的括注，如“公共外语（拓展类课程）”→“公共外语”；
///   3. 末尾的“课”字，如“公共外语课”→“公共外语”。
///
/// 语义不同的名字（“数据与信息技术平台课”vs“人工智能与数据技术平台课”、
/// “科研与实践环节”vs“军事课”）一律**不**等价：宁可漏判进“未归类”，
/// 也不要把课程塞进错误的子项，错配比漏配更难被发现。
String normalizeCategory(String raw) {
  var s = raw.replaceAll('\u3000', ' ').replaceAll(RegExp(r'\s+'), '');
  s = s.replaceAll('(', '（').replaceAll(')', '）');
  final open = s.indexOf('（');
  if (open > 0) s = s.substring(0, open);
  while (s.endsWith('课') && s.length > 2) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// 只能靠用户申报完成、成绩单里没有对应课程的子项。
///
/// 名单按三个年级的方案取并集：2024 用“毕业论文 / 专业实践活动 / 职业生涯规划”，
/// 2025、2026 用“毕业论文（设计）/ 国际性学习课程 / 专业特色创新训练 / 创新引导课”，
/// 另有少数专业独有的一次性子项（学年论文、科研实践训练…）也一并列出，
/// 否则它们在页面上既匹配不到课程、也没有勾选入口。
const Set<String> kManualItems = <String>{
  '研究训练',
  '专业实习',
  '毕业论文',
  '毕业论文（设计）',
  '专业实践活动',
  '其他专业实践活动',
  '其它专业实践活动',
  '学年论文',
  '科研实践训练',
  '科研早培实践',
  '学术训练',
  '国际视野与学术交流',
  '创新研究与科研训练',
  '“卓越三农”综合训练',
  '能力训练与素质拓展',
  '专业特色创新训练',
  '专业特色创新训练（创研进阶课）',
  '专业特色创新训练（创研课）',
  '国际性学习课程',
  '创新引导课',
  '志愿服务',
  '劳动教育',
  '马克思主义经典著作研读营',
};

String itemKey(String module, String item) => '$module/$item';

bool _isIdeologicalTheoryItem(String name) {
  final normalized = normalizeCategory(name);
  return normalized == '思想政治理论' || normalized == '思政';
}

/// 将形势与政策从原有思政理论课的 2 学分中单列，仍属于同一培养方案模块。
List<PlanModule> progressModules(PlanMajor major) {
  var added = false;
  final modules = <PlanModule>[];
  for (final module in major.modules) {
    final items = <PlanItem>[];
    for (final item in module.items) {
      if (!added && _isIdeologicalTheoryItem(item.name)) {
        items.add(
          PlanItem(
            name: item.name,
            credits: item.credits >= 2 ? item.credits - 2 : 0,
            note: item.note,
          ),
        );
        items.add(const PlanItem(name: '形势与政策', credits: 2));
        added = true;
      } else {
        items.add(item);
      }
    }
    modules.add(
      PlanModule(
        name: module.name,
        credits: module.credits,
        countsTowardOverall: module.countsTowardOverall,
        items: items,
      ),
    );
  }
  return modules;
}

/// 培养方案里的一个子项在界面上的选项（自定义组合右侧下拉用）。
class ItemOption {
  const ItemOption({
    required this.key,
    required this.module,
    required this.item,
  });

  final String key;
  final String module;
  final String item;
}

List<ItemOption> itemOptions(PlanMajor major) {
  final out = <ItemOption>[];
  for (final module in major.modules) {
    for (final item in module.items) {
      out.add(
        ItemOption(
          key: itemKey(module.name, item.name),
          module: module.name,
          item: item.name,
        ),
      );
    }
  }
  return out;
}

/// 子项里一门课在展开区的分组标签。
///
/// - 没有分数（P/F、只记通过）的课单独成“自选（不计成绩）”组，对应
///   培养方案里"会出现在成绩单但不计入绩点"的自选学分；
/// - 体育类固定按必修/选修拆，因为体育的要求就是这两种叠加；
/// - 打开“高级分类[Beta]”时，其余子项按成绩单原始类别名再细拆一层
///   （通识课程群 → 新生研讨课 / 心理健康教育 / 美育课程 …）。
String courseGroupLabel(GradeCourse course, String itemName, bool beta) {
  final score = double.tryParse(course.zcj);
  if (score == null || score <= 0) return '自选（不计成绩）';
  final kind = course.kcxzname.trim();
  if (itemName.startsWith('公共体育')) return kind.isEmpty ? '必修' : kind;
  if (beta) {
    final cat = course.kclbname.trim();
    if (cat.isNotEmpty &&
        normalizeCategory(cat) != normalizeCategory(itemName)) {
      return cat;
    }
  }
  return kind.isEmpty ? '必修' : kind;
}

/// 总成绩 <=59 或等级为 F：这门课没拿到学分。
///
/// P/F 课通过时学校给的 zcj 是 61，不会被误判成不及格；等级制的 A/A- 同理。
bool isCourseFailed(GradeCourse course) {
  final grade = course.zcjname1.trim().toUpperCase();
  if (grade == 'F') return true;
  final score = double.tryParse(course.zcj.trim());
  if (score != null) return score <= 59;
  return false;
}

/// 这门课实际能计入培养方案的学分：不及格记 0。
///
/// Flag-1029 关闭时退回旧行为——任何课程都按成绩单学分照算。
double courseCredits(GradeCourse course) {
  if (!_failedFilterEnabled()) return double.tryParse(course.xf) ?? 0;
  return isCourseFailed(course) ? 0 : (double.tryParse(course.xf) ?? 0);
}

bool _failedFilterEnabled() => FeatureGateService.instance.isEnabled(
  FeatureGateService.flag1029FailedCourses,
);

/// 同名课程重修通过后，旧的不及格记录不再占位。
///
/// 优先使用官方课程标识 `jczy010id` 判断同一门课；缺少可靠标识时回退到严格
/// 课程名称（保留上下册、序号、等级等语义，仅统一全/半角括号、空白与大小写）。
/// 因此“西方哲学史（上）”不及格不会被“西方哲学史（下）”通过覆盖。
List<GradeCourse> dropCoveredFailures(List<GradeCourse> grades) {
  if (!_failedFilterEnabled()) return grades;
  final passedIds = <String>{};
  final passedNames = <String>{};
  for (final course in grades) {
    if (isCourseFailed(course)) continue;
    final id = course.jczy010id.trim();
    if (id.isNotEmpty) passedIds.add('id:$id');
    final norm = normalizeCourseTitle(course.kcname);
    if (norm.isNotEmpty) passedNames.add(norm);
  }
  bool covered(GradeCourse course) {
    final id = course.jczy010id.trim();
    if (id.isNotEmpty) return passedIds.contains('id:$id');
    return passedNames.contains(normalizeCourseTitle(course.kcname));
  }

  return <GradeCourse>[
    for (final course in grades)
      if (!(isCourseFailed(course) && covered(course))) course,
  ];
}

bool _zeroCreditExplicitlyNotRequired(PlanItem item) {
  if (item.credits > 0) return false;
  final note = item.note;
  return note.contains('无专业实习要求') ||
      note.contains('不计学分') ||
      note.contains('不计入学分') ||
      note.contains('不计入毕业学分');
}

/// 零学分要求中仍写明具体学分/门数要求的条项：数据抽取未拿到学分时不能直接
/// 当成“已完成”，需要人工核验。明确不计学分或写明无要求的条项不算异常。
bool _zeroCreditRequiresWork(PlanItem item) {
  if (item.credits > 0) return false;
  if (_zeroCreditExplicitlyNotRequired(item)) return false;
  final note = item.note;
  final count = r'(?:\d+(?:\.\d+)?|[一二三四五六七八九十两]+)';
  return RegExp(
    '(?:至少|最低|需|须|应|完成|修读|选修|必修|计)\\D{0,16}'
    '$count\\s*(?:个)?\\s*(?:学分|门)',
  ).hasMatch(note);
}

class ItemProgress {
  ItemProgress({
    required this.module,
    required this.item,
    required this.courses,
    required this.manualDone,
    required this.situationLectureDone,
    required this.situationSeminarDone,
    this.matchDetails = const <String, CourseMatchResult>{},
  });

  final PlanModule module;
  final PlanItem item;
  final List<GradeCourse> courses;
  final bool manualDone;
  final bool situationLectureDone;
  final bool situationSeminarDone;

  /// 本子项内课程 kth -> 完整匹配依据，供展开明细展示。
  final Map<String, CourseMatchResult> matchDetails;

  String get key => itemKey(module.name, item.name);

  bool get manualCapable => kManualItems.contains(item.name);

  bool get isSituationAndPolicy => item.name == '形势与政策';

  String get situationLectureKey => '$key/形势与政策讲座';
  String get situationSeminarKey => '$key/形势与政策研讨';

  double get required => item.credits;

  double get earned {
    if (isSituationAndPolicy) {
      return situationLectureDone && situationSeminarDone ? required : 0;
    }
    if (manualCapable && manualDone) return required;
    var sum = 0.0;
    for (final c in courses) {
      sum += courseCredits(c);
    }
    return sum;
  }

  /// 在当前子项中实际可计入的学分。超出的课程仍保留在列表中，不能静默
  /// 当作没有修过：它可能是兴趣多修，或需要由用户决定能否改计其他项目。
  double get countedCredits => earned > required ? required : earned;

  /// 当前归类课程超过本子项学分上限的部分；这不是无效课程的结论。
  double get excessCredits => earned > required ? earned - required : 0;

  /// 零学分但修读文字仍写明学分/门数要求的条项：数据异常，不能视为已满足。
  bool get zeroCreditUnverified => _zeroCreditRequiresWork(item);

  bool get satisfied {
    if (required <= 0) {
      if (isSituationAndPolicy) {
        return situationLectureDone && situationSeminarDone;
      }
      if (zeroCreditUnverified) return false;
      if (_zeroCreditExplicitlyNotRequired(item)) return true;
      if (manualCapable) return manualDone;
      return true;
    }
    return earned + 1e-9 >= required;
  }

  /// 已经修了但没修满：界面画圆圈，不画横线。
  bool get partial =>
      !satisfied &&
      (courses.isNotEmpty ||
          zeroCreditUnverified ||
          (isSituationAndPolicy &&
              (situationLectureDone || situationSeminarDone)));

  double get ratio {
    if (required <= 0) return satisfied ? 1 : 0;
    final r = earned / required;
    return r > 1 ? 1 : r;
  }
}

class ModuleProgress {
  ModuleProgress({required this.module, required this.items});

  final PlanModule module;
  final List<ItemProgress> items;

  double get required => module.credits;

  double get earned {
    var sum = 0.0;
    for (final it in items) {
      sum += it.countedCredits;
    }
    return sum;
  }

  double get ratio {
    if (required <= 0) return 1;
    final r = earned / required;
    return r > 1 ? 1 : r;
  }

  bool get satisfied => required <= 0 || earned + 1e-9 >= required;
}

/// 一次进度计算的全部产物。
class ProgressResult {
  ProgressResult({
    required this.major,
    required this.modules,
    required this.unmatched,
    required this.assigned,
    this.excluded = const <GradeCourse>[],
    this.matchDetails = const <String, CourseMatchResult>{},
  });

  final PlanMajor major;
  final List<ModuleProgress> modules;

  /// 待归类课程：自动规则没命中，或用户主动“取消归类”踢回来的课程。
  final List<GradeCourse> unmatched;

  /// kth -> 命中的子项 key（含自动匹配与用户指定）
  final Map<String, String> assigned;

  /// 用户排除的课程：不参与任何学分累加，但仍在成绩单里。
  final List<GradeCourse> excluded;

  /// kth -> 完整匹配结果（来源、状态、候选列表与依据说明）。
  final Map<String, CourseMatchResult> matchDetails;

  double get required => major.total;

  double get earned {
    var sum = 0.0;
    for (final m in modules) {
      if (m.module.countsTowardOverall) sum += m.earned;
    }
    return sum;
  }

  double get ratio {
    if (required <= 0) return 1;
    final r = earned / required;
    return r > 1 ? 1 : r;
  }

  Iterable<ItemProgress> get allItems => modules.expand((m) => m.items);
}

/// 按培养方案把成绩单课程分摊到子项。
///
/// 匹配统一委托给 [matchCourse]：人工排除/取消归类 > 手动指定 > 自定义规则 >
/// 专业特殊规则 > 专业专属课程目录 > 公共课程目录 > 无条件修读要求 >
/// 课程类别/子项名精确匹配。多个来源冲突、条件认定或多候选时保留候选并进入
/// 待归类，不再按成绩顺序强行分配。人工决定按 kth 存进 [ProgressState]，
/// 刷新成绩、重进页面都不会被自动规则抢走。
ProgressResult computeProgress({
  required PlanMajor major,
  required List<GradeCourse> grades,
  required Map<String, String> overrides,
  required Map<String, bool> manual,
  List<CustomRule> rules = const <CustomRule>[],
  Map<String, bool> excluded = const <String, bool>{},
  Map<String, bool> unclassified = const <String, bool>{},
}) {
  final buckets = <String, List<GradeCourse>>{};
  final assigned = <String, String>{};
  final matchDetails = <String, CourseMatchResult>{};
  final unmatched = <GradeCourse>[];
  final excludedCourses = <GradeCourse>[];

  // 重修通过后旧的不及格记录直接丢弃，不再参与匹配与学分累加。
  final effective = dropCoveredFailures(grades);

  for (final course in effective) {
    final result = matchCourse(
      major: major,
      name: course.kcname,
      category: course.kclbname,
      overrideKey: overrides[course.kth],
      isExcluded: excluded[course.kth] == true,
      isUnclassified: unclassified[course.kth] == true,
      rules: rules,
      matchItemNameDirectly: true,
      enforceSpecialRules: true,
    );
    matchDetails[course.kth] = result;

    if (result.status == CourseMatchStatus.excluded) {
      excludedCourses.add(course);
      continue;
    }
    if (result.status == CourseMatchStatus.unclassified ||
        result.requirementId == null) {
      unmatched.add(course);
      continue;
    }
    final hit = result.requirementId!;
    buckets.putIfAbsent(hit, () => <GradeCourse>[]).add(course);
    assigned[course.kth] = hit;
  }

  final modules = <ModuleProgress>[];
  for (final module in progressModules(major)) {
    final items = <ItemProgress>[];
    for (final item in module.items) {
      final key = itemKey(module.name, item.name);
      final courses = buckets[key] ?? const <GradeCourse>[];
      items.add(
        ItemProgress(
          module: module,
          item: item,
          courses: courses,
          manualDone: manual[key] ?? false,
          situationLectureDone: manual['$key/形势与政策讲座'] ?? false,
          situationSeminarDone: manual['$key/形势与政策研讨'] ?? false,
          matchDetails: <String, CourseMatchResult>{
            for (final c in courses)
              if (matchDetails[c.kth] != null) c.kth: matchDetails[c.kth]!,
          },
        ),
      );
    }
    modules.add(ModuleProgress(module: module, items: items));
  }

  return ProgressResult(
    major: major,
    modules: modules,
    unmatched: unmatched,
    assigned: assigned,
    excluded: excludedCourses,
    matchDetails: matchDetails,
  );
}
