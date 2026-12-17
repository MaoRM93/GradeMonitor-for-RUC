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
import '../../widgets/glass_card.dart';

/// 预计进度摘要 + 可展开的在修课程/模拟面板。
class ForecastPlanningPanel extends ConsumerStatefulWidget {
  const ForecastPlanningPanel({
    super.key,
    required this.major,
    required this.result,
  });

  final PlanMajor major;
  final ProgressResult result;

  @override
  ConsumerState<ForecastPlanningPanel> createState() => _ForecastPlanningPanelState();
}

class _ForecastPlanningPanelState extends ConsumerState<ForecastPlanningPanel> {
  bool _expanded = false;
  bool _importing = false;

  Map<String, String> _officialCategoryMap(List<GradeCourse> grades) {
    final map = <String, String>{};
    for (final g in grades) {
      final name = normalizeCourseTitle(g.kcname);
      final cat = g.kclbname.trim();
      if (name.isNotEmpty && cat.isNotEmpty) {
        map[name] = cat;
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
          );
    });
  }

  @override
  void didUpdateWidget(covariant ForecastPlanningPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.major.name != widget.major.name) {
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
      final officialNames = <String>{for (final g in grades) g.kcname.trim()};
      final officialKths = <String>{for (final g in grades) g.kth.trim()};
      final added = ref.read(planningOverlayProvider.notifier).importFromTimetable(
            snapshot,
            officialCourseNames: officialNames,
            officialKths: officialKths,
            officialCategoryByName: _officialCategoryMap(grades),
            major: widget.major,
            defaultSimulatedGrade: '-',
          );
      if (added > 0 && !_expanded) {
        setState(() => _expanded = true);
      }
      final semLabel = snapshot.semesterName.isNotEmpty
          ? snapshot.semesterName
          : snapshot.semesterId;
      ToastHost().show(added > 0
          ? '已从「$semLabel」导入 $added 门在修课程'
          : '「$semLabel」课表中的课程均已在列表或已出正式成绩');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final overlay = ref.watch(planningOverlayProvider);
    final estimate = computePlanningEstimate(
      official: widget.result,
      courses: overlay.courses,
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

  /// 浅色虚线边框摘要卡：正在修读课程汇总。
  Widget _summaryCard(
    BuildContext context,
    ColorScheme cs,
    PlanningEstimate estimate,
    List<InProgressCourse> courses,
  ) {
    final compact = isCompactLayout(context);
    return CustomPaint(
      painter: _DashedBorderPainter(color: cs.primary.withValues(alpha: .35)),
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
                      fontWeight: FontWeight.w600,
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
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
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
                  fontWeight: FontWeight.w600,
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
                        fontWeight: FontWeight.w600,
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
          _dropdown(
            context,
            cs,
            label: '匹配课程类别',
            value: validLinked,
            options: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('未匹配（不计入）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w400)),
              ),
              for (final option in options)
                DropdownMenuItem<String?>(
                  value: option.key,
                  child: Text(
                    option.label,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w400),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) => notifier.link(course.kth, value, major: widget.major),
          ),
          if (validLinked != null && course.manuallyLinked) ...[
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
                child: const Text('取消手动关联', style: TextStyle(fontSize: 12)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dropdown<T>(
    BuildContext context,
    ColorScheme cs, {
    required String label,
    required T value,
    required List<DropdownMenuItem<T>> options,
    required ValueChanged<T?> onChanged,
  }) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w400,
          color: cs.onSurface.withValues(alpha: .58),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppShape.cornerSmall)),
        isDense: true,
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w400,
            color: cs.onSurface,
          ),
          icon: const Icon(Icons.expand_more_rounded, size: 20),
          dropdownColor: AppShape.overlayFill(cs),
          elevation: 8,
          items: options,
          onChanged: onChanged,
        ),
      ),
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
    if (added != null) notifier.addCourse(added, major: major);
  }
}

/// 添加在修课程对话框：自持输入控制器与下拉选择状态。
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
    return AlertDialog(
      title: const Text('添加在修课程', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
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
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              initialValue: _selectedKey,
              dropdownColor: AppShape.overlayFill(Theme.of(context).colorScheme),
              elevation: 8,
              isExpanded: true,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w400,
                color: Theme.of(context).colorScheme.onSurface,
              ),
              decoration: const InputDecoration(
                labelText: '匹配课程类别（可稍后设置）',
                labelStyle: TextStyle(fontWeight: FontWeight.w400),
                isDense: true,
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('不手动指定', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w400)),
                ),
                for (final option in widget.options)
                  DropdownMenuItem<String?>(
                    value: option.key,
                    child: Text(option.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w400), overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) => setState(() => _selectedKey = value),
            ),
            if (_errorText != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.error),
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

/// 浅色虚线边框：绘制圆角虚线轮廓。
class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({required this.color});

  final Color color;
  static const double radius = AppShape.cornerLarge;
  static const double strokeWidth = 1.2;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    final path = Path()..addRRect(rrect);
    const dash = 6.0;
    const gap = 4.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = distance + dash;
        canvas.drawPath(metric.extractPath(distance, next.clamp(0.0, metric.length)), paint);
        distance = next + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color;
}