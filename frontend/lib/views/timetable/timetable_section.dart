/// 课表主面板 TimetableSection：供仪表板嵌入（填满剩余高度）与整页包装。
library;

import 'dart:async';
import 'dart:io';
import '../../backend/auth/unified_auth_service.dart';
import '../../widgets/toast_host.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../backend/service/activities/activity_models.dart';
import '../../backend/service/career_lectures/career_lecture_models.dart';
import '../../backend/service/timetable/exam_schedule_service.dart';
import '../../backend/service/timetable/timetable.dart';
import '../../backend/storage/app_prefs_storage.dart';
import '../../backend/storage/cache_storage.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/nav_signal.dart';
import '../../core/service/platform_info.dart';
import '../../core/utils/meta_separator.dart';
import '../../providers/activities_provider.dart';
import '../../providers/career_lectures_provider.dart';
import '../../providers/timetable_provider.dart';
import '../activities/activity_common_widgets.dart';
import '../activities/activity_detail_page.dart';
import '../career_lectures/career_lectures_page.dart';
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
  final void Function(TimetableOverlayItem item)? onActivityTap;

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
    this.onActivityTap,
  });

  @override
  ConsumerState<TimetableSection> createState() => _TimetableSectionState();
}

class _TimetableSectionState extends ConsumerState<TimetableSection> {
  bool _insideFullscreen = false;
  DateTime? _deepLinkSelectedDate;

  @override
  void initState() {
    super.initState();
    scheduleDeepLinkSignal.addListener(_onDeepLinkSignal);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 使用 post-frame 写入外部叠加（不会在 build 中更改 provider）。
      final loader = widget.overlayLoader;
      if (loader != null) {
        final items = loader(context);
        final controller = ref.read(timetableControllerProvider.notifier);
        if (items.isNotEmpty) controller.refreshOverlays(extras: items);
      }
      _consumeDeepLinkSignal();
    });
    ExamScheduleService.instance.revision.addListener(_onExamRevision);
    FeatureGateService.instance.states.addListener(_onExternalGateChanged);
  }

  void _onExamRevision() {
    if (mounted) setState(() {});
  }

  void _onExternalGateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ExamScheduleService.instance.revision.removeListener(_onExamRevision);
    FeatureGateService.instance.states.removeListener(
      _onExternalGateChanged,
    );
    scheduleDeepLinkSignal.removeListener(_onDeepLinkSignal);
    super.dispose();
  }

  void _onDeepLinkSignal() {
    if (!mounted) return;
    // 信号可能在没有其他重建来源时写入（首页已在前台），这里主动请求一帧，
    // 否则 post-frame 回调要等到下一次外部触发的帧才执行。
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _consumeDeepLinkSignal();
    });
  }

  Future<void> _consumeDeepLinkSignal() async {
    if (!mounted || widget.isFullscreen) return;
    final target = scheduleDeepLinkSignal.value;
    if (target == null) return;
    if (target.route == 'exam' &&
        !ref.read(timetableControllerProvider).initialized) return;
    scheduleDeepLinkSignal.value = null;

    final activeAccount = (CacheStorage.activeAccount ?? '').trim();
    if (activeAccount.isEmpty) return;
    final targetHash = (target.accountHash ?? '').trim();
    if (targetHash.isNotEmpty &&
        CacheStorage.accountHash(activeAccount) != targetHash) {
      return;
    }

    DateTime? targetDate;
    final dateIso = (target.dateIso ?? '').trim();
    if (dateIso.isNotEmpty) {
      final parsed = DateTime.tryParse(dateIso);
      if (parsed != null) {
        targetDate = DateTime(parsed.year, parsed.month, parsed.day);
      }
    }

    final controller = ref.read(timetableControllerProvider.notifier);
    final state = ref.read(timetableControllerProvider);
    final weekStart = state.snapshot?.weekStartDate;
    int? week = target.teachingWeek;
    if (target.route == 'exam' && targetDate != null) {
      controller.selectExamDate(targetDate, target.id);
    } else {
      if ((week == null || week <= 0) && targetDate != null && weekStart != null) {
        week = weekNumberForDate(targetDate, weekStart);
      }
      if (week != null && week > 0) controller.selectWeek(week);
    }
    if (targetDate != null) {
      setState(() => _deepLinkSelectedDate = targetDate);
    }

    if (target.route == 'exam' && widget.embedded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Scrollable.ensureVisible(context);
      });
    }
    final id = (target.id ?? '').trim();
    final effectiveWeek =
        (week != null && week > 0) ? week : state.selectedWeek;
    switch (target.route) {
      case 'course':
        if (id.isNotEmpty && state.snapshot != null) {
          for (final c in state.snapshot!.courses) {
            if (c.id == id) {
              await showCourseDetailSheet(
                context,
                c,
                week: effectiveWeek,
                weekStartDate: state.snapshot?.weekStartDate,
              );
              break;
            }
          }
        }
      case 'custom':
        if (id.isNotEmpty) {
          for (final item in state.customItems) {
            if (item.id == id) {
              await _handleCustomTap(item, targetDate: targetDate);
              break;
            }
          }
        }
      case 'activity':
        if (id.isNotEmpty) {
          await _openActivityDetailById(id);
        }
      case 'lecture':
        if (id.isNotEmpty) {
          await _openLectureDetailById(id);
        }
      case 'timetable':
      default:
        break;
    }
  }

  Future<void> _handleCustomTap(
    CustomScheduleItem item, {
    DateTime? targetDate,
  }) async {
    final shouldEdit = await showCustomScheduleDetailSheet(
      context,
      item,
      targetDate: targetDate,
    );
    if (shouldEdit == true && mounted) {
      await _openCustomDialog(item);
    }
  }

  Future<void> _openCustomDialog(
    CustomScheduleItem? existing, {
    DateTime? initialDate,
    TimeOfDay? initialStart,
    TimeOfDay? initialEnd,
  }) async {
    final state = ref.read(timetableControllerProvider);
    final controller = ref.read(timetableControllerProvider.notifier);
    final nowWall = beijingWallClock((widget.clock ?? state.clock)());
    final result = await showCustomScheduleDialog(
      context,
      existing: existing,
      initialDate: initialDate ?? nowWall,
      initialStart: initialStart,
      initialEnd: initialEnd,
    );
    if (result == null) return;
    if (result is CustomScheduleDelete) {
      controller.deleteCustomItem(result.id);
      ToastHost().show('已删除日程');
    } else if (result is CustomScheduleItem) {
      controller.saveCustomItem(result);
      ToastHost().show('已保存日程');
    }
  }

  Future<void> _handleActivityTap(TimetableOverlayItem item) async {
    if (widget.onActivityTap != null) {
      widget.onActivityTap!(item);
      return;
    }
    if (item.kind == 'exam') {
      final start = item.start;
      final startText =
          '${start.year}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')} '
          '${start.hour.toString().padLeft(2, '0')}:${start.minute.toString().padLeft(2, '0')}';
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(item.title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('开始时间：$startText'),
              if (item.location.isNotEmpty) Text('地点：${item.location}'),
              if (item.note.isNotEmpty) Text(item.note),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
      return;
    }
    if (item.kind == 'lecture') {
      final lid = item.id.startsWith('lecture-')
          ? item.id.substring('lecture-'.length)
          : item.id;
      await _openLectureDetailById(lid);
      return;
    }
    await _openActivityDetailById(item.id, overlay: item);
  }

  Future<void> _openActivityDetailById(
    String rawId, {
    TimetableOverlayItem? overlay,
  }) async {
    final aid = rawId.startsWith('activity-')
        ? rawId.substring('activity-'.length)
        : rawId;
    if (aid.isEmpty || !mounted) return;
    final controller = ref.read(activityControllerProvider.notifier);
    final service = ref.read(activityServiceProvider);
    final activities = ref.read(activityControllerProvider).activities;
    SchoolActivity? found;
    for (final a in activities) {
      if (a.aid == aid) {
        found = a;
        break;
      }
    }
    final activity = found ??
        SchoolActivity(
          aid: aid,
          name: overlay?.title ?? '活动详情',
          startTime: overlay?.start,
          endTime: overlay?.end,
          location: overlay?.location ?? '',
          category: overlay?.note ?? '',
        );
    unawaited(controller.selectAndLoad(aid));
    await Navigator.of(context, rootNavigator: isCompactLayout(context)).push(
      MaterialPageRoute<void>(
        builder: (_) => ActivityDetailPage(
          activity: activity,
          controller: controller,
          service: service,
          onOpenOfficial: (id) {
            unawaited(openActivityOfficialPage(id));
          },
        ),
      ),
    );
    if (controller.current.selectedAid == aid) {
      controller.select(null);
    }
  }

  Future<void> _openLectureDetailById(String rawId) async {
    if(!UnifiedAuthService.instance.careerEnabled.value) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('请前往设置-高级内开启')));
      return;
    }
    final lid = rawId.startsWith('lecture-')
        ? rawId.substring('lecture-'.length)
        : rawId;
    if (lid.isEmpty || !mounted) return;
    final controller = ref.read(careerLectureControllerProvider.notifier);
    final records = ref.read(careerLectureControllerProvider).records;
    CareerLecture? found;
    for (final l in records) {
      if (l.id == lid) {
        found = l;
        break;
      }
    }
    if (found == null) return;
    if (controller.service.readToken != null) {
      try {
        await controller.service.verifyAccess();
      } catch (_) {
        if (mounted) ToastHost().show('请连接校园网或校园 VPN，并确认微人大已登录');
        return;
      }
      if (!mounted) return;
    }
    await Navigator.of(context, rootNavigator: isCompactLayout(context)).push(
      MaterialPageRoute<void>(
        builder: (_) => CareerLectureDetailPage(
          lecture: found!,
          controller: controller,
          onOpenOfficial: (id) {
            unawaited(launchCareerLectureOfficial(id));
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(timetableControllerProvider.select((s) => s.initialized), (_, ready) {
      if (ready && scheduleDeepLinkSignal.value?.route == 'exam') {
        _onDeepLinkSignal();
      }
    });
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
    final activeSnap = state.snapshot;
    if (activeSnap != null &&
        FeatureGateService.instance.isEnabled(
          FeatureGateService.flag1120ExamScheduleDisplay,
        )) {
      for (final e in ExamScheduleService.instance.itemsForWeek(
        activeSnap.mondayOfWeek(state.selectedWeek),
        account: state.account,
      )) {
        addOverlay(TimetableOverlayItem(
          id: 'exam-${e.contentSignature}',
          kind: 'exam',
          title: e.courseName,
          // 结束时间不可信：业务数据 end 与 start 相同，布局高度单独由
          // layoutMinutes 提供，不参与真实时间/冲突判断。
          start: e.start,
          end: e.start,
          layoutMinutes: 60,
          hideEndTime: true,
          location: e.location,
          note: e.teacher.isNotEmpty ? '教师：${e.teacher}' : '',
        ));
      }
    }
    mergedOverlays.sort((a, b) => a.start.compareTo(b.start));
    final effectiveOverlays = mergedOverlays;

    void showMessage(String text) {
      ToastHost().show(text);
    }

    Future<void> openCustomDialog([CustomScheduleItem? existing]) =>
        _openCustomDialog(existing);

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

    // 首页宽屏紧凑课表：周末列按策略自动增减。
    final visibleDays = state.snapshot == null
        ? const <int>[1, 2, 3, 4, 5]
        : visibleWeekdaysFor(
            snapshot: state.snapshot!,
            week: state.selectedWeek,
            display: state.weekendDisplay,
            nowWall: nowWall,
            showNonCurrentWeek: state.showNonCurrentWeek,
            overlays: effectiveOverlays
                .where(
                  (o) =>
                      o.kind == 'exam' ||
                      o.isCustom || state.showLectures,
                )
                .toList(growable: false),
          );

    final toolbar = ValueListenableBuilder<int>(
      valueListenable: appPrefsRevisionProvider,
      builder: (context, _, _) => TimetableToolbar(
        state: state,
        compact: widget.daily || (!widget.plainTable && narrow),
        isFullscreen: isFullscreen,
        onSelectSemester: (id) => controller.selectSemester(id),
        onPreviousWeek: controller.previousWeek,
        onNextWeek: controller.nextWeek,
        onToday: () {
          if (_deepLinkSelectedDate != null) setState(() => _deepLinkSelectedDate = null);
          controller.goToday();
        },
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
        onToggleViewMode: widget.daily ? null : () => controller.setViewMode(mode == TimetableViewMode.week ? TimetableViewMode.day : TimetableViewMode.week),
        onSetWeekendDisplay: widget.daily ? null : controller.setWeekendDisplay,
        onToggleNonCurrent: controller.toggleNonCurrentWeek,
        onToggleLectures: controller.toggleLectures,
      ),
    );

    Widget body;
    final snap = state.snapshot;
    final visibleOverlays = effectiveOverlays
        .where(
          (o) =>
              o.kind == 'exam' ||
              o.isCustom || state.showLectures,
        )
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
    } else if (useDay) {
      final dayView = TimetableDayView(
        snapshot: snap,
        week: state.selectedWeek,
        nowWall: nowWall,
        scrollWithParent: widget.scrollWithParent,
        showNonCurrentWeek: state.showNonCurrentWeek,
        todayRequestId: state.todayRequestId,
        overlays: visibleOverlays,
        selectedDate: _deepLinkSelectedDate,
        onCourseTap: (c) => showCourseDetailSheet(context, c, week: state.selectedWeek, weekStartDate: snap.weekStartDate),
        onCustomTap: _handleCustomTap,
        onActivityTap: _handleActivityTap,
        onAddCustom: () => openCustomDialog(),
      );
      body = widget.plainTable
          ? Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: dayView,
            )
          : dayView;
    } else if (widget.plainTable) {
      body = Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: TimetableGrid(
          snapshot: snap,
          week: state.selectedWeek,
          nowWall: nowWall,
          visibleDays: visibleDays,
          density: TimetableDensity.compact,
          showNonCurrentWeek: state.showNonCurrentWeek,
          overlays: visibleOverlays,
          onCourseTap: (c) => showCourseDetailSheet(
            context, c, week: state.selectedWeek, weekStartDate: snap.weekStartDate,
          ),
          onCustomTap: _handleCustomTap,
          onActivityTap: _handleActivityTap,
          onEmptyCellTap: (date, start, end) => _openCustomDialog(
            null,
            initialDate: date,
            initialStart: start,
            initialEnd: end,
          ),
        ),
      );
    } else {
      final Widget rawGrid = TimetableGrid(
        snapshot: snap,
        week: state.selectedWeek,
        nowWall: nowWall,
        visibleDays: visibleDays,
        showNonCurrentWeek: state.showNonCurrentWeek,
        overlays: visibleOverlays,
        selectedDate: _deepLinkSelectedDate,
        onCourseTap: (c) => showCourseDetailSheet(context, c, week: state.selectedWeek, weekStartDate: snap.weekStartDate),
        onCustomTap: _handleCustomTap,
        onActivityTap: _handleActivityTap,
        onEmptyCellTap: (date, start, end) => _openCustomDialog(
          null,
          initialDate: date,
          initialStart: start,
          initialEnd: end,
        ),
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
              color: scheme.surfaceContainerHigh,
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
      color: widget.embedded ? scheme.surface : scheme.surfaceContainerLowest,
      borderRadius: isFullscreen || !widget.embedded
          ? BorderRadius.zero
          : const BorderRadius.all(Radius.circular(embeddedTimetableCardRadius)),
      clipBehavior: Clip.antiAlias,
      child: content,
    );

    if (isFullscreen) {
      return PopScope(
        canPop: true,
        child: Material(color: scheme.surfaceContainerLowest, child: SafeArea(child: decorated)),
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
