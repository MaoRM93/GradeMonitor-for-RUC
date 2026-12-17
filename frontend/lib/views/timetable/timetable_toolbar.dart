/// 课表工具栏：左侧选学期，中间上周/周次/下周，右侧今天/刷新/更多。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/meta_separator.dart';
import '../../providers/timetable_provider.dart';

class TimetableToolbar extends StatelessWidget {
  final TimetableState state;
  final ValueChanged<String> onSelectSemester;
  final VoidCallback onPreviousWeek;
  final VoidCallback onNextWeek;
  final VoidCallback onToday;
  final VoidCallback onRefresh;
  final VoidCallback? onAddCustom;
  final VoidCallback? onExportIcs;
  final VoidCallback? onToggleFullscreen;
  final VoidCallback? onToggleViewMode;
  final VoidCallback? onToggleWeekend;
  final VoidCallback? onToggleNonCurrent;
  final VoidCallback? onToggleLectures;
  final bool isFullscreen;
  final bool compact;

  const TimetableToolbar({
    super.key,
    required this.state,
    required this.onSelectSemester,
    required this.onPreviousWeek,
    required this.onNextWeek,
    required this.onToday,
    required this.onRefresh,
    this.onAddCustom,
    this.onExportIcs,
    this.onToggleFullscreen,
    this.onToggleViewMode,
    this.onToggleWeekend,
    this.onToggleNonCurrent,
    this.onToggleLectures,
    this.isFullscreen = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasSnapshot = state.snapshot != null;
    final maxWeek = hasSnapshot ? state.snapshot!.teachingWeekCount : 0;
    final week = state.selectedWeek;

    final center = _weekNavigator(context, theme, scheme, hasSnapshot, maxWeek, week);
    final actions = _actions(context, compact);

    if (compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            Expanded(child: Align(alignment: Alignment.centerLeft, child: center)),
            actions,
          ],
        ),
      );
    }
    final semester = _semesterButton(context);
    return SizedBox(
      height: 52,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 12),
        child: Row(
          children: [
            Expanded(flex: compact ? 3 : 3, child: Align(alignment: Alignment.centerLeft, child: semester)),
            const SizedBox(width: 4),
            Expanded(flex: compact ? 4 : 4, child: Center(child: center)),
            actions,
          ],
        ),
      ),
    );
  }

  Widget _semesterButton(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semesters = visibleTimetableSemesters(state.semesters);
    final selectedId = state.selectedSemesterId;
    final selected = state.semesters.where((s) => s.id == selectedId).map((s) => s.name).toList();
    final label = selected.isNotEmpty
        ? selected.first
        : (state.snapshot?.semesterName.isNotEmpty == true ? state.snapshot!.semesterName : '选择学期');

    if (compact) {
      return IconButton(
        tooltip: '选择学期',
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        icon: const Icon(Icons.calendar_month_rounded, size: 21),
        onPressed: semesters.isEmpty ? null : () => _showSemesterDialog(context, semesters),
      );
    }
    final child = Container(
      height: 36,
      padding: EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.calendar_month_rounded, size: 17, color: scheme.onSurfaceVariant),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (semesters.isNotEmpty) Icon(Icons.arrow_drop_down_rounded, size: 20, color: scheme.onSurfaceVariant),
        ],
      ),
    );

    if (semesters.isEmpty) {
      return Semantics(label: '学期 $label', child: child);
    }

    return PopupMenuButton<String>(
      tooltip: '选择学期',
      onSelected: onSelectSemester,
      itemBuilder: (context) => [
        for (final s in semesters)
          PopupMenuItem<String>(
            value: s.id,
            child: Row(
              children: [
                Icon(
                  s.id == selectedId ? Icons.check_rounded : Icons.calendar_month_outlined,
                  size: 18,
                  color: s.id == selectedId ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Flexible(child: Text(s.name, overflow: TextOverflow.ellipsis)),
              ],
            ),
          ),
      ],
      child: child,
    );
  }

  Future<void> _showSemesterDialog(BuildContext context, List<Semester> semesters) async {
    var pending = state.selectedSemesterId;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final scheme = Theme.of(context).colorScheme;
          return AlertDialog(
            backgroundColor: scheme.surfaceContainerHighest,
            surfaceTintColor: Colors.transparent,
            title: Text(
              '选择学期',
              style: TextStyle(fontWeight: FontWeight.w800, color: scheme.onSurface),
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420, maxHeight: 420),
              child: SizedBox(
                width: double.maxFinite,
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: semesters.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 2),
                  itemBuilder: (context, index) {
                    final semester = semesters[index];
                    final selected = semester.id == pending;
                    return Material(
                      color: selected ? scheme.primary.withValues(alpha: .14) : scheme.surface,
                      borderRadius: AppShape.inner,
                      child: ListTile(
                        selected: selected,
                        shape: RoundedRectangleBorder(borderRadius: AppShape.inner),
                        leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                        title: Text(semester.name, style: const TextStyle(fontFamily: AppTheme.sansFontFamily, fontSize: 13)),
                        onTap: () => setDialogState(() => pending = semester.id),
                      ),
                    );
                  },
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: pending == null ? null : () => Navigator.of(dialogContext).pop(pending),
                child: const Text('确认'),
              ),
            ],
          );
        },
      ),
    );
    if (context.mounted && result != null && result != state.selectedSemesterId) {
      onSelectSemester(result);
    }
  }

  Widget _weekNavigator(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    bool hasSnapshot,
    int maxWeek,
    int week,
  ) {
    final weekLabel = compact ? '第$week周' : '第 $week 周';
    final weekMeta = maxWeek > 0
        ? '共 $maxWeek 教学周'
        : joinMeta([state.snapshot == null ? '暂无数据' : null, '教学周未知']);
    final canPrev = week > 1;
    final canNext = maxWeek > 0 ? week < maxWeek : true;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '上一周',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
          padding: const EdgeInsets.all(4),
          onPressed: canPrev ? onPreviousWeek : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                weekLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, fontSize: compact ? 13 : null),
              ),
              if (!compact && weekMeta.isNotEmpty)
                Text(
                  weekMeta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(fontSize: 10.5, color: scheme.onSurfaceVariant, height: 1.15),
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: '下一周',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
          padding: const EdgeInsets.all(4),
          onPressed: canNext ? onNextWeek : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget _actions(BuildContext context, bool compact) {
    final scheme = Theme.of(context).colorScheme;
    final iconSize = compact ? 21.0 : 22.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!compact || onToggleViewMode != null) IconButton(
          tooltip: '回到今天',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
          padding: const EdgeInsets.all(4),
          onPressed: onToday,
          icon: Icon(Icons.today_rounded, size: iconSize),
        ),
        if (compact) _semesterButton(context),
        if (compact && onAddCustom != null)
          IconButton(
            tooltip: '添加日程',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
            padding: const EdgeInsets.all(4),
            onPressed: onAddCustom,
            icon: Icon(Icons.add_rounded, size: iconSize),
          ),
        IconButton(
          tooltip: '刷新课表',
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
          padding: const EdgeInsets.all(4),
          onPressed: state.refreshing ? null : onRefresh,
          icon: state.refreshing
              ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary))
              : Icon(Icons.refresh_rounded, size: iconSize),
        ),
        PopupMenuButton<String>(
          tooltip: '更多',
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(minWidth: 34, minHeight: 36),
          onSelected: _handleMore,
          itemBuilder: (context) => _moreItems(context, scheme),
          icon: Icon(Icons.more_horiz_rounded, size: iconSize),
        ),
      ],
    );
  }

  void _handleMore(String action) {
    switch (action) {
      case 'today':
        onToday();
        break;
      case 'mode':
        onToggleViewMode?.call();
        break;
      case 'weekend':
        onToggleWeekend?.call();
        break;
      case 'nonCurrent':
        onToggleNonCurrent?.call();
        break;
      case 'lectures':
        onToggleLectures?.call();
        break;
      case 'custom':
        onAddCustom?.call();
        break;
      case 'ics':
        onExportIcs?.call();
        break;
      case 'fullscreen':
        onToggleFullscreen?.call();
        break;
    }
  }

  List<PopupMenuEntry<String>> _moreItems(BuildContext context, ColorScheme scheme) {
    PopupMenuItem<String> item(String value, IconData icon, String label, {bool? checked}) => PopupMenuItem<String>(
          value: value,
          child: Row(
            children: [
              Icon(icon, size: 19, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(child: Text(label)),
              if (checked != null)
                Icon(checked ? Icons.check_circle_rounded : Icons.circle_outlined, size: 18, color: checked ? scheme.primary : scheme.onSurfaceVariant),
            ],
          ),
        );
    return [
      if (compact && onToggleViewMode == null) item('today', Icons.today_rounded, '回到今天'),
      if (onToggleViewMode != null) item(
        'mode',
        state.viewMode == TimetableViewMode.week ? Icons.view_day_rounded : Icons.calendar_view_week_rounded,
        state.viewMode == TimetableViewMode.week ? '按日查看' : '按周查看',
      ),
      const PopupMenuDivider(height: 8),
      if (onToggleWeekend != null) item('weekend', Icons.weekend_rounded, '显示周末', checked: state.showWeekend),
      item('nonCurrent', Icons.remove_red_eye_outlined, '显示非本周课程', checked: state.showNonCurrentWeek),
      item('lectures', Icons.campaign_rounded, '显示讲座', checked: state.showLectures),
      const PopupMenuDivider(height: 8),
      item('custom', Icons.edit_calendar_rounded, '自定义日程'),
      item('ics', Icons.file_download_outlined, '导出 ICS'),
      item('fullscreen', isFullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded, isFullscreen ? '退出全屏' : '全屏'),
    ];
  }
}
