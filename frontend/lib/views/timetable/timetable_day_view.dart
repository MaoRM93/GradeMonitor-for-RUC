/// 今日时间轴（移动默认）：按开始时间排序的当天卡片，含叠加讲座与自定义日程。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../backend/service/timetable/timetable_schedule.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../backend/service/timetable/timetable_time.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/meta_separator.dart';
import '../../providers/timetable_provider.dart';
import 'timetable_palette.dart';

class TimetableDayView extends StatefulWidget {
  final TimetableSnapshot? snapshot;
  final int week;
  final bool scrollWithParent;
  final DateTime nowWall;
  final bool showNonCurrentWeek;
  final bool showCustom;
  final List<TimetableOverlayItem> overlays;
  final void Function(TimetableCourse course)? onCourseTap;
  final void Function(CustomScheduleItem item)? onCustomTap;
  final VoidCallback? onAddCustom;
  final VoidCallback? onShowWeek;

  const TimetableDayView({
    super.key,
    required this.snapshot,
    required this.week,
    this.scrollWithParent = false,
    required this.nowWall,
    this.showNonCurrentWeek = false,
    this.showCustom = true,
    this.overlays = const <TimetableOverlayItem>[],
    this.onCourseTap,
    this.onCustomTap,
    this.onAddCustom,
    this.onShowWeek,
  });

  @override
  State<TimetableDayView> createState() => _TimetableDayViewState();
}

class _TimetableDayViewState extends State<TimetableDayView> {
  int? _selectedDayIndex;

  @override
  void didUpdateWidget(covariant TimetableDayView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.week != widget.week ||
        oldWidget.snapshot?.semesterId != widget.snapshot?.semesterId) {
      _selectedDayIndex = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final today = wallDate(widget.nowWall);
    final snap = widget.snapshot;
    final ws = snap?.weekStartDate;

    DateTime dateOfWeek(int w) {
      if (ws != null) return addDays(ws, (w - 1) * 7);
      final mondayOfToday = addDays(today, -(today.weekday - 1));
      return addDays(mondayOfToday, (w - 1) * 7);
    }

    final monday = dateOfWeek(widget.week);
    final weekDays = <DateTime>[for (var i = 0; i < 7; i++) addDays(monday, i)];
    final todayIndexInWeek = weekDays.indexWhere((d) => sameWallDate(d, today));
    final activeIndex = (_selectedDayIndex ?? (todayIndexInWeek >= 0 ? todayIndexInWeek : 0)).clamp(0, 6);
    final dayDate = weekDays[activeIndex];

    if (snap == null) {
      return _empty(
        context,
        title: '暂无课表',
        actionLabel: widget.onAddCustom == null ? null : '添加日程',
        onAction: widget.onAddCustom,
      );
    }

    final courses = snap.courses.where((c) {
      final d = wallDate(dayDate);
      if (c.explicitDate != null) {
        return sameWallDate(wallDate(c.explicitDate!), d);
      }
      if (c.weekday != d.weekday) return false;
      final inWeek = c.weeks.isEmpty || c.weeks.contains(widget.week);
      if (!widget.showNonCurrentWeek && !inWeek) return false;
      return true;
    }).toList();

    final dayOverlays = widget.overlays.where((o) {
      if (o.isCustom && !widget.showCustom) return false;
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      return !dayDate.isBefore(sd) && !dayDate.isAfter(ed);
    }).toList();

    // 按开始时间排序（课程和日程统一）。
    final entries = <_DayEntry>[];
    for (final c in courses) {
      entries.add(_DayEntry(
        start: c.startMinutes,
        end: c.endMinutes,
        course: c,
        inCurrentWeek: c.explicitDate != null || isCourseInWeek(c, widget.week),
        isAdjusted: c.isAdjusted,
      ));
    }
    for (final o in dayOverlays) {
      entries.add(_DayEntry(
        start: o.start.hour * 60 + o.start.minute,
        end: o.end.day != o.start.day ? 24 * 60 : o.end.hour * 60 + o.end.minute,
        overlay: o,
        inCurrentWeek: true,
      ));
    }
    entries.sort((a, b) => a.start.compareTo(b.start));

    final nowMinutes = widget.nowWall.hour * 60 + widget.nowWall.minute;
    final isToday = sameWallDate(dayDate, today);

    // 明天预告（周日跨周自动切到 week + 1，且排除停课）。
    final tomorrow = addDays(dayDate, 1);
    final tomorrowWeek = dayDate.weekday == 7 ? widget.week + 1 : widget.week;
    final tomorrowCourses = snap.courses.where((c) {
      if (c.isCancelled) return false;
      if (c.explicitDate != null) return sameWallDate(wallDate(c.explicitDate!), tomorrow);
      if (c.weekday != tomorrow.weekday) return false;
      return isCourseInWeek(c, tomorrowWeek);
    }).toList();

    const weekdayLabels = <String>['一', '二', '三', '四', '五', '六', '日'];

    const agendaPadding = EdgeInsets.fromLTRB(16, 4, 16, 16);

    Widget entryTile(int index) {
      final entry = entries[index];
      final isNow = isToday && nowMinutes >= entry.start && nowMinutes < entry.end;
      final isPast = isToday && nowMinutes >= entry.end;
      final overlay = entry.overlay;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: overlay != null
            ? _OverlayCard(
                overlay: overlay,
                isNow: isNow,
                isPast: isPast,
                onTap: overlay.isCustom ? () => widget.onCustomTap?.call(overlay.toCustomItem()) : null,
              )
            : _CourseCard(
                entry: entry,
                isNow: isNow,
                isPast: isPast,
                onTap: () => widget.onCourseTap?.call(entry.course!),
              ),
      );
    }

    final Widget agenda;
    if (entries.isEmpty) {
      agenda = _empty(
        context,
        title: isToday ? '今日无课' : '当日无课',
        subtitle: isToday && tomorrowCourses.isNotEmpty
            ? _tomorrowPreview(tomorrowCourses)
            : null,
      );
    } else if (widget.scrollWithParent) {
      agenda = Padding(
        padding: agendaPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [for (var index = 0; index < entries.length; index++) entryTile(index)],
        ),
      );
    } else {
      agenda = ListView.builder(
        padding: agendaPadding,
        itemCount: entries.length,
        itemBuilder: (context, index) => entryTile(index),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
          child: Row(
            children: [
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Semantics(
                    selected: i == activeIndex,
                    button: true,
                    child: InkWell(
                      key: ValueKey('timetable-weekday-$i'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => setState(() => _selectedDayIndex = i),
                      child: Ink(
                        decoration: BoxDecoration(
                          color: i == activeIndex ? scheme.primaryContainer : null,
                          borderRadius: BorderRadius.circular(10),
                          border: sameWallDate(weekDays[i], today) && i != activeIndex
                              ? Border.all(color: scheme.primary)
                              : null,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Column(
                            children: [
                              Text('周${weekdayLabels[i]}', style: theme.textTheme.labelSmall),
                              Text('${weekDays[i].day}', style: theme.textTheme.labelMedium),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        if (widget.scrollWithParent) agenda else Expanded(child: agenda),
      ],
    );
  }

  static String _tomorrowPreview(List<TimetableCourse> courses) {
    final sorted = [...courses]..sort((a, b) => a.startMinutes.compareTo(b.startMinutes));
    final first = sorted.first;
    final name = first.kcName.isEmpty ? '未命名课程' : first.kcName;
    return '明日 ${formatHm(first.startTime)}  $name';
  }

  Widget _empty(
    BuildContext context, {
    required String title,
    String? subtitle,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
            ],
          ],
        ),
      ),
    );
  }
}

class _DayEntry {
  final int start;
  final int end;
  final TimetableCourse? course;
  final TimetableOverlayItem? overlay;
  final bool inCurrentWeek;
  final bool isAdjusted;
  final bool isCancelledCourse;

  _DayEntry({
    required this.start,
    required this.end,
    this.course,
    this.overlay,
    this.inCurrentWeek = true,
    this.isAdjusted = false,
  }) : isCancelledCourse = course?.isCancelled ?? false;
}

class _CourseCard extends StatelessWidget {
  final _DayEntry entry;
  final bool isNow;
  final bool isPast;
  final VoidCallback? onTap;

  const _CourseCard({required this.entry, required this.isNow, required this.isPast, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final c = entry.course!;
    final cancelled = c.isCancelled;
    final makeup = c.isMakeup;
    final meta = joinMeta([c.campus, c.classroom]);
    final status = c.statusText;

    return Opacity(
      opacity: entry.inCurrentWeek ? (isPast ? 0.72 : 1.0) : 0.55,
      child: Semantics(
        button: onTap != null,
        label: joinMeta([c.kcName, c.timeRangeText, c.classroom, status]),
        child: Material(
          color: isNow
              ? scheme.primaryContainer.withValues(alpha: 0.72)
              : AppShape.insetFill(scheme),
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: () {
                final compactTime = FeatureGateService.instance.isEnabled(
                  FeatureGateService.flag1117CompactDayCardTime,
                );
                final timeStyle = theme.textTheme.titleSmall?.copyWith(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  height: 1.15,
                  color: isNow ? scheme.primary : scheme.onSurface,
                );
                return Row(
                  crossAxisAlignment: compactTime
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 54,
                      child: compactTime
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Text(formatHm(c.startTime), style: timeStyle),
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 1),
                                  child: Icon(
                                    Icons.arrow_downward_rounded,
                                    size: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                Text(formatHm(c.endTime), style: timeStyle),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  formatHm(c.startTime),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    color: isNow ? scheme.primary : scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  formatHm(c.endTime),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                if (c.sections.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    '第${c.sections.join('、')}节',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      fontSize: 10.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                c.kcName.isEmpty ? '未命名课程' : c.kcName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  decoration: cancelled ? TextDecoration.lineThrough : null,
                                ),
                              ),
                            ),
                            if (makeup) _tag(theme, '补', scheme.primary, scheme.onPrimary),
                            if (cancelled) _tag(theme, status.isEmpty ? '停课' : status, scheme.error, scheme.onError),
                            if (!makeup && !cancelled && status.isNotEmpty && status.trim() != '正常' && status.trim() != '上课')
                              _tag(theme, status, scheme.secondaryContainer, scheme.onSecondaryContainer),
                          ],
                        ),
                        if (meta.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Icon(Icons.location_on_outlined, size: 13, color: scheme.onSurfaceVariant),
                              const SizedBox(width: 3),
                              Expanded(
                                child: Text(
                                  meta,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (c.teacher.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.person_outline_rounded, size: 13, color: scheme.onSurfaceVariant),
                              const SizedBox(width: 3),
                              Expanded(
                                child: Text(
                                    c.teacher,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                  ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                );
              }(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(ThemeData theme, String text, Color bg, Color fg) => Container(
        margin: const EdgeInsets.only(left: 4),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
        child: Text(text, style: theme.textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w700, fontSize: 10.5, height: 1.1)),
      );
}

class _OverlayCard extends StatelessWidget {
  final TimetableOverlayItem overlay;
  final bool isPast;
  final bool isNow;
  final VoidCallback? onTap;

  const _OverlayCard({required this.overlay, required this.isPast, required this.isNow, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final custom = overlay.isCustom;
    final bg = overlayBackground(scheme, custom: custom);
    final fg = overlayForeground(scheme, custom: custom);
    final accent = overlayAccent(scheme, custom: custom);
    return Opacity(
      opacity: isPast ? 0.72 : 1.0,
      child: Material(
        color: bg.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border(left: BorderSide(color: accent, width: 3)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(custom ? Icons.event_note_rounded : Icons.campaign_rounded, size: 18, color: fg),
                const SizedBox(width: 8),
                SizedBox(
                  width: 62,
                  child: Text(
                    joinMeta(['${formatHm(overlay.start)}', '–${formatHm(overlay.end)}']),
                    style: theme.textTheme.labelSmall?.copyWith(color: fg.withValues(alpha: 0.85)),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              overlay.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(color: fg, fontWeight: FontWeight.w700),
                            ),
                          ),
                          if (isNow)
                            Container(
                              margin: const EdgeInsets.only(left: 4),
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(5)),
                              child: Text('进行中', style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimary, fontSize: 10)),
                            ),
                        ],
                      ),
                      if (overlay.location.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(overlay.location, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: fg.withValues(alpha: 0.85))),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
