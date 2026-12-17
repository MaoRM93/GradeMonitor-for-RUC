/// iCalendar（RFC 5545）导出：纯 Dart 生成，支持北京时间、单双周、停课/补课、转义与叠加。
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../../storage/timetable_storage.dart';
import 'timetable_models.dart';
import 'timetable_time.dart';

/// ICS 叠加事件（如已报名讲座）。
class IcsOverlayEvent {
  final String uid;
  final String title;
  final DateTime start;
  final DateTime end;
  final String location;
  final String note;

  const IcsOverlayEvent({
    required this.uid,
    required this.title,
    required this.start,
    required this.end,
    this.location = '',
    this.note = '',
  });
}

/// 课程表 ICS 导出器。
class TimetableIcsExporter {
  /// 默认账号 hash（无账号上下文时）。
  final String accountHash;

  const TimetableIcsExporter({this.accountHash = 'local'});

  /// 生成 ICS 字符串。
  String export(
    TimetableSnapshot snapshot, {
    String? semesterId,
    bool includeCustom = true,
    bool includeActivities = true,
    List<IcsOverlayEvent>? activities,
    List<CustomScheduleItem>? customItems,
    DateTime? now,
  }) {
    final stampNow = now ?? DateTime.now();
    if (!stampNow.isAfter(DateTime(2000))) {
      throw ArgumentError.value(now, 'now', '必须提供有效的 DTSTAMP 时间');
    }
    final sid = (semesterId != null && semesterId.isNotEmpty)
        ? semesterId
        : snapshot.semesterId;
    final lines = <String>[
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//GradeMonitor//Timetable//ZH-CN',
      'CALSCALE:GREGORIAN',
      'METHOD:PUBLISH',
      'X-WR-CALNAME:${_escapeText(snapshot.semesterName.isNotEmpty ? snapshot.semesterName : sid)}',
      'X-WR-TIMEZONE:Asia/Shanghai',
      'BEGIN:VTIMEZONE',
      'TZID:Asia/Shanghai',
      'X-LIC-LOCATION:Asia/Shanghai',
      'BEGIN:STANDARD',
      'TZOFFSETFROM:+0800',
      'TZOFFSETTO:+0800',
      'TZNAME:CST',
      'DTSTART:19700101T000000',
      'END:STANDARD',
      'END:VTIMEZONE',
    ];
    final dtstamp = formatIcsUtc(stampNow.toUtc());
    final ws = snapshot.weekStartDate;
    final emittedUids = <String>{};

    // 停课集合：同一授课记录在指定周（或补课日期）被取消。
    final cancelled = <String>{};
    for (final c in snapshot.courses) {
      if (!c.isCancelled) continue;
      final keyDate = c.explicitDate;
      if (keyDate != null) {
        cancelled.add(_cancelKey(c, formatYmd(wallDate(keyDate))));
      } else {
        for (final w in c.weeks) {
          cancelled.add(_cancelKey(c, 'w$w'));
        }
      }
    }

    // 基础/调停课程展开。
    for (final c in snapshot.courses) {
      // 同一授课 id 的调停记录优先，避免重复生成。
      if (c.isCancelled) {
        // 停课时优先不生成事件；若对应基础记录存在且以取消形式出现则跳过。
        continue;
      }
      final explicitDate = c.explicitDate;
      final occurrences = <({int week, DateTime date})>[];
      if (explicitDate != null) {
        final d = wallDate(explicitDate);
        final w = ws != null ? weekNumberForDate(d, ws) : 0;
        occurrences.add((week: w, date: d));
      } else {
        if (ws == null) continue;
        final weeks = c.weeks.toList()..sort();
        for (final w in weeks) {
          final d = addDays(ws, (w - 1) * 7 + ((c.weekday < 1 ? 1 : c.weekday) - 1));
          occurrences.add((week: w, date: d));
        }
      }
      for (final occ in occurrences) {
        final keys = <String>[
          _cancelKey(c, formatYmd(occ.date)),
          if (occ.week > 0) _cancelKey(c, 'w${occ.week}'),
        ];
        final isCancelledOccurrence = keys.any(cancelled.contains);
        final date = occ.date;
        final start = wallDateTime(
          date.year,
          date.month,
          date.day,
          c.startTime.hour,
          c.startTime.minute,
          c.startTime.second,
        );
        var end = wallDateTime(
          date.year,
          date.month,
          date.day,
          c.endTime.hour,
          c.endTime.minute,
          c.endTime.second,
        );
        if (!end.isAfter(start)) {
          end = start.add(const Duration(minutes: 45));
        }
        final recordId = _recordId(c);
        final uid = 'timetable-${accountHash.trim().isEmpty ? 'local' : accountHash.trim()}-$sid-$recordId-${occ.week}-${formatYmd(date)}@grademonitor';
        if (!emittedUids.add(uid)) continue;
        final summary = _escapeText(c.kcName.isNotEmpty ? c.kcName : c.ktmcName);
        final descParts = <String>[];
        if (c.ktmcName.isNotEmpty) descParts.add('教学班：${c.ktmcName}');
        if (c.teacher.isNotEmpty) descParts.add('教师：${c.teacher}');
        if (c.assistant.isNotEmpty) descParts.add('助教：${c.assistant}');
        if (c.weekText.isNotEmpty) descParts.add('周次：${c.weekText}');
        if (c.sections.isNotEmpty) descParts.add('节次：第${c.sections.join('、')}节');
        if (c.statusText.isNotEmpty) descParts.add('状态：${c.statusText}');
        if (c.note.isNotEmpty) descParts.add('备注：${c.note}');
        if (c.credit.isNotEmpty) descParts.add('学分：${c.credit}');
        if (c.attachments.isNotEmpty) descParts.add('资料：${c.attachments.join('、')}');
        final location = _combineLocation(c.campus, c.classroom);
        lines.addAll(<String>[
          'BEGIN:VEVENT',
          'UID:$uid',
          'DTSTAMP:$dtstamp',
          'DTSTART;TZID=Asia/Shanghai:${formatIcsWall(start)}',
          'DTEND;TZID=Asia/Shanghai:${formatIcsWall(end)}',
          'SUMMARY:$summary',
          if (descParts.isNotEmpty) 'DESCRIPTION:${_escapeText(descParts.join('\n'))}',
          if (location.isNotEmpty) 'LOCATION:${_escapeText(location)}',
          if (isCancelledOccurrence) 'STATUS:CANCELLED',
          if (c.isMakeup) 'CATEGORIES:补课',
          'END:VEVENT',
        ]);
      }
    }

    // 自定义日程。
    if (includeCustom && customItems != null) {
      for (final item in customItems) {
        if (item.title.trim().isEmpty && item.id.isEmpty) continue;
        final occs = item.occurrences(weekStartDate: snapshot.weekStartDate);
        for (var i = 0; i < occs.length; i++) {
          final occ = occs[i];
          final s = occ.start;
          final e = occ.end.isAfter(s) ? occ.end : s.add(const Duration(hours: 1));
          final suffix = occs.length > 1 ? '-$i' : '';
          final uid = 'custom-${accountHash.trim().isEmpty ? 'local' : accountHash.trim()}-${item.id}$suffix@grademonitor';
          if (!emittedUids.add(uid)) continue;
          lines.addAll(<String>[
            'BEGIN:VEVENT',
            'UID:${_escapeText(uid)}',
            'DTSTAMP:$dtstamp',
            'DTSTART;TZID=Asia/Shanghai:${formatIcsWall(s)}',
            'DTEND;TZID=Asia/Shanghai:${formatIcsWall(e)}',
            'SUMMARY:${_escapeText(item.title)}',
            if (item.location.isNotEmpty) 'LOCATION:${_escapeText(item.location)}',
            if (item.note.isNotEmpty) 'DESCRIPTION:${_escapeText(item.note)}',
            'END:VEVENT',
          ]);
        }
      }
    }

    // 已报名活动叠加。
    if (includeActivities && activities != null) {
      for (final a in activities) {
        final e = a.end.isAfter(a.start) ? a.end : a.start.add(const Duration(hours: 1));
        final uid = 'activity-${_hashUid(a.uid)}@grademonitor';
        if (!emittedUids.add(uid)) continue;
        lines.addAll(<String>[
          'BEGIN:VEVENT',
          'UID:$uid',
          'DTSTAMP:$dtstamp',
          'DTSTART;TZID=Asia/Shanghai:${formatIcsWall(a.start)}',
          'DTEND;TZID=Asia/Shanghai:${formatIcsWall(e)}',
          'SUMMARY:${_escapeText(a.title)}',
          if (a.location.isNotEmpty) 'LOCATION:${_escapeText(a.location)}',
          if (a.note.isNotEmpty) 'DESCRIPTION:${_escapeText(a.note)}',
          'END:VEVENT',
        ]);
      }
    }

    lines.add('END:VCALENDAR');
    // RFC 5545：CRLF 行结束。
    return '${lines.join('\r\n')}\r\n';
  }

  /// 导出到给定目录，返回写入的文件路径（覆盖同名文件，原子写）。
  String exportToDirectory(
    TimetableSnapshot snapshot, {
    required String directory,
    String? fileName,
    String? semesterId,
    bool includeCustom = true,
    bool includeActivities = true,
    List<IcsOverlayEvent>? activities,
    List<CustomScheduleItem>? customItems,
    DateTime? now,
  }) {
    final content = export(
      snapshot,
      semesterId: semesterId,
      includeCustom: includeCustom,
      includeActivities: includeActivities,
      activities: activities,
      customItems: customItems,
      now: now,
    );
    final dir = Directory(directory);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final safeName = (fileName ??
            'timetable_${(semesterId ?? snapshot.semesterId).replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}.ics')
        .replaceAll(RegExp(r'[\\/:]'), '_');
    final target = File(p.join(directory, safeName));
    final tmp = File(p.join(directory, '.${safeName}_${DateTime.now().microsecondsSinceEpoch}.tmp'));
    tmp.writeAsStringSync(content, flush: true);
    try {
      tmp.renameSync(target.path);
    } on FileSystemException {
      if (target.existsSync()) target.deleteSync();
      tmp.renameSync(target.path);
    }
    return target.path;
  }

  static String _cancelKey(TimetableCourse c, String suffix) =>
      '${_recordId(c)}|$suffix';

  static String _recordId(TimetableCourse c) {
    final raw = c.id.isNotEmpty ? c.id : (c.pkgl004id.isNotEmpty ? c.pkgl004id : (c.rawId.isNotEmpty ? c.rawId : c.kkgl004id));
    return raw.replaceAll(RegExp(r'\s+'), '_');
  }

  static String _hashUid(String raw) {
    // 稳定 UID：避免叠加事件 id 为空时冲突。
    var hash = 2166136261;
    for (final code in raw.codeUnits) {
      hash ^= code;
      hash = (hash * 16777619) & 0xffffffff;
    }
    return '${raw.isEmpty ? 'unknown' : raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}-${hash.toRadixString(16)}';
  }

  static String _combineLocation(String a, String b) {
    final parts = <String>[];
    if (a.trim().isNotEmpty) parts.add(a.trim());
    if (b.trim().isNotEmpty) parts.add(b.trim());
    return parts.join(' ');
  }

  /// RFC 5545 文本转义：反斜杠、分号、逗号、换行。
  static String _escapeText(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    return normalized
        .replaceAll('\\', '\\\\')
        .replaceAll(';', '\\;')
        .replaceAll(',', '\\,')
        .replaceAll('\n', '\\n');
  }
}
