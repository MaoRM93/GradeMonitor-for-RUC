/// 学业规划  预计进度面板：在修课程、手动关联、独立模拟成绩与预计进度。
///
/// 挂在修读进度页（Flag-1112）中，只读正式进度 [ProgressResult] 并在其上
/// 叠加独立的预计/模拟值；不写正式成绩、不修改任何正式统计。
library;

import 'package:flutter/material.dart';
import '../../widgets/toast_host.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../backend/auth/login_manager.dart' show TeachingAuth;
import '../../backend/service/planning/in_progress_service.dart';
import '../../backend/service/planning/planning_snapshot.dart';
import '../../backend/service/planning/planning_store.dart';
import '../../backend/service/timetable/timetable_repository.dart';
import '../../backend/storage/settings_storage.dart';
import '../../providers/grades_provider.dart';
import '../../providers/planning_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/timetable_provider.dart';
import '../progress/progress_core.dart';
import '../progress/progress_store.dart';
import '../../widgets/glass_card.dart';

/// 预计进度摘要 + 可展开的在修课程/模拟面板。
class ForecastPlanningPanel extends ConsumerStatefulWidget {
  const ForecastPlanningPanel({
    super.key,
    required this.major,
    required this.result,
    this.rules = const <CustomRule>[],
    this.onInheritManualLink,
  });

  final PlanMajor major;
  final ProgressResult result;

  /// 用户在修读进度页维护的自定义匹配规则，与正式成绩共用。
  final List<CustomRule> rules;

  /// 正式成绩出现后继承在修课程的人工归属：参数为正式成绩 kth 与目标子项 key。
  final void Function(String kth, String key)? onInheritManualLink;

  @override
  ConsumerState<ForecastPlanningPanel> createState() => _ForecastPlanningPanelState();
}

class _ForecastPlanningPanelState extends ConsumerState<ForecastPlanningPanel> {
  bool _expanded = false;
  bool _importing = false;

  /// 仅在同名课程的所有历史正式成绩类别唯一时才返回，避免成绩顺序决定归属。
  Map<String, String> _officialCategoryMap(List<GradeCourse> grades) {
    final categoriesByTitle = <String, Set<String>>{};
    for (final g in grades) {
      final name = normalizeCourseTitle(g.kcname);
      final cat = g.kclbname.trim();
      if (name.isNotEmpty && cat.isNotEmpty) {
        categoriesByTitle.putIfAbsent(name, () => <String>{}).add(cat);
      }
    }
    final map = <String, String>{};
    for (final entry in categoriesByTitle.entries) {
      if (entry.value.length == 1) {
        map[entry.key] = entry.value.first;
      }
    }
    return map;
  }

  @override
  void initState() {
    super.initState();
    _scheduleRematch();
  }

  void _scheduleRematch() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final grades = ref.read(gradesProvider).asData?.value ?? const <GradeCourse>[];
      ref.read(planningOverlayProvider.notifier).rematch(
            widget.major,
            officialCategoryByName: _officialCategoryMap(grades),
            rules: widget.rules,
          );
      _inheritManualLinks(grades);
    });
  }

  /// 在修期间由用户手动指定的归属，在对应课程出正式成绩后继承为正式人工指定。
  void _inheritManualLinks(List<GradeCourse> grades) {
    final callback = widget.onInheritManualLink;
    if (callback == null || grades.isEmpty) return;
    final overlay = ref.read(planningOverlayProvider);
    for (final link in inheritableManualLinks(
      courses: overlay.courses,
      grades: grades,
    )) {
      callback(link.officialKth, link.requirementKey);
    }
  }

  @override
  void didUpdateWidget(covariant ForecastPlanningPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    var rulesChanged = oldWidget.rules.length != widget.rules.length;
    if (!rulesChanged) {
      for (var i = 0; i < widget.rules.length; i++) {
        final a = oldWidget.rules[i];
        final b = widget.rules[i];
        if (a.left != b.left || a.right != b.right) {
          rulesChanged = true;
          break;
        }
      }
    }
    if (oldWidget.major != widget.major ||
        oldWidget.result != widget.result ||
        rulesChanged) {
      _scheduleRematch();
    }
  }

  Future<void> _importFromTimetable() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      final controller = ref.read(timetableControllerProvider.notifier);
      final username = ref.read(settingsProvider).username.trim();
      if (username.isNotEmpty &&
          (!ref.read(timetableControllerProvider).initialized ||
              ref.read(timetableControllerProvider).account != username)) {
        await controller.switchAccount(username);
      }
      if (controller.repository == null && username.isNotEmpty) {
        String password = '';
        try {
          password = (SettingsStorage.loadSettings()['password'] ?? '').toString();
        } catch (_) {}
        if (TeachingAuth.canQuery(username, password)) {
          controller.configureRepository(
            TimetableRepository.live(account: username, password: password),
          );
        }
      }
      final snapshot = await controller.loadCurrentOrPreviousSemesterSnapshot();
      if (!mounted) return;
      if (snapshot == null || snapshot.courses.isEmpty) {
        ToastHost().show('当前及上一学期课表均暂无课程');
        return;
      }
      final grades = ref.read(gradesProvider).asData?.value ?? const <GradeCourse>[];
      final officialNames = <String>{
        for (final g in grades)
          if (!isCourseFailed(g)) g.kcname.trim(),
      };
      final officialSemestersByName = <String, Set<String>>{};
      for (final g in grades) {
        if (isCourseFailed(g)) continue;
        final name = g.kcname.trim();
        final sem = g.xnxq.trim();
        if (name.isEmpty || sem.isEmpty) continue;
        officialSemestersByName.putIfAbsent(name, () => <String>{}).add(sem);
      }
      final officialKths = <String>{
        for (final g in grades)
          if (!isCourseFailed(g)) g.kth.trim(),
      };
      final added = ref.read(planningOverlayProvider.notifier).importFromTimetable(
            snapshot,
            officialCourseNames: officialNames,
            officialSemestersByName: officialSemestersByName,
            officialKths: officialKths,
            officialCategoryByName: _officialCategoryMap(grades),
            major: widget.major,
            rules: widget.rules,
            defaultSimulatedGrade: '-',
          );
      if (added > 0 && !_expanded) {
        setState(() => _expanded = true);
      }
      final semLabel = snapshot.semesterName.isNotEmpty
          ? snapshot.semesterName
          : snapshot.semesterId;
      ToastHost().show(added > 0
          ? '已从“$semLabel”导入 $added 门在修课程'
          : '“$semLabel”课表中的课程均已在列表或已出正式成绩');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<GradeCourse>>>(gradesProvider, (prev, next) {
      if (next.hasValue && !identical(prev?.asData?.value, next.asData?.value)) {
        _scheduleRematch();
      }
    });
    final cs = Theme.of(context).colorScheme;
    final overlay = ref.watch(planningOverlayProvider);
    final grades = ref.watch(gradesProvider).asData?.value ?? const <GradeCourse>[];
    final estimate = computePlanningEstimate(
      official: widget.result,
      courses: overlay.courses,
      allGrades: grades,
    );
    final list = overlay.courses;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _summaryCard(context, cs, estimate, list),
        if (_expanded) ...[
          const SizedBox(height: AppShape.gapGroup),
          _editor(context, cs, overlay, list),
        ],
      ],
    );
  }

  /// 摘要卡：正在修读课程汇总。
  Widget _summaryCard(
    BuildContext context,
    ColorScheme cs,
    PlanningEstimate estimate,
    List<InProgressCourse> courses,
  ) {
    final compact = isCompactLayout(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: AppShape.outer),
      child: Container(
        padding: EdgeInsets.all(compact ? 14 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_graph_rounded, size: 18, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '正在修读',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface.withValues(alpha: .82),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  style: TextButton.styleFrom(
                    foregroundColor: cs.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _expanded ? '收起' : '管理在修',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '正在修读 ${estimate.inProgressCount}门、${_fmt(estimate.inProgressCredits)}学分',
              style: TextStyle(
                fontSize: 13,
                color: cs.onSurface.withValues(alpha: .72),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _editor(
    BuildContext context,
    ColorScheme cs,
    PlanningOverlay overlay,
    List<InProgressCourse> courses,
  ) {
    final options = requirementOptions(widget.major);
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                '正在修读',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface.withValues(alpha: .86),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton.icon(
                    key: const ValueKey('planning-import-timetable'),
                    onPressed: _importing ? null : _importFromTimetable,
                    icon: _importing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_rounded, size: 17),
                    label: Text(
                      _importing ? '导入中…' : '从课表导入',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: cs.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _addCourseDialog(context, options),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('添加在修课程', style: TextStyle(fontSize: 12.5)),
                    style: TextButton.styleFrom(
                      foregroundColor: cs.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (courses.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final course in courses) ...[
              _courseCard(context, cs, course, options),
              const SizedBox(height: 10),
            ],
          ],
        ],
      ),
    );
  }

  Widget _courseCard(
    BuildContext context,
    ColorScheme cs,
    InProgressCourse course,
    List<RequirementOption> options,
  ) {
    final notifier = ref.read(planningOverlayProvider.notifier);
    final linkedKey = course.requirementId;
    final validLinked = linkedKey != null && options.any((o) => o.key == linkedKey) ? linkedKey : null;
    final autoDetail = matchRequirementForCourse(
      name: course.name,
      category: course.category,
      major: widget.major,
      rules: widget.rules,
    );
    final basis = course.manuallyLinked
        ? '已手动指定'
        : (validLinked != null
            ? autoDetail.reason
            : (autoDetail.needsConfirmation ? autoDetail.reason : ''));
    return Container(
      key: ValueKey<String>('in-progress-${course.kth}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppShape.insetFill(cs),
        borderRadius: BorderRadius.circular(AppShape.cornerSmall),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      course.name,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: cs.onSurface.withValues(alpha: .88),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_fmt(course.credit)} 学分',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurface.withValues(alpha: .58),
                      ),
                    ),
                    if (basis.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        basis,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurface.withValues(alpha: .45),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: '删除',
                onPressed: () => notifier.removeCourse(course.kth),
                icon: const Icon(Icons.close_rounded, size: 18),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                color: cs.onSurface.withValues(alpha: .5),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _categoryPickerField(
            context,
            cs,
            label: '匹配课程类别',
            value: validLinked,
            options: options,
            unmatchedLabel: '不计入毕业学分',
            onChanged: (value) {
              notifier.link(course.kth, value, major: widget.major);
              final suggestedId = course.matchedRequirementId;
              if (value != null &&
                  suggestedId != null &&
                  suggestedId != value &&
                  mounted) {
                final suggested = options
                    .where((o) => o.key == suggestedId)
                    .map((o) => '${o.module} / ${o.item}')
                    .firstOrNull;
                final chosen = options
                    .where((o) => o.key == value)
                    .map((o) => '${o.module} / ${o.item}')
                    .firstOrNull;
                showDialog<void>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('课程归属与培养方案建议不同'),
                    content: Text(
                      '你已将「${course.name}」归入${chosen ?? '所选类别'}，'
                      '培养方案建议归入${suggested ?? '其他类别'}。已保留你的选择。',
                    ),
                    actions: [
                      if (suggested != null)
                        TextButton(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            notifier.link(
                              course.kth,
                              suggestedId,
                              major: widget.major,
                            );
                          },
                          child: const Text('采用建议'),
                        ),
                      FilledButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('保留我的选择'),
                      ),
                    ],
                  ),
                );
              }
            },
          ),
          if ((validLinked != null && course.manuallyLinked) || course.manualUnlinked) ...[
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => notifier.clearManualLink(course.kth),
                style: TextButton.styleFrom(
                  foregroundColor: cs.primary,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  course.manualUnlinked ? '恢复自动匹配' : '取消手动关联',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _categoryPickerField(
    BuildContext context,
    ColorScheme cs, {
    required String label,
    required String? value,
    required List<RequirementOption> options,
    required String unmatchedLabel,
    required ValueChanged<String?> onChanged,
  }) {
    return _RequirementCategoryField(
      cs: cs,
      label: label,
      value: value,
      options: options,
      unmatchedLabel: unmatchedLabel,
      onChanged: onChanged,
    );
  }

  Future<void> _addCourseDialog(
    BuildContext context,
    List<RequirementOption> options,
  ) async {
    final notifier = ref.read(planningOverlayProvider.notifier);
    final major = widget.major;
    // 控制器归对话框自身的 State 管理并在其 dispose 时释放，
    // 避免在退场动画仍引用旧值时被外部提前 dispose。
    final added = await showDialog<InProgressCourse>(
      context: context,
      builder: (_) => _AddCourseDialog(options: options),
    );
    if (added != null) {
      notifier.addCourse(added, major: major, rules: widget.rules);
    }
  }
}

class RequirementCategorySelection {
  const RequirementCategorySelection(this.key);
  final String? key;
}

class _RequirementCategoryField extends StatelessWidget {
  const _RequirementCategoryField({
    required this.cs,
    required this.label,
    required this.value,
    required this.options,
    required this.unmatchedLabel,
    required this.onChanged,
  });

  final ColorScheme cs;
  final String label;
  final String? value;
  final List<RequirementOption> options;
  final String unmatchedLabel;
  final ValueChanged<String?> onChanged;

  RequirementOption? get _selectedOption {
    if (value == null) return null;
    for (final o in options) {
      if (o.key == value) return o;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selectedOption;
    final fillColor = cs.surfaceContainer;
    final borderSide = BorderSide(
      color: cs.outlineVariant.withValues(alpha: .75),
    );
    return Material(
      color: fillColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppShape.cornerSmall),
        side: borderSide,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('planning-category-picker-trigger'),
        onTap: () async {
          final result = await showRequirementCategoryPicker(
            context,
            options: options,
            currentKey: selected?.key,
            unmatchedLabel: unmatchedLabel,
          );
          if (result != null) {
            onChanged(result.key);
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w400,
                        color: cs.onSurface.withValues(alpha: .58),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      selected == null
                          ? unmatchedLabel
                          : '${selected.item}（${selected.module}）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w400,
                        color: selected == null
                            ? cs.onSurface.withValues(alpha: .65)
                            : cs.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.expand_more_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 课程归类选择弹窗：按模块分组展示、弱化并右对齐学分、支持搜索与 75% 最大高度约束。
Future<RequirementCategorySelection?> showRequirementCategoryPicker(
  BuildContext context, {
  required List<RequirementOption> options,
  required String? currentKey,
  String unmatchedLabel = '未匹配（不计入）',
}) {
  return showDialog<RequirementCategorySelection>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: .35),
    builder: (ctx) => _RequirementCategoryDialog(
      options: options,
      currentKey: currentKey,
      unmatchedLabel: unmatchedLabel,
    ),
  );
}

class _RequirementCategoryDialog extends StatefulWidget {
  const _RequirementCategoryDialog({
    required this.options,
    required this.currentKey,
    required this.unmatchedLabel,
  });

  final List<RequirementOption> options;
  final String? currentKey;
  final String unmatchedLabel;

  @override
  State<_RequirementCategoryDialog> createState() =>
      _RequirementCategoryDialogState();
}

class _RequirementCategoryDialogState extends State<_RequirementCategoryDialog> {
  bool _searching = false;
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      if (_searching) {
        _searching = false;
        _query = '';
        _searchCtrl.clear();
      } else {
        _searching = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final availableHeight =
        (media.size.height - media.viewInsets.bottom - media.padding.vertical)
            .clamp(240.0, media.size.height);
    final maxHeight = availableHeight * 0.75;
    final q = _query.trim().toLowerCase();

    final showUnmatched = q.isEmpty ||
        widget.unmatchedLabel.toLowerCase().contains(q) ||
        '未匹配'.contains(q);

    final grouped = <String, List<RequirementOption>>{};
    for (final option in widget.options) {
      if (q.isNotEmpty) {
        final hitItem = option.item.toLowerCase().contains(q);
        final hitModule = option.module.toLowerCase().contains(q);
        if (!hitItem && !hitModule) continue;
      }
      grouped.putIfAbsent(option.module, () => <RequirementOption>[]).add(option);
    }

    final rows = <Widget>[];
    if (showUnmatched) {
      rows.add(
        _optionRow(
          cs,
          title: widget.unmatchedLabel,
          creditText: null,
          selected: widget.currentKey == null,
          onTap: () => Navigator.of(context).pop(
            const RequirementCategorySelection(null),
          ),
        ),
      );
    }
    for (final entry in grouped.entries) {
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
          child: Text(
            entry.key,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: cs.primary,
            ),
          ),
        ),
      );
      for (final option in entry.value) {
        rows.add(
          _optionRow(
            cs,
            title: option.item,
            creditText: '${_fmt(option.credits)} 学分',
            selected: widget.currentKey == option.key,
            onTap: () => Navigator.of(context).pop(
              RequirementCategorySelection(option.key),
            ),
          ),
        );
      }
    }

    return Dialog(
      backgroundColor: AppShape.overlayFill(cs),
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: AppShape.outer),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        key: const ValueKey('category-picker-card'),
        constraints: BoxConstraints(maxWidth: 440, maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 10, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '归类',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w500,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('category-picker-search-btn'),
                    tooltip: _searching ? '收起搜索' : '搜索',
                    onPressed: _toggleSearch,
                    icon: Icon(
                      _searching ? Icons.search_off_rounded : Icons.search_rounded,
                      size: 20,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            if (_searching)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  key: const ValueKey('category-picker-search-field'),
                  controller: _searchCtrl,
                  autofocus: true,
                  style: TextStyle(fontSize: 13.5, color: cs.onSurface),
                  decoration: InputDecoration(
                    hintText: '搜索课程类别或模块',
                    isDense: true,
                    filled: true,
                    fillColor: AppShape.insetFill(cs),
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空',
                            icon: const Icon(Icons.clear_rounded, size: 16),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppShape.cornerSmall),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
            Flexible(
              child: rows.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 28,
                      ),
                      child: Center(
                        child: Text(
                          '未找到匹配的课程类别',
                          style: TextStyle(
                            fontSize: 13,
                            color: cs.onSurface.withValues(alpha: .55),
                          ),
                        ),
                      ),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: rows,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _optionRow(
    ColorScheme cs, {
    required String title,
    required String? creditText,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected ? cs.secondaryContainer : cs.surface,
        borderRadius: AppShape.inner,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                      color: selected ? cs.primary : cs.onSurface,
                    ),
                  ),
                ),
                if (creditText != null) ...[
                  const SizedBox(width: 12),
                  Text(
                    creditText,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurface.withValues(alpha: .52),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                SizedBox(
                  width: 18,
                  child: selected
                      ? Icon(Icons.check_rounded, size: 17, color: cs.primary)
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 添加在修课程对话框：自持输入控制器与类别选择状态。
class _AddCourseDialog extends StatefulWidget {
  const _AddCourseDialog({required this.options});

  final List<RequirementOption> options;

  @override
  State<_AddCourseDialog> createState() => _AddCourseDialogState();
}

class _AddCourseDialogState extends State<_AddCourseDialog> {
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _kthCtrl = TextEditingController();
  final TextEditingController _creditCtrl = TextEditingController();
  final TextEditingController _semesterCtrl = TextEditingController();
  String? _selectedKey;
  String? _errorText;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _kthCtrl.dispose();
    _creditCtrl.dispose();
    _semesterCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    final credit = double.tryParse(_creditCtrl.text.trim());
    if (name.isEmpty) {
      setState(() => _errorText = '请输入课程名称');
      return;
    }
    if (credit == null || credit < 0 || !credit.isFinite) {
      setState(() => _errorText = '请输入有效的非负学分');
      return;
    }
    var kth = _kthCtrl.text.trim();
    if (kth.isEmpty) {
      kth = 'manual-${name.hashCode}-${DateTime.now().microsecondsSinceEpoch}';
    }
    Navigator.of(context).pop(
      InProgressCourse(
        kth: kth,
        name: name,
        credit: credit,
        semester: _semesterCtrl.text.trim(),
        manualRequirementId: _selectedKey,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('添加在修课程', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nameCtrl,
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
              decoration: const InputDecoration(labelText: '课程名称', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _creditCtrl,
              onChanged: (_) {
                if (_errorText != null) setState(() => _errorText = null);
              },
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: '学分', isDense: true),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _kthCtrl,
              decoration: const InputDecoration(
                labelText: '课程号（选填，留空自动生成）',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _semesterCtrl,
              decoration: const InputDecoration(
                labelText: '学期（选填，如 2026-2027-1）',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            _RequirementCategoryField(
              cs: cs,
              label: '匹配课程类别（可稍后设置）',
              value: _selectedKey,
              options: widget.options,
              unmatchedLabel: '不手动指定',
              onChanged: (value) => setState(() => _selectedKey = value),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(fontSize: 12, color: cs.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

String _fmt(double value) {
  if (!value.isFinite) return '0';
  if ((value - value.roundToDouble()).abs() < 1e-6) return value.round().toString();
  return value.toStringAsFixed(1);
}
