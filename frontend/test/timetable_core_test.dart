import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/timetable/timetable.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:path/path.dart' as p;

/// 构造脱敏响应样本。所有测试默认离线，transport 为 fake（不访问学校域名）。
const String sem1 = '2025-2026-1';
const String sem2 = '2025-2026-2';
const String sem3 = '2026-2027-1';
const String sem4 = '2026-2027-2';

DateTime semMonday(String id) => switch (id) {
      sem1 => DateTime.utc(2025, 9, 1),
      sem2 => DateTime.utc(2026, 2, 23),
      sem3 => DateTime.utc(2026, 9, 7),
      _ => DateTime.utc(2027, 2, 22),
    };

Map<String, dynamic> planJson(String id) => <String, dynamic>{
      'errorCode': 'success',
      'data': [
        {
          'id': id,
          'name': '主修培养方案',
          'pkgl00201List': [
            {'id': 'plan-child-1', 'name': '必修'},
          ],
        },
      ],
    };

Map<String, dynamic> calendarJson(DateTime monday, int weeks) => <String, dynamic>{
      'errorCode': 'success',
      'data': {
        'jxzllist': [
          for (var w = 1; w <= weeks; w++)
            for (var d = 0; d < 7; d++)
              {
                'zc': '$w',
                'xq': '${d + 1}',
                'rq': addDays(monday, (w - 1) * 7 + d)
                    .subtract(kBeijingOffset)
                    .millisecondsSinceEpoch,
              },
        ],
      },
    };

Map<String, dynamic> courseRaw(Map<String, dynamic> overrides) => <String, dynamic>{
      'id': 'rec-1',
      'pkgl004id': 'pk-1',
      'kkgl004id': 'kk-1',
      'kc_name': '数据结构',
      'ktmc_name': '数据结构01班',
      'teachernames': '张老师',
      'zjls_name': '李助教',
      'xq_name': '中关村校区',
      'js_name': '立德403',
      'pkzt_name': '正常',
      'bz': '',
      'pkzc': '1-16周',
      'pkzcmx': '1-16周',
      'pksjmx': '1-2节',
      'pksjshow': '1-2节',
      'jczy01501ids': ['1', '2'],
      'djkssj': '08:00',
      'djjssj': '09:40',
      'xqj': '1',
      'xf': '4.0',
      'kcxz_name': '必修',
      'fjname': '',
      ...overrides,
    };

/// 四学期 fake 传输：根据 path 返回样本；无网络访问。
class FakeTransport implements TimetableTransport {
  final Map<String, Map<String, dynamic>> semesters = <String, Map<String, dynamic>>{};
  final List<({String path, Map<String, dynamic> body})> calls = [];
  bool failWithOffline = false;
  bool markCurrent = false;

  @override
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
    HttpSession session,
  ) async {
    calls.add((path: path, body: jsonDecode(jsonEncode(body)) as Map<String, dynamic>));
    if (failWithOffline) {
      throw const TimetableApiException('网络不可用', code: 'offline', offline: true);
    }
    if (path == pathFindSemesterList) {
      return <String, dynamic>{
        'errorCode': 'success',
        'data': [
          {'id': sem3, 'name': '2026-2027 学年 第1学期'},
          {'id': sem2, 'name': '2025-2026 学年 第2学期', if (markCurrent) 'sfdqxqcode': '1'},
          {'id': sem1, 'name': '2025-2026 学年 第1学期'},
          {'id': sem4, 'name': '2026-2027 学年 第2学期'},
        ],
      };
    }
    if (path == pathSearchPlanList) {
      return planJson('plan-${body['jczy013id']}');
    }
    if (path == pathFindWeekCalendar) {
      final sid = body['xnxq'];
      return semesters[sid]?['calendar'] as Map<String, dynamic>? ??
          calendarJson(semMonday(sid.toString()), 16);
    }
    if (path == pathSearchOneXskbList) {
      final sid = body['jczy013id'];
      return semesters[sid]?['base'] as Map<String, dynamic>? ??
          <String, dynamic>{
            'errorCode': 'success',
            'data': <dynamic>[],
          };
    }
    if (path == pathFindXsdTtkMx) {
      final sid = body['jczy013id'];
      return semesters[sid]?['adjust'] as Map<String, dynamic>? ??
          <String, dynamic>{
            'errorCode': 'success',
            'data': {'items': <dynamic>[], 'rowCount': 0},
          };
    }
    return <String, dynamic>{'errorCode': 'not_found'};
  }
}

class PlanTransport extends FakeTransport {
  String? capturedPlanId;

  @override
  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body, HttpSession session) async {
    if (path == pathSearchPlanList) {
      return <String, dynamic>{
        'errorCode': 'success',
        'data': [
          {'id': 'plan-1', 'name': '方案一', 'pkgl00201List': []},
          {'id': 'plan-2', 'name': '方案二', 'pkgl00201List': []},
        ],
      };
    }
    if (path == pathSearchOneXskbList) {
      capturedPlanId = body['pkgl002id']?.toString();
      return <String, dynamic>{'errorCode': 'success', 'data': <dynamic>[]};
    }
    return super.post(path, body, session);
  }
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('timetable_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('时间与周次解析', () {
    test('北京时间解析不依赖本地时区', () {
      final ms = DateTime.utc(2025, 8, 31, 16, 0).millisecondsSinceEpoch;
      final wall = beijingFromMilliseconds(ms);
      expect(wall.isUtc, isTrue);
      expect(wall.year, 2025);
      expect(wall.month, 9);
      expect(wall.day, 1);
      expect(wall.hour, 0);

      final iso = parseBeijingDateTime('2025-09-01T00:00:00Z');
      expect(iso!.hour, 8);
      expect(iso.day, 1);

      final plain = parseBeijingDateTime('2025-09-01 08:30:00');
      expect(plain!.hour, 8);
      expect(plain.minute, 30);
    });

    test('单双周周次解析', () {
      expect(parseWeeks('1-16单周'), {1, 3, 5, 7, 9, 11, 13, 15});
      expect(parseWeeks('1-8,10-16周'), {1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15, 16});
      expect(parseWeeks('第1-16周(双)'), {2, 4, 6, 8, 10, 12, 14, 16});
      expect(parseWeeks('1-12周（单）'), {1, 3, 5, 7, 9, 11});
      expect(parseWeeks('3周'), {3});
      expect(parseWeeks(''), isEmpty);
      expect(parseWeeks(null), isEmpty);
      expect(parseWeeks('1-16周'), List.generate(16, (i) => i + 1).toSet());
    });

    test('周历推导第一教学周周一与教学周数', () {
      final monday = DateTime.utc(2025, 9, 1);
      final cal = parseWeekCalendar(calendarJson(monday, 16));
      expect(cal.weekStartDate, DateTime.utc(2025, 9, 1));
      expect(cal.teachingWeekCount, 16);
      expect(weekNumberForDate(DateTime.utc(2025, 9, 8), cal.weekStartDate!), 2);
      expect(weekNumberForDate(DateTime.utc(2025, 8, 31), cal.weekStartDate!), 0);
    });

    test('考试周不重复空周次调课，保留明确日期的补课', () {
      final day = DateTime.utc(2026, 12, 28);
      TimetableCourse course(String id, DateTime? date) => TimetableCourse(
        id: id, kcName: '信仰学概论', weekday: 1, fromAdjustment: true,
        startTime: day, endTime: day.add(const Duration(hours: 1)),
        explicitDate: date,
      );
      final snap = TimetableSnapshot(
        semesterId: sem3, weekStartDate: semMonday(sem3), fetchedAt: day,
        teachingWeekCount: 16, courses: [course('empty', null), course('dated', day)],
      );
      expect(snap.currentWeekAt(day), 17);
      expect(snap.currentWeekAt(DateTime.utc(2027, 1, 4)), 18);
      expect(snap.currentWeekAt(DateTime.utc(2027, 1, 11)), isNull);
      expect(coursesForWeek(snap, 17, includeNonCurrent: true).single.id, 'dated');
      expect(coursesForWeek(snap, 18), isEmpty);
      expect(snap.courses.first.dateInWeek(17, snap.weekStartDate), isNull);
      expect(const AcademicWeek(19, 16).label(), 'J1');
      expect(const AcademicWeek(20, 16).label(compact: true), 'J2');
    });

    test('缓存中的第 17、18 周不计入 16 个教学周', () {
      final oldCache = {
        'semesterId': sem1,
        'teachingWeekCount': 18,
      };
      expect(TimetableSnapshot.fromJson(oldCache).teachingWeekCount, 16);
    });

    test('节次解析与默认节次表', () {
      expect(parseSections('1-2节'), [1, 2]);
      expect(parseSections('3-4节'), [3, 4]);
      expect(parseSections(['5', '6']), [5, 6]);
      expect(parseSections(''), isEmpty);
      expect(DEFAULT_SECTION_TIMES, isNotEmpty);
      expect(defaultSectionTime(1)!.startText, '08:00');
      expect(defaultSectionTime(1)!.endText, '08:45');
      expect(defaultSectionTime(3)!.startText, '09:00');
      expect(defaultSectionTime(3)!.endText, '09:45');
    });
  });

  group('解析与规范化', () {
    test('宽容解析缺失字段不崩', () {
      final c = parseCourse(<String, dynamic>{'kc_name': '缺字段课程'}, weekStartDate: DateTime.utc(2025, 9, 1));
      expect(c.kcName, '缺字段课程');
      expect(c.classroom, '');
      expect(c.weeks, isEmpty);
      expect(c.statusText, '');
      expect(c.isCancelled, false);
      final empty = parseCourse(<String, dynamic>{}, weekStartDate: null);
      expect(empty.kcName, '');
    });

    test('从原始条目解析全字段与调停状态', () {
      final c = parseCourse(
        courseRaw({
          'id': 'rec-9',
          'pkgl004id': 'pk-9',
          'kkgl004id': 'kk-9',
          'kc_name': '高等数学',
          'ktmc_name': '高数A班',
          'teachernames': '王老师',
          'zjls_name': '赵助教',
          'pkzc': '第1-16周(双)',
          'pkzcmx': '第1-16周(双)',
          'pksjmx': '3-4节',
          'djkssj': '09:00',
          'djjssj': '09:45',
          'js_name': '明德301',
          'xq_name': '中关村校区',
          'pkzt_name': '停课',
          'bz': '停课一次',
          'fjname': '讲义.pdf,课件.zip',
          'xf': '5.0',
          'kcxz_name': '必修',
        }),
        weekStartDate: DateTime.utc(2025, 9, 1),
      );
      expect(c.id, 'pk-9');
      expect(c.pkgl004id, 'pk-9');
      expect(c.kkgl004id, 'kk-9');
      expect(c.kcName, '高等数学');
      expect(c.ktmcName, '高数A班');
      expect(c.teacher, '王老师');
      expect(c.assistant, '赵助教');
      expect(c.weekday, 1);
      expect(c.sections, [3, 4]);
      expect(c.weeks, {2, 4, 6, 8, 10, 12, 14, 16});
      expect(c.weekText, '第1-16周(双)');
      expect(c.campus, '中关村校区');
      expect(c.classroom, '明德301');
      expect(c.statusText, '停课');
      expect(c.isCancelled, isTrue);
      expect(c.note, '停课一次');
      expect(c.credit, '5.0');
      expect(c.courseType, '必修');
      expect(c.attachments, ['讲义.pdf', '课件.zip']);
      expect(c.startTime.hour, 9);
      expect(c.startTime.minute, 0);
      expect(c.endTime.hour, 9);
      expect(c.endTime.minute, 45);
      expect(c.rawId, 'rec-9');
    });

    test('同名多门课不合并，同 id 重复才去重', () {
      final rawItems = [
        courseRaw({'id': 'a', 'pkgl004id': 'pk-a', 'kkgl004id': 'kk-a', 'kc_name': '同名课', 'js_name': 'A101', 'xqj': '1'}),
        courseRaw({'id': 'b', 'pkgl004id': 'pk-b', 'kkgl004id': 'kk-b', 'kc_name': '同名课', 'js_name': 'B202', 'xqj': '2'}),
        courseRaw({'id': 'a', 'pkgl004id': 'pk-a', 'kkgl004id': 'kk-a', 'kc_name': '同名课', 'js_name': 'A101', 'xqj': '1'}),
      ];
      final courses = parseCourseList(rawItems, weekStartDate: DateTime.utc(2025, 9, 1));
      expect(courses.length, 2);
      expect(courses.map((c) => c.id).toSet(), {'pk-a', 'pk-b'});
      expect(courses.every((c) => c.kcName == '同名课'), isTrue);
    });

    test('调停课覆盖基础课表并去重', () {
      final ws = DateTime.utc(2025, 9, 1);
      final base = parseCourseList([
        courseRaw({'id': 'base-1', 'pkgl004id': 'pk-1', 'kkgl004id': 'kk-1', 'xqj': '1'}),
        courseRaw({'id': 'base-2', 'pkgl004id': 'pk-2', 'kkgl004id': 'kk-2', 'xqj': '2', 'kc_name': '第二门'}),
      ], weekStartDate: ws);
      final adj = parseCourseList([
        courseRaw({
          'id': 'adj-1',
          'pkgl004id': 'pk-1',
          'kkgl004id': 'kk-1',
          'xqj': '1',
          'pkzt_name': '停课',
          'rq': '2025-09-08',
          'djkssj': '08:00',
          'djjssj': '09:40',
        }),
      ], weekStartDate: ws, fromAdjustment: true);
      final merged = mergeAdjustments(base, [...adj, ...adj]);
      expect(merged.length, 2);
      final pk1 = merged.firstWhere((c) => c.pkgl004id == 'pk-1');
      expect(pk1.isCancelled, isTrue);
      expect(pk1.fromAdjustment, isTrue);
      expect(merged.where((c) => c.pkgl004id == 'pk-1').length, 1);
      expect(merged.firstWhere((c) => c.pkgl004id == 'pk-2').isCancelled, isFalse);
    });

    test('diff 忽略列表顺序与服务端时间戳，识别增/改/调停', () {
      final ws = DateTime.utc(2025, 9, 1);
      final fetched = wallDateTime(2025, 9, 1, 8, 0);
      final c1 = parseCourse(courseRaw({'id': 'a', 'pkgl004id': 'pk-a', 'kkgl004id': 'kk-a'}), weekStartDate: ws);
      final c2 = parseCourse(courseRaw({'id': 'b', 'pkgl004id': 'pk-b', 'kkgl004id': 'kk-b', 'kc_name': '另一门', 'xqj': '2'}), weekStartDate: ws);
      final prev = TimetableSnapshot(semesterId: sem1, courses: [c1, c2], fetchedAt: fetched, confirmedEmpty: false, weekStartDate: ws, teachingWeekCount: 16);

      final reordered = TimetableSnapshot(semesterId: sem1, courses: [c2, c1], fetchedAt: fetched.add(const Duration(hours: 1)), confirmedEmpty: false, weekStartDate: ws, teachingWeekCount: 16);
      final diff0 = diffTimetable(prev, reordered, adjustedIds: const []);
      expect(diff0.all, isFalse);

      final changed = c1.copyWith(classroom: '立德505');
      final cancelled = c2.copyWith(statusText: '停课');
      final curr = TimetableSnapshot(semesterId: sem1, courses: [changed, cancelled], fetchedAt: fetched.add(const Duration(hours: 2)), confirmedEmpty: false, weekStartDate: ws, teachingWeekCount: 16);
      final diff1 = diffTimetable(prev, curr, adjustedIds: const []);
      expect(diff1.all, isTrue);
      expect(diff1.timeOrRoomChanged.map((c) => c.id), contains('pk-a'));
      expect(diff1.adjusted.map((c) => c.id), contains('pk-b'));
      expect(diff1.removedIds, isEmpty);

      final diff2 = diffTimetable(prev, prev.copyWith(courses: [c1]), adjustedIds: const []);
      expect(diff2.removedIds, ['pk-b']);
      expect(diff2.all, isTrue);
    });
  });

  group('Repository（注入 fake，零网络）', () {
    test('四学期样本返回课程与调用顺序', () async {
      final transport = FakeTransport();
      final ids = [sem1, sem2, sem3, sem4];
      for (var i = 0; i < ids.length; i++) {
        final sid = ids[i];
        transport.semesters[sid] = {
          'calendar': calendarJson(semMonday(sid), 16),
          'base': {
            'errorCode': 'success',
            'data': [
              courseRaw({'id': 'c-$sid', 'pkgl004id': 'pk-$sid', 'kkgl004id': 'kk-$sid', 'kc_name': '课程$i'}),
            ],
          },
          'adjust': {
            'errorCode': 'success',
            'data': {'items': <dynamic>[], 'rowCount': 0},
          },
        };
      }
      final repo = TimetableRepository(transport: transport, clock: () => DateTime.utc(2026, 9, 10));
      final semesters = await repo.fetchSemesters();
      expect(semesters.map((s) => s.id).toList(), [sem3, sem2, sem1, sem4]);
      for (var i = 0; i < ids.length; i++) {
        final sid = ids[i];
        final snap = await repo.fetchSnapshot(sid);
        expect(snap.semesterId, sid);
        expect(snap.weekStartDate, semMonday(sid));
        expect(snap.teachingWeekCount, 16);
        expect(snap.courses.length, 1);
        expect(snap.courses.first.kcName, '课程$i');
        expect(snap.confirmedEmpty, isFalse);
      }
      final planCall = transport.calls.firstWhere((c) => c.path == pathSearchPlanList);
      expect(planCall.body['dwcheck'], '1');
      final kbCall = transport.calls.firstWhere((c) => c.path == pathSearchOneXskbList);
      expect(kbCall.body['jczy013id'], sem1);
      expect(kbCall.body['pkgl002id'], 'plan-$sem1');
      final adjCall = transport.calls.firstWhere((c) => c.path == pathFindXsdTtkMx);
      expect(adjCall.body['pkgl004idList'], ['pk-$sem1']);
      final calCall = transport.calls.firstWhere((c) => c.path == pathFindWeekCalendar);
      expect(calCall.body['xnxq'], sem1);
    });

    test('仅 errorCode=success 才接受；空数组才 confirmedEmpty', () async {
      final t = FakeTransport();
      final repo = TimetableRepository(transport: t);
      final empty = await repo.fetchSnapshot(sem1);
      expect(empty.confirmedEmpty, isTrue);
      expect(empty.courses, isEmpty);

      t.semesters[sem1] = {
        'calendar': calendarJson(DateTime.utc(2025, 9, 1), 16),
        'base': {'errorCode': 'success', 'data': null},
      };
      final notConfirmed = await repo.fetchSnapshot(sem1);
      expect(notConfirmed.confirmedEmpty, isFalse);
      expect(notConfirmed.courses, isEmpty);

      t.semesters[sem1] = {
        'calendar': calendarJson(DateTime.utc(2025, 9, 1), 16),
        'base': {'errorCode': 'security.httpstatu.401.1006', 'errorMessage': 'HTTP 401', 'data': []},
      };
      await expectLater(
        repo.fetchSnapshot(sem1),
        throwsA(isA<TimetableApiException>().having((e) => e.authFailure, 'authFailure', isTrue)),
      );
    });

    test('多方案时保留第一个并允许注入 selectedPlan', () async {
      final custom = PlanTransport();
      final repo2 = TimetableRepository(transport: custom, selectedPlanId: 'plan-2');
      final snap = await repo2.fetchSnapshot(sem1);
      expect(custom.capturedPlanId, 'plan-2');
      expect(snap.semesterId, sem1);

      final custom2 = PlanTransport();
      final repo3 = TimetableRepository(transport: custom2);
      await repo3.fetchSnapshot(sem1);
      expect(custom2.capturedPlanId, 'plan-1');

      final custom3 = PlanTransport();
      final repo4 = TimetableRepository(transport: custom3, selectedPlanId: 'nope');
      await repo4.fetchSnapshot(sem1);
      expect(custom3.capturedPlanId, 'plan-1');
    });
  });

  group('Storage 隔离与断网保留', () {
    test('账号隔离 + 原子写不存密码', () {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final snapA = TimetableSnapshot(
        semesterId: sem1,
        semesterName: sem1,
        courses: [
          parseCourse(courseRaw({'kc_name': 'A账号课程'}), weekStartDate: DateTime.utc(2025, 9, 1)),
        ],
        fetchedAt: wallDateTime(2025, 9, 1, 8, 0),
        weekStartDate: DateTime.utc(2025, 9, 1),
        teachingWeekCount: 16,
      );
      final snapB = TimetableSnapshot(
        semesterId: sem1,
        courses: [
          parseCourse(courseRaw({'id': 'b', 'pkgl004id': 'pk-b', 'kkgl004id': 'kk-b', 'kc_name': 'B账号课程'}), weekStartDate: DateTime.utc(2025, 9, 1)),
        ],
        fetchedAt: wallDateTime(2025, 9, 1, 9, 0),
        weekStartDate: DateTime.utc(2025, 9, 1),
        teachingWeekCount: 16,
      );
      storage.saveEntry('accountA', sem1, TimetableCacheEntry(snapshot: snapA, baselineEstablished: true, lastRefreshAt: snapA.fetchedAt));
      storage.saveEntry('accountB', sem1, TimetableCacheEntry(snapshot: snapB, baselineEstablished: true, lastRefreshAt: snapB.fetchedAt));
      expect(storage.loadEntry('accountA', sem1)!.snapshot!.courses.first.kcName, 'A账号课程');
      expect(storage.loadEntry('accountB', sem1)!.snapshot!.courses.first.kcName, 'B账号课程');
      expect(storage.loadEntry('accountA', sem1)!.snapshot!.courses.any((c) => c.kcName.contains('B账号')), isFalse);
      expect(storage.loadEntry('accountC', sem1), isNull);

      final files = Directory(p.join(tmp.path, 'tt')).listSync().whereType<File>().toList();
      expect(files, isNotEmpty);
      for (final f in files) {
        expect(f.path.contains('accountA'), isFalse);
        final raw = f.readAsStringSync();
        expect(raw.contains('accountA'), isFalse);
        expect(raw.contains('password'), isFalse);
        expect(f.path.endsWith('.tmp'), isFalse);
      }

      storage.saveEntry('accountA', sem2, TimetableCacheEntry(snapshot: snapA.copyWith(semesterId: sem2), baselineEstablished: true));
      expect(storage.loadEntry('accountA', sem1)!.snapshot!.semesterId, sem1);
      expect(storage.loadEntry('accountA', sem2)!.snapshot!.semesterId, sem2);
    });

    test('自定义日程独立存储/编辑/删除', () {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final item = CustomScheduleItem(
        id: 'c1',
        title: '值班',
        start: wallDateTime(2025, 9, 1, 9, 0),
        end: wallDateTime(2025, 9, 1, 10, 0),
        location: '办公室',
        note: '带电脑',
      );
      storage.upsertCustomItem('accountA', item);
      storage.upsertCustomItem('accountB', item.copyWith(title: 'B的值班'));
      expect(storage.loadCustomItems('accountA').single.title, '值班');
      expect(storage.loadCustomItems('accountB').single.title, 'B的值班');
      storage.upsertCustomItem('accountA', item.copyWith(title: '值班2'));
      expect(storage.loadCustomItems('accountA').single.title, '值班2');
      storage.deleteCustomItem('accountA', 'c1');
      expect(storage.loadCustomItems('accountA'), isEmpty);
      expect(storage.loadCustomItems('accountB').single.title, 'B的值班');
    });
  });

  group('监控状态机', () {
    TimetableSnapshot snap(List<TimetableCourse> courses, {bool empty = false, int hour = 8}) =>
        TimetableSnapshot(
          semesterId: sem3,
          semesterName: '2026-2027-1',
          courses: courses,
          fetchedAt: wallDateTime(2026, 9, 7, hour, 0),
          confirmedEmpty: empty,
          weekStartDate: DateTime.utc(2026, 9, 7),
          teachingWeekCount: 16,
        );

    TimetableCourse course(String id, {String name = '课程', String status = '正常', String room = '立德101', String xqj = '1'}) =>
        parseCourse(
          courseRaw({'id': id, 'pkgl004id': id, 'kkgl004id': 'kk-$id', 'kc_name': name, 'pkzt_name': status, 'js_name': room, 'xqj': xqj}),
          weekStartDate: DateTime.utc(2026, 9, 7),
        );

    test('连续手动刷新和重读缓存不覆盖监控基准、检测时间', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final engine = TimetableMonitorEngine(storage: storage, account: 'u');
      final initial = await engine.evaluate(snap([course('a')]));
      final changed = snap([course('a', room: '明德201')], hour: 10);
      for (var i = 0; i < 2; i++) {
        final entry = storage.loadEntry('u', sem3)!;
        storage.saveEntry('u', sem3, entry.refreshed(changed, monitoring: true));
      }
      final saved = storage.loadEntry('u', sem3)!;
      expect(saved.snapshot!.courses.single.classroom, '明德201');
      expect(saved.lastCheckedAt, initial.entry.lastCheckedAt);
      final result = await engine.evaluate(changed);
      expect(result.events.single.type, TimetableEventType.timeChanged);
      expect(result.entry.monitorBaseline, isNull);
      expect((await engine.evaluate(changed)).events, isEmpty);
    });

    test('同一组删课连续两轮才确认，恢复或缺失集合变化则重置', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final notifications = <String>[];
      TimetableMonitorEngine engine() => TimetableMonitorEngine(
        storage: storage,
        account: 'u',
        onNotify: (_, _, type) async => notifications.add(type),
      );
      final full = snap([course('a'), course('b')]);
      final partial = snap([course('a')]);
      final empty = snap([], empty: true);
      await engine().evaluate(full);
      expect((await engine().evaluate(partial)).needsReview, isTrue);
      expect((await engine().evaluate(full)).needsReview, isFalse);
      expect((await engine().evaluate(partial)).needsReview, isTrue);
      expect((await engine().evaluate(empty)).needsReview, isTrue);
      expect((await engine().evaluate(partial)).needsReview, isTrue);
      expect(notifications, isEmpty);
      final confirmed = await engine().evaluate(partial);
      expect(confirmed.needsReview, isFalse);
      expect(confirmed.entry.snapshot!.courses.single.id, 'a');
      expect((await engine().evaluate(partial)).events, isEmpty);
      expect((await engine().evaluate(empty)).needsReview, isTrue);
      expect((await engine().evaluate(empty)).entry.snapshot!.courses, isEmpty);
      expect(notifications, ['timetable_removed', 'timetable_removed']);
    });

    test('首轮建立基线不通知；空转非空通知新学期已发布且不重复', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final notes = <String>[];
      final now = DateTime.utc(2026, 9, 7, 0, 0);
      TimetableMonitorEngine engine() => TimetableMonitorEngine(
            storage: storage,
            account: 'u',
            clock: () => now,
            onNotify: (t, b, ty) async => notes.add(t),
          );
      final out1 = await engine().evaluate(snap([], empty: true));
      expect(out1.notified, isFalse);
      expect(out1.events, isEmpty);
      expect(out1.baselineEstablished, isTrue);
      expect(out1.entry.baselineWasEmpty, isTrue);
      expect(notes, isEmpty);

      final out2 = await engine().evaluate(snap([course('a')]));
      expect(out2.notified, isTrue);
      expect(notes.single, '新学期课表已发布');
      expect(out2.entry.snapshot!.courses.length, 1);

      final out3 = await engine().evaluate(snap([course('a')]));
      expect(out3.notified, isFalse);
      expect(notes.length, 1);
    });

    test('首轮已有课程不通知；后续增课/改地点/调停分别通知且去重', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final notes = <String>[];
      final now = DateTime.utc(2026, 9, 7, 0, 0);
      TimetableMonitorEngine engine() => TimetableMonitorEngine(
            storage: storage,
            account: 'u',
            clock: () => now,
            onNotify: (t, b, ty) async => notes.add(t),
          );
      final out0 = await engine().evaluate(snap([course('a'), course('b')]));
      expect(out0.notified, isFalse);
      expect(notes, isEmpty);

      final out1 = await engine().evaluate(snap([course('a'), course('b'), course('c')]));
      expect(out1.notified, isTrue);
      expect(notes, ['课表新增课程']);

      final out1b = await engine().evaluate(snap([course('a'), course('b'), course('c')]));
      expect(out1b.notified, isFalse);
      expect(notes.length, 1);

      final out2 = await engine().evaluate(snap([course('a'), course('b', room: '明德202'), course('c')]));
      expect(out2.notified, isTrue);
      expect(notes, ['课表新增课程', '上课时间地点有变']);

      final out3 = await engine().evaluate(snap([course('a'), course('b', room: '明德202', status: '停课'), course('c')]));
      expect(out3.notified, isTrue);
      expect(notes, contains('调停课提醒'));

      final entry = storage.loadEntry('u', sem3)!;
      expect(entry.notifiedFingerprints.length, greaterThanOrEqualTo(3));
      expect(entry.baselineEstablished, isTrue);
    });

    test('删课/整表消失保留旧缓存并标记需复核', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final now = DateTime.utc(2026, 9, 7, 0, 0);
      TimetableMonitorEngine engine() => TimetableMonitorEngine(storage: storage, account: 'u', clock: () => now);
      await engine().evaluate(snap([course('a'), course('b')]));
      final out = await engine().evaluate(snap([course('a')]));
      expect(out.needsReview, isTrue);
      expect(out.entry.needsReview, isTrue);
      final cached = storage.loadEntry('u', sem3)!;
      expect(cached.snapshot!.courses.length, 2);
      expect(cached.needsReview, isTrue);

      final out2 = await engine().evaluate(snap([], empty: true));
      expect(out2.needsReview, isTrue);
      expect(storage.loadEntry('u', sem3)!.snapshot!.courses.length, 2);
    });

    test('未确认空（data null）不视为删课', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final now = DateTime.utc(2026, 9, 7, 0, 0);
      TimetableMonitorEngine engine() => TimetableMonitorEngine(storage: storage, account: 'u', clock: () => now);
      await engine().evaluate(snap([course('a')]));
      final out = await engine().evaluate(snap([], empty: false));
      expect(out.needsReview, isFalse);
      expect(storage.loadEntry('u', sem3)!.snapshot!.courses.length, 1);
    });
  });

  group('调度任务 TimetableMonitorTask', () {
    test('首次成功建立基线，无通知；间隔门控与 force；失败保留旧缓存', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      var now = DateTime.utc(2026, 9, 7, 0, 0);
      final transport = FakeTransport();
      transport.semesters[sem3] = {
        'calendar': calendarJson(DateTime.utc(2026, 9, 7), 16),
        'base': {
          'errorCode': 'success',
          'data': [courseRaw({'id': 'a', 'pkgl004id': 'pk-a', 'kkgl004id': 'kk-a', 'kc_name': '课程A'})],
        },
        'adjust': {'errorCode': 'success', 'data': {'items': <dynamic>[], 'rowCount': 0}},
      };
      final repo = TimetableRepository(transport: transport);
      final notes = <String>[];
      final task = TimetableMonitorTask(
        account: 'u',
        repository: repo,
        storage: storage,
        clock: () => now,
        semesterId: sem3,
        intervalMinutes: 30,
        onNotify: (t, b, ty) async => notes.add(t),
      );
      final r1 = await task.trigger(force: true);
      expect(r1.ok, isTrue);
      expect(r1.notified, isFalse);
      expect(notes, isEmpty);
      expect(r1.nextIntervalMinutes, 30);
      expect(r1.snapshot!.courses.length, 1);

      now = now.add(const Duration(minutes: 5));
      final skipped = await task.trigger();
      expect(skipped.skipped, isTrue);
      expect(skipped.nextIntervalMinutes, 25);

      now = now.add(const Duration(minutes: 25));
      final r2 = await task.trigger();
      expect(r2.skipped, isFalse);
      expect(r2.ok, isTrue);

      transport.failWithOffline = true;
      now = now.add(const Duration(hours: 1));
      final r3 = await task.trigger(force: true);
      expect(r3.ok, isFalse);
      expect(r3.status, 'offline');
      expect(r3.snapshot!.courses.length, 1);
      final cached = storage.loadEntry('u', sem3)!;
      expect(cached.snapshot!.courses.length, 1);
      expect(cached.needsReview, isFalse);
    });

    test('旧缓存不锁定上学期，优先使用服务端本学期标记，否则按日期选择', () async {
      for (final marked in [false, true]) {
        final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt-$marked'));
        storage.saveSemesters('u', [const Semester(id: sem1, name: '旧学期')]);
        final transport = FakeTransport()..markCurrent = marked;
        final task = TimetableMonitorTask(
          account: 'u',
          repository: TimetableRepository(transport: transport),
          storage: storage,
          clock: () => DateTime.utc(2027, 3, 5),
        );
        final result = await task.trigger();
        expect(result.ok, isTrue, reason: result.error);
        expect(result.snapshot!.semesterId, marked ? sem2 : sem4);
        expect((await task.trigger()).skipped, isTrue);
        expect(transport.calls.where((c) => c.path == pathFindSemesterList), hasLength(1));
      }
    });

    test('间隔未到的缓存读取不触发任何拉取', () async {
      final storage = TimetableStorage(rootDir: p.join(tmp.path, 'tt'));
      final snap = TimetableSnapshot(
        semesterId: sem3,
        courses: [parseCourse(courseRaw({'id': 'x'}), weekStartDate: DateTime.utc(2026, 9, 7))],
        fetchedAt: wallDateTime(2026, 9, 7, 8, 0),
        confirmedEmpty: false,
        weekStartDate: DateTime.utc(2026, 9, 7),
        teachingWeekCount: 16,
      );
      storage.saveEntry('u', sem3, TimetableCacheEntry(snapshot: snap, baselineEstablished: true, lastRefreshAt: snap.fetchedAt, lastCheckedAt: DateTime.utc(2026, 9, 7, 0, 10)));
      var fetched = 0;
      final task = TimetableMonitorTask(
        account: 'u',
        repository: TimetableRepository(transport: FakeTransport()),
        storage: storage,
        clock: () => DateTime.utc(2026, 9, 7, 0, 20),
        semesterId: sem3,
        intervalMinutes: 30,
        fetchOverride: (sid, name) async {
          fetched++;
          return snap;
        },
      );
      final r = await task.trigger();
      expect(r.skipped, isTrue);
      expect(fetched, 0);
    });
  });
}
