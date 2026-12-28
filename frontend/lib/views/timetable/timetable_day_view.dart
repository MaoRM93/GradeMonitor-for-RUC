/// 今日时间轴（移动默认）：按开始时间排序的当天卡片，含叠加讲座与自定义日程。
library;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../backend/service/timetable/timetable_schedule.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../backend/service/timetable/timetable_time.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/meta_separator.dart';
import '../../providers/timetable_provider.dart';
import 'course_detail_sheet.dart';

class TimetableDayView extends StatefulWidget {
  final TimetableSnapshot? snapshot;
  final int week;
  final bool scrollWithParent;
  final DateTime nowWall;
  final bool showNonCurrentWeek;
  final int todayRequestId;
  final List<TimetableOverlayItem> overlays;
  final void Function(TimetableCourse course)? onCourseTap;
  final void Function(CustomScheduleItem item)? onCustomTap;
  final void Function(TimetableOverlayItem item)? onActivityTap;
  final VoidCallback? onAddCustom;
  final VoidCallback? onShowWeek;
  final DateTime? selectedDate;

  const TimetableDayView({
    super.key,
    required this.snapshot,
    required this.week,
    this.scrollWithParent = false,
    required this.nowWall,
    this.showNonCurrentWeek = false,
    this.todayRequestId = 0,
    this.overlays = const <TimetableOverlayItem>[],
    this.onCourseTap,
    this.onCustomTap,
    this.onActivityTap,
    this.onAddCustom,
    this.onShowWeek,
    this.selectedDate,
  });

  @override
  State<TimetableDayView> createState() => _TimetableDayViewState();
}

class _TimetableDayViewState extends State<TimetableDayView> {
  int? _selectedDayIndex;

  int? _dayIndexForDate(DateTime? target) {
    if (target == null) return null;
    final snap = widget.snapshot;
    final ws = snap?.weekStartDate;
    final today = wallDate(widget.nowWall);
    final monday = ws != null
        ? addDays(ws, (widget.week - 1) * 7)
        : addDays(addDays(today, -(today.weekday - 1)), (widget.week - 1) * 7);
    final diff = wallDate(target).difference(monday).inDays;
    if (diff >= 0 && diff < 7) return diff;
    return null;
  }

  @override
  void initState() {
    super.initState();
    _selectedDayIndex = _dayIndexForDate(widget.selectedDate);
  }

  @override
  void didUpdateWidget(covariant TimetableDayView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedDate != oldWidget.selectedDate &&
        widget.selectedDate != null) {
      _selectedDayIndex = _dayIndexForDate(widget.selectedDate);
    } else if (oldWidget.week != widget.week ||
        oldWidget.snapshot?.semesterId != widget.snapshot?.semesterId ||
        oldWidget.todayRequestId != widget.todayRequestId) {
      _selectedDayIndex = _dayIndexForDate(widget.selectedDate);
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

    final courses = coursesForWeek(snap, widget.week,
        includeNonCurrent: widget.showNonCurrentWeek).where((c) =>
        c.explicitDate != null
            ? sameWallDate(wallDate(c.explicitDate!), wallDate(dayDate))
            : c.weekday == dayDate.weekday).toList();

    final dayOverlays = widget.overlays.where((o) {
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      return !dayDate.isBefore(sd) && !dayDate.isAfter(ed);
    }).toList();

    // 按开始时间排序（课程按同一时间段叠放，优先展示正常上课）。
    final slotGroups = <String, List<TimetableCourse>>{};
    for (final c in courses) {
      final key = '${c.startMinutes}-${c.endMinutes}';
      slotGroups.putIfAbsent(key, () => <TimetableCourse>[]).add(c);
    }

    int coursePriority(TimetableCourse c) {
      if (!c.isCancelled && !c.isMakeup) return 0;
      if (!c.isCancelled) return 1;
      return 2;
    }

    final entries = <_DayEntry>[];
    for (final group in slotGroups.values) {
      group.sort((a, b) => coursePriority(a).compareTo(coursePriority(b)));
      final primary = group.first;
      final hidden = group.length > 1 ? group.sublist(1) : const <TimetableCourse>[];
      entries.add(_DayEntry(
        start: primary.startMinutes,
        end: primary.endMinutes,
        course: primary,
        hiddenCourses: hidden,
        inCurrentWeek: primary.explicitDate != null || isCourseInWeek(primary, widget.week),
        isAdjusted: primary.isAdjusted,
      ));
    }
    for (final o in dayOverlays) {
      final layoutEnd = o.layoutEnd;
      entries.add(_DayEntry(
        start: o.start.hour * 60 + o.start.minute,
        end: layoutEnd.day != o.start.day
            ? 24 * 60
            : layoutEnd.hour * 60 + layoutEnd.minute,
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

    const agendaPadding = EdgeInsets.fromLTRB(8, 4, 8, 16);

    Widget entryTile(int index) {
      final entry = entries[index];
      final overlay = entry.overlay;
      // 仅有开始时间的事件（如考试）不把布局占位时长当作真实结束时间。
      final hasOnlyStartTime = overlay != null && overlay.layoutMinutes != null;
      final isNow = !hasOnlyStartTime &&
          isToday &&
          nowMinutes >= entry.start &&
          nowMinutes < entry.end;
      final isPast =
          !hasOnlyStartTime && isToday && nowMinutes >= entry.end;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: overlay != null
            ? (overlay.isCustom
                  ? _CourseCard.custom(
                      overlay: overlay,
                      isNow: isNow,
                      isPast: isPast,
                      onTap: () => widget.onCustomTap?.call(overlay.toCustomItem()),
                    )
                  : _OverlayCard(
                      overlay: overlay,
                      isNow: isNow,
                      isPast: isPast,
                      onTap: widget.onActivityTap != null
                          ? () => widget.onActivityTap!(overlay)
                          : null,
                    ))
            : _CourseCard(
                entry: entry,
                isNow: isNow,
                isPast: isPast,
                onTap: entry.hiddenCourses.isNotEmpty
                    ? () => showCourseDetailSheet(
                          context,
                          entry.course!,
                          week: widget.week,
                          weekStartDate: snap.weekStartDate,
                          hiddenCourses: entry.hiddenCourses,
                        )
                    : () => widget.onCourseTap?.call(entry.course!),
              ),
      );
    }

    final Widget agenda;
    if (entries.isEmpty) {
      agenda = _empty(
        context,
        title: isToday ? '今天似乎没有日程安排' : '当日无课',
        illustrated: true,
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
                          color: i == activeIndex ? scheme.secondaryContainer : null,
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
    bool illustrated = false,
    String? subtitle,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final theme = Theme.of(context);
    if (illustrated) {
      final scheme = theme.colorScheme;
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SvgPicture.asset(
                'assets/empty_schedule.svg',
                width: 64,
                height: 62,
                fit: BoxFit.contain,
                excludeFromSemantics: true,
                colorMapper: theme.brightness == Brightness.dark
                    ? const _DarkScheduleArt()
                    : null,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    )),
                    if (subtitle != null && subtitle.isNotEmpty)
                      Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        )),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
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

class _DarkScheduleArt extends ColorMapper {
  const _DarkScheduleArt();

  @override
  Color substitute(String? id, String elementName, String attributeName, Color color) {
    if (color == const Color(0xFF171717)) return const Color(0xFFECEAF0);
    if (color == const Color(0xFFB4B4B4)) return const Color(0xFFA4A1AD);
    return color;
  }
}

class _DayEntry {
  final int start;
  final int end;
  final TimetableCourse? course;
  final List<TimetableCourse> hiddenCourses;
  final TimetableOverlayItem? overlay;
  final bool inCurrentWeek;
  final bool isAdjusted;
  final bool isCancelledCourse;

  _DayEntry({
    required this.start,
    required this.end,
    this.course,
    this.hiddenCourses = const <TimetableCourse>[],
    this.overlay,
    this.inCurrentWeek = true,
    this.isAdjusted = false,
  }) : isCancelledCourse = course?.isCancelled ?? false;
}

class _CourseCard extends StatelessWidget {
  final String title;
  final DateTime startTime;
  final DateTime endTime;
  final List<int> sections;
  final String meta;
  final String teacher;
  final String status;
  final bool cancelled;
  final bool makeup;
  final int hiddenCount;
  final bool inCurrentWeek;
  final bool isNow;
  final bool isPast;
  final VoidCallback? onTap;

  _CourseCard({
    required _DayEntry entry,
    required this.isNow,
    required this.isPast,
    this.onTap,
  }) : title = entry.course!.kcName.isEmpty ? '未命名课程' : entry.course!.kcName,
       startTime = entry.course!.startTime,
       endTime = entry.course!.endTime,
       sections = entry.course!.sections,
       meta = joinMeta([entry.course!.campus, entry.course!.classroom]),
       teacher = entry.course!.teacher,
       status = entry.course!.statusText,
       cancelled = entry.course!.isCancelled,
       makeup = entry.course!.isMakeup,
       hiddenCount = entry.hiddenCourses.length,
       inCurrentWeek = entry.inCurrentWeek;

  _CourseCard.custom({
    required TimetableOverlayItem overlay,
    required this.isNow,
    required this.isPast,
    this.onTap,
  }) : title = overlay.title.isEmpty ? '未命名日程' : overlay.title,
       startTime = overlay.start,
       endTime = overlay.end,
       sections = const <int>[],
       meta = overlay.location,
       teacher = '',
       status = '',
       cancelled = false,
       makeup = false,
       hiddenCount = 0,
       inCurrentWeek = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final timeRange = '${formatHm(startTime)}-${formatHm(endTime)}';

    return Opacity(
      opacity: inCurrentWeek ? (isPast ? 0.72 : 1.0) : 0.55,
      child: Semantics(
        button: onTap != null,
        label: joinMeta([title, timeRange, meta, status]),
        child: Material(
          color: isNow
              ? scheme.secondaryContainer
              : AppShape.insetFill(scheme),
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: () {
                final compactTime = FeatureGateService.instance.isEnabled(
                  FeatureGateService.flag1117CompactDayCardTime,
                );
                final timeStyle = theme.textTheme.titleSmall?.copyWith(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  height: 1.15,
                  color: isNow ? scheme.primary : scheme.onSurface,
                );
                return Row(
                  crossAxisAlignment: compactTime
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 56,
                      child: compactTime
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Text(formatHm(startTime), style: timeStyle),
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 1),
                                  child: Icon(
                                    Icons.arrow_downward_rounded,
                                    size: 12,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                Text(formatHm(endTime), style: timeStyle),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  formatHm(startTime),
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w500,
                                    color: isNow ? scheme.primary : scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  formatHm(endTime),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                if (sections.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    '第${sections.join('、')}节',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      fontSize: 10.5,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  decoration: cancelled ? TextDecoration.lineThrough : null,
                                ),
                              ),
                            ),
                            if (makeup) _tag(theme, '补', scheme.primary, scheme.onPrimary),
                            if (cancelled) _tag(theme, status.isEmpty ? '停课' : status, scheme.error, scheme.onError),
                            if (!makeup && !cancelled && status.isNotEmpty && status.trim() != '正常' && status.trim() != '上课')
                              _tag(theme, status, scheme.secondaryContainer, scheme.onSecondaryContainer),
                            if (hiddenCount > 0)
                              _tag(theme, '+$hiddenCount', scheme.primaryContainer, scheme.onPrimaryContainer),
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
                        if (teacher.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.person_outline_rounded, size: 13, color: scheme.onSurfaceVariant),
                              const SizedBox(width: 3),
                              Expanded(
                                child: Text(
                                    teacher,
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
        child: Text(text, style: theme.textTheme.labelSmall?.copyWith(color: fg, fontWeight: FontWeight.w500, fontSize: 10.5, height: 1.1)),
      );
}

class _OverlayCard extends StatelessWidget {
  final TimetableOverlayItem overlay;
  final bool isPast;
  final bool isNow;
  final VoidCallback? onTap;

  const _OverlayCard({
    required this.overlay,
    required this.isPast,
    required this.isNow,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = scheme.onSurface;
    return Opacity(
      opacity: isPast ? 0.72 : 1.0,
      child: Material(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 56,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(formatHm(overlay.start), style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w500, color: fg)),
                      if (!overlay.hideEndTime) ...[
                        Icon(Icons.arrow_downward_rounded, size: 12, color: scheme.onSurfaceVariant),
                        Text(formatHm(overlay.end), style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w500, color: fg)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              overlay.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(color: fg, fontWeight: FontWeight.w500),
                            ),
                          ),
                          if (isNow)
                            Container(
                              margin: const EdgeInsets.only(left: 4),
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(5)),
                              child: Text('进行中', style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimary, fontSize: 10)),
                            ),
                        ],
                      ),
                      if (overlay.location.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(Icons.location_on_outlined, size: 14, color: scheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                overlay.location.replaceAll('中关村校区', '村').replaceAll('通州校区', '通').replaceAll('苏州校区', '苏'),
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
            ),
          ),
        ),
      ),
    );
  }
}
