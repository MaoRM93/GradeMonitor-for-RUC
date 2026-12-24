/// 课表工具栏：左侧选学期，中间周导航，右侧同步/全屏/视图菜单。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../backend/service/schedule/schedule_widget_bridge.dart';
import '../../backend/service/schedule/unified_schedule_service.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../backend/service/timetable/timetable_time.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/timetable_provider.dart';
import '../../widgets/expressive_switch.dart';

const BoxConstraints _kCompactIconConstraints = BoxConstraints(minWidth: 32, minHeight: 32);
const EdgeInsets _kCompactIconPadding = EdgeInsets.all(2);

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
  final ValueChanged<WeekendDisplay>? onSetWeekendDisplay;
  final VoidCallback? onToggleNonCurrent;
  final VoidCallback? onToggleLectures;
  final VoidCallback? onToggleCustom;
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
    this.onSetWeekendDisplay,
    this.onToggleNonCurrent,
    this.onToggleLectures,
    this.onToggleCustom,
    this.isFullscreen = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        _buildToolbar(context, compact || constraints.maxWidth < 540),
  );

  Widget _buildToolbar(BuildContext context, bool compact) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasSnapshot = state.snapshot != null;
    final maxWeek = hasSnapshot ? state.snapshot!.teachingWeekCount : 0;
    final week = state.selectedWeek;
    final refreshing = state.refreshing;

    final semesterButton = _SemesterButton(
      state: state,
      compact: compact,
      onSelectSemester: onSelectSemester,
    );

    /// 紧凑模式下的圆形图标按钮：统一圆底与描边图标，适配窄屏不溢出。
    final circleBg = scheme.surfaceContainer;
    Widget compactIcon({
      required String tooltip,
      required IconData icon,
      required VoidCallback? onPressed,
      Widget? child,
    }) {
      return Tooltip(
        message: tooltip,
        child: Material(
          color: circleBg,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 30,
              height: 30,
              child: Center(
                child: child ?? Icon(icon, size: 17, color: onPressed == null ? scheme.onSurface.withValues(alpha: 0.38) : scheme.onSurface),
              ),
            ),
          ),
        ),
      );
    }

    Widget iconButton({
      required String tooltip,
      required IconData icon,
      required VoidCallback? onPressed,
      Widget? child,
    }) {
      return IconButton(
        tooltip: tooltip,
        style: IconButton.styleFrom(
          backgroundColor: circleBg,
          foregroundColor: scheme.onSurfaceVariant,
          fixedSize: const Size.square(36),
          minimumSize: const Size.square(36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const CircleBorder(),
        ),
        padding: EdgeInsets.zero,
        iconSize: 20,
        onPressed: onPressed,
        icon: child ?? Icon(icon, size: 20),
      );
    }

    final weekNavigator = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (compact)
          compactIcon(
            tooltip: '上一周',
            icon: Icons.chevron_left,
            onPressed: onPreviousWeek,
          )
        else
          iconButton(
            tooltip: '上一周',
            icon: Icons.chevron_left_rounded,
            onPressed: onPreviousWeek,
          ),
        if (compact)
          Flexible(
            child: Tooltip(
              message: '回到今天',
              child: InkWell(
                onTap: onToday,
                child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '第$week周',
                maxLines: 1,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w500,
                  fontSize: 13,
                ),
              ),
            ),
          )))
        else
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        '第 $week 周',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (_isCurrentWeek(state)) ...[
                      const SizedBox(width: 6),
                      const _CurrentWeekChip(),
                    ],
                  ],
                ),
                Text(
                  _weekSubtitle(state, maxWeek),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 10.5,
                    height: 1.15,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        if (compact)
          compactIcon(
            tooltip: '下一周',
            icon: Icons.chevron_right,
            onPressed: onNextWeek,
          )
        else
          iconButton(
            tooltip: '下一周',
            icon: Icons.chevron_right_rounded,
            onPressed: onNextWeek,
          ),
      ],
    );

    final syncChild = refreshing
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : null;

    final actions = <Widget>[
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.windows))
        (compact ? compactIcon : iconButton)(
          tooltip: '添加今日课表小组件',
          icon: Icons.file_download_outlined,
          onPressed: () => defaultTargetPlatform == TargetPlatform.windows
              ? _showWindowsWidget(context)
              : _showMacWidget(context),
        ),
      if (!compact && !_isCurrentWeek(state))
        iconButton(
          tooltip: '回到本周',
          icon: Icons.today_rounded,
          onPressed: onToday,
        ),
      if (compact) ...[
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          compactIcon(
            tooltip: '一键添加到桌面',
            icon: Icons.file_download_outlined,
            onPressed: () => _pinSchedule(context),
          ),
        compactIcon(
          tooltip: '选择学期',
          icon: Icons.calendar_today_outlined,
          onPressed: state.semesters.isEmpty
              ? null
              : () => _showSemesterDialog(context, state, onSelectSemester),
        ),
        compactIcon(tooltip: '添加日程', icon: Icons.add, onPressed: onAddCustom),
        compactIcon(
          tooltip: '从教务系统同步课表',
          icon: Icons.refresh,
          onPressed: refreshing ? null : onRefresh,
          child: syncChild,
        ),
      ] else
        iconButton(
          tooltip: '从教务系统同步课表',
          icon: Icons.sync_rounded,
          onPressed: refreshing ? null : onRefresh,
          child: syncChild,
        ),
      _ViewMenuButton(
        state: state,
        compact: compact,
        isFullscreen: isFullscreen,
        onToggleViewMode: onToggleViewMode,
        onSetWeekendDisplay: onSetWeekendDisplay,
        onToggleNonCurrent: onToggleNonCurrent,
        onToggleLectures: onToggleLectures,
        onToggleCustom: onToggleCustom,
        onAddCustom: compact ? onAddCustom : null,
        onExportIcs: onExportIcs,
        onToggleFullscreen: onToggleFullscreen,
      ),
    ];

    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: weekNavigator),
            ...actions,
          ],
        ),
      );
    }

    return SizedBox(
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(child: Align(alignment: Alignment.centerLeft, child: semesterButton)),
            const SizedBox(width: 8),
            weekNavigator,
            const SizedBox(width: 10),
            for (final action in actions) ...[
              const SizedBox(width: 6),
              action,
            ],
            if (onAddCustom != null) ...[
              const SizedBox(width: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  fixedSize: const Size.fromHeight(36),
                  minimumSize: const Size(0, 36),
                  maximumSize: const Size(double.infinity, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  shape: const StadiumBorder(),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.standard,
                ),
                onPressed: onAddCustom,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建日程'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static bool _isCurrentWeek(TimetableState state) {
    final snapshot = state.snapshot;
    if (snapshot == null) return true;
    final monday = snapshot.mondayOfWeek(state.selectedWeek);
    if (monday == null) return true;
    final today = wallDate(beijingWallClock(state.clock()));
    return !today.isBefore(monday) && today.isBefore(addDays(monday, 7));
  }

  /// 周次下方的一行日期范围；无快照时退回教学周总数。
  static String _weekSubtitle(TimetableState state, int maxWeek) {
    final snapshot = state.snapshot;
    if (snapshot != null) {
      final monday = snapshot.mondayOfWeek(state.selectedWeek);
      if (monday != null) {
        final sunday = addDays(monday, 6);
        return '${monday.month}月${monday.day}日 → ${sunday.month}月${sunday.day}日';
      }
    }
    return maxWeek > 0 ? '共 $maxWeek 教学周' : '教学周';
  }

  Future<void> _showWindowsWidget(BuildContext context) async {
    var busy = false;
    var message = '';
    var enabled = await ScheduleWidgetBridge.instance.isDesktopWidgetEnabled();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          Future<void> toggleOrAdd() async {
            update(() => busy = true);
            try {
              final next = !enabled;
              await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(next);
              if (next) {
                await UnifiedScheduleService().refreshFromLocalStorage(
                  account: state.account,
                  semesterId: state.selectedSemesterId,
                );
              }
              enabled = next;
              message = next ? '已添加桌面小组件，可拖动顶部移动或拖动四角等比例缩放' : '已关闭桌面小组件';
            } catch (_) {
              message = '操作失败，请稍后重试';
            } finally {
              if (context.mounted) update(() => busy = false);
            }
          }

          return AlertDialog(
            title: const Text('今日课表小组件'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  enabled
                      ? '桌面小组件当前已开启。你可以拖动顶部标题栏移动位置，或拖动四角等比例缩放（75%–125%）。'
                      : '点击下方按钮即可一键将今日课表小组件添加到桌面。',
                ),
                if (message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(message),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('关闭'),
              ),
              FilledButton.icon(
                onPressed: busy ? null : toggleOrAdd,
                icon: Icon(
                  enabled ? Icons.visibility_off_outlined : Icons.add_to_queue_rounded,
                ),
                label: Text(
                  busy ? '处理中' : (enabled ? '隐藏小组件' : '一键添加到桌面'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showMacWidget(BuildContext context) async {
    var busy = false;
    var message = '';
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(builder: (context, update) {
        Future<void> refresh() async {
          update(() => busy = true);
          try {
            final snapshot = await UnifiedScheduleService().refreshFromLocalStorage(
              account: state.account,
              semesterId: state.selectedSemesterId,
            );
            final ok = await ScheduleWidgetBridge.defaultChannel
                .invokeMethod<bool>('reloadScheduleWidget');
            message = ok != true ? '无法刷新小组件，请重新打开应用后重试'
                : snapshot.status == 'logged_out' ? '请先登录'
                : snapshot.status == 'unsynced' ? '请先从教务系统同步课表'
                : '已更新课表数据，桌面显示可能稍有延迟';
          } catch (_) {
            message = '刷新失败，请检查小组件是否已添加后重试';
          } finally {
            if (context.mounted) update(() => busy = false);
          }
        }
        return AlertDialog(
          title: const Text('今日课表小组件'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('右键点击桌面，选择“编辑小组件”，搜索 GradeMonitor，添加中号“今日课表”。'),
            if (message.isNotEmpty) Padding(
              padding: const EdgeInsets.only(top: 12), child: Text(message)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('关闭')),
            FilledButton.icon(onPressed: busy ? null : refresh,
              icon: const Icon(Icons.refresh), label: Text(busy ? '刷新中' : '刷新课表数据')),
          ],
        );
      }),
    );
  }

  static Future<void> _pinSchedule(BuildContext context) async {
    final result = await ScheduleWidgetBridge.instance.requestPin();
    if (!context.mounted) return;
    if (result == 'requested') {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('请在桌面确认添加。如未出现弹窗，可长按桌面空白处添加“GradeMonitor 日程”。'),
      ));
      return;
    }
    final steps = switch (result) {
      'xiaomi' || 'redmi' || 'poco' => '双指捏合桌面，打开“添加小部件”，在全部或安卓小部件中查找。',
      'huawei' || 'honor' => '双指捏合桌面，打开“窗口小工具”或“桌面卡片”中的小工具。',
      'oppo' || 'realme' || 'oneplus' => '长按桌面空白处，打开“插件”或“小布组件”中的安卓组件。',
      'vivo' || 'iqoo' => '长按桌面空白处，打开“原子组件”或“桌面挂件”。',
      _ => '长按桌面空白处，打开“小组件”或“小工具”。',
    };
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('手动添加到桌面'),
        content: Text('$steps\n找到“GradeMonitor 日程”，长按拖到桌面空白处。'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
      ),
    );
  }

  static void _showSemesterDialog(
    BuildContext context,
    TimetableState state,
    ValueChanged<String> onSelectSemester,
  ) {
    final semesters = state.semesters;
    if (semesters.isEmpty) return;
    final scheme = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder: (context) {
        var selected = state.selectedSemesterId ?? semesters.first.id;
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            backgroundColor: scheme.surfaceContainerHighest,
            surfaceTintColor: Colors.transparent,
            title: const Text('选择学期'),
            contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            content: SizedBox(
              width: 340,
              height: 380,
              child: ListView.separated(
                itemCount: semesters.length,
                separatorBuilder: (_, _) => const SizedBox(height: 2),
                itemBuilder: (context, index) {
                  final s = semesters[index];
                  final active = s.id == selected;
                  return Material(
                    color: active ? scheme.secondaryContainer : scheme.surface,
                    borderRadius: AppShape.inner,
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      dense: true,
                      selected: active,
                      title: Text(s.name),
                      trailing: active
                          ? Icon(Icons.check_rounded, size: 18, color: scheme.primary)
                          : null,
                      onTap: () => setState(() => selected = s.id),
                    ),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  onSelectSemester(selected);
                },
                child: const Text('确定'),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SemesterButton extends StatelessWidget {
  final TimetableState state;
  final bool compact;
  final ValueChanged<String> onSelectSemester;

  const _SemesterButton({
    required this.state,
    required this.compact,
    required this.onSelectSemester,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final semesters = state.semesters;
    final selected = semesters.firstWhere(
      (s) => s.id == state.selectedSemesterId,
      orElse: () => Semester(id: '', name: '选择学期'),
    );
    if (compact) {
      return IconButton(
        tooltip: '选择学期',
        visualDensity: VisualDensity.compact,
        constraints: _kCompactIconConstraints,
        padding: _kCompactIconPadding,
        iconSize: 18,
        onPressed: semesters.isEmpty
            ? null
            : () => TimetableToolbar._showSemesterDialog(context, state, onSelectSemester),
        icon: const Icon(Icons.school_rounded, size: 20),
      );
    }
    return Tooltip(
      message: '选择学期',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: semesters.isEmpty
            ? null
            : () => TimetableToolbar._showSemesterDialog(context, state, onSelectSemester),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.calendar_today_rounded, size: 18, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  selected.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              Icon(Icons.arrow_drop_down_rounded, size: 18, color: scheme.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

/// 周次旁的小胶囊，仅在浏览本周时出现。
class _CurrentWeekChip extends StatelessWidget {
  const _CurrentWeekChip();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        '本周',
        style: theme.textTheme.labelSmall?.copyWith(
          color: scheme.onSecondaryContainer,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _ViewMenuButton extends StatelessWidget {
  final TimetableState state;
  final bool compact;
  final bool isFullscreen;
  final VoidCallback? onToggleViewMode;
  final ValueChanged<WeekendDisplay>? onSetWeekendDisplay;
  final VoidCallback? onToggleNonCurrent;
  final VoidCallback? onToggleLectures;
  final VoidCallback? onToggleCustom;
  final VoidCallback? onAddCustom;
  final VoidCallback? onExportIcs;
  final VoidCallback? onToggleFullscreen;

  const _ViewMenuButton({
    required this.state,
    required this.compact,
    required this.isFullscreen,
    this.onToggleViewMode,
    this.onSetWeekendDisplay,
    this.onToggleNonCurrent,
    this.onToggleLectures,
    this.onToggleCustom,
    this.onAddCustom,
    this.onExportIcs,
    this.onToggleFullscreen,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final menuButton = PopupMenuButton<String>(
      tooltip: '视图',
      clipBehavior: Clip.antiAlias,
      padding: compact ? EdgeInsets.zero : const EdgeInsets.all(8),
      constraints: compact ? const BoxConstraints(minWidth: 30, minHeight: 30) : null,
      iconSize: compact ? 17 : 20,
      icon: compact ? Icon(Icons.more_vert, size: 17, color: scheme.onSurface) : Icon(Icons.more_horiz_rounded, color: scheme.onSurfaceVariant),
      onSelected: _handle,
      itemBuilder: (context) => [
        if (onToggleViewMode != null)
          PopupMenuItem<String>(
            value: 'mode',
            child: Row(
              children: [
                Icon(
                  state.viewMode == TimetableViewMode.week
                      ? Icons.view_day_rounded
                      : Icons.calendar_view_week_rounded,
                  size: 19,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    state.viewMode == TimetableViewMode.week ? '按日查看' : '按周查看',
                  ),
                ),
              ],
            ),
          ),
        if (onSetWeekendDisplay != null) ...[
          const PopupMenuDivider(height: 8),
          for (final option in WeekendDisplay.values)
            PopupMenuItem<String>(
              value: 'weekend:${option.name}',
              child: Row(
                children: [
                  Icon(Icons.weekend_rounded, size: 19, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  Expanded(child: Text(option.label)),
                  if (state.weekendDisplay == option)
                    Icon(Icons.check_rounded, size: 18, color: scheme.primary),
                ],
              ),
            ),
        ],
        const PopupMenuDivider(height: 8),
        PopupMenuItem<String>(
          value: 'nonCurrent',
          child: Row(
            children: [
              Icon(Icons.remove_red_eye_outlined, size: 19, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              const Expanded(child: Text('显示非本周课程')),
              ExpressiveSwitch(
                value: state.showNonCurrentWeek,
                height: 26,
                onChanged: onToggleNonCurrent == null ? null : (_) => onToggleNonCurrent!.call(),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'lectures',
          child: Row(
            children: [
              Icon(Icons.campaign_rounded, size: 19, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              const Expanded(child: Text('显示讲座')),
              ExpressiveSwitch(
                value: state.showLectures,
                height: 26,
                onChanged: onToggleLectures == null ? null : (_) => onToggleLectures!.call(),
              ),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'customToggle',
          child: Row(
            children: [
              Icon(Icons.event_note_rounded, size: 19, color: scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              const Expanded(child: Text('显示自定义日程')),
              ExpressiveSwitch(
                value: state.showCustom,
                height: 26,
                onChanged: onToggleCustom == null ? null : (_) => onToggleCustom!.call(),
              ),
            ],
          ),
        ),
        const PopupMenuDivider(height: 8),
        if (onAddCustom != null)
          PopupMenuItem<String>(
            value: 'custom',
            child: Row(
              children: [
                Icon(Icons.edit_calendar_rounded, size: 19, color: scheme.onSurfaceVariant),
                const SizedBox(width: 10),
                const Expanded(child: Text('自定义日程')),
              ],
            ),
          ),
        if (onExportIcs != null)
          PopupMenuItem<String>(
            value: 'ics',
            child: Row(
              children: [
                Icon(Icons.file_download_outlined, size: 19, color: scheme.onSurfaceVariant),
                const SizedBox(width: 10),
                const Expanded(child: Text('导出到日历 (.ics)')),
              ],
            ),
          ),
        if (onToggleFullscreen != null)
          PopupMenuItem<String>(
            value: 'fullscreen',
            child: Row(
              children: [
                Icon(
                  isFullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                  size: 19,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(isFullscreen ? '退出全屏' : '全屏')),
              ],
            ),
          ),
      ],
    );
    if (!compact) {
      return Material(
        color: scheme.surfaceContainer,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: SizedBox.square(dimension: 36, child: menuButton),
      );
    }
    return Material(
      color: scheme.surfaceContainer,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 30,
        height: 30,
        child: Center(child: menuButton),
      ),
    );
  }

  void _handle(String value) {
    if (value.startsWith('weekend:')) {
      onSetWeekendDisplay?.call(
        WeekendDisplay.parse(value.substring('weekend:'.length)),
      );
      return;
    }
    switch (value) {
      case 'mode':
        onToggleViewMode?.call();
        break;
      case 'nonCurrent':
        onToggleNonCurrent?.call();
        break;
      case 'lectures':
        onToggleLectures?.call();
        break;
      case 'customToggle':
        onToggleCustom?.call();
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
}
