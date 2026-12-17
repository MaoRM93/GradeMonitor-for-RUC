import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:path/path.dart' as p;

TimetableSnapshot _snapshot({
  List<TimetableCourse>? courses,
  DateTime? fetchedAt,
  DateTime? weekStart,
  int weeks = 16,
}) {
  final ws = weekStart ?? DateTime.utc(2026, 9, 7);
  return TimetableSnapshot(
    semesterId: '2026-2027-1',
    semesterName: '2026-2027 第1学期',
    courses: courses ??
        [
          TimetableCourse(
            id: 'pk-1',
            pkgl004id: 'pk-1',
            kkgl004id: 'kk-1',
            kcName: '数据结构',
            ktmcName: '数据结构01班',
            teacher: '张老师',
            weekday: 1,
            sections: const [1, 2],
            startTime: wallDateTime(2026, 9, 7, 8, 0),
            endTime: wallDateTime(2026, 9, 7, 9, 40),
            weeks: {1, 2, 3, 4},
            weekText: '1-4周',
            classroom: '立德403',
            campus: '中关村校区',
            statusText: '正常',
            note: '备注含,逗号;分号',
          ),
        ],
    fetchedAt: fetchedAt ?? wallDateTime(2026, 9, 7, 7, 30),
    confirmedEmpty: false,
    weekStartDate: ws,
    teachingWeekCount: weeks,
  );
}

void main() {
  const exporter = TimetableIcsExporter(accountHash: 'accthash');
  final now = DateTime.utc(2026, 9, 7, 0, 0);

  group('ICS 导出', () {
    test('RFC5545 头、CRLF、DTSTAMP UTC 与稳定 UID', () {
      final snap = _snapshot();
      final ics = exporter.export(snap, now: now);
      expect(ics.contains('BEGIN:VCALENDAR\r\n'), isTrue);
      expect(ics.endsWith('END:VCALENDAR\r\n'), isTrue);
      expect(ics.contains('VERSION:2.0\r\n'), isTrue);
      expect(ics.contains('PRODID:'), isTrue);
      expect(ics.contains('BEGIN:VTIMEZONE'), isTrue);
      expect(ics.contains('TZID:Asia/Shanghai'), isTrue);
      expect(ics.contains('DTSTAMP:20260907T000000Z'), isTrue);
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20260907T080000'), isTrue);
      expect(ics.contains('DTEND;TZID=Asia/Shanghai:20260907T094000'), isTrue);
      // 单双周展开为每周事件：4 周 → 4 个 VEVENT
      final events = 'BEGIN:VEVENT'.allMatches(ics).length;
      expect(events, 4);
      // 稳定 UID 包含账号 hash、学期、记录 id、周次、日期
      expect(ics.contains('UID:timetable-accthash-2026-2027-1-pk-1-1-20260907@grademonitor'), isTrue);
      expect(ics.contains('UID:timetable-accthash-2026-2027-1-pk-1-2-20260914@grademonitor'), isTrue);
      expect(ics.contains('UID:timetable-accthash-2026-2027-1-pk-1-4-20260928@grademonitor'), isTrue);
      // 两次导出 UID 完全一致
      final ics2 = exporter.export(snap, now: now.add(const Duration(days: 1)));
      final uids1 = RegExp(r'^UID:.*$', multiLine: false).allMatches(ics.replaceAll('\r\n', '\n')).map((m) => m.group(0)).toList();
      final uids2 = RegExp(r'^UID:.*$', multiLine: false).allMatches(ics2.replaceAll('\r\n', '\n')).map((m) => m.group(0)).toList();
      expect(uids1, uids2);
    });

    test('单周/双周按实际授课日期展开', () {
      TimetableCourse course({required Set<int> weeks, required String id}) => TimetableCourse(
            id: id,
            pkgl004id: id,
            kcName: '单双周课程',
            weekday: 2,
            sections: const [3, 4],
            startTime: wallDateTime(2026, 9, 8, 10, 10),
            endTime: wallDateTime(2026, 9, 8, 11, 55),
            weeks: weeks,
          );
      final snap = _snapshot(courses: [
        course(weeks: parseWeeks('1-8单周'), id: 'odd'),
        course(weeks: parseWeeks('1-8双周'), id: 'even'),
      ]);
      final ics = exporter.export(snap, now: now);
      // 单周 1,3,5,7 → 20260908, 20260922, 20261006, 20261020
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20260908T101000'), isTrue);
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20260922T101000'), isTrue);
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20261006T101000'), isTrue);
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20261020T101000'), isTrue);
      expect(ics.contains('UID:timetable-accthash-2026-2027-1-odd-1-20260908@grademonitor'), isTrue);
      // 双周 2,4,6,8 → 20260915, 20260929, 20261013, 20261027
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20260915T101000'), isTrue);
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20261013T101000'), isTrue);
      expect(ics.contains('UID:timetable-accthash-2026-2027-1-even-2-20260915@grademonitor'), isTrue);
      expect('BEGIN:VEVENT'.allMatches(ics).length, 8);
    });

    test('停课不生成或标记 CANCELLED；补课在补课日期生成', () {
      final cancelled = TimetableCourse(
        id: 'stop',
        pkgl004id: 'stop',
        kcName: '停课课程',
        weekday: 1,
        startTime: wallDateTime(2026, 9, 7, 8, 0),
        endTime: wallDateTime(2026, 9, 7, 9, 40),
        weeks: {1, 2},
        statusText: '停课',
      );
      final makeup = TimetableCourse(
        id: 'make',
        pkgl004id: 'make',
        kcName: '补课课程',
        weekday: 1,
        startTime: wallDateTime(2026, 9, 12, 14, 0),
        endTime: wallDateTime(2026, 9, 12, 15, 40),
        explicitDate: DateTime.utc(2026, 9, 12),
        weeks: {1},
        statusText: '补课',
        classroom: '明德301',
      );
      final ics = exporter.export(_snapshot(courses: [cancelled, makeup]), now: now);
      // 停课不生成事件
      expect(ics.contains('停课课程'), isFalse);
      // 补课按补课日期生成
      expect(ics.contains('SUMMARY:补课课程'), isTrue);
      expect(ics.contains('DTSTART;TZID=Asia/Shanghai:20260912T140000'), isTrue);
      expect(ics.contains('DTEND;TZID=Asia/Shanghai:20260912T154000'), isTrue);
      expect(ics.contains('CATEGORIES:补课'), isTrue);
      expect('BEGIN:VEVENT'.allMatches(ics).length, 1);

      // 基础记录 + 同一 id 的调停课（停课）：优先调停，不重复生成
      final base = TimetableCourse(
        id: 'x',
        pkgl004id: 'x',
        kcName: '调停课程',
        weekday: 1,
        startTime: wallDateTime(2026, 9, 7, 8, 0),
        endTime: wallDateTime(2026, 9, 7, 9, 40),
        weeks: {1, 2},
      );
      final adjusted = base.copyWith(statusText: '停课', explicitDate: DateTime.utc(2026, 9, 7), fromAdjustment: true);
      final merged = mergeAdjustments([base], [adjusted]);
      final ics2 = exporter.export(_snapshot(courses: merged), now: now);
      // 调停停课覆盖基础后不重复生成，也不残留基础事件。
      expect('BEGIN:VEVENT'.allMatches(ics2).length, 0);
      expect(ics2.contains('调停课程'), isFalse);
    });

    test('文本转义换行、逗号、分号、反斜杠', () {
      final course = TimetableCourse(
        id: 'esc',
        pkgl004id: 'esc',
        kcName: '课程,含分号;和\\反斜杠',
        teacher: '张老师',
        weekday: 1,
        startTime: wallDateTime(2026, 9, 7, 8, 0),
        endTime: wallDateTime(2026, 9, 7, 9, 40),
        weeks: {1},
        classroom: '教室,101',
        note: '第一行\n第二行',
      );
      final ics = exporter.export(_snapshot(courses: [course]), now: now);
      expect(ics.contains('SUMMARY:课程\\,含分号\\;和\\\\反斜杠'), isTrue);
      expect(ics.contains('LOCATION:教室\\,101'), isTrue);
      expect(ics.contains('备注：第一行\\n第二行'), isTrue);
      // 任何行都不能包含未转义的裸换行
      for (final line in ics.split('\r\n')) {
        expect(line.contains('\n'), isFalse);
      }
    });

    test('自定义日程与活动叠加导出，退报移除后不再出现', () {
      final custom = [
        CustomScheduleItem(
          id: 'c1',
          title: '社团,值班',
          start: wallDateTime(2026, 9, 8, 19, 0),
          end: wallDateTime(2026, 9, 8, 20, 0),
          location: '活动中心',
          note: '带电脑',
        ),
      ];
      final activities = [
        IcsOverlayEvent(
          uid: 'act-42',
          title: '形势与政策讲座',
          start: wallDateTime(2026, 9, 9, 14, 0),
          end: wallDateTime(2026, 9, 9, 16, 0),
          location: '逸夫会堂',
          note: '报名活动',
        ),
      ];
      final withAll = exporter.export(
        _snapshot(),
        now: now,
        customItems: custom,
        activities: activities,
      );
      expect(withAll.contains('SUMMARY:社团\\,值班'), isTrue);
      expect(withAll.contains('DTSTART;TZID=Asia/Shanghai:20260908T190000'), isTrue);
      expect(withAll.contains('SUMMARY:形势与政策讲座'), isTrue);
      expect(withAll.contains('DTSTART;TZID=Asia/Shanghai:20260909T140000'), isTrue);
      expect(withAll.contains('UID:activity-act-42-'), isTrue);
      expect('BEGIN:VEVENT'.allMatches(withAll).length, 6);

      // 退报：activities 为空 → 不包含活动事件，其他保持
      final withoutActivity = exporter.export(
        _snapshot(),
        now: now,
        customItems: custom,
        activities: const [],
      );
      expect(withoutActivity.contains('形势与政策讲座'), isFalse);
      expect(withoutActivity.contains('SUMMARY:社团\\,值班'), isTrue);
      expect('BEGIN:VEVENT'.allMatches(withoutActivity).length, 5);

      // includeActivities/includeCustom 开关
      final none = exporter.export(_snapshot(), now: now, includeCustom: false, includeActivities: false, customItems: custom, activities: activities);
      expect(none.contains('形势与政策讲座'), isFalse);
      expect(none.contains('社团'), isFalse);
      expect('BEGIN:VEVENT'.allMatches(none).length, 4);
    });

    test('空表导出只有 VCALENDAR 头尾；写出目录可回读', () {
      final empty = _snapshot(courses: []);
      final ics = exporter.export(empty, now: now);
      expect('BEGIN:VEVENT'.allMatches(ics).length, 0);
      expect(ics.contains('END:VCALENDAR'), isTrue);

      final tmp = Directory.systemTemp.createTempSync('tt_ics_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final path = exporter.exportToDirectory(_snapshot(), directory: tmp.path, now: now, fileName: 'my.ics');
      final file = File(path);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync(), exporter.export(_snapshot(), now: now));
      expect(p.basename(path), 'my.ics');
    });
  });

  group('冲突检测', () {
    test('左闭右开区间与包含边界', () {
      final snap = _snapshot();
      // 第一节 08:00-09:40
      // 08:00-08:30 → conflict
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30)).hasConflict, isTrue);
      // 07:00-08:00 右端恰为课程开始：不冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 7, 0), wallDateTime(2026, 9, 7, 8, 0)).hasConflict, isFalse);
      // 09:40-10:30 左端恰为课程结束：不冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 9, 40), wallDateTime(2026, 9, 7, 10, 30)).hasConflict, isFalse);
      // 09:39-10:30 → conflict
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 9, 39), wallDateTime(2026, 9, 7, 10, 30)).hasConflict, isTrue);
      // 09:40:01 开始 → 不冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 9, 40, 1), wallDateTime(2026, 9, 7, 10, 30)).hasConflict, isFalse);
      // 课程区间内完全包含
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 8, 15), wallDateTime(2026, 9, 7, 9, 0)).hasConflict, isTrue);
      final r = conflicts(snap, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30));
      expect(r.scheduleKnown, isTrue);
      expect(r.titles, contains('数据结构'));
    });

    test('活动在非教学周/无课日期不冲突', () {
      final snap = _snapshot();
      // 第 5 周周一（课程仅 1-4 周）
      expect(conflicts(snap, wallDateTime(2026, 10, 5, 8, 0), wallDateTime(2026, 10, 5, 9, 0)).hasConflict, isFalse);
      // 周二
      expect(conflicts(snap, wallDateTime(2026, 9, 8, 8, 0), wallDateTime(2026, 9, 8, 9, 0)).hasConflict, isFalse);
    });

    test('通勤余量 commuteMinutes 向前后扩展', () {
      final snap = _snapshot();
      // 09:40 结束后预留 15 分钟 → 09:55 前活动冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 9, 45), wallDateTime(2026, 9, 7, 10, 30), commuteMinutes: 15).hasConflict, isTrue);
      // 不预留则不冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 9, 45), wallDateTime(2026, 9, 7, 10, 30), commuteMinutes: 0).hasConflict, isFalse);
      // 08:00 开始前预留 30 分钟 → 07:45 活动冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 7, 0), wallDateTime(2026, 9, 7, 7, 45), commuteMinutes: 30).hasConflict, isTrue);
    });

    test('未知（课表缺失/无教学周/无周次）绝不声称无冲突', () {
      expect(conflicts(null, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 9, 0)).hasConflict, isNull);
      expect(conflicts(null, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 9, 0)).scheduleKnown, isFalse);

      // 有课程但无 weekStartDate
      final snapNoCalendar = TimetableSnapshot(semesterId: 'x', courses: _snapshot().courses, fetchedAt: wallDateTime(2026, 9, 7, 7, 0));
      final r1 = conflicts(snapNoCalendar, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30));
      expect(r1.hasConflict, isNull);
      expect(r1.scheduleKnown, isFalse);

      // 教学周数为 0
      final snapNoWeeks = _snapshot(weeks: 0);
      expect(conflicts(snapNoWeeks, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30)).hasConflict, isNull);

      // 未确认空（courses 空且 confirmedEmpty=false）
      final snapUnknownEmpty = _snapshot(courses: []);
      expect(conflicts(snapUnknownEmpty, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30)).hasConflict, isNull);

      // 已确认空表 → 明确无冲突
      final snapEmpty = TimetableSnapshot(
        semesterId: 'x',
        courses: const [],
        fetchedAt: wallDateTime(2026, 9, 7, 7, 0),
        confirmedEmpty: true,
        weekStartDate: DateTime.utc(2026, 9, 7),
        teachingWeekCount: 16,
      );
      final r2 = conflicts(snapEmpty, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30));
      expect(r2.hasConflict, isFalse);
      expect(r2.scheduleKnown, isTrue);

      // 课程周次集合为空 → 该项周次未知 → 未知
      final unknownWeekCourse = _snapshot().courses.first.copyWith(weeks: <int>{});
      final r3 = conflicts(_snapshot(courses: [unknownWeekCourse]), wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30));
      expect(r3.hasConflict, isNull);
    });

    test('已停课课程不算冲突，补课在补课日期算冲突', () {
      final cancelled = _snapshot().courses.first.copyWith(statusText: '停课');
      expect(conflicts(_snapshot(courses: [cancelled]), wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30)).hasConflict, isFalse);

      final makeup = TimetableCourse(
        id: 'm',
        pkgl004id: 'm',
        kcName: '补课',
        weekday: 1,
        startTime: wallDateTime(2026, 9, 12, 14, 0),
        endTime: wallDateTime(2026, 9, 12, 15, 40),
        explicitDate: DateTime.utc(2026, 9, 12),
        weeks: const {1},
        statusText: '补课',
      );
      final snap = _snapshot(courses: [makeup]);
      // 补课日冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 12, 14, 30), wallDateTime(2026, 9, 12, 15, 0)).hasConflict, isTrue);
      // 正常日不冲突
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 14, 30), wallDateTime(2026, 9, 7, 15, 0)).hasConflict, isFalse);
    });

    test('weeks 过滤、activityConflict 与可注入回调', () {
      final snap = _snapshot();
      // weeks 过滤：事件日期 2026-09-07 是第 1 周周一。
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30), weeks: {1}).hasConflict, isTrue);
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30), weeks: {2}).hasConflict, isFalse);
      expect(conflicts(snap, wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 8, 30), weeks: {9}).hasConflict, isFalse);
      final c = activityConflict(snap, wallDateTime(2026, 9, 7, 8, 10), wallDateTime(2026, 9, 7, 8, 20));
      expect(c.hasConflict, isTrue);
      final cb = timetableConflictChecker(snap, commuteMinutes: 10);
      expect(cb(wallDateTime(2026, 9, 7, 9, 45), wallDateTime(2026, 9, 7, 10, 0)).hasConflict, isTrue);
      expect(timetableConflictChecker(null)(wallDateTime(2026, 9, 7, 8, 0), wallDateTime(2026, 9, 7, 9, 0)).hasConflict, isNull);
    });
  });
}
