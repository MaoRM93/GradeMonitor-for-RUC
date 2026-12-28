/// 统一日程模型与聚合引擎：将教务课表、已报名活动、已加入职业讲座与自定义日程
/// 规范化为统一的北京时间墙上时钟与 UTC 毫秒时间戳条目，并支持去重与桌面组件快照序列化。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/theme/app_theme.dart';
import '../activities/activity_models.dart';
import '../career_lectures/career_lecture_models.dart';
import '../timetable/timetable_models.dart';
import '../timetable/timetable_time.dart';
import '../../storage/timetable_storage.dart';

/// 统一日程条目类型。
enum ScheduleItemKind {
  course,
  lecture,
  custom,
  activity;

  static ScheduleItemKind parse(String raw) {
    for (final value in ScheduleItemKind.values) {
      if (value.name == raw) return value;
    }
    return ScheduleItemKind.custom;
  }
}

/// 统一日程条目（所有时间均包含北京时间墙上字段与真实 UTC 毫秒时间戳）。
class UnifiedScheduleItem {
  final String id;
  final String sourceId;
  final String source;
  final ScheduleItemKind kind;
  final String title;
  final String location;
  final String teacher;
  final String note;
  final String dateIso;
  final int? teachingWeek;
  final int weekday;
  final String startTimeText;
  final String endTimeText;
  final int startUtcMs;
  final int endUtcMs;
  final bool isAllDay;
  final bool isCrossMidnight;
  final bool isAdjusted;
  final bool isMakeup;
  final String colorSeed;

  const UnifiedScheduleItem({
    required this.id,
    required this.sourceId,
    required this.source,
    required this.kind,
    required this.title,
    this.location = '',
    this.teacher = '',
    this.note = '',
    required this.dateIso,
    required this.teachingWeek,
    required this.weekday,
    required this.startTimeText,
    required this.endTimeText,
    required this.startUtcMs,
    required this.endUtcMs,
    this.isAllDay = false,
    this.isCrossMidnight = false,
    this.isAdjusted = false,
    this.isMakeup = false,
    this.colorSeed = '',
  });

  /// 稳定去重键：仅按来源 + 来源稳定 ID + 实际起止时间去重，绝不按标题去重。
  String get dedupKey => '$source|$sourceId|$startUtcMs|$endUtcMs';

  DateTime get startUtc =>
      DateTime.fromMillisecondsSinceEpoch(startUtcMs, isUtc: true);

  DateTime get endUtc =>
      DateTime.fromMillisecondsSinceEpoch(endUtcMs, isUtc: true);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'sourceId': sourceId,
        'source': source,
        'kind': kind.name,
        'title': title,
        'location': location,
        'teacher': teacher,
        'note': note,
        'dateIso': dateIso,
        'teachingWeek': teachingWeek,
        'weekday': weekday,
        'startTimeText': startTimeText,
        'endTimeText': endTimeText,
        'startUtcMs': startUtcMs,
        'endUtcMs': endUtcMs,
        'isAllDay': isAllDay,
        'isCrossMidnight': isCrossMidnight,
        'isAdjusted': isAdjusted,
        'isMakeup': isMakeup,
        'colorSeed': colorSeed,
      };

  factory UnifiedScheduleItem.fromJson(Map<String, dynamic> json) {
    final rawWeek = json['teachingWeek'];
    final parsedWeek = rawWeek is num
        ? rawWeek.toInt()
        : int.tryParse(rawWeek?.toString() ?? '');
    return UnifiedScheduleItem(
      id: (json['id'] ?? '').toString(),
      sourceId: (json['sourceId'] ?? '').toString(),
      source: (json['source'] ?? 'custom').toString(),
      kind: ScheduleItemKind.parse((json['kind'] ?? 'custom').toString()),
      title: (json['title'] ?? '').toString(),
      location: (json['location'] ?? '').toString(),
      teacher: (json['teacher'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      dateIso: (json['dateIso'] ?? '').toString(),
      teachingWeek: (parsedWeek != null && parsedWeek >= 1) ? parsedWeek : null,
      weekday: (json['weekday'] is num)
          ? (json['weekday'] as num).toInt()
          : int.tryParse('${json['weekday'] ?? ''}') ?? 1,
      startTimeText: (json['startTimeText'] ?? '').toString(),
      endTimeText: (json['endTimeText'] ?? '').toString(),
      startUtcMs: (json['startUtcMs'] is num)
          ? (json['startUtcMs'] as num).toInt()
          : int.tryParse('${json['startUtcMs'] ?? ''}') ?? 0,
      endUtcMs: (json['endUtcMs'] is num)
          ? (json['endUtcMs'] as num).toInt()
          : int.tryParse('${json['endUtcMs'] ?? ''}') ?? 0,
      isAllDay: json['isAllDay'] == true,
      isCrossMidnight: json['isCrossMidnight'] == true,
      isAdjusted: json['isAdjusted'] == true,
      isMakeup: json['isMakeup'] == true,
      colorSeed: (json['colorSeed'] ?? '').toString(),
    );
  }
}

/// 桌面组件主题快照配置（仅包含公开颜色数值，不含敏感信息）。
class WidgetThemeConfig {
  final String mode;
  final String preset;
  final int lightPrimaryArgb;
  final int lightSurfaceArgb;
  final int lightOnSurfaceArgb;
  final int lightOnSurfaceVariantArgb;
  final int darkPrimaryArgb;
  final int darkSurfaceArgb;
  final int darkOnSurfaceArgb;
  final int darkOnSurfaceVariantArgb;

  const WidgetThemeConfig({
    required this.mode,
    required this.preset,
    required this.lightPrimaryArgb,
    required this.lightSurfaceArgb,
    required this.lightOnSurfaceArgb,
    required this.lightOnSurfaceVariantArgb,
    required this.darkPrimaryArgb,
    required this.darkSurfaceArgb,
    required this.darkOnSurfaceArgb,
    required this.darkOnSurfaceVariantArgb,
  });

  factory WidgetThemeConfig.fromAppTheme({
    ThemePreset? preset,
    String mode = 'system',
  }) {
    final resolvedPreset = preset ?? AppTheme.defaultPreset;
    final lightScheme = AppTheme.lightThemeFor(resolvedPreset).colorScheme;
    final darkScheme = AppTheme.darkThemeFor(resolvedPreset).colorScheme;
    return WidgetThemeConfig(
      mode: (mode == 'light' || mode == 'dark') ? mode : 'system',
      preset: resolvedPreset.id,
      lightPrimaryArgb: lightScheme.primary.toARGB32(),
      lightSurfaceArgb: lightScheme.surface.toARGB32(),
      lightOnSurfaceArgb: lightScheme.onSurface.toARGB32(),
      lightOnSurfaceVariantArgb: lightScheme.onSurfaceVariant.toARGB32(),
      darkPrimaryArgb: darkScheme.primary.toARGB32(),
      darkSurfaceArgb: darkScheme.surface.toARGB32(),
      darkOnSurfaceArgb: darkScheme.onSurface.toARGB32(),
      darkOnSurfaceVariantArgb: darkScheme.onSurfaceVariant.toARGB32(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode,
        'preset': preset,
        'lightPrimaryArgb': lightPrimaryArgb,
        'lightSurfaceArgb': lightSurfaceArgb,
        'lightOnSurfaceArgb': lightOnSurfaceArgb,
        'lightOnSurfaceVariantArgb': lightOnSurfaceVariantArgb,
        'darkPrimaryArgb': darkPrimaryArgb,
        'darkSurfaceArgb': darkSurfaceArgb,
        'darkOnSurfaceArgb': darkOnSurfaceArgb,
        'darkOnSurfaceVariantArgb': darkOnSurfaceVariantArgb,
      };

  factory WidgetThemeConfig.fromJson(Map<String, dynamic> json) {
    int readInt(String key, int fallback) {
      final v = json[key];
      if (v is num) return v.toInt();
      return int.tryParse(v?.toString() ?? '') ?? fallback;
    }

    final fallback = WidgetThemeConfig.fromAppTheme();
    return WidgetThemeConfig(
      mode: (json['mode'] ?? fallback.mode).toString(),
      preset: (json['preset'] ?? fallback.preset).toString(),
      lightPrimaryArgb: readInt('lightPrimaryArgb', fallback.lightPrimaryArgb),
      lightSurfaceArgb: readInt('lightSurfaceArgb', fallback.lightSurfaceArgb),
      lightOnSurfaceArgb:
          readInt('lightOnSurfaceArgb', fallback.lightOnSurfaceArgb),
      lightOnSurfaceVariantArgb: readInt(
        'lightOnSurfaceVariantArgb',
        fallback.lightOnSurfaceVariantArgb,
      ),
      darkPrimaryArgb: readInt('darkPrimaryArgb', fallback.darkPrimaryArgb),
      darkSurfaceArgb: readInt('darkSurfaceArgb', fallback.darkSurfaceArgb),
      darkOnSurfaceArgb:
          readInt('darkOnSurfaceArgb', fallback.darkOnSurfaceArgb),
      darkOnSurfaceVariantArgb: readInt(
        'darkOnSurfaceVariantArgb',
        fallback.darkOnSurfaceVariantArgb,
      ),
    );
  }
}

/// 桌面组件离线快照（严禁包含密码、cookie、令牌、成绩或转发密钥）。
class ScheduleWidgetSnapshot {
  static const int currentSchemaVersion = 1;
  static const Set<String> validStatuses = <String>{
    'logged_out',
    'unsynced',
    'ready',
    'error',
  };

  final int schemaVersion;
  final int updatedAtUtcMs;
  final String accountHash;
  final String semesterId;
  final String? weekStartDateIso;
  final int teachingWeekCount;
  final String status;
  final WidgetThemeConfig theme;
  final List<UnifiedScheduleItem> items;

  const ScheduleWidgetSnapshot({
    this.schemaVersion = currentSchemaVersion,
    required this.updatedAtUtcMs,
    required this.accountHash,
    this.semesterId = '',
    this.weekStartDateIso,
    this.teachingWeekCount = 0,
    required this.status,
    required this.theme,
    this.items = const <UnifiedScheduleItem>[],
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'updatedAtUtcMs': updatedAtUtcMs,
        'accountHash': accountHash,
        'semesterId': semesterId,
        'weekStartDateIso': weekStartDateIso,
        'teachingWeekCount': teachingWeekCount,
        'status': validStatuses.contains(status) ? status : 'error',
        'theme': theme.toJson(),
        'items': items.map((e) => e.toJson()).toList(),
      };

  factory ScheduleWidgetSnapshot.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final items = <UnifiedScheduleItem>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is Map) {
          items.add(
            UnifiedScheduleItem.fromJson(Map<String, dynamic>.from(raw)),
          );
        }
      }
    }
    return ScheduleWidgetSnapshot(
      schemaVersion: (json['schemaVersion'] is num)
          ? (json['schemaVersion'] as num).toInt()
          : currentSchemaVersion,
      updatedAtUtcMs: (json['updatedAtUtcMs'] is num)
          ? (json['updatedAtUtcMs'] as num).toInt()
          : 0,
      accountHash: (json['accountHash'] ?? 'anonymous').toString(),
      semesterId: (json['semesterId'] ?? '').toString(),
      weekStartDateIso: json['weekStartDateIso']?.toString(),
      teachingWeekCount: (json['teachingWeekCount'] is num)
          ? (json['teachingWeekCount'] as num).toInt()
          : 0,
      status: (json['status'] ?? 'unsynced').toString(),
      theme: json['theme'] is Map
          ? WidgetThemeConfig.fromJson(
              Map<String, dynamic>.from(json['theme'] as Map),
            )
          : WidgetThemeConfig.fromAppTheme(),
      items: items,
    );
  }
}

/// 统一日程构建器（纯函数，无 IO 副作用）。
class UnifiedScheduleEngine {
  UnifiedScheduleEngine._();

  static String _stableItemId(
    String source,
    String sourceId,
    String dateIso,
    String startTimeText,
    int startUtcMs,
  ) {
    final raw = '$source|$sourceId|$dateIso|$startTimeText|$startUtcMs';
    return sha256.convert(utf8.encode(raw)).toString().substring(0, 20);
  }

  static int? _computeTeachingWeek(
    DateTime wallDateOnly,
    DateTime? weekStartDate,
    int teachingWeekCount,
  ) {
    if (weekStartDate == null || teachingWeekCount <= 0) return null;
    final w = weekNumberForDate(wallDateOnly, weekStartDate);
    if (!AcademicWeek(w, teachingWeekCount).active) return null;
    return w;
  }

  static String _courseLocation(TimetableCourse c) {
    final campus = c.campus.trim();
    final room = c.classroom.trim();
    if (campus.isEmpty) return room;
    if (room.isEmpty) return campus;
    if (room.contains(campus)) return room;
    return '$campus $room';
  }

  static UnifiedScheduleItem _fromWallInterval({
    required String source,
    required String sourceId,
    required ScheduleItemKind kind,
    required String title,
    required String location,
    required String teacher,
    required String note,
    required DateTime startWall,
    required DateTime endWall,
    required DateTime? weekStartDate,
    required int teachingWeekCount,
    int? explicitWeekday,
    bool isAllDay = false,
    bool isAdjusted = false,
    bool isMakeup = false,
    String colorSeed = '',
  }) {
    final safeEnd = endWall.isAfter(startWall)
        ? endWall
        : startWall.add(const Duration(minutes: 45));
    final dateOnly = wallDate(startWall);
    final dateIso = formatYmdDash(dateOnly);
    final startText = formatHm(startWall);
    final endText = formatHm(safeEnd);
    final startUtcMs = wallClockToInstant(startWall).millisecondsSinceEpoch;
    final endUtcMs = wallClockToInstant(safeEnd).millisecondsSinceEpoch;
    final weekday = (explicitWeekday != null &&
            explicitWeekday >= 1 &&
            explicitWeekday <= 7)
        ? explicitWeekday
        : startWall.weekday;
    return UnifiedScheduleItem(
      id: _stableItemId(source, sourceId, dateIso, startText, startUtcMs),
      sourceId: sourceId,
      source: source,
      kind: kind,
      title: title.trim(),
      location: location.trim(),
      teacher: teacher.trim(),
      note: note.trim(),
      dateIso: dateIso,
      teachingWeek:
          _computeTeachingWeek(dateOnly, weekStartDate, teachingWeekCount),
      weekday: weekday,
      startTimeText: startText,
      endTimeText: endText,
      startUtcMs: startUtcMs,
      endUtcMs: endUtcMs,
      isAllDay: isAllDay,
      isCrossMidnight: !sameWallDate(startWall, safeEnd),
      isAdjusted: isAdjusted,
      isMakeup: isMakeup,
      colorSeed: colorSeed,
    );
  }

  static ({DateTime startWall, DateTime endWall}) _courseWallInterval(
    DateTime dateOnly,
    TimetableCourse c,
  ) {
    final startWall = wallDateTime(
      dateOnly.year,
      dateOnly.month,
      dateOnly.day,
      c.startTime.hour,
      c.startTime.minute,
      c.startTime.second,
    );
    var endWall = wallDateTime(
      dateOnly.year,
      dateOnly.month,
      dateOnly.day,
      c.endTime.hour,
      c.endTime.minute,
      c.endTime.second,
    );
    if (c.endMinutes < c.startMinutes) {
      endWall = endWall.add(const Duration(days: 1));
    } else if (!endWall.isAfter(startWall)) {
      endWall = startWall.add(const Duration(minutes: 45));
    }
    return (startWall: startWall, endWall: endWall);
  }

  /// 将多源日程展开、过滤、去重并按起止时间排序。
  static List<UnifiedScheduleItem> buildItems({
    TimetableSnapshot? timetable,
    List<SchoolActivity> activities = const <SchoolActivity>[],
    List<MyActivityItem> myActivities = const <MyActivityItem>[],
    Set<String> enrolledActivityIds = const <String>{},
    List<CareerLecture> enrolledCareerLectures = const <CareerLecture>[],
    List<CustomScheduleItem> customItems = const <CustomScheduleItem>[],
    DateTime? weekStartDateOverride,
    int? teachingWeekCountOverride,
  }) {
    final weekStartDate = weekStartDateOverride ?? timetable?.weekStartDate;
    final teachingWeekCount =
        teachingWeekCountOverride ?? timetable?.teachingWeekCount ?? 0;

    final raw = <UnifiedScheduleItem>[];

    // 1. 教务课表（排除已停课；支持显式日期、补课、单双周、不连续周与跨午夜）
    if (timetable != null) {
      for (final c in timetable.courses) {
        if (c.isCancelled) continue;
        final location = _courseLocation(c);
        final explicit = c.explicitDate;
        if (explicit != null) {
          final dateOnly = wallDate(explicit);
          final interval = _courseWallInterval(dateOnly, c);
          raw.add(
            _fromWallInterval(
              source: 'timetable',
              sourceId: c.id,
              kind: ScheduleItemKind.course,
              title: c.kcName,
              location: location,
              teacher: c.teacher,
              note: c.note,
              startWall: interval.startWall,
              endWall: interval.endWall,
              weekStartDate: weekStartDate,
              teachingWeekCount: teachingWeekCount,
              explicitWeekday: c.weekday,
              isAdjusted: c.isAdjusted,
              isMakeup: c.isMakeup,
              colorSeed: c.colorSeed,
            ),
          );
          continue;
        }

        if (weekStartDate == null || c.weekday < 1 || c.weekday > 7) continue;
        if (c.weeks.isEmpty) continue;
        final sortedWeeks = c.weeks.toList()..sort();
        for (final w in sortedWeeks) {
          if (w < 1) continue;
          if (teachingWeekCount > 0 && w > teachingWeekCount) continue;
          final dateOnly = addDays(weekStartDate, (w - 1) * 7 + (c.weekday - 1));
          final interval = _courseWallInterval(dateOnly, c);
          raw.add(
            _fromWallInterval(
              source: 'timetable',
              sourceId: c.id,
              kind: ScheduleItemKind.course,
              title: c.kcName,
              location: location,
              teacher: c.teacher,
              note: c.note,
              startWall: interval.startWall,
              endWall: interval.endWall,
              weekStartDate: weekStartDate,
              teachingWeekCount: teachingWeekCount,
              explicitWeekday: c.weekday,
              isAdjusted: c.isAdjusted,
              isMakeup: c.isMakeup,
              colorSeed: c.colorSeed,
            ),
          );
        }
      }
    }

    // 2. 校内活动：仅纳入明确已报名的活动（isRegistered || enrolledAids.contains(aid)），
    //    绝不自动纳入未报名或仅收藏的活动。
    final enrolledAids = <String>{
      ...enrolledActivityIds.where((e) => e.trim().isNotEmpty),
      for (final m in myActivities)
        if (m.aid.trim().isNotEmpty) m.aid.trim(),
    };
    final addedActivityAids = <String>{};

    for (final a in activities) {
      if (a.aid.trim().isEmpty) continue;
      if (!(a.isRegistered || enrolledAids.contains(a.aid))) continue;
      final start = a.startTime;
      if (start == null) continue;
      final startWall = beijingWallClock(start);
      final endWall = (a.endTime != null && a.endTime!.isAfter(start))
          ? beijingWallClock(a.endTime!)
          : startWall.add(const Duration(hours: 1));
      final loc = [a.campus.trim(), a.location.trim()]
          .where((s) => s.isNotEmpty)
          .toSet()
          .join(' ');
      addedActivityAids.add(a.aid);
      raw.add(
        _fromWallInterval(
          source: 'activity',
          sourceId: a.aid,
          kind: ScheduleItemKind.activity,
          title: a.name,
          location: loc,
          teacher: a.sponsors,
          note: a.category,
          startWall: startWall,
          endWall: endWall,
          weekStartDate: weekStartDate,
          teachingWeekCount: teachingWeekCount,
          colorSeed: 'activity:${a.aid}',
        ),
      );
    }

    for (final m in myActivities) {
      if (m.aid.trim().isEmpty || addedActivityAids.contains(m.aid)) continue;
      final start = m.startTime;
      if (start == null) continue;
      final startWall = beijingWallClock(start);
      final endWall = (m.endTime != null && m.endTime!.isAfter(start))
          ? beijingWallClock(m.endTime!)
          : startWall.add(const Duration(hours: 1));
      raw.add(
        _fromWallInterval(
          source: 'activity',
          sourceId: m.aid,
          kind: ScheduleItemKind.activity,
          title: m.name,
          location: m.location,
          teacher: '',
          note: m.category,
          startWall: startWall,
          endWall: endWall,
          weekStartDate: weekStartDate,
          teachingWeekCount: teachingWeekCount,
          colorSeed: 'activity:${m.aid}',
        ),
      );
    }

    // 3. 职业发展讲座：仅纳入用户显式报名/加入的讲座。
    for (final l in enrolledCareerLectures) {
      if (l.id.trim().isEmpty) continue;
      final start = l.startTime;
      if (start == null) continue;
      final startWall = beijingWallClock(start);
      final endWall = (l.endTime != null && l.endTime!.isAfter(start))
          ? beijingWallClock(l.endTime!)
          : startWall.add(const Duration(hours: 1));
      raw.add(
        _fromWallInterval(
          source: 'career_lecture',
          sourceId: l.id,
          kind: ScheduleItemKind.lecture,
          title: l.title,
          location: l.location,
          teacher: '',
          note: l.typeName,
          startWall: startWall,
          endWall: endWall,
          weekStartDate: weekStartDate,
          teachingWeekCount: teachingWeekCount,
          colorSeed: 'lecture:${l.id}',
        ),
      );
    }

    // 4. 自定义日程：通过 CustomScheduleItem.occurrences(weekStartDate: ...) 展开。
    for (final item in customItems) {
      if (item.id.trim().isEmpty) continue;
      final occs = item.occurrences(weekStartDate: weekStartDate);
      for (final occ in occs) {
        final startWall = occ.start;
        final endWall = occ.end.isAfter(startWall)
            ? occ.end
            : startWall.add(const Duration(hours: 1));
        final isAllDay = startWall.hour == 0 &&
            startWall.minute == 0 &&
            ((endWall.hour == 23 && endWall.minute == 59) ||
                endWall.difference(startWall) >=
                    const Duration(hours: 23, minutes: 59));
        raw.add(
          _fromWallInterval(
            source: 'custom',
            sourceId: item.id,
            kind: ScheduleItemKind.custom,
            title: item.title,
            location: item.location,
            teacher: '',
            note: item.note,
            startWall: startWall,
            endWall: endWall,
            weekStartDate: weekStartDate,
            teachingWeekCount: teachingWeekCount,
            isAllDay: isAllDay,
            colorSeed: 'custom:${item.id}',
          ),
        );
      }
    }

    // 5. 稳定去重：source + sourceId + startUtcMs + endUtcMs
    final seen = <String>{};
    final deduped = <UnifiedScheduleItem>[];
    for (final item in raw) {
      if (seen.add(item.dedupKey)) {
        deduped.add(item);
      }
    }

    deduped.sort((a, b) {
      final c1 = a.startUtcMs.compareTo(b.startUtcMs);
      if (c1 != 0) return c1;
      final c2 = a.endUtcMs.compareTo(b.endUtcMs);
      if (c2 != 0) return c2;
      final c3 = a.source.compareTo(b.source);
      if (c3 != 0) return c3;
      return a.sourceId.compareTo(b.sourceId);
    });

    return List<UnifiedScheduleItem>.unmodifiable(deduped);
  }
}
