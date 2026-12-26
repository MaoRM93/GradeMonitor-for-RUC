/// 周视图：左侧时间列 + 可见日期列，真实起止时间定位，冲突并排，当前时间线。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/holiday_calendar_service.dart';
import '../../backend/service/timetable/timetable_models.dart';
import '../../backend/service/timetable/timetable_schedule.dart';
import '../../backend/service/timetable/timetable_time.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../providers/timetable_provider.dart';
import 'course_block.dart';
import 'course_detail_sheet.dart';

const double kWeekGridColumnHeaderHeight = 46;
const double kWeekGridTimeColumnWidth = 54;

/// 首页紧凑模式：表头高、时间列宽、空闲时段折叠条高与最小像素密度。
const double kCompactColumnHeaderHeight = 40;
const double kCompactTimeColumnWidth = 44;
const double kCompactFoldHeight = 16;
const double kCompactMinPxPerMinute = 0.6;

/// 周视图密度：整页课表用 regular，首页嵌入用 compact。
enum TimetableDensity { regular, compact }

typedef TimetableCellCallback = void Function(DateTime date, TimeOfDay start, TimeOfDay end);

Widget _cellGesture({
  required BuildContext context,
  required void Function(Offset localPosition) add,
  Widget? child,
}) {
  return GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapUp: isDesktopPlatform ? null : (details) => add(details.localPosition),
    onSecondaryTapUp: !isDesktopPlatform ? null : (details) async {
      final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
      final anchor = overlay.globalToLocal(details.globalPosition);
      final selected = await showMenu<bool>(
        context: context,
        position: RelativeRect.fromRect(anchor & Size.zero, Offset.zero & overlay.size),
        items: const [
          PopupMenuItem(value: true, child: Text('添加日程')),
        ],
      );
      if (selected == true && context.mounted) add(details.localPosition);
    },
    child: child,
  );
}

class TimetableGrid extends StatelessWidget {
  final TimetableSnapshot snapshot;
  final int week;
  final DateTime nowWall;

  /// 是否显示周末；仅在未提供 [visibleDays] 时作为兜底。
  final bool showWeekend;

  /// 可见星期（1..7），由上层按周末策略计算。
  final List<int>? visibleDays;
  final TimetableDensity density;
  final bool showNonCurrentWeek;
  final List<TimetableOverlayItem> overlays;
  final void Function(TimetableCourse course)? onCourseTap;
  final void Function(CustomScheduleItem item)? onCustomTap;
  final void Function(TimetableOverlayItem item)? onActivityTap;
  final TimetableCellCallback? onEmptyCellTap;
  final double? hourHeight;
  final void Function(DateTime date)? onDateTap;
  final DateTime? selectedDate;

  const TimetableGrid({
    super.key,
    required this.snapshot,
    required this.week,
    required this.nowWall,
    this.showWeekend = true,
    this.visibleDays,
    this.density = TimetableDensity.regular,
    this.showNonCurrentWeek = false,
    this.overlays = const <TimetableOverlayItem>[],
    this.onCourseTap,
    this.onCustomTap,
    this.onActivityTap,
    this.onEmptyCellTap,
    this.hourHeight,
    this.onDateTap,
    this.selectedDate,
  });

  bool get _compact => density == TimetableDensity.compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final nowDate = wallDate(nowWall);
    final monday = snapshot.mondayOfWeek(week) ??
        addDays(addDays(nowDate, -(nowDate.weekday - 1)), (week - 1) * 7);
    final weekEnd = addDays(monday, 7);
    final dayNumbers = visibleDays ??
        (showWeekend ? const <int>[1, 2, 3, 4, 5, 6, 7] : const <int>[1, 2, 3, 4, 5]);
    final days = <DateTime>[for (final n in dayNumbers) addDays(monday, n - 1)];

    // 数据周内包含课程（含非本周/调停/周末），用于决定显示与空态提示。
    final weekCourses = <TimetableCourse>[
      ..._coursesInGridWeek(snapshot, monday, week),
      if (showNonCurrentWeek)
        ...snapshot.courses.where((c) =>
            c.explicitDate == null && c.weeks.isNotEmpty && !c.weeks.contains(week)),
    ];
    final weekOverlays = overlays.where((o) {
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      return ed.isAfter(monday.subtract(const Duration(days: 1))) && sd.isBefore(weekEnd);
    }).toList();

    if (_compact) {
      return _buildCompact(context, days: days, weekCourses: weekCourses, weekOverlays: weekOverlays, nowDate: nowDate);
    }
    return _buildRegular(context, days: days, weekCourses: weekCourses, weekOverlays: weekOverlays, nowDate: nowDate, scheme: scheme);
  }

  // ---------------------------------------------------------------- 整页

  Widget _buildRegular(
    BuildContext context, {
    required List<DateTime> days,
    required List<TimetableCourse> weekCourses,
    required List<TimetableOverlayItem> weekOverlays,
    required DateTime nowDate,
    required ColorScheme scheme,
  }) {
    final theme = Theme.of(context);
    final axisCourses = weekCourses.where((c) {
      final inCurrent = isCourseInWeek(c, week);
      if (!inCurrent && !showNonCurrentWeek) return false;
      return true;
    });
    final axis = buildAxis(axisCourses, fallbackStart: 8 * 60, fallbackEnd: 22 * 60 + 30);
    final totalHeight = hourHeight != null
        ? hourHeight! * ((axis.endMinute - axis.startMinute) / 60.0)
        : (axis.endMinute - axis.startMinute).clamp(780, 1500).toDouble();
    final axisHeight = totalHeight < 420 ? 420.0 : totalHeight;
    final pxPerMinute = axisHeight / (axis.endMinute - axis.startMinute);

    final today = nowDate.weekday <= 7 ? nowDate : null;
    final nowMinutes = nowWall.hour * 60 + nowWall.minute;
    final showNowLine = days.any((d) => sameWallDate(d, nowDate));

    final header = _GridHeader(
      days: days,
      today: today,
      selectedDate: selectedDate,
      week: week,
      onDateTap: onDateTap,
    );

    final grid = LayoutBuilder(
      builder: (context, constraints) {
        final gridWidth = constraints.maxWidth - kWeekGridTimeColumnWidth;
        final colWidth = gridWidth / days.length;
        final children = <Widget>[];

        children.add(Positioned.fill(
          child: CustomPaint(
            painter: _GridPainter(
              startMinute: axis.startMinute,
              endMinute: axis.endMinute,
              pxPerMinute: pxPerMinute,
              columns: days.length,
              timeColumnWidth: kWeekGridTimeColumnWidth,
              lineColor: scheme.outlineVariant,
              todayColumn: days.indexWhere((d) => sameWallDate(d, nowDate)),
              todayColor: scheme.primary,
              surface: scheme.surface,
            ),
          ),
        ));

        if (onEmptyCellTap != null) {
          children.add(Positioned.fill(
            left: kWeekGridTimeColumnWidth,
            child: _cellGesture(
              context: context,
              add: (position) {
                final dy = position.dy;
                if (colWidth <= 0) return;
                final colIndex = (position.dx / colWidth)
                    .floor()
                    .clamp(0, days.length - 1);
                final date = days[colIndex];
                final minute = axis.startMinute + (dy / pxPerMinute);
                int startMin;
                int endMin;
                SectionTime? hit;
                for (final section in axis.sections) {
                  if (minute >= section.startMinute && minute < section.endMinute) {
                    hit = section;
                    break;
                  }
                }
                if (hit != null) {
                  startMin = hit.startMinute;
                  endMin = hit.endMinute;
                } else {
                  startMin = (minute ~/ 60) * 60;
                  endMin = (startMin + 60).clamp(0, 24 * 60);
                }
                startMin = startMin.clamp(0, 24 * 60 - 1);
                endMin = endMin.clamp(startMin + 1, 24 * 60);
                onEmptyCellTap!(
                  date,
                  TimeOfDay(hour: startMin ~/ 60, minute: startMin % 60),
                  TimeOfDay(hour: endMin ~/ 60, minute: endMin % 60),
                );
              },
            ),
          ));
        }

        for (final section in axis.sections) {
          if (section.startMinute < axis.startMinute || section.endMinute > axis.endMinute) continue;
          final top = (section.startMinute - axis.startMinute) * pxPerMinute;
          final h = (section.endMinute - section.startMinute) * pxPerMinute;
          if (h < 20) continue;
          children.add(Positioned(
            left: 0,
            top: top,
            width: kWeekGridTimeColumnWidth - 4,
            height: h,
            child: Padding(
              padding: const EdgeInsets.only(left: 4, top: 3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${section.index}',
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w500),
                  ),
                  if (h >= 44)
                    Text(
                      section.startText,
                      style: theme.textTheme.labelSmall?.copyWith(fontSize: 9.5, color: scheme.onSurfaceVariant.withValues(alpha: 0.82), height: 1.15),
                    ),
                  if (h >= 54)
                    Text(
                      section.endText,
                      style: theme.textTheme.labelSmall?.copyWith(fontSize: 9.5, color: scheme.onSurfaceVariant.withValues(alpha: 0.62), height: 1.15),
                    ),
                ],
              ),
            ),
          ));
        }

        for (var i = 0; i < days.length; i++) {
          final date = days[i];
          final dayCourses = _dayCourses(weekCourses, date);
          final cancelledKeys = dayCourses.where((c) => c.isCancelled).map(_recordKey).toSet();
          final visible = dayCourses.where((c) => c.isCancelled || !cancelledKeys.contains(_recordKey(c))).toList();
          final laidOut = layoutDayCourses(visible.where((c) => !c.isCancelled).toList());
          final cancelledList = visible.where((c) => c.isCancelled).toList();

          void placeBlock(TimetableCourse c, int col, int colCount, {required bool inWeek}) {
            final topMinute = c.startMinutes;
            final bottomMinute = c.endMinutes > topMinute ? c.endMinutes : topMinute + 45;
            var top = (topMinute - axis.startMinute) * pxPerMinute;
            var height = (bottomMinute - topMinute) * pxPerMinute;
            if (top < 0) {
              height += top;
              top = 0;
            }
            if (top >= axisHeight) return;
            if (height < 22) height = 22;
            if (top + height > axisHeight) height = axisHeight - top;
            const gap = 2.0;
            final available = colWidth - gap * 2;
            final width = (available / colCount).clamp(24.0, available);
            final left = kWeekGridTimeColumnWidth + i * colWidth + gap + col * width;
            children.add(Positioned(
              left: left,
              top: top + 1,
              width: (width - 1).clamp(20.0, double.infinity),
              height: (height - 2).clamp(20.0, double.infinity),
              child: CourseBlock(
                course: c,
                inCurrentWeek: inWeek,
                radius: 12,
                onTap: () => onCourseTap?.call(c),
              ),
            ));
          }

          for (final item in laidOut) {
            final c = item.course;
            final inWeek = c.explicitDate != null ? true : isCourseInWeek(c, week);
            placeBlock(c, item.column, item.columnCount, inWeek: inWeek);
          }
          var ci = 0;
          for (final c in cancelledList) {
            placeBlock(c, ci % 2, 2, inWeek: isCourseInWeek(c, week));
            ci++;
          }

          final dayOverlays = _dayOverlays(weekOverlays, date);
          var oy = 0;
          for (final o in dayOverlays) {
            final startMin = o.start.hour * 60 + o.start.minute;
            final layoutEnd = o.layoutEnd;
            final endMin = layoutEnd.day != o.start.day
                ? 24 * 60
                : layoutEnd.hour * 60 + layoutEnd.minute;
            final top = ((startMin - axis.startMinute) * pxPerMinute).clamp(0.0, axisHeight - 28);
            final height = ((endMin - startMin).abs() * pxPerMinute).clamp(28.0, 90.0);
            final bg = scheme.secondaryContainer;
            final fg = scheme.onPrimaryContainer;
            final inset = (colWidth * 0.14).clamp(4.0, 20.0) + (oy % 2) * 3.0;
            final overlayW = (colWidth - inset - 4).clamp(24.0, colWidth - 4);
            children.add(Positioned(
              left: kWeekGridTimeColumnWidth + i * colWidth + inset,
              top: top + 2,
              width: overlayW,
              height: height,
              child: Material(
                color: bg,
                borderRadius: BorderRadius.circular(9),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: o.isCustom
                      ? () => onCustomTap?.call(o.toCustomItem())
                      : (onActivityTap != null ? () => onActivityTap!(o) : null),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          o.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(fontSize: 10.5, color: fg, fontWeight: FontWeight.w500),
                        ),
                        if (o.location.isNotEmpty && height >= 42) ...[
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.location_on_outlined, size: 11, color: fg.withValues(alpha: 0.85)),
                              const SizedBox(width: 2),
                              Expanded(
                                child: Text(
                                  o.location.replaceAll('中关村校区', '村').replaceAll('通州校区', '通').replaceAll('苏州校区', '苏'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(fontSize: 10, color: fg.withValues(alpha: 0.85)),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ));
            oy++;
          }
        }

        if (showNowLine && nowMinutes >= axis.startMinute && nowMinutes <= axis.endMinute) {
          final y = (nowMinutes - axis.startMinute) * pxPerMinute;
          final todayIndex = days.indexWhere((d) => sameWallDate(d, nowDate));
          if (todayIndex >= 0) {
            final lineLeft = kWeekGridTimeColumnWidth + todayIndex * colWidth;
            children.add(Positioned(
              left: (lineLeft - 3.5).clamp(kWeekGridTimeColumnWidth - 3.5, double.infinity),
              top: y - 3,
              width: colWidth + 3.5,
              height: 7,
              child: IgnorePointer(
                child: Row(
                  children: [
                    _nowDot(scheme.primary),
                    Expanded(
                      child: Container(
                        height: 1.5,
                        color: scheme.primary.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
              ),
            ));
          }
        }

        if (weekCourses.isEmpty && weekOverlays.isEmpty) {
          children.add(Positioned(
            left: kWeekGridTimeColumnWidth,
            right: 0,
            top: 40,
            child: IgnorePointer(
              child: Center(
                child: Text(
                  snapshot.confirmedEmpty ? '本周无课' : '本周暂无课程',
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ),
          ));
        }

        return SizedBox(
          height: axisHeight,
          child: Stack(children: children),
        );
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(0, 0, 0, 12),
            child: grid,
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- 首页紧凑

  Widget _buildCompact(
    BuildContext context, {
    required List<DateTime> days,
    required List<TimetableCourse> weekCourses,
    required List<TimetableOverlayItem> weekOverlays,
    required DateTime nowDate,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final nowMinutes = nowWall.hour * 60 + nowWall.minute;
    final todayIndex = days.indexWhere((d) => sameWallDate(d, nowDate));

    final layout = _CompactLayout.compute(
      days: days,
      week: week,
      courses: weekCourses,
      overlays: weekOverlays,
      showNonCurrentWeek: showNonCurrentWeek,
    );

    final header = ValueListenableBuilder<int>(
      valueListenable: HolidayCalendarService.instance.revision,
      builder: (_, _, _) => _CompactHeader(days: days, todayIndex: todayIndex),
    );

    if (layout == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          Expanded(
            child: Center(
              child: Text(
                snapshot.confirmedEmpty ? '本周无课' : '本周暂无课程',
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final available = constraints.maxHeight.isFinite && constraints.maxHeight > 0
                  ? constraints.maxHeight
                  : 320.0;
              final pxPerMinute = layout.pxPerMinuteFor(available);
              final axisHeight = layout.heightFor(pxPerMinute);
              final body = SizedBox(
                height: axisHeight,
                child: _CompactCanvas(
                  layout: layout,
                  days: days,
                  week: week,
                  pxPerMinute: pxPerMinute,
                  axisHeight: axisHeight,
                  courses: weekCourses,
                  overlays: weekOverlays,
                  todayIndex: todayIndex,
                  nowMinutes: nowMinutes,
                  showNonCurrentWeek: showNonCurrentWeek,
                  onEmptyCellTap: onEmptyCellTap,
                  onCourseTap: onCourseTap,
                  onCustomTap: onCustomTap,
                  onActivityTap: onActivityTap,
                ),
              );
              if (axisHeight <= available + 0.5) return body;
              return Scrollbar(
                child: SingleChildScrollView(child: body),
              );
            },
          ),
        ),
      ],
    );
  }

  static String _recordKey(TimetableCourse c) =>
      c.pkgl004id.isNotEmpty ? c.pkgl004id : (c.id.isNotEmpty ? c.id : c.rawId);

  /// 某一天的课程：显式日期优先，其次按星期与本周次匹配，并按名称+起止时间去重。
  static List<TimetableCourse> _dayCourses(List<TimetableCourse> courses, DateTime date) {
    final matched = courses.where((c) {
      if (c.explicitDate != null) return sameWallDate(wallDate(c.explicitDate!), date);
      return c.weekday == date.weekday;
    });
    final byKey = <(String, DateTime, DateTime), TimetableCourse>{};
    for (final c in matched) {
      final key = (c.kcName, c.startTime, c.endTime);
      final prev = byKey[key];
      if (prev == null || (prev.classroom.isEmpty && c.classroom.isNotEmpty)) {
        byKey[key] = c;
      }
    }
    return byKey.values.toList();
  }

  static List<TimetableOverlayItem> _dayOverlays(List<TimetableOverlayItem> overlays, DateTime date) {
    final list = overlays.where((o) {
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      return !date.isBefore(sd) && !date.isAfter(ed);
    }).toList();
    list.sort((a, b) => a.start.compareTo(b.start));
    return list;
  }

  /// 网格周内课程：本周有效课程 + 明确调停课（停课/补课）记录。
  static List<TimetableCourse> _coursesInGridWeek(
    TimetableSnapshot snapshot,
    DateTime monday,
    int week,
  ) {
    final out = <TimetableCourse>[];
    final weekEnd = addDays(monday, 7);
    for (final c in snapshot.courses) {
      if (c.explicitDate != null) {
        final d = wallDate(c.explicitDate!);
        if (!d.isBefore(monday) && d.isBefore(weekEnd)) out.add(c);
        continue;
      }
      if (c.weeks.isEmpty || c.weeks.contains(week)) {
        out.add(c);
      }
    }
    return out;
  }
}


class _HolidayBadge extends StatelessWidget {
  final DateTime day;
  const _HolidayBadge(this.day);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final holiday = HolidayCalendarService.instance.primaryEntryForDate(day);
    if (holiday == null || holiday.effectiveBadge.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(left: 2),
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 0.5),
      decoration: BoxDecoration(
        color: holiday.type == HolidayEntryType.holiday
            ? scheme.errorContainer
            : scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        holiday.effectiveBadge,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 8.5,
          height: 1.1,
          fontWeight: FontWeight.w600,
          color: holiday.type == HolidayEntryType.holiday
              ? scheme.onErrorContainer
              : scheme.onTertiaryContainer,
        ),
      ),
    );
  }
}

class _GridHeader extends StatelessWidget {
  final List<DateTime> days;
  final DateTime? today;
  final DateTime? selectedDate;
  final int week;
  final void Function(DateTime date)? onDateTap;

  const _GridHeader({
    required this.days,
    required this.today,
    this.selectedDate,
    required this.week,
    this.onDateTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ValueListenableBuilder<int>(
      valueListenable: HolidayCalendarService.instance.revision,
      builder: (context, _, _) => SizedBox(
        height: kWeekGridColumnHeaderHeight,
        child: Row(
          children: [
            const SizedBox(width: kWeekGridTimeColumnWidth),
            for (final day in days)
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppShape.cornerSmall),
                  onTap: onDateTap == null ? null : () => onDateTap!(day),
                  child: Container(
                    decoration: BoxDecoration(
                      color: selectedDate != null && sameWallDate(day, selectedDate!)
                          ? scheme.secondaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(AppShape.cornerSmall),
                    ),
                    margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 3),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                '周${['一', '二', '三', '四', '五', '六', '日'][day.weekday - 1]}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontSize: 12,
                                  fontWeight: today != null && sameWallDate(day, today!)
                                      ? FontWeight.w500 : FontWeight.w400,
                                  color: today != null && sameWallDate(day, today!)
                                      ? scheme.primary
                                      : scheme.onSurface,
                                ),
                              ),
                            ),
                            _HolidayBadge(day),
                          ],
                        ),
                        Text(
                          '${day.month}月${day.day}日',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            fontWeight: today != null && sameWallDate(day, today!)
                                ? FontWeight.w500
                                : FontWeight.normal,
                            color: today != null && sameWallDate(day, today!)
                                ? scheme.primary.withValues(alpha: 0.9)
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  final int startMinute;
  final int endMinute;
  final double pxPerMinute;
  final int columns;
  final double timeColumnWidth;
  final Color lineColor;
  final int todayColumn;
  final Color todayColor;
  final Color surface;

  const _GridPainter({
    required this.startMinute,
    required this.endMinute,
    required this.pxPerMinute,
    required this.columns,
    required this.timeColumnWidth,
    required this.lineColor,
    required this.todayColumn,
    required this.todayColor,
    required this.surface,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final totalHeight = (endMinute - startMinute) * pxPerMinute;
    final gridWidth = size.width - timeColumnWidth;
    final colWidth = gridWidth / columns;

    final linePaint = Paint()
      ..color = lineColor.withValues(alpha: 0.34)
      ..strokeWidth = 0.6;
    final halfPaint = Paint()
      ..color = lineColor.withValues(alpha: 0.16)
      ..strokeWidth = 0.5;

    for (final section in DEFAULT_SECTION_TIMES) {
      for (final minute in [section.startMinute, section.endMinute]) {
        if (minute < startMinute || minute > endMinute) continue;
        final y = (minute - startMinute) * pxPerMinute;
        canvas.drawLine(Offset(timeColumnWidth, y), Offset(size.width, y), linePaint);
      }
      final mid = (section.startMinute + section.endMinute) ~/ 2;
      if (mid > startMinute && mid < endMinute) {
        final y = (mid - startMinute) * pxPerMinute;
        canvas.drawLine(Offset(timeColumnWidth, y), Offset(size.width, y), halfPaint);
      }
    }
    for (var i = 0; i <= columns; i++) {
      final x = timeColumnWidth + i * colWidth;
      canvas.drawLine(Offset(x, 0), Offset(x, totalHeight), linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) =>
      old.startMinute != startMinute ||
      old.endMinute != endMinute ||
      old.pxPerMinute != pxPerMinute ||
      old.columns != columns ||
      old.todayColumn != todayColumn ||
      old.todayColor != todayColor ||
      old.lineColor != lineColor;
}
Widget _nowDot(Color color) => Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );

/// 紧凑网格的一段：正常时段按分钟映射，折叠时段固定高度。
class _CompactSlot {
  final int startMinute;
  final int endMinute;
  final bool folded;

  const _CompactSlot({
    required this.startMinute,
    required this.endMinute,
    this.folded = false,
  });

  int get minutes => endMinute - startMinute;
}

/// 紧凑网格的纵轴：只覆盖本周实际有课的时间范围，连续 2 小时以上的空档折叠。
class _CompactLayout {
  final List<_CompactSlot> slots;
  final int startMinute;
  final int endMinute;

  const _CompactLayout({
    required this.slots,
    required this.startMinute,
    required this.endMinute,
  });

  int get visibleMinutes {
    var sum = 0;
    for (final s in slots) {
      if (!s.folded) sum += s.minutes;
    }
    return sum;
  }

  int get foldedCount => slots.where((s) => s.folded).length;

  double pxPerMinuteFor(double available) {
    final visible = visibleMinutes <= 0 ? 1 : visibleMinutes;
    final raw = (available - foldedCount * kCompactFoldHeight) / visible;
    return raw < kCompactMinPxPerMinute ? kCompactMinPxPerMinute : raw;
  }

  double heightFor(double pxPerMinute) {
    var height = 0.0;
    for (final s in slots) {
      height += s.folded ? kCompactFoldHeight : s.minutes * pxPerMinute;
    }
    return height;
  }

  static _CompactLayout? compute({
    required List<DateTime> days,
    required int week,
    required List<TimetableCourse> courses,
    required List<TimetableOverlayItem> overlays,
    required bool showNonCurrentWeek,
  }) {
    const fixedSlots = <_CompactSlot>[
      _CompactSlot(startMinute: 480, endMinute: 570, folded: false),
      _CompactSlot(startMinute: 600, endMinute: 690, folded: false),
      _CompactSlot(startMinute: 720, endMinute: 810, folded: false),
      _CompactSlot(startMinute: 840, endMinute: 930, folded: false),
      _CompactSlot(startMinute: 960, endMinute: 1050, folded: false),
      _CompactSlot(startMinute: 1080, endMinute: 1170, folded: false),
      _CompactSlot(startMinute: 1180, endMinute: 1270, folded: false),
    ];
    return const _CompactLayout(
      slots: fixedSlots,
      startMinute: 480,
      endMinute: 1270,
    );
  }
}

/// 紧凑网格画布：分节底色 + 缝隙 + 课块 + 折叠条 + 当前时间线。
class _CompactCanvas extends StatelessWidget {
  final _CompactLayout layout;
  final List<DateTime> days;
  final int week;
  final double pxPerMinute;
  final double axisHeight;
  final List<TimetableCourse> courses;
  final List<TimetableOverlayItem> overlays;
  final int todayIndex;
  final int nowMinutes;
  final bool showNonCurrentWeek;
  final void Function(TimetableCourse course)? onCourseTap;
  final void Function(CustomScheduleItem item)? onCustomTap;
  final void Function(TimetableOverlayItem item)? onActivityTap;

  final TimetableCellCallback? onEmptyCellTap;

  const _CompactCanvas({
    this.onEmptyCellTap,
    required this.layout,
    required this.days,
    required this.week,
    required this.pxPerMinute,
    required this.axisHeight,
    required this.courses,
    required this.overlays,
    required this.todayIndex,
    required this.nowMinutes,
    required this.showNonCurrentWeek,
    this.onCourseTap,
    this.onCustomTap,
    this.onActivityTap,
  });

  double _top(int minute) {
    var top = 0.0;
    for (final slot in layout.slots) {
      if (minute >= slot.endMinute) {
        top += slot.folded ? kCompactFoldHeight : slot.minutes * pxPerMinute;
        continue;
      }
      if (minute <= slot.startMinute) break;
      top += slot.folded
          ? kCompactFoldHeight
          : (minute - slot.startMinute) * pxPerMinute;
      break;
    }
    return top;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final colWidth = (width - kCompactTimeColumnWidth) / days.length;
        final children = <Widget>[];

        const gap = AppShape.gapInner;
        final cellWidth = (colWidth - gap).clamp(0.0, double.infinity);
        double cellLeft(int day) => kCompactTimeColumnWidth + day * colWidth + gap / 2;
        final cellColor = scheme.surfaceContainer;

        // 折叠条：连续 2 小时以上无课时压缩成一条细线。
        var y = 0.0;
        for (final slot in layout.slots) {
          final slotHeight = slot.folded ? kCompactFoldHeight : slot.minutes * pxPerMinute;
          if (slot.folded) {
            children.add(Positioned(
              left: kCompactTimeColumnWidth,
              top: y,
              right: 0,
              height: slotHeight,
              child: IgnorePointer(
                child: Row(
                  children: [
                    Text(
                      formatHm(DateTime.utc(2026, 1, 1, slot.startMinute ~/ 60, slot.startMinute % 60)),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 9.5,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: CustomPaint(
                        painter: _DashedLinePainter(
                          color: scheme.outlineVariant.withValues(alpha: 0.55),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      formatHm(DateTime.utc(2026, 1, 1, slot.endMinute ~/ 60, slot.endMinute % 60)),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 9.5,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.62),
                      ),
                    ),
                  ],
                ),
              ),
            ));
          } else {
            for (var day = 0; day < days.length; day++) {
              final date = days[day];
              final cell = DecoratedBox(
                key: ValueKey('slot-$day-${slot.startMinute}'),
                decoration: BoxDecoration(
                  color: cellColor,
                  borderRadius: BorderRadius.circular(AppShape.cornerSmall),
                ),
              );
              children.add(Positioned(
                left: cellLeft(day),
                top: y + gap / 2,
                width: cellWidth,
                height: slotHeight - gap,
                child: onEmptyCellTap == null ? cell : _cellGesture(
                  context: context,
                  add: (_) => onEmptyCellTap!(
                    date,
                    TimeOfDay(hour: slot.startMinute ~/ 60, minute: slot.startMinute % 60),
                    TimeOfDay(hour: slot.endMinute ~/ 60, minute: slot.endMinute % 60),
                  ),
                  child: cell,
                ),
              ));
            }
          }
          y += slotHeight;
        }

        // 时间列：仅展示每个大节的开始时间，避免起止时间重叠。
        final labels = <int>{
          for (final slot in layout.slots) slot.startMinute,
        };
        for (final minute in labels) {
          if (minute < layout.startMinute || minute > layout.endMinute) continue;
          final top = _top(minute);
          children.add(Positioned(
            left: 0,
            top: (top - 7).clamp(0.0, axisHeight - 14),
            width: kCompactTimeColumnWidth - 4,
            height: 14,
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                formatHm(DateTime.utc(2026, 1, 1, minute ~/ 60, minute % 60)),
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 10,
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ));
        }

        // 课块与叠加日程。
        for (var i = 0; i < days.length; i++) {
          final date = days[i];
          final dayCourses = courses.where((c) {
            if (c.explicitDate != null) return sameWallDate(wallDate(c.explicitDate!), date);
            return c.weekday == date.weekday;
          }).toList();
          final cancelledKeys = dayCourses.where((c) => c.isCancelled).map(TimetableGrid._recordKey).toSet();
          final visible = dayCourses
              .where((c) => c.isCancelled || !cancelledKeys.contains(TimetableGrid._recordKey(c)))
              .toList();
          final slotGroups = <(int, int), List<TimetableCourse>>{};
          for (final c in visible) {
            final endM = c.endMinutes > c.startMinutes ? c.endMinutes : c.startMinutes + 45;
            slotGroups.putIfAbsent((c.startMinutes, endM), () => []).add(c);
          }

          void placeBlock(
            TimetableCourse c, {
            required bool inWeek,
            List<TimetableCourse> hidden = const [],
          }) {
            final topMinute = c.startMinutes;
            final bottomMinute = c.endMinutes > topMinute ? c.endMinutes : topMinute + 45;
            final top = _top(topMinute);
            final height = (_top(bottomMinute) - top).clamp(22.0, axisHeight);
            if (top >= axisHeight) return;
            children.add(Positioned(
              left: cellLeft(i),
              top: top + gap / 2,
              width: cellWidth,
              height: (height - gap).clamp(20.0, double.infinity),
              child: CourseBlock(
                course: c,
                inCurrentWeek: inWeek,
                radius: AppShape.cornerSmall,
                onTap: hidden.isNotEmpty
                    ? () => showCourseDetailSheet(
                          context,
                          c,
                          week: week,
                          hiddenCourses: hidden,
                        )
                    : () => onCourseTap?.call(c),
              ),
            ));
          }

          for (final group in slotGroups.values) {
            group.sort((a, b) {
              int rank(TimetableCourse c) {
                if (!c.isCancelled && !c.isMakeup) return 0;
                if (!c.isCancelled) return 1;
                return 2;
              }
              return rank(a).compareTo(rank(b));
            });
            final primary = group.first;
            final hidden = group.length > 1 ? group.sublist(1) : const <TimetableCourse>[];
            placeBlock(
              primary,
              inWeek: primary.explicitDate != null || isCourseInWeek(primary, week),
              hidden: hidden,
            );
          }

          final dayOverlays = overlays.where((o) {
            final sd = wallDate(o.start);
            final ed = wallDate(o.end);
            return !date.isBefore(sd) && !date.isAfter(ed);
          }).toList()
            ..sort((a, b) => a.start.compareTo(b.start));
          for (final o in dayOverlays) {
            final startMin = o.start.hour * 60 + o.start.minute;
            final layoutEnd = o.layoutEnd;
            final endMin = layoutEnd.day != o.start.day
                ? 24 * 60
                : layoutEnd.hour * 60 + layoutEnd.minute;
            final top = _top(startMin);
            final height = (_top(endMin) - top).clamp(24.0, 90.0);
            final bg = scheme.secondaryContainer;
            final fg = scheme.onPrimaryContainer;
            children.add(Positioned(
              left: cellLeft(i),
              top: top + gap / 2,
              width: cellWidth,
              height: height - gap,
              child: Material(
                color: bg,
                borderRadius: BorderRadius.circular(AppShape.cornerSmall),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: o.isCustom
                      ? () => onCustomTap?.call(o.toCustomItem())
                      : (onActivityTap != null ? () => onActivityTap!(o) : null),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          o.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11,
                            color: fg,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (o.location.isNotEmpty && height >= 42) ...[
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.location_on_outlined, size: 11, color: fg.withValues(alpha: 0.85)),
                              const SizedBox(width: 2),
                              Expanded(
                                child: Text(
                                  o.location.replaceAll('中关村校区', '村').replaceAll('通州校区', '通').replaceAll('苏州校区', '苏'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontSize: 10,
                                    color: fg.withValues(alpha: 0.85),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ));
          }
        }

        // 当前时间线。
        if (todayIndex >= 0 &&
            nowMinutes >= layout.startMinute &&
            nowMinutes <= layout.endMinute) {
          final y = _top(nowMinutes);
          final left = kCompactTimeColumnWidth + todayIndex * colWidth;
          children.add(Positioned(
            left: (left - 3.5).clamp(kCompactTimeColumnWidth - 3.5, double.infinity),
            top: (y - 3).clamp(0.0, axisHeight),
            width: colWidth + 3.5,
            height: 7,
            child: IgnorePointer(
              child: Row(
                children: [
                  _nowDot(scheme.primary),
                  Expanded(
                    child: Container(
                      height: 1.5,
                      color: scheme.primary.withValues(alpha: 0.72),
                    ),
                  ),
                ],
              ),
            ),
          ));
        }

        return Stack(children: children);
      },
    );
  }
}

/// 紧凑表头：星期 + 日期，今天用主色底，列与网格对齐留出 2px 缝隙。
class _CompactHeader extends StatelessWidget {
  final List<DateTime> days;
  final int todayIndex;

  const _CompactHeader({required this.days, required this.todayIndex});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      height: kCompactColumnHeaderHeight,
      child: Row(
        children: [
          const SizedBox(width: kCompactTimeColumnWidth),
          for (var i = 0; i < days.length; i++)
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  right: i == days.length - 1 ? 0 : AppShape.gapInner,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.only(
                      topLeft: i == 0 ? AppShape.largeRadius : AppShape.smallRadius,
                      topRight: i == days.length - 1 ? AppShape.largeRadius : AppShape.smallRadius,
                      bottomLeft: AppShape.smallRadius,
                      bottomRight: AppShape.smallRadius,
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              '周${['一', '二', '三', '四', '五', '六', '日'][days[i].weekday - 1]}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontSize: 12,
                                fontWeight: i == todayIndex ? FontWeight.w500 : FontWeight.w400,
                                color: i == todayIndex ? scheme.primary : scheme.onSurface,
                              ),
                            ),
                          ),
                          _HolidayBadge(days[i]),
                        ],
                      ),
                      Text(
                        '${days[i].month}月${days[i].day}日',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10,
                          fontWeight: i == todayIndex ? FontWeight.w500 : FontWeight.normal,
                          color: i == todayIndex
                              ? scheme.primary.withValues(alpha: 0.9)
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DashedLinePainter extends CustomPainter {
  final Color color;

  const _DashedLinePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    final y = size.height / 2;
    const dash = 4.0;
    const gap = 4.0;
    var x = 0.0;
    while (x < size.width) {
      canvas.drawLine(Offset(x, y), Offset((x + dash).clamp(0, size.width), y), paint);
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant _DashedLinePainter old) => old.color != color;
}
