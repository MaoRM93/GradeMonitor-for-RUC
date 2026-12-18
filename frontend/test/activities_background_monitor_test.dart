import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_background_monitor.dart';
import 'package:grademonitor/backend/service/activities/activity_filter.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_service.dart';
import 'package:grademonitor/backend/service/activities/activity_store.dart';
import 'package:grademonitor/backend/service/activities/activity_transport.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';

class _FakeBgTransport implements ActivityTransport {
  final List<({String method, String path, Map<String, String>? body})> calls = [];
  Map<String, dynamic> Function(int page)? onList;
  Map<String, dynamic> Function(String aid)? onRegistInfo;

  @override
  Future<ActivityHttpResp> get(String path, {Map<String, String>? query}) async {
    calls.add((method: 'GET', path: path, body: query));
    if (path == '/v2/getlist') {
      final page = int.tryParse(query?['page'] ?? '1') ?? 1;
      return ActivityHttpResp(
        statusCode: 200,
        body: jsonEncode(onList?.call(page) ?? {'code': 0, 'data': {'count': 0, 'data': []}}),
      );
    }
    return ActivityHttpResp(statusCode: 404, body: '{}');
  }

  @override
  Future<ActivityHttpResp> postForm(String path, Map<String, String> body) async {
    calls.add((method: 'POST', path: path, body: body));
    if (path == '/Regist/Info') {
      final aid = body['aid'] ?? '';
      return ActivityHttpResp(
        statusCode: 200,
        body: jsonEncode(onRegistInfo?.call(aid) ?? {'code': 1, 'data': '名额已满'}),
      );
    }
    return ActivityHttpResp(statusCode: 404, body: '{}');
  }

  @override
  Future<Uint8List> getBytes(String path, {int maxBytes = 6 * 1024 * 1024}) async =>
      Uint8List(0);

  @override
  void close() {}
}

void main() {
  group('FeatureGate Flag-1107', () {
    test('Flag-1107 默认开启且保留在 serverModules 中', () {
      expect(FeatureGatesStorage.defaultGatesOff.contains('Flag-1107'), isFalse);
      expect(FeatureGatesStorage.serverModules.contains('Flag-1107'), isTrue);
      expect(FeatureGateService.instance.isEnabled(FeatureGateService.flag1107ActivitiesMonitor), isTrue);
    });
  });

  group('时间窗口与调度间隔', () {
    test('08:30 前与 18:30 后不在监控窗口内', () {
      // 北京时间 08:29 = UTC 00:29
      expect(ActivityBackgroundMonitor.isWithinMonitorWindow(DateTime.utc(2026, 5, 1, 0, 29)), isFalse);
      // 北京时间 08:30 = UTC 00:30
      expect(ActivityBackgroundMonitor.isWithinMonitorWindow(DateTime.utc(2026, 5, 1, 0, 30)), isTrue);
      // 北京时间 18:30 = UTC 10:30
      expect(ActivityBackgroundMonitor.isWithinMonitorWindow(DateTime.utc(2026, 5, 1, 10, 30)), isTrue);
      // 北京时间 18:31 = UTC 10:31
      expect(ActivityBackgroundMonitor.isWithinMonitorWindow(DateTime.utc(2026, 5, 1, 10, 31)), isFalse);
    });

    test('新讲座轮询间隔在 40～50 分钟之间，候补为 30 分钟', () {
      final now = DateTime.utc(2026, 5, 1, 2, 0); // 北京时间 10:00
      for (var i = 0; i < 20; i++) {
        final nextNew = ActivityBackgroundMonitor.computeNextNewLectureAt(now, random: Random(i));
        final diff = nextNew.difference(now).inMinutes;
        expect(diff, inInclusiveRange(40, 50));
      }
      final nextWait = ActivityBackgroundMonitor.computeNextWaitlistAt(now);
      expect(nextWait.difference(now).inMinutes, 30);
    });
  });

  group('新讲座差量轮询', () {
    test('首次建立基线不通知，无新增仅请求一次列表，有新增通知且跨轮去重', () async {
      final transport = _FakeBgTransport();
      final service = ActivityService(
        transport: transport,
        account: 'u1',
        clock: () => DateTime.utc(2026, 5, 1, 2, 0),
      );
      const sub = ActivitySubscription(newLectureEnabled: true);

      transport.onList = (_) => {
            'code': 0,
            'data': {
              'count': 1,
              'data': [
                {'aid': '101', 'name': '历史讲座A', 'time': '2026-05-02 14:00', 'place': '明德堂'}
              ],
            },
          };

      // 第 1 轮：建立基线，不通知
      final r1 = await ActivityBackgroundMonitor.pollNewLectures(
        service: service,
        state: const ActivityBackgroundState(),
        subscription: sub,
        now: DateTime.utc(2026, 5, 1, 2, 0),
      );
      expect(r1.state.baselineEstablished, isTrue);
      expect(r1.state.knownAids, {'101'});
      expect(r1.notifications, isEmpty);
      expect(transport.calls.length, 1);

      // 未到下次执行时间，不发请求
      final rEarly = await ActivityBackgroundMonitor.pollNewLectures(
        service: service,
        state: r1.state,
        subscription: sub,
        now: DateTime.utc(2026, 5, 1, 2, 10),
      );
      expect(rEarly.notifications, isEmpty);
      expect(transport.calls.length, 1);

      // 第 2 轮：无新增，仅请求一次列表
      final r2 = await ActivityBackgroundMonitor.pollNewLectures(
        service: service,
        state: r1.state,
        subscription: sub,
        now: r1.state.nextNewLectureAt!,
      );
      expect(r2.notifications, isEmpty);
      expect(transport.calls.length, 2);

      // 第 3 轮：新增 102，触发通知
      transport.onList = (_) => {
            'code': 0,
            'data': {
              'count': 2,
              'data': [
                {'aid': '102', 'name': '新讲座B', 'time': '2026-05-03 14:00', 'place': '逸夫楼'},
                {'aid': '101', 'name': '历史讲座A', 'time': '2026-05-02 14:00', 'place': '明德堂'},
              ],
            },
          };
      final r3 = await ActivityBackgroundMonitor.pollNewLectures(
        service: service,
        state: r2.state,
        subscription: sub,
        now: r2.state.nextNewLectureAt!,
      );
      expect(r3.notifications.length, 1);
      expect(r3.notifications.first.aid, '102');
      expect(r3.notifications.first.title, contains('新讲座B'));

      // 第 4 轮：重复出现 102 不再通知
      final r4 = await ActivityBackgroundMonitor.pollNewLectures(
        service: service,
        state: r3.state,
        subscription: sub,
        now: r3.state.nextNewLectureAt!,
      );
      expect(r4.notifications, isEmpty);
    });
  });

  group('候补余位监控', () {
    test('满员->可报名通知，连续可报名不重复，再次满员后释放可再通知，已报名移除', () async {
      final transport = _FakeBgTransport();
      final service = ActivityService(
        transport: transport,
        account: 'u1',
        clock: () => DateTime.utc(2026, 5, 1, 2, 0),
      );

      var state = ActivityBackgroundState(
        waitlistItems: {
          '201': WaitlistEntry(
            aid: '201',
            name: '热门讲座',
            lastState: RegistrationState.full,
            addedAt: DateTime.utc(2026, 5, 1, 1, 0),
          ),
        },
      );

      // 1. 满员 -> 可报名：触发通知
      transport.onRegistInfo = (_) => {'code': 2, 'data': '我要报名', 'msg': '剩余1个名额'};
      final r1 = await ActivityBackgroundMonitor.pollWaitlist(
        service: service,
        state: state,
        now: DateTime.utc(2026, 5, 1, 2, 0),
      );
      expect(r1.notifications.length, 1);
      expect(r1.notifications.first.title, '讲座有余位了');
      expect(r1.state.waitlistItems['201']?.lastState, RegistrationState.available);

      // 2. 连续可报名：不重复通知
      final r2 = await ActivityBackgroundMonitor.pollWaitlist(
        service: service,
        state: r1.state,
        now: r1.state.nextWaitlistAt!,
      );
      expect(r2.notifications, isEmpty);

      // 3. 再次满员：恢复等待
      transport.onRegistInfo = (_) => {'code': 1, 'data': '名额已满'};
      final r3 = await ActivityBackgroundMonitor.pollWaitlist(
        service: service,
        state: r2.state,
        now: r2.state.nextWaitlistAt!,
      );
      expect(r3.notifications, isEmpty);
      expect(r3.state.waitlistItems['201']?.lastState, RegistrationState.full);

      // 4. 再次可报名：允许再次通知
      transport.onRegistInfo = (_) => {'code': 2, 'data': '我要报名'};
      final r4 = await ActivityBackgroundMonitor.pollWaitlist(
        service: service,
        state: r3.state,
        now: r3.state.nextWaitlistAt!,
      );
      expect(r4.notifications.length, 1);

      // 5. 已报名：自动移除候补
      transport.onRegistInfo = (_) => {
            'code': 3,
            'data': '取消报名',
            'regist': {'id': '999', 'aid': '201'},
          };
      final r5 = await ActivityBackgroundMonitor.pollWaitlist(
        service: service,
        state: r4.state,
        now: r4.state.nextWaitlistAt!,
      );
      expect(r5.state.waitlistItems.containsKey('201'), isFalse);
    });
  });
}
