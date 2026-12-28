/// 课表节次时间表、周课程占用网格与冲突检测（纯逻辑）。
library;

import 'timetable_models.dart';
import 'timetable_time.dart';

/// 单个学校大节的时间与节次范围（默认值供网格与兜底，真实课程按 djkssj/djjssj 定位）。
class SectionTime {
  final int index;
  final int startMinute;
  final int endMinute;
  final List<int> sectionIndexes;

  const SectionTime({
    required this.index,
    required this.startMinute,
    required this.endMinute,
    required this.sectionIndexes,
  });

  int get durationMinutes => endMinute - startMinute;
  String get startText => _hm(startMinute);
  String get endText => _hm(endMinute);
  String get rangeText => '$startText–$endText';
}

String _hm(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}';
}

// ignore: non_constant_identifier_names
/// 默认学校大节表（可被真实课程起止时间覆盖）。
final List<SectionTime> DEFAULT_SECTION_TIMES = List<SectionTime>.unmodifiable(<SectionTime>[
  const SectionTime(index: 1, startMinute: 8 * 60, endMinute: 8 * 60 + 45, sectionIndexes: [1, 2]),
  const SectionTime(index: 2, startMinute: 9 * 60, endMinute: 9 * 60 + 45, sectionIndexes: [3, 4]),
  const SectionTime(index: 3, startMinute: 10 * 60 + 10, endMinute: 11 * 60 + 55, sectionIndexes: [5, 6]),
  const SectionTime(index: 4, startMinute: 14 * 60, endMinute: 14 * 60 + 45, sectionIndexes: [7, 8]),
  const SectionTime(index: 5, startMinute: 15 * 60 + 10, endMinute: 16 * 60 + 55, sectionIndexes: [9, 10]),
  const SectionTime(index: 6, startMinute: 18 * 60 + 30, endMinute: 20 * 60 + 15, sectionIndexes: [11, 12]),
  const SectionTime(index: 7, startMinute: 20 * 60 + 25, endMinute: 22 * 60 + 10, sectionIndexes: [13, 14]),
  const SectionTime(index: 8, startMinute: 22 * 60 + 20, endMinute: 23 * 60 + 30, sectionIndexes: [15, 16]),
]);

/// 按节次序号（1-based，逐小节）返回对应大节时间。
SectionTime? defaultSectionTime(int sectionIndex) {
  if (sectionIndex <= 0) return null;
  for (final s in DEFAULT_SECTION_TIMES) {
    if (s.sectionIndexes.contains(sectionIndex)) return s;
  }
  return null;
}

/// 网格纵轴（分钟）：默认大节表 + 实际数据扩展。
class TimetableAxis {
  final List<SectionTime> sections;
  final int startMinute;
  final int endMinute;

  const TimetableAxis({
    this.sections = const <SectionTime>[],
    this.startMinute = 480,
    this.endMinute = 1410,
  });

  int get total => endMinute - startMinute;

  double fractionOf(int minute) =>
      ((minute - startMinute) / total).clamp(0.0, 1.0);

  double topForMinutes(double offset) => offset / total;

  double heightForDuration(int minutes) => minutes / total;
}

/// 计算网格轴：如果有真实起止时间，使用它扩展 min/max；无数据时使用默认大节表。
TimetableAxis buildAxis(Iterable<TimetableCourse> courses, {int fallbackStart = 480, int fallbackEnd = 1410}) {
  var lo = fallbackStart;
  var hi = fallbackEnd;
  for (final c in courses) {
    final s = c.startMinutes;
    final e = c.endMinutes;
    if (s < lo) lo = (s ~/ 10) * 10;
    if (e > hi) hi = ((e + 9) ~/ 10) * 10;
  }
  if (hi <= lo) hi = lo + 600;
  return TimetableAxis(sections: DEFAULT_SECTION_TIMES, startMinute: lo, endMinute: hi);
}

/// 某一天的课程列布局结果：同时间重叠的课程并排。
class DayLayoutItem {
  final TimetableCourse course;
  final int column;
  final int columnCount;

  const DayLayoutItem({required this.course, required this.column, required this.columnCount});
}

/// 将某一天的课程按真实起止时间并排分列（冲突并排）。
List<DayLayoutItem> layoutDayCourses(Iterable<TimetableCourse> courses) {
  final list = courses.where((c) => !c.isCancelled).toList()
    ..sort((a, b) {
      final x = a.startMinutes.compareTo(b.startMinutes);
      if (x != 0) return x;
      return b.endMinutes.compareTo(a.endMinutes);
    });
  final result = <DayLayoutItem>[];
  var i = 0;
  while (i < list.length) {
    // 找到同一重叠簇
    var clusterEnd = list[i].endMinutes;
    final cluster = <TimetableCourse>[list[i]];
    var j = i + 1;
    while (j < list.length && list[j].startMinutes < clusterEnd) {
      cluster.add(list[j]);
      if (list[j].endMinutes > clusterEnd) clusterEnd = list[j].endMinutes;
      j++;
    }
    // 简化并排：若簇内存在重叠，所有簇内课程按列分配。
    final columnsEnd = <int>[];
    final colOf = <String, int>{};
    for (final c in cluster) {
      var placed = -1;
      for (var col = 0; col < columnsEnd.length; col++) {
        if (columnsEnd[col] <= c.startMinutes) {
          placed = col;
          columnsEnd[col] = c.endMinutes;
          break;
        }
      }
      if (placed == -1) {
        placed = columnsEnd.length;
        columnsEnd.add(c.endMinutes);
      }
      colOf[c.id] = placed;
    }
    final cols = columnsEnd.length;
    for (final c in cluster) {
      result.add(DayLayoutItem(course: c, column: colOf[c.id] ?? 0, columnCount: cols));
    }
    i = j;
  }
  return result;
}

/// 冲突检测结果。
class ConflictResult {
  final bool? hasConflict;
  final List<String> titles;

  /// 课表或教学周是否已知。false 时 hasConflict 必为 null。
  final bool scheduleKnown;

  const ConflictResult({
    this.hasConflict,
    this.titles = const <String>[],
    this.scheduleKnown = true,
  });

  static const ConflictResult unknown = ConflictResult(
    hasConflict: null,
    titles: <String>[],
    scheduleKnown: false,
  );

  static const ConflictResult free = ConflictResult(hasConflict: false);
}

/// 判断 [start, end) 与课表是否冲突；左闭右开。
/// 课表缺失或无教学周数据返回未知（hasConflict=null），绝不声称无冲突。
ConflictResult conflicts(
  TimetableSnapshot? snapshot,
  DateTime start,
  DateTime end, {
  Set<int>? weeks,
  int commuteMinutes = 0,
}) {
  if (snapshot == null || !end.isAfter(start)) {
    if (snapshot == null) return ConflictResult.unknown;
    return const ConflictResult(hasConflict: false, scheduleKnown: true);
  }
  final ws = snapshot.weekStartDate;
  final weekCount = snapshot.teachingWeekCount;
  if (!snapshot.confirmedEmpty && snapshot.courses.isEmpty) {
    return ConflictResult.unknown;
  }
  if (ws == null || weekCount <= 0) {
    return ConflictResult.unknown;
  }
  // 入参约定为北京时间墙上时钟；若传入本地时区的绝对时刻则先换算。
  final wallStart = start.isUtc ? start : beijingWallClock(start);
  final wallEnd = end.isUtc ? end : beijingWallClock(end);
  final commute = Duration(minutes: commuteMinutes < 0 ? 0 : commuteMinutes);
  final startMin = wallStart.subtract(commute);
  final endMax = wallEnd.add(commute);
  final titles = <String>[];
  var checkedAnyOccurrence = false;
  var unresolved = false;

  for (final c in snapshot.courses) {
    if (c.isCancelled) continue;
    final explicit = c.explicitDate;
    Iterable<int> candidateWeeks;
    if (explicit != null) {
      candidateWeeks = weeks ?? const <int>[-999];
    } else {
      if (c.weeks.isEmpty) {
        unresolved = true;
        continue;
      }
      candidateWeeks = weeks != null ? weeks.where(c.weeks.contains) : c.weeks;
    }
    for (final week in candidateWeeks) {
      if (explicit == null && (week < 1 || week > weekCount)) continue;
      final interval = c.absoluteInterval(week, ws);
      if (interval == null) continue;
      checkedAnyOccurrence = true;
      // 左闭右开：other.end > start && other.start < end
      if (interval.end.isAfter(startMin) && interval.start.isBefore(endMax)) {
        if (!titles.contains(c.kcName)) titles.add(c.kcName);
      }
    }
  }
  if (unresolved && titles.isEmpty) return ConflictResult.unknown;
  if (!checkedAnyOccurrence && !snapshot.confirmedEmpty) {
    // 显式指定 weeks 且无交集 → 明确无冲突；否则有课程但无法展开授课周次 → 未知。
    final allCancelled = snapshot.courses.isNotEmpty && snapshot.courses.every((c) => c.isCancelled);
    if (!allCancelled && weeks == null) {
      return ConflictResult.unknown;
    }
  }
  return ConflictResult(
    hasConflict: titles.isNotEmpty,
    titles: List<String>.unmodifiable(titles),
    scheduleKnown: true,
  );
}

/// 活动冲突检测（便捷封装）。
ConflictResult activityConflict(
  TimetableSnapshot? snapshot,
  DateTime start,
  DateTime end, {
  int commuteMinutes = 0,
}) =>
    conflicts(snapshot, start, end, commuteMinutes: commuteMinutes);

/// 生成可注入活动模块的回调。
ConflictResult Function(DateTime start, DateTime end) timetableConflictChecker(
  TimetableSnapshot? snapshot, {
  int commuteMinutes = 0,
  Set<int>? weeks,
}) {
  return (start, end) => conflicts(snapshot, start, end, weeks: weeks, commuteMinutes: commuteMinutes);
}

/// 快照按周提取课程（含非本周/补停课选项由 UI 控制）。
List<TimetableCourse> coursesForWeek(
  TimetableSnapshot snapshot,
  int week, {
  bool includeNonCurrent = false,
}) {
  final ws = snapshot.weekStartDate;
  final result = <TimetableCourse>[];
  for (final c in snapshot.courses) {
    if (c.explicitDate != null) {
      if (ws != null) {
        final monday = addDays(ws, (week - 1) * 7);
        final d = wallDate(c.explicitDate!);
        if (!d.isBefore(monday) && d.isBefore(addDays(monday, 7))) {
          result.add(c);
        }
      } else if (includeNonCurrent) {
        result.add(c);
      }
      continue;
    }
    if (c.weeks.isEmpty) continue;
    if (snapshot.teachingWeekCount > 0 &&
        (week < 1 || week > snapshot.teachingWeekCount)) continue;
    if (c.weeks.contains(week) || includeNonCurrent) {
      result.add(c);
    }
  }
  return result;
}

/// 判断课程在给定周是否“本周有效”（用于淡化显示）。
bool isCourseInWeek(TimetableCourse c, int week) {
  if (c.explicitDate != null) return true;
  if (c.weeks.isEmpty) return false;
  return c.weeks.contains(week);
}
