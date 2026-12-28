import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/account_lifecycle_service.dart';
import 'package:grademonitor/backend/service/new_background_tasks.dart';
import 'package:grademonitor/backend/service/timetable/exam_schedule_service.dart';
import 'package:grademonitor/backend/service/timetable/timetable_models.dart';
import 'package:grademonitor/backend/service/timetable/timetable_time.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/core/service/notification_service.dart';

import 'support/test_storage_isolation.dart';

Map<String, dynamic> _batchResponse(List<Map<String, dynamic>> items) => {
      'errorCode': 'success',
      'data': {'items': items},
    };

Map<String, dynamic> _scheduleResponse(
  List<Map<String, dynamic>> xq1Items,
) =>
    {
      'errorCode': 'success',
      'data': [
        {
          'sjjdcode': '1-1',
          'sjjdname': '第一周上午',
          'xq1': xq1Items,
          'xq2': <dynamic>[],
          'xq3': '',
        },
      ],
    };

Map<String, dynamic> _batchItem({
  String id = 'final-1',
  String semesterId = '2026-2027-1',
  String kind = '期末',
  String name = '期末考试',
}) =>
    {
      'id': id,
      'jczy013id': semesterId,
      'kslb_name': kind,
      'ksmc_name': name,
    };

Map<String, dynamic> _examRecord({
  String id = 'rec-1',
  String courseCode = 'MATH101',
  String classNo = '01',
  String courseName = '微积分CⅠ',
  String start = '2026-12-28 08:00',
  String semesterId = '2026-2027-1',
  String location = '公学一楼202',
  String teacher = '刘双',
  String sessionName = '12月28日周一上午第1场',
  String date = '',
  String seatNo = '',
  String ticketNo = '',
  String conflict = '0',
}) =>
    {
      'id': id,
      'kcbh': courseCode,
      'kth': classNo,
      'kc_name': courseName,
      'kskssj': start,
      if (date.isNotEmpty) 'ksrq': date,
      'kcmc_name': location,
      'skls_name': teacher,
      'ksccmc_name': sessionName,
      'jczy013id': semesterId,
      'zwh': seatNo,
      'zkzh': ticketNo,
      'sfct': conflict,
    };

void main() {
  late Directory tempDir;
  late List<(String, String)> notifications;
  late int transportCalls;
  late bool notificationShouldFail;
  late ExamScheduleService svc;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('exam_schedule_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    CacheStorage.setActiveAccount('20260001');
    svc = ExamScheduleService.instance;
    svc.resetForTest();
    notifications = <(String, String)>[];
    transportCalls = 0;
    notificationShouldFail = false;
    svc.testFlagChecker = (_) => true;
    svc.testCredentialLoader = () => null;
    svc.testNotifier = (title, body) async {
      if (notificationShouldFail) {
        throw StateError('simulated notification failure');
      }
      notifications.add((title, body));
    };
  });

  tearDown(() {
    svc.resetForTest();
    CacheStorage.setActiveAccount(null);
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  ExamTransport successTransport({
    List<Map<String, dynamic>>? records,
    String semesterId = '2026-2027-1',
  }) {
    return ExamFetchTransport((url, body, session) async {
      transportCalls++;
      if (url == ExamScheduleService.batchEndpoint) {
        return _batchResponse([_batchItem(semesterId: semesterId)]);
      }
      return _scheduleResponse(
        records ?? [_examRecord(semesterId: semesterId)],
      );
    });
  }

  group('教学周与时间窗口边界', () {
    test('computeActualTeachingWeek 严格按校历计算，缺失时返回 null', () {
      expect(
        ExamScheduleService.computeActualTeachingWeek(
          startMonday: null,
          nowWall: DateTime(2026, 12, 14, 10, 0),
        ),
        isNull,
      );
      final monday = DateTime(2026, 9, 7);
      expect(
        ExamScheduleService.computeActualTeachingWeek(
          startMonday: monday,
          nowWall: monday.add(const Duration(days: 13 * 7)),
        ),
        14,
      );
    });

    test('仅第 14–18 周且在 08:30–19:30 允许自动检测', () {
      for (final week in <int>[13, 19, 0, -1]) {
        expect(
          svc.shouldAutoFetch(
            currentWeek: week,
            nowWall: DateTime(2026, 12, 7, 10, 0),
            semesterId: '2026-2027-1',
          ),
          isFalse,
        );
      }
      expect(
        svc.shouldAutoFetch(
          currentWeek: null,
          nowWall: DateTime(2026, 12, 14, 10, 0),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );
      for (final week in <int>[14, 15, 16, 17, 18]) {
        expect(
          svc.shouldAutoFetch(
            currentWeek: week,
            nowWall: DateTime(2026, 12, 14, 10, 0),
            semesterId: '2026-2027-1',
          ),
          isTrue,
        );
      }
      // 08:29 / 08:30 / 19:30 / 19:31
      expect(
        svc.shouldAutoFetch(
          currentWeek: 14,
          nowWall: DateTime(2026, 12, 14, 8, 29),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );
      expect(
        svc.shouldAutoFetch(
          currentWeek: 14,
          nowWall: DateTime(2026, 12, 14, 8, 30),
          semesterId: '2026-2027-1',
        ),
        isTrue,
      );
      expect(
        svc.shouldAutoFetch(
          currentWeek: 15,
          nowWall: DateTime(2026, 12, 21, 19, 30),
          semesterId: '2026-2027-1',
        ),
        isTrue,
      );
      expect(
        svc.shouldAutoFetch(
          currentWeek: 16,
          nowWall: DateTime(2026, 12, 28, 19, 31),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );
    });
  });

  group('刷新频率与节流', () {
    test('未获数据时 49 分钟跳过、50 分钟重试；已获数据时 71 小时跳过、72 小时刷新', () async {
      var emptyPhase = true;
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse(
          emptyPhase ? <Map<String, dynamic>>[] : [_examRecord()],
        );
      });

      final t0 = DateTime(2026, 12, 14, 9, 0);
      final r0 = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(r0.status, ExamFetchStatus.empty);
      expect(notifications, isEmpty);

      final r49 = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(minutes: 49)),
      );
      expect(r49.status, ExamFetchStatus.skipped);

      emptyPhase = false;
      final t1 = t0.add(const Duration(minutes: 50));
      final r50 = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t1,
      );
      expect(r50.status, ExamFetchStatus.ok);
      expect(notifications, [('考试日程已出', '微积分CⅠ')]);

      final r71 = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t1.add(const Duration(hours: 71)),
      );
      expect(r71.status, ExamFetchStatus.skipped);

      final r72 = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t1.add(const Duration(hours: 72)),
      );
      expect(r72.status, ExamFetchStatus.ok);
      expect(notifications.length, 1);
    });

    test('缺失凭据也算一次失败尝试并受 50 分钟节流限制', () async {
      svc.testTransport = null;
      svc.testCredentialLoader = () => null;
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final r0 = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(r0.status, ExamFetchStatus.failed);
      expect(r0.errorMessage, contains('缺少登录凭据'));
      expect(svc.failureNotice.value?.message, contains('缺少登录凭据'));
      expect(transportCalls, 0);
      expect(
        svc.shouldAutoFetch(
          currentWeek: 14,
          nowWall: t0.add(const Duration(minutes: 49)),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );

      svc.testCredentialLoader = () => 'pw';
      svc.testTransport = successTransport();
      final skipped = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(minutes: 49)),
      );
      expect(skipped.status, ExamFetchStatus.skipped);
      expect(transportCalls, 0);

      final ok = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(minutes: 50)),
      );
      expect(ok.status, ExamFetchStatus.ok);
      expect(transportCalls, 2);
    });

    test('获取过有效数据后，失败与空结果均保留旧数据且继续按 72 小时节流', () async {
      var mode = 'ok';
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          if (mode == 'throw') throw Exception('network down');
          return _batchResponse([_batchItem()]);
        }
        if (mode == 'empty') return _scheduleResponse([]);
        if (mode == 'fail') {
          return {'errorCode': 'failed', 'errorMessage': 'server error'};
        }
        return _scheduleResponse([_examRecord()]);
      });

      final t0 = DateTime(2026, 12, 14, 9, 0);
      final ok = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(ok.status, ExamFetchStatus.ok);
      expect(svc.itemsForSemester('2026-2027-1').length, 1);

      mode = 'throw';
      final t1 = t0.add(const Duration(hours: 72));
      final failed = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t1,
      );
      expect(failed.status, ExamFetchStatus.failed);
      expect(svc.itemsForSemester('2026-2027-1').length, 1);
      expect(
        svc.shouldAutoFetch(
          currentWeek: 14,
          nowWall: t1.add(const Duration(hours: 71)),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );

      mode = 'empty';
      final t2 = t1.add(const Duration(hours: 72));
      final empty = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t2,
      );
      expect(empty.status, ExamFetchStatus.empty);
      expect(svc.itemsForSemester('2026-2027-1').length, 1);
      expect(notifications.length, 1);
    });

    test('模拟应用重启后从磁盘重新读取仍遵守频率限制与缓存数据', () async {
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(svc.itemsForSemester('2026-2027-1').length, 1);

      svc.clearMemoryCacheForTest();
      expect(svc.itemsForSemester('2026-2027-1').length, 1);
      final skipped = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(minutes: 10)),
      );
      expect(skipped.status, ExamFetchStatus.skipped);
      expect(transportCalls, 2);
    });
  });

  group('批次筛选、解析与异常区分', () {
    test('保留期末和缓考批次，排除期中和补考', () {
      final ids = ExamScheduleService.findFinalBatchIds(
        _batchResponse([
          _batchItem(id: 'mid-1', kind: '期中', name: '期中考试'),
          _batchItem(id: 'final-1'),
          _batchItem(id: 'makeup-1', kind: '补考', name: '补考'),
          _batchItem(id: 'final-2', kind: '期末', name: '延期期末考试'),
          _batchItem(id: 'final-makeup', kind: '期末补考', name: '期末补考'),
          _batchItem(id: 'delay', kind: '缓考', name: '缓考'),
          _batchItem(id: 'final-delay', kind: '期末缓考', name: '期末缓考'),
          Map<String, dynamic>.from(_batchItem())..['id'] = 'final-1',
        ]),
        '2026-2027-1',
      );
      expect(ids, ['final-1', 'final-2', 'delay', 'final-delay']);
    });

    test('合法空数据静默返回，结构异常与非法日期时间抛出 FormatException', () {
      expect(
        ExamScheduleService.parseExamScheduleResponse({'data': <dynamic>[]}),
        isEmpty,
      );
      expect(
        ExamScheduleService.parseExamScheduleResponse(_scheduleResponse([])),
        isEmpty,
      );

      final invalidCases = <Map<String, dynamic>>[
        <String, dynamic>{},
        {'data': 'bad'},
        {
          'data': ['bad-row'],
        },
        {
          'data': [
            {'xq1': 'not-a-list'},
          ],
        },
        _scheduleResponse([
          {'id': '1', 'kc_name': '', 'kskssj': '2026-12-28 08:00'},
        ]),
        _scheduleResponse([
          {'id': '1', 'kc_name': '数学', 'kskssj': ''},
        ]),
        _scheduleResponse([
          {'id': '1', 'kc_name': '数学', 'kskssj': '2026-02-30 08:00'},
        ]),
        _scheduleResponse([
          {'id': '1', 'kc_name': '数学', 'kskssj': '2026-12-28 25:00'},
        ]),
        _scheduleResponse([
          {
            'id': '1',
            'kc_name': '数学',
            'kskssj': '2026-12-28 08:00',
            'jczy013id': '2025-2026-2',
          },
        ]),
      ];
      for (final json in invalidCases) {
        expect(
          () => ExamScheduleService.parseExamScheduleResponse(
            json,
            expectedSemesterId: '2026-2027-1',
          ),
          throwsFormatException,
          reason: '$json',
        );
      }
      expect(
        () => ExamScheduleService.parseExamScheduleResponse(
          _scheduleResponse([
            _examRecord(date: '2026-12-29'),
          ]),
          expectedSemesterId: '2026-2027-1',
        ),
        throwsFormatException,
      );
      expect(
        () => ExamScheduleService.parseExamScheduleResponse(
          _scheduleResponse([
            _examRecord(semesterId: ''),
          ]),
          expectedSemesterId: '2026-2027-1',
        ),
        throwsFormatException,
      );
    });

    test('同课程同课堂不同时间全部保留，完全重复记录去重', () {
      final parsed = ExamScheduleService.parseExamScheduleResponse(
        _scheduleResponse([
          _examRecord(id: 'a', start: '2026-12-28 08:00'),
          _examRecord(id: 'b', start: '2026-12-30 14:00'),
          _examRecord(id: 'a-copy', start: '2026-12-28 08:00'),
        ]),
        expectedSemesterId: '2026-2027-1',
      );
      expect(parsed.length, 2);
      expect(parsed.map((e) => e.start).toList(), [
        wallDateTime(2026, 12, 28, 8, 0),
        wallDateTime(2026, 12, 30, 14, 0),
      ]);
    });

    test('多批次中任一批次失败时不使用残缺结果覆盖已有缓存', () async {
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          return _batchResponse([
            _batchItem(id: 'final-1'),
            _batchItem(id: 'final-2'),
          ]);
        }
        final batchId = body['kwgl001id'];
        if (batchId == 'final-1') {
          return _scheduleResponse([_examRecord(courseName: '微积分CⅠ')]);
        }
        return {'errorCode': 'failed', 'errorMessage': '部分失败'};
      });
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(res.status, ExamFetchStatus.failed);
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
      expect(notifications, isEmpty);
      expect(transportCalls, 3);
    });

    test('响应解析异常明确失败并停止后续写入', () async {
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse([
          _examRecord(start: '2026-02-30 08:00'),
        ]);
      });
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(res.status, ExamFetchStatus.failed);
      expect(res.errorMessage, contains('解析失败'));
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
      expect(notifications, isEmpty);
    });
  });

  group('通知可靠性', () {
    test('首次获取 / 变更通知标题正文固定，课程名去重顿号分隔；无变化不重复', () async {
      var records = <Map<String, dynamic>>[
        _examRecord(courseName: '微积分CⅠ', start: '2026-12-28 08:00'),
        _examRecord(
          id: 'rec-2',
          courseCode: 'ENG101',
          classNo: '02',
          courseName: '大学英语综合Ⅱ',
          start: '2026-12-29 08:00',
        ),
      ];
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse(records);
      });

      final t0 = DateTime(2026, 12, 14, 9, 0);
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(notifications.length, 1);
      expect(notifications.first.$1, '考试日程已出');
      expect(notifications.first.$2, '微积分CⅠ、大学英语综合Ⅱ');

      // 72 小时后无变化
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(hours: 72)),
      );
      expect(notifications.length, 1);

      // 地点变更 + 新增课程
      records = [
        _examRecord(
          id: 'id-changed',
          courseName: '微积分CⅠ',
          start: '2026-12-28 08:00',
          location: '公学二楼101',
        ),
        _examRecord(
          id: 'rec-2',
          courseCode: 'ENG101',
          classNo: '02',
          courseName: '大学英语综合Ⅱ',
          start: '2026-12-29 08:00',
        ),
        _examRecord(
          id: 'rec-3',
          courseCode: 'ECO101',
          classNo: '03',
          courseName: '经济学原理I',
          start: '2026-12-30 14:00',
        ),
      ];
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(hours: 144)),
      );
      expect(notifications.length, 2);
      expect(notifications.last.$1, '考试安排有变更');
      expect(
        notifications.last.$2.split('、').toSet(),
        {'微积分CⅠ', '经济学原理I'},
      );
    });

    test('排考记录 ID 变化但业务信息不变不误报；课程删除会报告课程名', () {
      final a = ExamScheduleItem(
        id: 'old-id',
        courseCode: 'MATH101',
        classNo: '01',
        courseName: '数学',
        examName: '期末考试',
        start: DateTime(2026, 12, 28, 8, 0),
        location: '公学202',
        teacher: '刘双',
        sessionName: '第1场',
        semesterId: '2026-2027-1',
      );
      final b = ExamScheduleItem(
        id: 'new-id',
        courseCode: 'MATH101',
        classNo: '01',
        courseName: '数学',
        examName: '期末考试',
        start: DateTime(2026, 12, 28, 8, 0),
        location: '公学202',
        teacher: '刘双',
        sessionName: '第1场',
        semesterId: '2026-2027-1',
      );
      expect(
        ExamScheduleService.buildNotification(
          hadPreviousData: true,
          previousItems: [a],
          nextItems: [b],
        ),
        isNull,
      );
      expect(
        ExamScheduleService.buildNotification(
          hadPreviousData: true,
          previousItems: [a],
          nextItems: const <ExamScheduleItem>[],
        ),
        (title: '考试安排有变更', body: '数学'),
      );
    });

    test('通知发送失败会持久化待发送，下次仅重试通知且不重新请求教务接口', () async {
      notificationShouldFail = true;
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(res.status, ExamFetchStatus.ok);
      expect(notifications, isEmpty);
      expect(svc.pendingNotificationCountForTest(), 1);
      final callsAfterFetch = transportCalls;

      final cache = jsonDecode(File(CacheStorage.getAccountFilePath(
        'exam_schedule_cache.json', account: '20260001',
      )).readAsStringSync());
      expect(cache['2026-2027-1']['pendingNotifications'][0]['dateIso'], '2026-12-28');

      // 模拟重启后仍可恢复待发送通知
      svc.clearMemoryCacheForTest();
      expect(svc.pendingNotificationCountForTest(), 1);
      notificationShouldFail = false;
      await svc.flushPendingNotifications();
      expect(notifications, [('考试日程已出', '微积分CⅠ')]);
      expect(svc.pendingNotificationCountForTest(), 0);
      expect(transportCalls, callsAfterFetch);

      // 重复 flush 不重复通知
      await svc.flushPendingNotifications();
      expect(notifications.length, 1);
    });

    test('账号切换 / 检测开关关闭后不会继续发送失效通知', () async {
      notificationShouldFail = true;
      svc.testTransport = successTransport();
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(svc.pendingNotificationCountForTest(), 1);

      svc.onAccountChanged(previousAccount: '20260001');
      expect(svc.pendingNotificationCountForTest(), 0);
      notificationShouldFail = false;
      await svc.flushPendingNotifications(account: '20260001');
      expect(notifications, isEmpty);

      // 检测 Flag 关闭时既不发送，也不重新拉取
      svc.testFlagChecker = (flag) => flag != 'Flag-1119';
      final skipped = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 16, 9, 0),
      );
      expect(skipped.status, ExamFetchStatus.skipped);
      await svc.flushPendingNotifications();
      expect(notifications, isEmpty);
    });

    test('检测开关在请求期间关闭时结果被丢弃且不通知', () async {
      final gate = Completer<void>();
      var transportEnabled = true;
      svc.testFlagChecker = (flag) {
        if (flag != 'Flag-1119') return true;
        return transportEnabled;
      };
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          await gate.future;
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse([_examRecord()]);
      });
      final future = svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      await Future<void>.delayed(Duration.zero);
      transportEnabled = false;
      svc.onFlagsChanged();
      gate.complete();
      final res = await future;
      expect(res.status, ExamFetchStatus.skipped);
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
      expect(notifications, isEmpty);
    });
  });

  group('并发、超时与账号生命周期', () {
    test('跨 isolate / 跨进程锁已占用时跳过，不重复发起请求', () async {
      final lockFile = File(
        CacheStorage.getAccountFilePath(
          'exam_schedule.lock',
          account: '20260001',
        ),
      );
      lockFile.parent.createSync(recursive: true);
      lockFile.createSync(exclusive: true);
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final skipped = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(skipped.status, ExamFetchStatus.skipped);
      expect(transportCalls, 0);

      lockFile.deleteSync();
      final ok = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(ok.status, ExamFetchStatus.ok);
      expect(transportCalls, 2);
    });

    test('当前激活账号不匹配时拒绝请求，避免串用其他账号凭据', () async {
      CacheStorage.setActiveAccount('20260002');
      svc.testTransport = successTransport();
      final res = await svc.maybeAutoFetch(
        account: '20260001',
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(res.status, ExamFetchStatus.skipped);
      expect(transportCalls, 0);
    });

    test('前台后台同时触发只执行一次请求', () async {
      final gate = Completer<void>();
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          await gate.future;
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse([_examRecord()]);
      });
      final first = svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      final second = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(second.status, ExamFetchStatus.skipped);
      gate.complete();
      expect((await first).status, ExamFetchStatus.ok);
      expect(transportCalls, 2);
    });

    test('请求超时后失效，迟到响应不得写缓存/通知，且超时计入 50 分钟节流', () async {
      svc.testOverallTimeout = const Duration(milliseconds: 40);
      final gate = Completer<Map<String, dynamic>>();
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          return gate.future;
        }
        return _scheduleResponse([_examRecord()]);
      });
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(res.status, ExamFetchStatus.failed);
      expect(res.errorMessage, contains('超时'));
      gate.complete(_batchResponse([_batchItem()]));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
      expect(notifications, isEmpty);
      expect(
        svc.shouldAutoFetch(
          currentWeek: 14,
          nowWall: t0.add(const Duration(minutes: 49)),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );
    });

    test('请求期间退出登录 / 切换账号 A→B→A，旧请求失效且不串数据', () async {
      final gate = Completer<void>();
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          await gate.future;
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse([_examRecord(courseName: '账号A课程')]);
      });
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final first = svc.maybeAutoFetch(
        account: '20260001',
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      await Future<void>.delayed(Duration.zero);
      CacheStorage.setActiveAccount('20260002');
      svc.onAccountChanged(previousAccount: '20260001');
      CacheStorage.setActiveAccount('20260001');
      svc.onAccountChanged(previousAccount: '20260002');
      gate.complete();
      final res = await first;
      expect(res.status, ExamFetchStatus.skipped);
      expect(svc.itemsForSemester('2026-2027-1', account: '20260001'), isEmpty);
      expect(notifications, isEmpty);

      // 旧请求结束后新请求可正常执行
      svc.testTransport = successTransport(records: [
        _examRecord(courseName: '账号A课程'),
      ]);
      final ok = await svc.maybeAutoFetch(
        account: '20260001',
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(minutes: 50)),
      );
      expect(ok.status, ExamFetchStatus.ok);
      expect(svc.itemsForSemester('2026-2027-1', account: '20260001').length, 1);
    });

    test('账号生命周期 bumpSessionEpoch 接入考试服务失效链路', () async {
      final gate = Completer<void>();
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          await gate.future;
          return _batchResponse([_batchItem()]);
        }
        return _scheduleResponse([_examRecord()]);
      });
      final future = svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      await Future<void>.delayed(Duration.zero);
      AccountLifecycleService.instance.bumpSessionEpoch();
      CacheStorage.setActiveAccount(null);
      gate.complete();
      final res = await future;
      expect(res.status, ExamFetchStatus.skipped);
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
      expect(notifications, isEmpty);
    });

    test('不同账号缓存严格隔离', () async {
      svc.testTransport = successTransport(records: [
        _examRecord(courseName: '账号A课程'),
      ]);
      final resA = await svc.maybeAutoFetch(
        account: '20260001',
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 10, 0),
      );
      expect(resA.status, ExamFetchStatus.ok);
      expect(
        svc.itemsForSemester('2026-2027-1', account: '20260001').length,
        1,
      );
      expect(
        svc.itemsForSemester('2026-2027-1', account: 'accountB'),
        isEmpty,
      );
    });

    test('缓存损坏与写入失败均安全降级，不崩溃', () async {
      final cachePath = CacheStorage.getAccountFilePath(
        'exam_schedule_cache.json',
        account: '20260001',
      );
      File(cachePath).parent.createSync(recursive: true);
      File(cachePath).writeAsStringSync('{broken-json');
      svc.clearMemoryCacheForTest();
      svc.testTransport = successTransport();
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
      final ok = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(ok.status, ExamFetchStatus.ok);

      // 写入失败：把缓存路径替换为目录，使原子写抛异常
      final secondDir =
          Directory.systemTemp.createTempSync('exam_schedule_write_fail_');
      addTearDown(() {
        if (secondDir.existsSync()) secondDir.deleteSync(recursive: true);
      });
      CacheStorage.testDataDirOverride = secondDir.path;
      CacheStorage.resetDataDirCache();
      CacheStorage.setActiveAccount('20260002');
      final dirAtCachePath = Directory(
        CacheStorage.getAccountFilePath(
          'exam_schedule_cache.json',
          account: '20260002',
        ),
      )..createSync(recursive: true);
      expect(dirAtCachePath.existsSync(), isTrue);
      svc.testTransport = successTransport(records: [
        _examRecord(courseName: '写入失败课程'),
      ]);
      final writeFail = await svc.maybeAutoFetch(
        account: '20260002',
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 10, 0),
      );
      expect(writeFail.status, ExamFetchStatus.ok);
      expect(
        svc.itemsForSemester('2026-2027-1', account: '20260002').length,
        1,
      );
    });

    test('测试环境未注入传输/通知依赖时明确失败，不回退生产实现', () async {
      svc.testTransport = null;
      svc.testCredentialLoader = () => 'pw';
      svc.testNotifier = (_, _) async {};
      await expectLater(
        svc.maybeAutoFetch(
          semesterId: '2026-2027-1',
          currentWeek: 14,
          nowWall: DateTime(2026, 12, 14, 9, 0),
        ),
        throwsA(isA<ExamDependencyNotInjected>()),
      );

      // 传输已注入但通知未注入
      svc.testNotifier = null;
      svc.testTransport = successTransport();
      await expectLater(
        svc.maybeAutoFetch(
          semesterId: '2026-2027-1',
          currentWeek: 14,
          nowWall: DateTime(2026, 12, 14, 9, 50),
        ),
        throwsA(isA<ExamDependencyNotInjected>()),
      );
    });
  });

  group('独立后台调度与远程 Flag', () {
    TimetableStorage storageWithCalendar({
      required DateTime nowWall,
      int teachingWeekCount = 16,
    }) {
      final storage = TimetableStorage();
      final snapshot = TimetableSnapshot(
        semesterId: '2026-2027-1',
        semesterName: '2026-2027-1',
        courses: const <TimetableCourse>[],
        fetchedAt: wallDateTime(2026, 9, 7, 8, 0),
        confirmedEmpty: true,
        weekStartDate: wallDateTime(2026, 9, 7, 0, 0),
        teachingWeekCount: teachingWeekCount,
      );
      storage.saveEntry(
        '20260001',
        '2026-2027-1',
        TimetableCacheEntry(snapshot: snapshot),
      );
      return storage;
    }

    test('不打开课表页面时，后台入口也能依据真实校历独立完成检测', () async {
      final storage = storageWithCalendar(nowWall: DateTime(2026, 12, 9, 10, 0));
      svc.testTransport = successTransport();
      // 2026-12-09 为第 14 周星期三
      final res = await ExamScheduleService.instance.runBackgroundCheck(
        account: '20260001',
        password: 'pw',
        nowWall: DateTime(2026, 12, 9, 10, 0),
        timetableStorage: storage,
      );
      expect(res.calendarAvailable, isTrue);
      expect(res.result.status, ExamFetchStatus.ok);
      expect(transportCalls, 2);
      expect(
        ExamScheduleService.instance
            .itemsForSemester('2026-2027-1', account: '20260001')
            .length,
        1,
      );

      // 统一后台任务静态入口同样可触发
      transportCalls = 0;
      final cacheFile = File(
        CacheStorage.getAccountFilePath(
          'exam_schedule_cache.json',
          account: '20260001',
        ),
      );
      if (cacheFile.existsSync()) cacheFile.deleteSync();
      svc.resetForTest();
      svc.testFlagChecker = (_) => true;
      svc.testCredentialLoader = () => null;
      svc.testNotifier = (title, body) async => notifications.add((title, body));
      svc.testTransport = successTransport();
      final delay = await NewBackgroundTasks.runExamScheduleTask(
        account: '20260001',
        password: 'pw',
        nowWall: DateTime(2026, 12, 9, 10, 0),
        timetableStorage: storage,
      );
      expect(delay, isNotNull);
      expect(transportCalls, 2);
    });

    test('第 13 周或校历缺失时暂停自动检测，不发起网络请求', () async {
      final storage =
          storageWithCalendar(nowWall: DateTime(2026, 12, 2, 10, 0));
      svc.testTransport = successTransport();
      // 2026-12-02 为第 13 周
      final week13 = await svc.runBackgroundCheck(
        account: '20260001',
        password: 'pw',
        nowWall: DateTime(2026, 12, 2, 10, 0),
        timetableStorage: storage,
      );
      expect(week13.result.status, ExamFetchStatus.skipped);
      expect(week13.calendarAvailable, isTrue);
      expect(transportCalls, 0);

      final emptyStorage = TimetableStorage(
        rootDir: '${tempDir.path}/empty_timetable',
      );
      final missing = await svc.runBackgroundCheck(
        account: '20260001',
        password: 'pw',
        nowWall: DateTime(2026, 12, 9, 10, 0),
        timetableStorage: emptyStorage,
      );
      expect(missing.result.status, ExamFetchStatus.skipped);
      expect(missing.calendarAvailable, isFalse);
      expect(missing.nextDelay, isNotNull);
      expect(transportCalls, 0);
    });

    test('Flag-1119 关闭时后台入口跳过且重排为无任务；开启后恢复检测', () async {
      final storage = storageWithCalendar(nowWall: DateTime(2026, 12, 9, 10, 0));
      FeatureGatesStorage.setGate('Flag-1119', false);
      svc.testTransport = successTransport();
      final delay = await NewBackgroundTasks.runExamScheduleTask(
        account: '20260001',
        password: 'pw',
        nowWall: DateTime(2026, 12, 9, 10, 0),
        timetableStorage: storage,
      );
      expect(delay, isNull);
      expect(transportCalls, 0);

      FeatureGatesStorage.setGate('Flag-1119', true);
      final resumed = await NewBackgroundTasks.runExamScheduleTask(
        account: '20260001',
        password: 'pw',
        nowWall: DateTime(2026, 12, 9, 10, 0),
        timetableStorage: storage,
      );
      expect(resumed, isNotNull);
      expect(transportCalls, 2);
    });

    test('Flag-1119 与 Flag-1120 独立：关闭显示不清空缓存，关闭检测停止请求', () async {
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      final before = svc.itemsForSemester('2026-2027-1');
      expect(before.length, 1);

      // 关闭显示 Flag（由 UI 层读取），服务缓存保持不变，且检测仍可继续
      FeatureGatesStorage.setGate('Flag-1120', false);
      expect(svc.itemsForSemester('2026-2027-1').length, 1);
      final stillDetect = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(hours: 72)),
      );
      expect(stillDetect.status, ExamFetchStatus.ok);

      // 关闭检测 Flag 后检测入口跳过
      FeatureGatesStorage.setGate('Flag-1119', false);
      svc.testFlagChecker = (flag) => FeatureGatesStorage.gateEnabled(flag);
      final callsBefore = transportCalls;
      final skipped = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 20, 9, 0),
      );
      expect(skipped.status, ExamFetchStatus.skipped);
      expect(transportCalls, callsBefore);
      // 关闭检测仍保留既有缓存数据供显示开关独立控制
      expect(svc.itemsForSemester('2026-2027-1').length, 1);
    });
  });

  group('三审整改专项', () {
    test('获取锁后重读磁盘复核资格，避免前后台串行重复请求', () async {
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      svc.testAfterLockAcquired = () async {
        final path = CacheStorage.getAccountFilePath(
          'exam_schedule_cache.json',
          account: '20260001',
        );
        CacheStorage.atomicWriteJson(path, <String, dynamic>{
          '2026-2027-1': <String, dynamic>{
            'semesterId': '2026-2027-1',
            'lastFetchAt': t0.toIso8601String(),
            'hasData': true,
            'items': <dynamic>[],
            'pendingNotifications': <dynamic>[],
          },
        });
      };
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(res.status, ExamFetchStatus.skipped);
      expect(transportCalls, 0);
    });

    test('过期锁被接管后，旧任务释放不得删除新锁', () async {
      final lockPath = CacheStorage.getAccountFilePath(
        'exam_schedule.lock',
        account: '20260001',
      );
      final file = File(lockPath);
      final oldLock = svc.debugAcquireProcessLock('20260001');
      expect(oldLock, isNotNull);
      expect(file.existsSync(), isTrue);
      file.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 11)),
      );
      final newLock = svc.debugAcquireProcessLock('20260001');
      expect(newLock, isNotNull);
      final ownerBefore = file.readAsStringSync().trim();
      expect(ownerBefore, isNotEmpty);

      svc.debugReleaseProcessLock(oldLock);
      expect(file.existsSync(), isTrue);
      expect(file.readAsStringSync().trim(), ownerBefore);

      svc.debugReleaseProcessLock(newLock);
      expect(file.existsSync(), isFalse);
    });

    test('请求发出前持久化检测时间，进程终止后重启仍受节流限制', () async {
      final gate = Completer<Map<String, dynamic>>();
      svc.testTransport = ExamFetchTransport((url, body, session) async {
        transportCalls++;
        if (url == ExamScheduleService.batchEndpoint) {
          return gate.future;
        }
        return _scheduleResponse([_examRecord()]);
      });
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final future = svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      await Future<void>.delayed(Duration.zero);
      final cachePath = CacheStorage.getAccountFilePath(
        'exam_schedule_cache.json',
        account: '20260001',
      );
      expect(File(cachePath).existsSync(), isTrue);
      expect(File(cachePath).readAsStringSync(), contains(t0.toIso8601String()));

      // 模拟进程终止后重启：丢弃内存状态，直接读取磁盘节流记录。
      svc.onAccountChanged(previousAccount: '20260001');
      svc.clearMemoryCacheForTest();
      expect(
        svc.shouldAutoFetch(
          currentWeek: 14,
          nowWall: t0.add(const Duration(minutes: 49)),
          semesterId: '2026-2027-1',
        ),
        isFalse,
      );

      gate.complete(_batchResponse([_batchItem()]));
      final res = await future;
      expect(res.status, ExamFetchStatus.skipped);
      expect(svc.itemsForSemester('2026-2027-1'), isEmpty);
    });

    test('通知投递失败/权限关闭保留待发，明确跳过才结束该条通知', () async {
      svc.testNotifier = null;
      var status = NotificationDeliveryStatus.permissionDenied;
      final attempts = <String>[];
      svc.testNotifierWithResult = (title, body) async {
        attempts.add(body);
        return status;
      };
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(res.status, ExamFetchStatus.ok);
      expect(svc.pendingNotificationCountForTest(), 1);

      status = NotificationDeliveryStatus.failed;
      await svc.flushPendingNotifications();
      expect(svc.pendingNotificationCountForTest(), 1);

      status = NotificationDeliveryStatus.disabled;
      await svc.flushPendingNotifications();
      expect(svc.pendingNotificationCountForTest(), 0);
      expect(attempts.length, 3);
    });

    test('通知发送期间退出登录，迟到回调不得写回缓存', () async {
      final gate = Completer<void>();
      svc.testNotifier = (title, body) async {
        await gate.future;
      };
      svc.testTransport = successTransport();
      final future = svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      CacheStorage.setActiveAccount(null);
      svc.onAccountChanged(previousAccount: '20260001');
      gate.complete();
      final res = await future;
      expect(res.status, ExamFetchStatus.ok);

      CacheStorage.setActiveAccount('20260001');
      expect(
        svc.pendingNotificationCountForTest(
          semesterId: '2026-2027-1',
          account: '20260001',
        ),
        0,
      );
    });

    test('通知发送期间关闭检测 Flag，队列清空后旧回调返回不崩溃', () async {
      final gate = Completer<void>();
      svc.testNotifier = (title, body) async {
        await gate.future;
      };
      svc.testTransport = successTransport();
      final future = svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      svc.testFlagChecker = (flag) => flag != 'Flag-1119';
      svc.onFlagsChanged();
      gate.complete();
      final res = await future;
      expect(res.status, ExamFetchStatus.ok);
      expect(svc.pendingNotificationCountForTest(), 0);
    });

    test('通知投递超时不误判考试拉取失败，迟到回调不得移除待发通知', () async {
      final gate = Completer<void>();
      svc.testNotifyTimeout = const Duration(milliseconds: 40);
      svc.testNotifier = null;
      svc.testNotifierWithResult = (title, body) async {
        await gate.future;
        return NotificationDeliveryStatus.delivered;
      };
      svc.testTransport = successTransport();
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(res.status, ExamFetchStatus.ok);
      expect(svc.failureNotice.value, isNull);
      expect(svc.pendingNotificationCountForTest(), 1);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(svc.pendingNotificationCountForTest(), 1);
    });

    test('持久化失败时暂不投递通知，恢复后仅通知一次且重启不重复', () async {
      final blockedDir =
          Directory.systemTemp.createTempSync('exam_write_block_');
      addTearDown(() {
        if (blockedDir.existsSync()) blockedDir.deleteSync(recursive: true);
      });
      CacheStorage.testDataDirOverride = blockedDir.path;
      CacheStorage.resetDataDirCache();
      CacheStorage.setActiveAccount('20260001');
      final cachePath = CacheStorage.getAccountFilePath(
        'exam_schedule_cache.json',
        account: '20260001',
      );
      Directory(cachePath).createSync(recursive: true);
      svc.clearMemoryCacheForTest();
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(res.status, ExamFetchStatus.ok);
      expect(notifications, isEmpty);
      expect(svc.pendingNotificationCountForTest(), 1);

      // 修复磁盘路径并模拟重启：此前未投递，重启后仅正常通知一次。
      Directory(cachePath).deleteSync(recursive: true);
      svc.clearMemoryCacheForTest();
      final retry = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(retry.status, ExamFetchStatus.ok);
      expect(notifications, [('考试日程已出', '微积分CⅠ')]);

      svc.clearMemoryCacheForTest();
      final later = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0.add(const Duration(hours: 72)),
      );
      expect(later.status, ExamFetchStatus.ok);
      expect(notifications.length, 1);
    });

    test('持久化失败后恢复写盘时，同一进程可补发并清空待发通知', () async {
      final blockedDir =
          Directory.systemTemp.createTempSync('exam_dirty_retry_');
      addTearDown(() {
        if (blockedDir.existsSync()) blockedDir.deleteSync(recursive: true);
      });
      CacheStorage.testDataDirOverride = blockedDir.path;
      CacheStorage.resetDataDirCache();
      CacheStorage.setActiveAccount('20260001');
      final cachePath = CacheStorage.getAccountFilePath(
        'exam_schedule_cache.json',
        account: '20260001',
      );
      Directory(cachePath).createSync(recursive: true);
      svc.clearMemoryCacheForTest();
      svc.testTransport = successTransport();
      final res = await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: DateTime(2026, 12, 14, 9, 0),
      );
      expect(res.status, ExamFetchStatus.ok);
      expect(notifications, isEmpty);
      expect(svc.pendingNotificationCountForTest(), 1);

      Directory(cachePath).deleteSync(recursive: true);
      await svc.flushPendingNotifications();
      expect(notifications, [('考试日程已出', '微积分CⅠ')]);
      expect(svc.pendingNotificationCountForTest(), 0);
    });

    test('历史待发送通知仅在当前学期第 14–18 周重试，过期学期被清理', () async {
      notificationShouldFail = true;
      svc.testTransport = successTransport();
      final t0 = DateTime(2026, 12, 14, 9, 0);
      await svc.maybeAutoFetch(
        semesterId: '2026-2027-1',
        currentWeek: 14,
        nowWall: t0,
      );
      expect(
        svc.pendingNotificationCountForTest(semesterId: '2026-2027-1'),
        1,
      );
      notificationShouldFail = false;

      await svc.flushPendingNotifications(
        semesterId: '2026-2027-1',
        currentWeek: 13,
      );
      expect(notifications, isEmpty);
      expect(
        svc.pendingNotificationCountForTest(semesterId: '2026-2027-1'),
        1,
      );

      await svc.flushPendingNotifications(
        semesterId: '2026-2027-2',
        currentWeek: 14,
      );
      expect(notifications, isEmpty);
      expect(
        svc.pendingNotificationCountForTest(semesterId: '2026-2027-1'),
        0,
      );
    });
  });
}
