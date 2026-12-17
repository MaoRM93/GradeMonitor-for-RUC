/// 周视图：左侧节次时间列 + 7 列日期，真实起止时间定位，冲突并排，当前时间线。
library;

import 'package:flutter/material.dart';

import '../../backend/service/timetable/timetable_models.dart';
import '../../backend/service/timetable/timetable_schedule.dart';
import '../../backend/service/timetable/timetable_time.dart';
import '../../backend/storage/timetable_storage.dart';
import '../../core/utils/meta_separator.dart';
import '../../providers/timetable_provider.dart';
import 'course_block.dart';
import 'timetable_palette.dart';

const double kWeekGridColumnHeaderHeight = 46;
const double kWeekGridTimeColumnWidth = 54;

class TimetableGrid extends StatelessWidget {
  final TimetableSnapshot snapshot;
  final int week;
  final DateTime nowWall;
  final bool showWeekend;
  final bool showNonCurrentWeek;
  final List<TimetableOverlayItem> overlays;
  final void Function(TimetableCourse course)? onCourseTap;
  final void Function(CustomScheduleItem item)? onCustomTap;
  final double? hourHeight;
  final void Function(DateTime date)? onDateTap;

  const TimetableGrid({
    super.key,
    required this.snapshot,
    required this.week,
    required this.nowWall,
    this.showWeekend = true,
    this.showNonCurrentWeek = false,
    this.overlays = const <TimetableOverlayItem>[],
    this.onCourseTap,
    this.onCustomTap,
    this.hourHeight,
    this.onDateTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final nowDay = wallDate(nowWall);
    final monday = snapshot.mondayOfWeek(week) ??
        addDays(addDays(nowDay, -(nowDay.weekday - 1)), (week - 1) * 7);
    final allDays = <DateTime>[for (var i = 0; i < 7; i++) addDays(monday, i)];
    final weekEnd = addDays(monday, 7);

    // 数据周内包含课程（含非本周/调停/周末），用于决定显示与空态提示。
    final weekCourses = <TimetableCourse>[
      ..._coursesInGridWeek(snapshot, monday, week),
      if (showNonCurrentWeek)
        ...snapshot.courses.where((c) => c.explicitDate == null && c.weeks.isNotEmpty && !c.weeks.contains(week)),
    ];
    final weekOverlays = overlays.where((o) {
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      return ed.isAfter(monday.subtract(const Duration(days: 1))) && sd.isBefore(weekEnd);
    }).toList();
    final hasWeekendCourse = weekCourses.any((c) => c.weekday == 6 || c.weekday == 7) ||
        weekOverlays.any((o) {
          final sat = allDays[5];
          final sun = allDays[6];
          final sd = wallDate(o.start);
          final ed = wallDate(o.end);
          return (!sat.isBefore(sd) && !sat.isAfter(ed)) ||
              (!sun.isBefore(sd) && !sun.isAfter(ed));
        });
    final showWeekendEffective = showWeekend || hasWeekendCourse;
    final days = showWeekendEffective ? allDays : allDays.sublist(0, 5);

    // 当前周定位需要 weekStartDate；没有日历数据时退化。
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

    // 当前时间线（仅当今天位于该网格周内）。
    final nowDate = wallDate(nowWall);
    final today = nowDate.weekday <= days.length ? nowDate : null;
    final nowMinutes = nowWall.hour * 60 + nowWall.minute;
    final showNowLine = nowDate.isAtSameMomentAs(wallDate(days.first)) || days.any((d) => sameWallDate(d, nowDate));

    final header = _GridHeader(
      days: days,
      today: today,
      week: week,
      onDateTap: onDateTap,
    );

    final grid = LayoutBuilder(
      builder: (context, constraints) {
        final gridWidth = constraints.maxWidth - kWeekGridTimeColumnWidth;
        final colWidth = gridWidth / days.length;
        final children = <Widget>[];
        final bgColor = scheme.surface;

        // 背景与节次横向淡网格线；无阴影。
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
              surface: bgColor,
            ),
          ),
        ));

        // 左侧节次时间列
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
                    style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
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

        // 课程块：按真实开始/结束时间定位，同时间重叠并排。
        for (var i = 0; i < days.length; i++) {
          final date = days[i];
          final weekday = date.weekday;
          final dayCourses = weekCourses.where((c) {
            if (c.explicitDate != null) {
              return sameWallDate(wallDate(c.explicitDate!), date);
            }
            if (c.weekday != weekday) return false;
            final inCurrent = isCourseInWeek(c, week);
            if (!showNonCurrentWeek && !inCurrent) return false;
            if (c.isCancelled) {
              // 停课记录仅在本周（含停课周）显示，否则不显示。
              return c.weeks.contains(week) || c.weeks.isEmpty;
            }
            return true;
          }).toList();

          // 停课记录若与同记录的非停课重复，去掉非停课（调停覆盖优先）。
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
            final gap = 2.0;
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
            final inWeek = isCourseInWeek(c, week);
            placeBlock(c, ci % 2, 2, inWeek: inWeek);
            ci++;
          }

          // 叠加日程（讲座/自定义）：按时间排成半透明小条（不溢出列宽）。
          final dayOverlays = weekOverlays.where((o) {
            final sd = wallDate(o.start);
            final ed = wallDate(o.end);
            return !date.isBefore(sd) && !date.isAfter(ed);
          }).toList()
            ..sort((a, b) => a.start.compareTo(b.start));
          var oy = 0;
          for (final o in dayOverlays.take(4)) {
            final startMin = o.start.hour * 60 + o.start.minute;
            final endMin = o.end.day != o.start.day ? 24 * 60 : o.end.hour * 60 + o.end.minute;
            final top = ((startMin - axis.startMinute) * pxPerMinute).clamp(0.0, axisHeight - 28);
            final height = ((endMin - startMin).abs() * pxPerMinute).clamp(28.0, 90.0);
            final bg = overlayBackground(scheme, custom: o.isCustom);
            final fg = overlayForeground(scheme, custom: o.isCustom);
            final accent = overlayAccent(scheme, custom: o.isCustom);
            final inset = (colWidth * 0.14).clamp(4.0, 20.0) + (oy % 2) * 3.0;
            final overlayW = (colWidth - inset - 4).clamp(24.0, colWidth - 4);
            children.add(Positioned(
              left: kWeekGridTimeColumnWidth + i * colWidth + inset,
              top: top + 2,
              width: overlayW,
              height: height,
              child: Material(
                color: bg.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(9),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: o.isCustom ? () => onCustomTap?.call(o.toCustomItem()) : null,
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(color: accent, width: 3)),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                    child: Row(
                      children: [
                        Icon(o.isCustom ? Icons.event_note_rounded : Icons.campaign_rounded, size: 12, color: fg),
                        const SizedBox(width: 2),
                        Expanded(
                          child: Text(
                            o.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(fontSize: 10.5, color: fg, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ));
            oy++;
          }
        }

        // 当前时间水平线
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

  static String _recordKey(TimetableCourse c) =>
      c.pkgl004id.isNotEmpty ? c.pkgl004id : (c.id.isNotEmpty ? c.id : c.rawId);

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
      } else if (c.isAdjusted && c.weeks.isNotEmpty) {
        // 非本周的调停记录不显示在网格（非本周开关仅影响普通课程淡化）。
      }
    }
    return out;
  }
}

Widget _nowDot(Color color) => Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );

class _GridHeader extends StatelessWidget {
  final List<DateTime> days;
  final DateTime? today;
  final int week;
  final void Function(DateTime date)? onDateTap;

  const _GridHeader({required this.days, required this.today, required this.week, this.onDateTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      height: kWeekGridColumnHeaderHeight,
      child: Row(
        children: [
          const SizedBox(width: kWeekGridTimeColumnWidth),
          for (final day in days)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onDateTap == null ? null : () => onDateTap!(day),
                child: Container(
                  decoration: BoxDecoration(
                    color: today != null && sameWallDate(day, today!)
                        ? scheme.primaryContainer.withValues(alpha: 0.65)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 3),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        joinMeta([['一', '二', '三', '四', '五', '六', '日'][day.weekday - 1], '${day.day}日']),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 11,
                          color: today != null && sameWallDate(day, today!) ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                          fontWeight: today != null && sameWallDate(day, today!) ? FontWeight.w700 : FontWeight.w500,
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

    // 当前日列淡高亮。
    if (todayColumn >= 0 && todayColumn < columns) {
      final rect = Rect.fromLTWH(timeColumnWidth + todayColumn * colWidth, 0, colWidth, totalHeight);
      canvas.drawRect(rect, Paint()..color = todayColor.withValues(alpha: 0.045));
    }

    final linePaint = Paint()
      ..color = lineColor.withValues(alpha: 0.34)
      ..strokeWidth = 0.6;
    final halfPaint = Paint()
      ..color = lineColor.withValues(alpha: 0.16)
      ..strokeWidth = 0.5;

    // 每半小时淡线 + 大节边界（默认节次表起止）。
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
    // 列分隔线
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
