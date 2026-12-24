import 'dart:convert';

import '../../core/service/ui_prefs_service.dart';

/// 一条“自定义组合”规则：`（左边）=（右边）`。
///
/// 左边可以是成绩单里的课程名，也可以是课程类别名；右边是培养方案子项的 key。
/// 用户用它把系统不敢自动判断的课程手工挂到某个子项上，而且**一次管一类**，
/// 不必逐门课点选。
class CustomRule {
  const CustomRule({required this.left, required this.right});

  final String left;
  final String right;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'left': left,
    'right': right,
  };

  static CustomRule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final left = (raw['left'] ?? '').toString();
    final right = (raw['right'] ?? '').toString();
    if (left.isEmpty || right.isEmpty) return null;
    return CustomRule(left: left, right: right);
  }
}

/// 修读进度的本地解释层：课程类别覆盖 + 实践项勾选 + 免修说明 + 自定义组合。
///
/// 只存"用户对本地进度的解释"，不改写成绩单原始数据；键按年级+专业分开，
/// 换专业不会串味。
class ProgressState {
  ProgressState({
    Map<String, String>? overrides,
    Map<String, bool>? manual,
    List<CustomRule>? rules,
    Map<String, bool>? excluded,
    Map<String, bool>? unclassified,
    Map<String, bool>? inheritHandled,
    this.note = '',
  }) : overrides = overrides ?? <String, String>{},
       manual = manual ?? <String, bool>{},
       rules = rules ?? <CustomRule>[],
       excluded = excluded ?? <String, bool>{},
       unclassified = unclassified ?? <String, bool>{},
       inheritHandled = inheritHandled ?? <String, bool>{};

  /// kth -> 培养方案子项 key（用户手工指定的课程类别）
  final Map<String, String> overrides;

  /// 培养方案子项 key -> 是否已完成（实践、论文、实习等非课程项）
  final Map<String, bool> manual;

  /// 自定义组合规则（左边 = 右边）
  final List<CustomRule> rules;

  /// kth -> true：用户把这一门课从计算里排除。
  ///
  /// 排除只影响进度累加，成绩单原文照旧；课程仍在页面上，只是不参与计算。
  final Map<String, bool> excluded;

  /// kth -> true：用户把这一门课**取消归类**，踢回“待归类课程”。
  ///
  /// 自动规则本来会给它一个子项，用户不同意，于是记下"这门课别自动塞"，
  /// 之后即使刷新成绩、重进页面也保持，直到用户重新指派或恢复自动归类。
  final Map<String, bool> unclassified;

  /// kth -> true：用户已明确处理过（如恢复自动归类），不再从在修记录重新继承旧决定。
  final Map<String, bool> inheritHandled;

  /// 免修与替代说明（自由文本）
  String note;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'overrides': overrides,
    'manual': manual,
    'rules': [for (final r in rules) r.toJson()],
    'excluded': excluded,
    'unclassified': unclassified,
    'inheritHandled': inheritHandled,
    'note': note,
  };

  static ProgressState fromJson(Map<String, dynamic> raw) {
    // 旧版 PDF 识读错误产生的子项键，仅转换归类目标。
    String canonical(String key) {
      if (key.startsWith('思立本模块/')) {
        return key
            .replaceFirst('思立本模块/', '立本模块/')
            .replaceFirst('/思想政治理论课', '/思政课');
      }
      return <String, String>{
            '专业模块/专业核心课原典选修二级学科选修': '专业模块/专业核心课',
            '通识模块/思想政治理论课1选修模块': '通识模块/思想政治理论课',
            '通识模块/通识课课程群': '通识模块/通识课程群',
            '专业模块/创新研究与科研训练': '创新训练与科学研究/研究训练',
            '专业模块/专业实习': '创新训练与科学研究/专业实习',
            '专业模块/毕业论文': '创新训练与科学研究/毕业论文',
            '创新训练与科学研究/素质拓展与发展指': '素质拓展与发展指导/公共选修课',
            for (final name in ['劳动教育', '军事课', '职业生涯规划', '志愿服务'])
              '创新训练与科学研究/$name': '素质拓展与发展指导/$name',
          }[key] ??
          key;
    }

    final overrides = <String, String>{};
    final manual = <String, bool>{};
    final rules = <CustomRule>[];
    final excluded = <String, bool>{};
    final unclassified = <String, bool>{};
    final rawOverrides = raw['overrides'];
    if (rawOverrides is Map) {
      for (final entry in rawOverrides.entries) {
        overrides[entry.key.toString()] = canonical(entry.value.toString());
      }
    }
    final rawManual = raw['manual'];
    if (rawManual is Map) {
      for (final entry in rawManual.entries) {
        manual[canonical(entry.key.toString())] = entry.value == true;
      }
    }
    final rawRules = raw['rules'];
    if (rawRules is List) {
      for (final item in rawRules) {
        final rule = CustomRule.fromJson(item);
        if (rule != null)
          rules.add(CustomRule(left: rule.left, right: canonical(rule.right)));
      }
    }
    final rawExcluded = raw['excluded'];
    if (rawExcluded is Map) {
      for (final entry in rawExcluded.entries) {
        if (entry.value == true) excluded[entry.key.toString()] = true;
      }
    }
    final rawUnclassified = raw['unclassified'];
    if (rawUnclassified is Map) {
      for (final entry in rawUnclassified.entries) {
        if (entry.value == true) unclassified[entry.key.toString()] = true;
      }
    }
    final inheritHandled = <String, bool>{};
    final rawInheritHandled = raw['inheritHandled'];
    if (rawInheritHandled is Map) {
      for (final entry in rawInheritHandled.entries) {
        if (entry.value == true) inheritHandled[entry.key.toString()] = true;
      }
    }
    return ProgressState(
      overrides: overrides,
      manual: manual,
      rules: rules,
      excluded: excluded,
      unclassified: unclassified,
      inheritHandled: inheritHandled,
      note: raw['note']?.toString() ?? '',
    );
  }
}

/// 进度状态的读写（落 ui_prefs.json，与提示条隐藏记录同一份文件）。
class ProgressStore {
  ProgressStore._();

  /// “高级分类[Beta]”的本地开关；缺省关闭，与功能组开关 Flag-1026 一起决定。
  static const String prefAdvancedClassify = 'progress_advanced_classify';

  static String _stateKey(String year, String major) =>
      'progress_state_${year}_$major';

  static String _majorKey(String year) => 'progress_major_$year';

  static ProgressState load(String year, String major) {
    final raw = UiPrefsService.readPref(_stateKey(year, major));
    if (raw == null || raw.isEmpty) return ProgressState();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return ProgressState.fromJson(decoded);
      }
      if (decoded is Map) {
        return ProgressState.fromJson(decoded.cast<String, dynamic>());
      }
    } catch (_) {
      // 记录损坏按"无覆盖"处理，不影响页面
    }
    return ProgressState();
  }

  static Future<void> save(String year, String major, ProgressState state) =>
      UiPrefsService.writePref(
        _stateKey(year, major),
        jsonEncode(state.toJson()),
      );

  static String? loadMajor(String year) =>
      UiPrefsService.readPref(_majorKey(year));

  static Future<void> saveMajor(String year, String major) =>
      UiPrefsService.writePref(_majorKey(year), major);

  static bool loadAdvancedClassify() =>
      UiPrefsService.readBoolPref(prefAdvancedClassify, fallback: false);

  static Future<void> saveAdvancedClassify(bool value) =>
      UiPrefsService.writeBoolPref(prefAdvancedClassify, value);
}
