/// 课表数据模型：课程、快照、学期、周历与差异。
library;

import 'timetable_time.dart';

/// 学期。
class Semester {
  final String id;
  final String name;

  final bool isCurrent;

  const Semester({required this.id, required this.name, this.isCurrent = false});

  bool get isVacationSemester => name.contains('寒') || name.contains('暑');

  Map<String, dynamic> toJson() => <String, dynamic>{'id': id, 'name': name, if (isCurrent) 'isCurrent': true};

  factory Semester.fromJson(Map<String, dynamic> json) => Semester(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        isCurrent: json['isCurrent'] == true,
      );

  static String _first(Map<dynamic, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
    return '';
  }

  factory Semester.fromRaw(Map<dynamic, dynamic> raw) {
    final id = _first(raw, const ['id', 'jczy013id', 'semesterId', 'code', 'value']);
    final name = _first(raw, const ['name', 'xnxq_name', 'jczy013mc', 'semesterName', 'mc', 'label', 'title']);
    return Semester(
      id: id,
      name: name.isEmpty ? id : name,
      isCurrent: raw['sfdqxqcode']?.toString() == '1',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Semester && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// 课程状态。
enum CourseStatus {
  normal,
  cancelled,
  makeup,
  other;

  static CourseStatus parse(String raw) {
    final t = raw.trim();
    if (t.contains('停')) return CourseStatus.cancelled;
    if (t.contains('补')) return CourseStatus.makeup;
    if (t.isEmpty || t.contains('正常') || t.contains('照常')) {
      return CourseStatus.normal;
    }
    return CourseStatus.other;
  }

  String get id => name;
}

/// 单条授课记录（保留同名课程的多次授课）。
class TimetableCourse {
  /// 稳定唯一键（优先排课记录 id，其次 pkgl004id / 组合键）。
  final String id;

  /// 排课记录 id（findXsdTtkMx 的查询键候选）。
  final String pkgl004id;

  /// 开课归口/教学班 id。
  final String kkgl004id;
  final String kcName;
  final String ktmcName;
  final String teacher;
  final String assistant;

  /// 星期 1..7，未知为 0。
  final int weekday;

  /// 节次列表（如 [1, 2]）。
  final List<int> sections;

  /// 北京时间墙上时钟的实际起止（含日期：第一教学周对应日或显式补课日期）。
  final DateTime startTime;
  final DateTime endTime;
  final DateTime? explicitDate;

  /// 上课周次集合；空集合表示周次未知。
  final Set<int> weeks;

  /// 学校展示的周次文本（pkzc）。
  final String weekText;
  final String campus;
  final String classroom;
  final String statusText;

  /// 是否来自调停课明细。
  final bool fromAdjustment;
  final String note;
  final String credit;
  final String courseType;
  final List<String> attachments;

  /// 原始记录 id（id 字段）。
  final String rawId;

  const TimetableCourse({
    required this.id,
    required this.kcName,
    required this.startTime,
    required this.endTime,
    this.pkgl004id = '',
    this.kkgl004id = '',
    this.ktmcName = '',
    this.teacher = '',
    this.assistant = '',
    this.weekday = 0,
    this.sections = const <int>[],
    this.explicitDate,
    this.weeks = const <int>{},
    this.weekText = '',
    this.campus = '',
    this.classroom = '',
    this.statusText = '',
    this.fromAdjustment = false,
    this.note = '',
    this.credit = '',
    this.courseType = '',
    this.attachments = const <String>[],
    this.rawId = '',
  });

  CourseStatus get status => CourseStatus.parse(statusText);
  bool get isCancelled => status == CourseStatus.cancelled;
  bool get isMakeup => status == CourseStatus.makeup;

  /// 是否属于调停课（停课、补课、其他异常状态或来自调停课明细）。
  bool get isAdjusted => fromAdjustment || status != CourseStatus.normal;

  /// 所属教学班键。
  String get classKey => kkgl004id.isNotEmpty
      ? kkgl004id
      : (ktmcName.isNotEmpty ? ktmcName : id);

  int get startMinutes => startTime.hour * 60 + startTime.minute;
  int get endMinutes => endTime.hour * 60 + endTime.minute;

  String get timeRangeText => '${formatHm(startTime)}–${formatHm(endTime)}';

  /// 在指定周次上的实际授课日期（北京时间墙上日期）。
  DateTime? dateInWeek(int week, DateTime? weekStartDate) {
    final explicit = explicitDate;
    if (explicit != null) return wallDate(explicit);
    if (weekStartDate == null || weekday < 1 || weekday > 7) return null;
    if (week < 1 || !weeks.contains(week)) return null;
    return addDays(weekStartDate, (week - 1) * 7 + (weekday - 1));
  }

  /// 在指定周次上该课的绝对起止（用于取消判定/导出）。
  ({DateTime start, DateTime end})? absoluteInterval(
    int week,
    DateTime? weekStartDate,
  ) {
    final date = dateInWeek(week, weekStartDate);
    if (date == null) return null;
    final s = DateTime.utc(
      date.year,
      date.month,
      date.day,
      startTime.hour,
      startTime.minute,
      startTime.second,
    );
    var e = DateTime.utc(
      date.year,
      date.month,
      date.day,
      endTime.hour,
      endTime.minute,
      endTime.second,
    );
    if (!e.isAfter(s)) e = s.add(Duration(minutes: (endMinutes - startMinutes) > 0 ? (endMinutes - startMinutes) : 45));
    // 返回北京时间墙上时钟（与模型其他时间字段一致）。
    return (start: s, end: e);
  }

  TimetableCourse copyWith({
    String? id,
    String? pkgl004id,
    String? kkgl004id,
    String? kcName,
    String? ktmcName,
    String? teacher,
    String? assistant,
    int? weekday,
    List<int>? sections,
    DateTime? startTime,
    DateTime? endTime,
    DateTime? explicitDate,
    bool clearExplicitDate = false,
    Set<int>? weeks,
    String? weekText,
    String? campus,
    String? classroom,
    String? statusText,
    bool? fromAdjustment,
    String? note,
    String? credit,
    String? courseType,
    List<String>? attachments,
    String? rawId,
  }) {
    return TimetableCourse(
      id: id ?? this.id,
      pkgl004id: pkgl004id ?? this.pkgl004id,
      kkgl004id: kkgl004id ?? this.kkgl004id,
      kcName: kcName ?? this.kcName,
      ktmcName: ktmcName ?? this.ktmcName,
      teacher: teacher ?? this.teacher,
      assistant: assistant ?? this.assistant,
      weekday: weekday ?? this.weekday,
      sections: sections ?? this.sections,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      explicitDate: clearExplicitDate ? null : (explicitDate ?? this.explicitDate),
      weeks: weeks ?? this.weeks,
      weekText: weekText ?? this.weekText,
      campus: campus ?? this.campus,
      classroom: classroom ?? this.classroom,
      statusText: statusText ?? this.statusText,
      fromAdjustment: fromAdjustment ?? this.fromAdjustment,
      note: note ?? this.note,
      credit: credit ?? this.credit,
      courseType: courseType ?? this.courseType,
      attachments: attachments ?? this.attachments,
      rawId: rawId ?? this.rawId,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'pkgl004id': pkgl004id,
        'kkgl004id': kkgl004id,
        'kcName': kcName,
        'ktmcName': ktmcName,
        'teacher': teacher,
        'assistant': assistant,
        'weekday': weekday,
        'sections': sections,
        'startTime': _wallIso(startTime),
        'endTime': _wallIso(endTime),
        'explicitDate': explicitDate == null ? null : _wallIso(explicitDate!),
        'weeks': weeks.toList()..sort(),
        'weekText': weekText,
        'campus': campus,
        'classroom': classroom,
        'statusText': statusText,
        'fromAdjustment': fromAdjustment,
        'note': note,
        'credit': credit,
        'courseType': courseType,
        'attachments': attachments,
        'rawId': rawId,
      };

  factory TimetableCourse.fromJson(Map<String, dynamic> json) {
    return TimetableCourse(
      id: (json['id'] ?? '').toString(),
      pkgl004id: (json['pkgl004id'] ?? '').toString(),
      kkgl004id: (json['kkgl004id'] ?? '').toString(),
      kcName: (json['kcName'] ?? '').toString(),
      ktmcName: (json['ktmcName'] ?? '').toString(),
      teacher: (json['teacher'] ?? '').toString(),
      assistant: (json['assistant'] ?? '').toString(),
      weekday: (json['weekday'] is num) ? (json['weekday'] as num).toInt() : int.tryParse('${json['weekday'] ?? ''}') ?? 0,
      sections: (json['sections'] is List)
          ? (json['sections'] as List).map((e) => e is num ? e.toInt() : int.tryParse(e.toString()) ?? 0).where((e) => e > 0).toList()
          : const <int>[],
      startTime: _parseWallIso(json['startTime']) ?? wallDateTime(1970, 1, 1, 0, 0),
      endTime: _parseWallIso(json['endTime']) ?? wallDateTime(1970, 1, 1, 0, 45),
      explicitDate: _parseWallIso(json['explicitDate']),
      weeks: (json['weeks'] is List)
          ? (json['weeks'] as List).map((e) => e is num ? e.toInt() : int.tryParse(e.toString()) ?? 0).where((e) => e > 0).toSet()
          : const <int>{},
      weekText: (json['weekText'] ?? '').toString(),
      campus: (json['campus'] ?? '').toString(),
      classroom: (json['classroom'] ?? '').toString(),
      statusText: (json['statusText'] ?? '').toString(),
      fromAdjustment: json['fromAdjustment'] == true,
      note: (json['note'] ?? '').toString(),
      credit: (json['credit'] ?? '').toString(),
      courseType: (json['courseType'] ?? '').toString(),
      attachments: (json['attachments'] is List)
          ? (json['attachments'] as List).map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
          : const <String>[],
      rawId: (json['rawId'] ?? '').toString(),
    );
  }

  /// 变更检测用规范化字段（忽略列表顺序与服务器时间字段）。
  Map<String, dynamic> normalized() => <String, dynamic>{
        'kcName': kcName.trim(),
        'ktmcName': ktmcName.trim(),
        'teacher': teacher.trim(),
        'assistant': assistant.trim(),
        'weekday': weekday,
        'sections': (sections.toList()..sort()).join(','),
        'start': '${startTime.hour}:${startTime.minute}',
        'end': '${endTime.hour}:${endTime.minute}',
        'date': explicitDate == null ? '' : formatYmd(explicitDate!),
        'weeks': (weeks.toList()..sort()).join(','),
        'campus': campus.trim(),
        'classroom': classroom.trim(),
        'status': statusText.trim(),
        'fromAdjustment': fromAdjustment,
        'note': note.trim(),
        'credit': credit.trim(),
        'attachments': (attachments.toList()..sort()).join('|'),
      };

  /// 稳定颜色 seed：按课程号/教学班 hash。
  String get colorSeed => kkgl004id.isNotEmpty ? kkgl004id : id;
}

/// 课表快照。
class TimetableSnapshot {
  final String semesterId;
  final String semesterName;
  final List<TimetableCourse> courses;
  final DateTime fetchedAt;

  /// 仅当服务端 errorCode=success 且明确返回空列表时为 true。
  final bool confirmedEmpty;

  /// 第一教学周周一（北京时间墙上日期）。
  final DateTime? weekStartDate;

  /// 教学周数。
  final int teachingWeekCount;

  const TimetableSnapshot({
    required this.semesterId,
    this.semesterName = '',
    this.courses = const <TimetableCourse>[],
    required this.fetchedAt,
    this.confirmedEmpty = false,
    this.weekStartDate,
    int teachingWeekCount = 0,
  }) : teachingWeekCount = teachingWeekCount > 16 ? 16 : teachingWeekCount;

  /// 是否具备判断冲突所需的完整排课信息。
  bool get scheduleKnown {
    final ws = weekStartDate;
    if (!confirmedEmpty && courses.isEmpty) return false;
    if (ws == null || teachingWeekCount <= 0) return false;
    for (final c in courses) {
      if (c.weeks.isEmpty && c.explicitDate == null) return false;
    }
    return true;
  }

  int? currentWeekAt(DateTime wallNow) {
    final ws = weekStartDate;
    if (ws == null || teachingWeekCount <= 0) return null;
    final w = weekNumberForDate(wallNow, ws);
    if (!AcademicWeek(w, teachingWeekCount).active) return null;
    return w;
  }

  /// 第 [week] 周（1-based）在校园日历中的周一日期。
  DateTime? mondayOfWeek(int week) {
    final ws = weekStartDate;
    if (ws == null) return null;
    return addDays(ws, (week - 1) * 7);
  }

  TimetableSnapshot copyWith({
    String? semesterId,
    String? semesterName,
    List<TimetableCourse>? courses,
    DateTime? fetchedAt,
    bool? confirmedEmpty,
    DateTime? weekStartDate,
    int? teachingWeekCount,
  }) {
    return TimetableSnapshot(
      semesterId: semesterId ?? this.semesterId,
      semesterName: semesterName ?? this.semesterName,
      courses: courses ?? this.courses,
      fetchedAt: fetchedAt ?? this.fetchedAt,
      confirmedEmpty: confirmedEmpty ?? this.confirmedEmpty,
      weekStartDate: weekStartDate ?? this.weekStartDate,
      teachingWeekCount: teachingWeekCount ?? this.teachingWeekCount,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'semesterId': semesterId,
        'semesterName': semesterName,
        'courses': courses.map((c) => c.toJson()).toList(),
        'fetchedAt': fetchedAt.toUtc().toIso8601String(),
        'confirmedEmpty': confirmedEmpty,
        'weekStartDate': weekStartDate == null ? null : _wallIso(weekStartDate!),
        'teachingWeekCount': teachingWeekCount,
      };

  factory TimetableSnapshot.fromJson(Map<String, dynamic> json) {
    final courses = <TimetableCourse>[];
    if (json['courses'] is List) {
      for (final raw in json['courses'] as List) {
        if (raw is Map) {
          try {
            courses.add(TimetableCourse.fromJson(Map<String, dynamic>.from(raw)));
          } catch (_) {}
        }
      }
    }
    final fetchedAt = _parseWallIso(json['fetchedAt']) ?? wallDateTime(1970, 1, 1, 0, 0);
    return TimetableSnapshot(
      semesterId: (json['semesterId'] ?? '').toString(),
      semesterName: (json['semesterName'] ?? '').toString(),
      courses: courses,
      fetchedAt: fetchedAt,
      confirmedEmpty: json['confirmedEmpty'] == true,
      weekStartDate: _parseWallIso(json['weekStartDate']),
      teachingWeekCount: (json['teachingWeekCount'] is num)
          ? (json['teachingWeekCount'] as num).toInt()
          : int.tryParse('${json['teachingWeekCount'] ?? ''}') ?? 0,
    );
  }
}

/// 周历。
class WeekCalendar {
  final DateTime? weekStartDate;
  final int teachingWeekCount;
  final Map<int, DateTime> weekMondays;
  final List<WeekCalendarDay> days;

  const WeekCalendar({
    this.weekStartDate,
    this.teachingWeekCount = 0,
    this.weekMondays = const <int, DateTime>{},
    this.days = const <WeekCalendarDay>[],
  });
}

class WeekCalendarDay {
  final int week;
  final int weekday;
  final DateTime date;

  const WeekCalendarDay({
    required this.week,
    required this.weekday,
    required this.date,
  });
}

/// 课表差异。
class TimetableDiff {
  final List<TimetableCourse> newCourses;
  final List<String> removedIds;
  final List<TimetableCourse> timeOrRoomChanged;
  final List<TimetableCourse> adjusted;

  /// 非时间地点字段的轻微变化（课程名、学分、备注等）。
  final List<TimetableCourse> otherChanged;

  const TimetableDiff({
    this.newCourses = const <TimetableCourse>[],
    this.removedIds = const <String>[],
    this.timeOrRoomChanged = const <TimetableCourse>[],
    this.adjusted = const <TimetableCourse>[],
    this.otherChanged = const <TimetableCourse>[],
  });

  bool get all =>
      newCourses.isNotEmpty ||
      removedIds.isNotEmpty ||
      timeOrRoomChanged.isNotEmpty ||
      adjusted.isNotEmpty ||
      otherChanged.isNotEmpty;

  static const TimetableDiff empty = TimetableDiff();
}

/// 规范化的差异计算（纯函数）。
TimetableDiff diffTimetable(
  TimetableSnapshot? previous,
  TimetableSnapshot current, {
  List<String> adjustedIds = const <String>[],
}) {
  if (previous == null) {
    return TimetableDiff(
      newCourses: List<TimetableCourse>.unmodifiable(current.courses),
      adjusted: List<TimetableCourse>.unmodifiable(
        current.courses
            .where((c) => c.isAdjusted || adjustedIds.contains(c.id))
            .toList(),
      ),
    );
  }
  final prevById = <String, TimetableCourse>{
    for (final c in previous.courses) c.id: c,
  };
  final currIds = <String>{for (final c in current.courses) c.id};
  final adjustedSet = adjustedIds.toSet();
  final added = <TimetableCourse>[];
  final changed = <TimetableCourse>[];
  final adjusted = <TimetableCourse>[];
  final other = <TimetableCourse>[];

  const timeOrRoomKeys = <String>[
    'teacher',
    'assistant',
    'weekday',
    'sections',
    'start',
    'end',
    'date',
    'weeks',
    'campus',
    'classroom',
  ];
  const otherKeys = <String>[
    'kcName',
    'ktmcName',
    'status',
    'fromAdjustment',
    'note',
    'credit',
    'attachments',
  ];

  for (final c in current.courses) {
    final old = prevById[c.id];
    if (old == null) {
      added.add(c);
      if (c.isAdjusted || adjustedSet.contains(c.id)) adjusted.add(c);
      continue;
    }
    final oldNorm = old.normalized();
    final newNorm = c.normalized();
    var timeOrRoom = false;
    for (final k in timeOrRoomKeys) {
      if (oldNorm[k] != newNorm[k]) {
        timeOrRoom = true;
        break;
      }
    }
    final statusChanged = oldNorm['status'] != newNorm['status'];
    var otherChanged = false;
    for (final k in otherKeys) {
      if (k == 'status' || k == 'fromAdjustment') continue;
      if (oldNorm[k] != newNorm[k]) {
        otherChanged = true;
        break;
      }
    }
    if (timeOrRoom) changed.add(c);
    final wasAdjusted = old.isAdjusted;
    final nowAdjusted = c.isAdjusted || adjustedSet.contains(c.id);
    // 停课/补课状态变更、首次由正常变为调停、或明确列为调停记录均归类 adjusted。
    if (nowAdjusted && (statusChanged || !wasAdjusted || (adjustedSet.contains(c.id) && oldNorm['status'] != newNorm['status']) || (adjustedSet.contains(c.id) && !wasAdjusted))) {
      adjusted.add(c);
    }
    if (otherChanged && !(nowAdjusted && !wasAdjusted) && !statusChanged) {
      other.add(c);
    }
  }
  final removed = <String>[
    for (final c in previous.courses)
      if (!currIds.contains(c.id)) c.id,
  ];
  return TimetableDiff(
    newCourses: List<TimetableCourse>.unmodifiable(added),
    removedIds: List<String>.unmodifiable(removed),
    timeOrRoomChanged: List<TimetableCourse>.unmodifiable(changed),
    adjusted: List<TimetableCourse>.unmodifiable(adjusted),
    otherChanged: List<TimetableCourse>.unmodifiable(other),
  );
}

/// 墙上时钟序列化：不带 Z，避免被当作绝对时刻再次换算时区。
String _wallIso(DateTime wall) =>
    '${wall.year.toString().padLeft(4, '0')}-${wall.month.toString().padLeft(2, '0')}-${wall.day.toString().padLeft(2, '0')}T${wall.hour.toString().padLeft(2, '0')}:${wall.minute.toString().padLeft(2, '0')}:${wall.second.toString().padLeft(2, '0')}';

DateTime? _parseWallIso(dynamic raw) {
  if (raw == null) return null;
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  // 兼容旧缓存（带 Z 的墙上时钟）：直接截取前 19 位作为墙上时间，不再加时区。
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})').firstMatch(text);
  if (m != null) {
    return DateTime.utc(
      int.parse(m.group(1)!),
      int.parse(m.group(2)!),
      int.parse(m.group(3)!),
      int.parse(m.group(4)!),
      int.parse(m.group(5)!),
      int.parse(m.group(6)!),
    );
  }
  return parseBeijingDateTime(raw);
}

enum AcademicPhase { teaching, exam, vacation, unknown }

class AcademicWeek {
  const AcademicWeek(this.number, this.teachingCount);
  final int number;
  final int teachingCount;

  AcademicPhase get phase {
    if (teachingCount <= 0) return AcademicPhase.unknown;
    if (number < 1) return AcademicPhase.vacation;
    if (number <= teachingCount) return AcademicPhase.teaching;
    if (teachingCount == 16 && number <= 18) return AcademicPhase.exam;
    return AcademicPhase.vacation;
  }

  bool get active => phase == AcademicPhase.teaching || phase == AcademicPhase.exam;

  String label({bool compact = false}) => switch (phase) {
    AcademicPhase.exam => 'K${number - teachingCount}',
    AcademicPhase.vacation => number < 1 ? '假期' :
        'J${number - teachingCount - (teachingCount == 16 ? 2 : 0)}',
    AcademicPhase.unknown => '周次待定',
    AcademicPhase.teaching => compact ? '第$number周' : '第 $number 周',
  };
}
