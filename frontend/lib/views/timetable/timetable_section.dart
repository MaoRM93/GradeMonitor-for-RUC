/// 课表主面板 TimetableSection：供仪表板嵌入（填满剩余高度）与整页包装。
library;

import 'dart:io';
import '../../widgets/toast_host.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../backend/service/timetable/timetable.dart';
import '../../backend/storage/app_prefs_storage.dart';
import '../../backend/storage/cache_storage.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/meta_separator.dart';
import '../../providers/timetable_provider.dart';
import 'course_detail_sheet.dart';
import 'custom_schedule_dialog.dart';
import 'timetable_day_view.dart';
import 'timetable_grid.dart';
import 'timetable_toolbar.dart';

/// 整页课表（独立导航备用入口，仪表板直接嵌 TimetableSection）。
class TimetablePage extends StatelessWidget {
  const TimetablePage({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: SafeArea(child: TimetablePanel()));
  }
}

const double embeddedTimetableCardRadius = 16;

/// 课表主面板。默认桌面周视图，窄屏/移动默认日视图并记住选择。
class TimetableSection extends ConsumerStatefulWidget {
  /// 嵌入仪表板时为 true；false 时页面级标题/背景由外层提供。
  final bool embedded;

  final bool isFullscreen;
  final bool plainTable;
  final bool daily;
  final bool scrollWithParent;
  final VoidCallback? onToggleFullscreen;

  /// 可选导出回调：返回提示文本（null 表示未导出/已取消）。
  final Future<String?> Function(TimetableSnapshot snapshot, List<CustomScheduleItem> customItems)? onExportIcs;

  /// 可选叠加条目（若提供优先于 timetableOverlaysProvider）。
  final List<TimetableOverlayItem>? overlays;

  /// 可选叠加加载器（按 BuildContext 计算，如 activitiesProvider 安全读取）。
  final List<TimetableOverlayItem> Function(BuildContext context)? overlayLoader;

  final DateTime Function()? clock;
  final bool showDebugEmptyState;

  const TimetableSection({
    super.key,
    this.embedded = true,
    this.isFullscreen = false,
    this.plainTable = false,
    this.daily = false,
    this.scrollWithParent = false,
    this.onToggleFullscreen,
    this.onExportIcs,
    this.overlays,
    this.overlayLoader,
    this.clock,
    this.showDebugEmptyState = false,
  });

  @override
  ConsumerState<TimetableSection> createState() => _TimetableSectionState();
}

class _TimetableSectionState extends ConsumerState<TimetableSection> {
  bool _insideFullscreen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 使用 post-frame 写入外部叠加（不会在 build 中更改 provider）。
      final loader = widget.overlayLoader;
      if (loader != null) {
        final items = loader(context);
        final controller = ref.read(timetableControllerProvider.notifier);
        if (items.isNotEmpty) controller.refreshOverlays(extras: items);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(timetableControllerProvider);
    final controller = ref.read(timetableControllerProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final nowWall = beijingWallClock((widget.clock ?? state.clock)());
    final fromWidget = widget.overlays ?? widget.overlayLoader?.call(context);
    final providerOverlays = ref.watch(timetableOverlaysProvider);
    final mergedOverlays = <TimetableOverlayItem>[];
    void addOverlay(TimetableOverlayItem o) {
      if (!mergedOverlays.any((e) => e.id == o.id && e.start == o.start && e.end == o.end)) {
        mergedOverlays.add(o);
      }
    }
    for (final c in state.customItems) {
      for (final expanded in TimetableOverlayItem.expandCustom(c, weekStartDate: state.snapshot?.weekStartDate)) {
        addOverlay(expanded);
      }
    }
    for (final o in state.overlays) {
      addOverlay(o);
    }
    for (final o in providerOverlays) {
      addOverlay(o);
    }
    if (fromWidget != null) {
      for (final o in fromWidget) {
        addOverlay(o);
      }
    }
    mergedOverlays.sort((a, b) => a.start.compareTo(b.start));
    final effectiveOverlays = mergedOverlays;

    void showMessage(String text) {
      ToastHost().show(text);
    }

    Future<void> openCustomDialog([CustomScheduleItem? existing]) async {
      final result = await showCustomScheduleDialog(
        context,
        existing: existing,
        initialDate: nowWall,
      );
      if (result == null) return;
      if (result is CustomScheduleDelete) {
        controller.deleteCustomItem(result.id);
        showMessage('已删除日程');
      } else if (result is CustomScheduleItem) {
        controller.saveCustomItem(result);
        showMessage('已保存日程');
      }
    }

    Future<void> exportIcs() async {
      final snap = state.snapshot;
      if (snap == null) {
        showMessage('暂无课表可导出');
        return;
      }
      try {
        if (widget.onExportIcs != null) {
          final message = await widget.onExportIcs!(snap, state.customItems);
          if (message != null && message.isNotEmpty) showMessage(message);
          return;
        }
        if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
          final dir = p.join(CacheStorage.getDataDir(), 'exports');
          final path = const TimetableIcsExporter().exportToDirectory(
            snap,
            directory: dir,
            semesterId: snap.semesterId,
            includeCustom: true,
            includeActivities: true,
            customItems: state.customItems,
            activities: [
              for (final o in effectiveOverlays)
                if (!o.isCustom && o.kind == 'activity') o.toIcs(),
            ],
            now: DateTime.now().toUtc(),
          );
          showMessage('已导出至 $path');
        } else {
          showMessage('当前平台请使用导出回调保存 ICS');
        }
      } catch (_) {
        showMessage('导出失败');
      }
    }

    final isFullscreen = widget.isFullscreen || _insideFullscreen;
    void toggleFullscreen() {
      if (widget.onToggleFullscreen != null) {
        widget.onToggleFullscreen!();
      } else {
        setState(() => _insideFullscreen = !_insideFullscreen);
      }
    }

    final width = MediaQuery.sizeOf(context).width;
    final narrow = width < 760;
    final mode = state.viewMode;
    final useDay = widget.daily || mode == TimetableViewMode.day;

    final toolbar = ValueListenableBuilder<int>(
      valueListenable: appPrefsRevisionProvider,
      builder: (context, _, _) => TimetableToolbar(
        state: state,
        compact: widget.daily || (!widget.plainTable && narrow) || isFullscreen,
        isFullscreen: isFullscreen,
        onSelectSemester: (id) => controller.selectSemester(id),
        onPreviousWeek: controller.previousWeek,
        onNextWeek: controller.nextWeek,
        onToday: controller.goToday,
        onRefresh: () async {
          if (controller.repository == null) {
            final user = state.account;
            if (user.isEmpty) {
              showMessage('请先登录');
              return;
            }
            showMessage('未配置教务数据源');
            return;
          }
          await controller.refresh();
          final err = ref.read(timetableControllerProvider).error;
          if (err != null && err.isNotEmpty && mounted) showMessage(err);
        },
        onAddCustom: () => openCustomDialog(),
        onExportIcs: exportIcs,
        onToggleFullscreen: toggleFullscreen,
        onToggleViewMode: widget.plainTable || widget.daily ? null : () => controller.setViewMode(mode == TimetableViewMode.week ? TimetableViewMode.day : TimetableViewMode.week),
        onToggleWeekend: widget.plainTable || widget.daily ? null : controller.toggleWeekend,
        onToggleNonCurrent: controller.toggleNonCurrentWeek,
        onToggleLectures: controller.toggleLectures,
      ),
    );

    Widget body;
    final snap = state.snapshot;
    final visibleOverlays = effectiveOverlays
        .where((o) => o.isCustom ? state.showCustom : state.showLectures)
        .toList(growable: false);
    if (!state.initialized) {
      body = const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)));
    } else if (snap == null) {
      final canRefresh = state.account.isNotEmpty && controller.repository != null;
      body = _EmptyState(
        title: state.error ?? (state.account.isEmpty ? '登录后查看课表' : '暂无课表'),
        actionLabel: state.error != null ? '重试' : (canRefresh ? '加载课表' : null),
        onAction: (state.error != null || canRefresh) ? () => controller.refresh() : null,
      );
    } else if (widget.plainTable) {
      body = _PlainTimetable(
        snapshot: snap,
        week: state.selectedWeek,
        showNonCurrentWeek: state.showNonCurrentWeek,
        overlays: visibleOverlays,
        onCourseTap: (course) => showCourseDetailSheet(
          context, course, week: state.selectedWeek, weekStartDate: snap.weekStartDate,
        ),
        onCustomTap: openCustomDialog,
      );
    } else if (useDay) {
      body = TimetableDayView(
        snapshot: snap,
        week: state.selectedWeek,
        nowWall: nowWall,
        scrollWithParent: widget.scrollWithParent,
        showNonCurrentWeek: state.showNonCurrentWeek,
        showCustom: state.showCustom,
        overlays: visibleOverlays,
        onCourseTap: (c) => showCourseDetailSheet(context, c, week: state.selectedWeek, weekStartDate: snap.weekStartDate),
        onCustomTap: openCustomDialog,
        onAddCustom: () => openCustomDialog(),
      );
    } else {
      final Widget rawGrid = TimetableGrid(
        snapshot: snap,
        week: state.selectedWeek,
        nowWall: nowWall,
        showWeekend: state.showWeekend,
        showNonCurrentWeek: state.showNonCurrentWeek,
        overlays: visibleOverlays,
        onCourseTap: (c) => showCourseDetailSheet(context, c, week: state.selectedWeek, weekStartDate: snap.weekStartDate),
        onCustomTap: openCustomDialog,
      );
      Widget grid = rawGrid;
      if (width < 680) {
        grid = LayoutBuilder(
          builder: (context, constraints) {
            final gridHeight = constraints.maxHeight.isFinite && constraints.maxHeight > 0
                ? constraints.maxHeight
                : (MediaQuery.sizeOf(context).height - 200).clamp(320.0, 720.0);
            return Scrollbar(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(width: 680, height: gridHeight, child: rawGrid),
              ),
            );
          },
        );
      }
      body = grid;
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        toolbar,
        if (state.needsReview)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: scheme.tertiaryContainer.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: scheme.onTertiaryContainer),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '课表数据待复核，当前显示上次缓存',
                    style: theme.textTheme.labelMedium?.copyWith(color: scheme.onTertiaryContainer),
                  ),
                ),
              ],
            ),
          ),
        if (state.error != null && snap != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              joinMeta([state.error!, '显示上次缓存']),
              style: theme.textTheme.labelSmall?.copyWith(color: scheme.error),
            ),
          ),
        if (widget.scrollWithParent) body else Expanded(child: body),
      ],
    );

    final decorated = Material(
      color: widget.embedded ? AppShape.groupFill(scheme) : scheme.surface,
      borderRadius: isFullscreen || !widget.embedded
          ? BorderRadius.zero
          : const BorderRadius.all(Radius.circular(embeddedTimetableCardRadius)),
      clipBehavior: Clip.antiAlias,
      child: content,
    );

    if (isFullscreen) {
      return PopScope(
        canPop: true,
        child: Material(color: scheme.surface, child: SafeArea(child: decorated)),
      );
    }
    return decorated;
  }
}

/// 同 TimetableSection 的别名，便于外部统一命名。
class TimetablePanel extends TimetableSection {
  const TimetablePanel({
    super.key,
    super.embedded,
    super.isFullscreen,
    super.onToggleFullscreen,
    super.onExportIcs,
    super.overlays,
    super.overlayLoader,
    super.clock,
  });
}

class _EmptyState extends StatelessWidget {
  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _EmptyState({required this.title, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.calendar_month_rounded, size: 34, color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7)),
            const SizedBox(height: 10),
            Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 10),
              OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}


class _PlainTimetable extends StatelessWidget {
  const _PlainTimetable({
    required this.snapshot,
    required this.week,
    required this.showNonCurrentWeek,
    required this.overlays,
    required this.onCourseTap,
    required this.onCustomTap,
  });

  final TimetableSnapshot snapshot;
  final int week;
  final bool showNonCurrentWeek;
  final List<TimetableOverlayItem> overlays;
  final ValueChanged<TimetableCourse> onCourseTap;
  final ValueChanged<CustomScheduleItem> onCustomTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final monday = snapshot.weekStartDate == null
        ? null
        : addDays(snapshot.weekStartDate!, (week - 1) * 7);
    final entries = <({int day, DateTime start, DateTime end, String title,
        String place, VoidCallback? onTap})>[
      for (final course in coursesForWeek(snapshot, week, includeNonCurrent: showNonCurrentWeek))
        (
          day: course.explicitDate?.weekday ?? course.weekday,
          start: course.startTime,
          end: course.endTime,
          title: course.isCancelled ? joinMeta([course.kcName, '停课']) :
              (!isCourseInWeek(course, week) ? joinMeta([course.kcName, '非本周']) : course.kcName),
          place: course.classroom,
          onTap: () => onCourseTap(course),
        ),
      if (monday != null)
        for (final item in overlays)
          if (!wallDate(item.start).isBefore(monday) && wallDate(item.start).isBefore(addDays(monday, 7)))
            (day: item.start.weekday, start: item.start, end: item.end,
              title: item.title, place: item.location,
              onTap: item.isCustom ? () => onCustomTap(item.toCustomItem()) : null),
    ]..sort((a, b) {
      final dayOrder = a.day.compareTo(b.day);
      return dayOrder != 0 ? dayOrder : formatHm(a.start).compareTo(formatHm(b.start));
    });
    if (entries.isEmpty) return const Center(child: Text('本周暂无课程'));

    final byDay = List.generate(7, (index) =>
        entries.where((entry) => entry.day == index + 1).toList());
    final rows = byDay.fold<int>(0, (count, items) => items.length > count ? items.length : count);
    return LayoutBuilder(builder: (context, constraints) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: FittedBox(
          alignment: Alignment.topCenter,
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: (constraints.maxWidth - 16).clamp(1.0, double.infinity),
            child: Table(
              border: TableBorder.all(color: theme.colorScheme.outlineVariant),
              defaultVerticalAlignment: TableCellVerticalAlignment.top,
              children: [
                TableRow(children: [
                  for (final label in const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'])
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Text(label, textAlign: TextAlign.center, style: theme.textTheme.labelLarge),
                    ),
                ]),
                for (var row = 0; row < rows; row++)
                  TableRow(children: [
                    for (final day in byDay)
                      if (row >= day.length)
                        const SizedBox.shrink()
                      else
                        InkWell(
                          onTap: day[row].onTap,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                            child: Text(
                              [
                                '${formatHm(day[row].start)}–${formatHm(day[row].end)}',
                                day[row].title,
                                if (day[row].place.isNotEmpty) day[row].place,
                              ].join('\n'),
                              style: theme.textTheme.bodySmall?.copyWith(height: 1.18),
                            ),
                          ),
                        ),
                  ]),
              ],
            ),
          ),
        ),
      );
    });
  }
}
