/// 课表响应解析（字段来自观察样本；未验证字段保持宽容缺省）。
library;

import 'timetable_models.dart';
import 'timetable_schedule.dart';
import 'timetable_time.dart';

/// 从动态 Map 中宽容读取文本字段。
String readText(dynamic value) {
  if (value == null) return '';
  if (value is String) return value.trim();
  if (value is num || value is bool) return value.toString();
  if (value is List) {
    return value.map(readText).where((e) => e.isNotEmpty).join(', ');
  }
  if (value is Map) {
    for (final key in const ['name', 'label', 'value', 'mc', 'id']) {
      final v = readText(value[key]);
      if (v.isNotEmpty) return v;
    }
  }
  return value.toString().trim();
}

String _pick(Map<dynamic, dynamic> map, List<String> keys) {
  for (final k in keys) {
    if (map.containsKey(k)) {
      final v = readText(map[k]);
      if (v.isNotEmpty) return v;
    }
  }
  return '';
}

dynamic _pickRaw(Map<dynamic, dynamic> map, List<String> keys) {
  for (final k in keys) {
    final v = map[k];
    if (v != null && readText(v).isNotEmpty) return v;
  }
  return null;
}

/// 将 "1-16单周" / "1-8,10-16周" / "第1-16周(双)" / "3周" 等解析为周次集合。
Set<int> parseWeeks(dynamic raw) {
  final text = readText(raw);
  if (text.isEmpty) return <int>{};
  final result = <int>{};
  // 兼容 list 形式
  if (raw is List) {
    for (final item in raw) {
      result.addAll(parseWeeks(item));
    }
    return result;
  }
  final compact = text
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll('，', ',')
      .replaceAll('、', ',')
      .replaceAll('；', ',')
      .replaceAll(';', ',')
      .replaceAll('至', '-')
      .replaceAll('~', '-')
      .replaceAll('—', '-')
      .replaceAll('–', '-');
  // 逐段解析单/双周（避免 "1-8单周,10-16双周" 或 "1-8周,9-15单周" 互相覆盖）。
  for (final rawSeg in compact.split(',')) {
    final seg = rawSeg.trim();
    if (seg.isEmpty) continue;
    final oddOnly = seg.contains('单');
    final evenOnly = seg.contains('双');
    final scrubbed = seg
        .replaceAll(RegExp(r'\([^)]*\)'), ' ')
        .replaceAll(RegExp(r'[单双]周'), '')
        .replaceAll('单', '')
        .replaceAll('双', '')
        .replaceAll('周次', '')
        .replaceAll('周', ' ')
        .replaceAll('第', ' ')
        .replaceAll(RegExp(r'[()\[\]{}]'), ' ');
    for (final part in scrubbed.split(RegExp(r'\s+'))) {
      final token = part.trim();
      if (token.isEmpty) continue;
      final range = RegExp(r'^(\d+)\s*[-]\s*(\d+)$').firstMatch(token);
      int? start;
      int? end;
      if (range != null) {
        start = int.tryParse(range.group(1)!);
        end = int.tryParse(range.group(2)!);
      } else {
        final single = RegExp(r'^(\d+)$').firstMatch(token);
        if (single != null) {
          start = int.tryParse(single.group(1)!);
          end = start;
        }
      }
      if (start == null || end == null || start <= 0) continue;
      if (end < start) {
        final t = start;
        start = end;
        end = t;
      }
      for (var w = start; w <= end && w <= 60; w++) {
        if (oddOnly && !evenOnly && w.isEven) continue;
        if (evenOnly && !oddOnly && w.isOdd) continue;
        result.add(w);
      }
    }
  }
  return result;
}

/// 解析节次列表（"1-2节"、"第1,2节"、[1,2]）。
List<int> parseSections(dynamic raw) {
  final result = <int>[];
  if (raw == null) return result;
  if (raw is List) {
    for (final item in raw) {
      final n = item is num ? item.toInt() : int.tryParse(readText(item));
      if (n != null && n > 0 && n < 20 && !result.contains(n)) result.add(n);
    }
    return result..sort();
  }
  final text = readText(raw);
  if (text.isEmpty) return result;
  // 常见："1-2节"、"1,2节"、"0102"、"第01-02节"
  final range = RegExp(r'(\d+)\s*[-~至]\s*(\d+)').firstMatch(text);
  if (range != null) {
    final a = int.parse(range.group(1)!);
    final b = int.parse(range.group(2)!);
    final lo = a < b ? a : b;
    final hi = a < b ? b : a;
    if (lo > 0 && hi < 20) {
      return <int>[for (var i = lo; i <= hi; i++) i];
    }
  }
  for (final m in RegExp(r'\d+').allMatches(text)) {
    final n = int.tryParse(m.group(0)!);
    if (n != null && n > 0 && n < 20 && !result.contains(n)) result.add(n);
  }
  return result..sort();
}

/// 解析教学周历。
WeekCalendar parseWeekCalendar(Map<String, dynamic> response) {
  final data = response['data'];
  final rawList = <dynamic>[
    if (data is Map && data['jxzllist'] is List) ...(data['jxzllist'] as List),
    if (data is List) ...data,
  ];
  final days = <WeekCalendarDay>[];
  final mondayByWeek = <int, DateTime>{};
  var maxWeek = 0;
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final week = int.tryParse(readText(_pickRaw(raw, const ['zc', 'week', 'weekNo']))) ?? 0;
    var weekday = int.tryParse(readText(_pickRaw(raw, const ['xq', 'weekday', 'xqj']))) ?? 0;
    final date = parseBeijingDateTime(_pickRaw(raw, const ['rq', 'date', 'day']));
    if (date == null) continue;
    final d = wallDate(date);
    if (weekday < 1 || weekday > 7) weekday = d.weekday;
    if (weekday < 1 || weekday > 7) weekday = 1;
    days.add(WeekCalendarDay(week: week, weekday: weekday, date: d));
    if (week <= 0) continue;
    if (week > maxWeek) maxWeek = week;
    final monday = addDays(d, -(weekday - 1));
    final existing = mondayByWeek[week];
    if (existing == null || monday.isBefore(existing)) mondayByWeek[week] = monday;
  }
  DateTime? weekStart = mondayByWeek[1];
  if (weekStart == null) {
    for (final m in mondayByWeek.values) {
      if (weekStart == null || m.isBefore(weekStart)) weekStart = m;
    }
  }
  return WeekCalendar(
    weekStartDate: weekStart,
    teachingWeekCount: maxWeek,
    weekMondays: mondayByWeek,
    days: days,
  );
}

/// 解析方案列表。
List<TimetablePlan> parsePlans(Map<String, dynamic> response) {
  final data = response['data'];
  final rawList = <dynamic>[
    if (data is List) ...data,
    if (data is Map && data['items'] is List) ...(data['items'] as List),
    if (data is Map && data['list'] is List) ...(data['list'] as List),
  ];
  final plans = <TimetablePlan>[];
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final id = _pick(raw, const ['id', 'pkgl002id', 'value']);
    if (id.isEmpty) continue;
    List<Map<String, dynamic>> children = const <Map<String, dynamic>>[];
    if (raw['pkgl00201List'] is List) {
      children = (raw['pkgl00201List'] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    plans.add(TimetablePlan(id: id, name: _pick(raw, const ['name', 'pkgl00201', 'mc', 'label']) , children: children));
  }
  return plans;
}

/// 培养方案。
class TimetablePlan {
  final String id;
  final String name;
  final List<Map<String, dynamic>> children;

  const TimetablePlan({required this.id, this.name = '', this.children = const <Map<String, dynamic>>[]});
}

/// 从 searchOneXskbList / findXsdTtkMx 响应中取出条目。
({List<Map<String, dynamic>> items, bool confirmedEmpty}) extractScheduleItems(Map<String, dynamic> response) {
  final data = response['data'];
  if (data is List) {
    final items = data.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    return (items: items, confirmedEmpty: data.isEmpty);
  }
  if (data is Map) {
    for (final key in const ['items', 'list', 'rows', 'records', 'xskbList', 'ttkBcList']) {
      final v = data[key];
      if (v is List) {
        return (
          items: v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList(),
          confirmedEmpty: false,
        );
      }
    }
  }
  return (items: const <Map<String, dynamic>>[], confirmedEmpty: false);
}

/// 解析单条排课记录。
TimetableCourse parseCourse(
  Map<dynamic, dynamic> raw, {
  required DateTime? weekStartDate,
  bool fromAdjustment = false,
}) {
  final map = Map<dynamic, dynamic>.from(raw);
  final kcName = _pick(map, const ['kc_name', 'kcname', 'courseName', 'kcmc']);
  final ktmcName = _pick(map, const ['ktmc_name', 'ktmc', 'className', 'ktmcName']);
  final kkgl = _pick(map, const ['kkgl004id', 'kkgl_id', 'classId']);
  final explicitPkgl = _pick(map, const ['pkgl004id', 'pkgl_id', 'scheduleId', 'pksj_id']);
  final rawId = _pick(map, const ['id', 'pksjid', 'recordId']);
  final pkgl = explicitPkgl.isNotEmpty || fromAdjustment ? explicitPkgl : rawId;
  final teacher = _pick(map, const ['teachernames', 'teacher', 'teacherNames', 'skjs']);
  final assistant = _pick(map, const ['zjls_name', 'zjls', 'assistant']);
  final classroom = _pick(map, const ['js_name', 'jsmc', 'classroom', 'js']);
  final campus = _pick(map, const ['xq_name', 'xqmc', 'campus']);
  final statusName = _pick(map, const ['pkzt_name', 'pkzt', 'status']);
  final note = _pick(map, const ['bz', 'note', 'remark']);
  final credit = _pick(map, const ['xf', 'credit', 'kc_xf']);
  final courseType = _pick(map, const ['kcxz_name', 'kcxz', 'courseType', 'kclb_name']);
  final weekText = _pick(map, const ['pkzc', 'zc', 'weekText']);
  final weekDetail = _pick(map, const ['pkzcmx', 'zc_mx', 'weeks']);
  final weeks = parseWeeks(weekDetail.isNotEmpty ? weekDetail : weekText);
  // pksjmx 的 403,404 表示周四第 03、04 节，xq_name 则是校区。
  final encoded = RegExp(r'(?<![0-9])([1-7])([0-9]{2})(?![0-9])')
      .allMatches(readText(map['pksjmx'])).toList();
  final sections = encoded.isEmpty
      ? parseSections(_pickRaw(map, const ['pksjmx', 'jczy01501ids', 'pksjshow', 'sections', 'jc']))
      : (encoded.map((m) => int.parse(m[2]!)).toSet().toList()..sort());

  DateTime? date = parseBeijingDateTime(_pickRaw(map, const ['rq', 'skrq', 'date', 'sk_date']));
  dynamic startRaw = _pickRaw(map, const ['djkssj', 'kssj', 'startTime', 'start_time']);
  dynamic endRaw = _pickRaw(map, const ['djjssj', 'jssj', 'endTime', 'end_time']);
  final startParsed = parseBeijingDateTime(startRaw);
  final endParsed = parseBeijingDateTime(endRaw);

  var startWall = startParsed ?? startClockOnEpoch();
  var endWall = endParsed ?? startWall.add(const Duration(minutes: 45));
  // 若只给出时刻，规范化到 1970-01-01 墙上时钟。
  if (startParsed == null) {
    final clock = parseClock(startRaw);
    if (clock != null) {
      startWall = wallDateTime(1970, 1, 1, clock.hour, clock.minute);
      final endClock = parseClock(endRaw);
      if (endClock != null) {
        endWall = wallDateTime(1970, 1, 1, endClock.hour, endClock.minute);
      } else {
        endWall = startWall.add(Duration(minutes: _sectionsDuration(sections)));
      }
    }
  } else if (endParsed == null) {
    endWall = startWall.add(Duration(minutes: _sectionsDuration(sections)));
  }
  // 仅时刻/日期基准：若解析出完整日期，则把日期挪到 explicitDate 或按周次重排。
  var weekday = int.tryParse(_pick(map, const ['xqj', 'weekday', 'week', 'xq_num'])) ?? 0;
  DateTime? explicitDate;
  if (startParsed != null && startParsed.year > 1970) {
    // base 课表的绝对时间可能是该周首次上课时间，不固定为单次。
    if (fromAdjustment || date != null) {
      explicitDate = wallDate(date ?? startParsed);
    }
    if (weekday < 1 || weekday > 7) weekday = (date ?? startParsed).weekday;
  } else if (date != null) {
    explicitDate = wallDate(date);
    if (weekday < 1 || weekday > 7) weekday = date.weekday;
  }
  if (weekday < 1 || weekday > 7) {
    final xqText = _pick(map, const ['pksjshow', 'week', 'xq', 'xq_name']);
    weekday = encoded.isNotEmpty ? int.parse(encoded.first[1]!) : _weekdayFromText(xqText) ?? 0;
  }

  DateTime withDate(DateTime clock) {
    final baseDate = explicitDate;
    if (baseDate != null) {
      return wallDateTime(baseDate.year, baseDate.month, baseDate.day, clock.hour, clock.minute, clock.second);
    }
    if (weekStartDate != null && weekday >= 1 && weekday <= 7) {
      final d = addDays(weekStartDate, weekday - 1);
      return wallDateTime(d.year, d.month, d.day, clock.hour, clock.minute, clock.second);
    }
    return clock;
  }

  startWall = withDate(startWall);
  endWall = withDate(endWall);
  if (!endWall.isAfter(startWall)) {
    endWall = startWall.add(Duration(minutes: _sectionsDuration(sections)));
  }

  var id = pkgl.isNotEmpty ? pkgl : rawId;
  if (id.isEmpty) {
    id = '${kkgl.isEmpty ? kcName : kkgl}|${weekday}|${formatHm(startWall)}|${formatHm(endWall)}|${(weeks.toList()..sort()).join('.')}';
  }

  final attachments = _parseAttachments(map['fjname'] ?? map['attachments'] ?? map['fj']);

  return TimetableCourse(
    id: id,
    pkgl004id: pkgl,
    kkgl004id: kkgl,
    kcName: kcName,
    ktmcName: ktmcName,
    teacher: teacher,
    assistant: assistant,
    weekday: weekday,
    sections: sections,
    startTime: startWall,
    endTime: endWall,
    explicitDate: explicitDate,
    weeks: weeks,
    weekText: weekText.isNotEmpty ? weekText : (weekDetail.isNotEmpty ? weekDetail : _weekSetText(weeks)),
    campus: campus,
    classroom: classroom,
    statusText: statusName.isNotEmpty ? statusName : (fromAdjustment ? '调停课' : ''),
    fromAdjustment: fromAdjustment,
    note: note,
    credit: credit,
    courseType: courseType,
    attachments: attachments,
    rawId: rawId,
  );
}

DateTime startClockOnEpoch() => wallDateTime(1970, 1, 1, 8, 0);

int _sectionsDuration(List<int> sections) {
  var total = 0;
  for (final s in sections) {
    final slot = defaultSectionTime(s);
    if (slot != null) {
      total += slot.durationMinutes;
    }
  }
  if (total > 0) return total;
  if (sections.length > 1) return 95;
  return 45;
}

int? _weekdayFromText(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  const names = ['一', '二', '三', '四', '五', '六', '日'];
  for (var i = 0; i < names.length; i++) {
    if (t.contains('周${names[i]}') || t == '星期${names[i]}') return i + 1;
  }
  final m = RegExp(r'[周星期]\s*([1-7])').firstMatch(t);
  if (m != null) return int.parse(m.group(1)!);
  final n = int.tryParse(t);
  if (n != null && n >= 1 && n <= 7) return n;
  return null;
}

String _weekSetText(Set<int> weeks) {
  if (weeks.isEmpty) return '';
  final sorted = weeks.toList()..sort();
  final parts = <String>[];
  var i = 0;
  while (i < sorted.length) {
    var j = i;
    while (j + 1 < sorted.length && sorted[j + 1] == sorted[j] + 1) {
      j++;
    }
    if (j - i >= 2) {
      parts.add('${sorted[i]}-${sorted[j]}');
      i = j + 1;
    } else {
      parts.add('${sorted[i]}');
      i++;
    }
  }
  return '${parts.join(',')}周';
}

List<String> _parseAttachments(dynamic raw) {
  if (raw == null) return const <String>[];
  if (raw is List) {
    final out = <String>[];
    for (final item in raw) {
      out.addAll(_parseAttachments(item));
    }
    return out;
  }
  final text = readText(raw);
  if (text.isEmpty) return const <String>[];
  return text
      .split(RegExp(r'[,，、;；\n]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
}

/// 解析 searchOneXskbList 响应为课程列表。
List<TimetableCourse> parseCourseList(
  List<Map<String, dynamic>> rawItems, {
  required DateTime? weekStartDate,
  bool fromAdjustment = false,
}) {
  final result = <TimetableCourse>[];
  final seen = <String, int>{};
  for (final raw in rawItems) {
    try {
      final course = parseCourse(raw, weekStartDate: weekStartDate, fromAdjustment: fromAdjustment);
      // 同一响应中真正重复的记录（同 id）只保留首条；同名不同 id 必须保留。
      final count = seen[course.id] ?? 0;
      if (count == 0) {
        seen[course.id] = 1;
        result.add(course);
      }
    } catch (_) {
      // 单条脏数据不影响其他课程。
    }
  }
  return result;
}

/// 调停课覆盖基础课表：按授课记录 id / pkgl004id 去重，调停课优先。
List<TimetableCourse> mergeAdjustments(
  List<TimetableCourse> base,
  List<TimetableCourse> adjustments,
) {
  String keyOf(TimetableCourse c) =>
      c.pkgl004id.isNotEmpty ? c.pkgl004id : (c.id.isNotEmpty ? c.id : c.rawId);
  final merged = <String, TimetableCourse>{};
  final order = <String>[];
  for (final c in base) {
    final k = keyOf(c);
    if (merged.containsKey(k)) continue;
    merged[k] = c;
    order.add(k);
  }
  final adjustedKeys = <String>{};
  for (final a in adjustments) {
    final k = keyOf(a);
    if (adjustedKeys.contains(k)) continue; // 同一调停记录不得重复应用
    adjustedKeys.add(k);
    if (!merged.containsKey(k)) order.add(k);
    merged[k] = a.copyWith(fromAdjustment: true);
  }
  return <TimetableCourse>[for (final k in order) merged[k]!];
}

/// 学期列表解析。
List<Semester> parseSemesterList(Map<String, dynamic> response) {
  final data = response['data'];
  final rawList = <dynamic>[
    if (data is List) ...data,
    if (data is Map && data['JwPublicXnxq'] is List) ...(data['JwPublicXnxq'] as List),
    if (data is Map && data['items'] is List) ...(data['items'] as List),
    if (data is Map && data['list'] is List) ...(data['list'] as List),
  ];
  final result = <Semester>[];
  final seen = <String>{};
  for (final raw in rawList) {
    if (raw is! Map) continue;
    final s = Semester.fromRaw(raw);
    if (s.id.isEmpty || seen.contains(s.id)) continue;
    seen.add(s.id);
    if (raw['sfdqxqcode']?.toString() == '1') {
      result.insert(0, s);
    } else {
      result.add(s);
    }
  }
  return result;
}
