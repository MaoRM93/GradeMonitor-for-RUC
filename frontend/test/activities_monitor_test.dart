import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_filter.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_monitor.dart';
import 'package:grademonitor/backend/service/activities/activity_reminder_policy.dart';
import 'package:grademonitor/backend/service/activities/activity_service.dart';
import 'package:grademonitor/backend/service/activities/activity_store.dart';

final DateTime _now = DateTime.utc(2026, 5, 12, 2); // 北京时间 10:00

SchoolActivity _act({
  String aid = '49924',
  String name = '中国式现代化与青年发展专题报告',
  String category = '形势与政策',
  String campus = '中关村校区',
  String sponsors = '党委学生工作部',
  DateTime? startTime,
  DateTime? endTime,
  DateTime? registrationStart,
  DateTime? registrationEnd,
  int? registerCount,
  int? remainder,
  int? allowedNum,
  RegistrationState state = RegistrationState.available,
  ActivityStatus status = ActivityStatus.upcoming,
  double? partakeScore = 5,
  String abstractText = '',
  bool registered = false,
  Set<ActivityReminderKind> reminders = const <ActivityReminderKind>{},
}) {
  return SchoolActivity(
    aid: aid,
    name: name,
    category: category,
    campus: campus,
    sponsors: sponsors,
    startTime: startTime ?? DateTime.utc(2026, 5, 15, 11),
    endTime: endTime ?? DateTime.utc(2026, 5, 15, 13),
    registrationStart: registrationStart ?? DateTime.utc(2026, 5, 1),
    registrationEnd: registrationEnd ?? DateTime.utc(2026, 5, 14, 16),
    registerCount: registerCount,
    remainder: remainder,
    allowedNum: allowedNum,
    registrationState: state,
    status: status,
    partakeScore: partakeScore,
    abstractText: abstractText,
    registered: registered,
    reminders: reminders,
  );
}

class _Recorder {
  final List<String> calls = <String>[];
  void call(String title, String body, String aid) => calls.add('$aid|$title|$body');
}

void main() {
  group('ActivityMonitor 纯逻辑', () {
    test('首轮只建基线，不通知也不调用 onNotify', () {
      final rec = _Recorder();
      final monitor = ActivityMonitor(onNotify: rec.call);
      final first = monitor.evaluateDetailed(
        previous: null,
        current: [_act(registerCount: 56, remainder: 44)],
        now: _now,
        clock: () => _now,
      );
      expect(first.events, isEmpty);
      expect(rec.calls, isEmpty);
      expect(first.next.initialized, isTrue);
      expect(first.next.known.containsKey('49924'), isTrue);
      expect(first.next.known['49924']!['remainder'], 44);
      expect(first.next.lastNotifiedRemainder['49924'], 44);
      // 同一状态再次评估：没有任何变化，仍无事件。
      final second = monitor.evaluateDetailed(
        previous: first.next,
        current: [_act(registerCount: 56, remainder: 44)],
        now: _now.add(const Duration(minutes: 10)),
        clock: () => _now,
      );
      expect(second.events, isEmpty);
      expect(rec.calls, isEmpty);
    });

    test('首轮状态即使满员也仅建基线', () {
      final rec = _Recorder();
      final monitor = ActivityMonitor(onNotify: rec.call);
      final first = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: '49917', state: RegistrationState.full, registerCount: 80, remainder: 0)],
        now: _now,
        clock: () => _now,
      );
      expect(first.events, isEmpty);
      expect(rec.calls, isEmpty);
      expect(first.next.fullSinceLastRelease.contains('49917'), isTrue);
    });

    test('基线之后新出现的活动触发新发布，且不会同时误报名额释放', () {
      final rec = _Recorder();
      final monitor = ActivityMonitor(onNotify: rec.call);
      final base = monitor.evaluateDetailed(
        previous: null,
        current: [_act()],
        now: _now,
        clock: () => _now,
      );
      final next = monitor.evaluateDetailed(
        previous: base.next,
        current: [
          _act(),
          _act(aid: '50001', name: '人工智能前沿通识讲座', state: RegistrationState.available, registerCount: 8, remainder: 32),
        ],
        now: _now.add(const Duration(minutes: 10)),
        clock: () => _now,
      );
      expect(next.events.map((e) => e.type), [ActivityEventType.newlyPublished]);
      expect(next.events.single.aid, '50001');
      expect(next.events.single.title, '新发布讲座');
      expect(next.events.single.body, '人工智能前沿通识讲座');
      expect(rec.calls.length, 1);
      expect(rec.calls.single, '50001|新发布讲座|人工智能前沿通识讲座');
      expect(next.next.lastNotifiedRemainder['50001'], 32);
    });

    test('满员释放余位提醒一次，同一余位不重复，满员后再次释放会再次提醒', () {
      final rec = _Recorder();
      final monitor = ActivityMonitor(onNotify: rec.call);
      DateTime t(int minutes) => _now.add(Duration(minutes: minutes));
      final s0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: '49917', name: '国际形势报告', state: RegistrationState.full, registerCount: 80, remainder: 0)],
        now: t(0),
        clock: () => t(0),
      ).next;
      // 第一轮之后：满员释放 2 个名额。
      final r1 = monitor.evaluateDetailed(
        previous: s0,
        current: [_act(aid: '49917', name: '国际形势报告', state: RegistrationState.available, registerCount: 78, remainder: 2)],
        now: t(10),
        clock: () => t(10),
      );
      expect(r1.events.map((e) => e.type), [ActivityEventType.remainderReleased]);
      expect(r1.events.single.title, '名额已释放');
      expect(r1.events.single.body, '国际形势报告 剩余 2 个报名名额');
      expect(r1.events.single.aid, '49917');
      expect(r1.next.releaseGeneration['49917'], 1);
      expect(r1.next.lastNotifiedRemainder['49917'], 2);
      expect(r1.next.fullSinceLastRelease.contains('49917'), isFalse);
      // 相同余位持续存在：不重复通知。
      final r2 = monitor.evaluateDetailed(
        previous: r1.next,
        current: [_act(aid: '49917', name: '国际形势报告', state: RegistrationState.available, registerCount: 78, remainder: 2)],
        now: t(20),
        clock: () => t(20),
      );
      expect(r2.events, isEmpty);
      expect(r2.next.releaseGeneration['49917'], 1);
      // 又满了：只记录满员，不发释放提醒。
      final r3 = monitor.evaluateDetailed(
        previous: r2.next,
        current: [_act(aid: '49917', name: '国际形势报告', state: RegistrationState.full, registerCount: 80, remainder: 0)],
        now: t(30),
        clock: () => t(30),
      );
      expect(r3.events, isEmpty);
      expect(r3.next.fullSinceLastRelease.contains('49917'), isTrue);
      expect(r3.next.lastNotifiedRemainder['49917'], 0);
      // 满员后再次释放（余位 1）：再次提醒。
      final r4 = monitor.evaluateDetailed(
        previous: r3.next,
        current: [_act(aid: '49917', name: '国际形势报告', state: RegistrationState.available, registerCount: 79, remainder: 1)],
        now: t(40),
        clock: () => t(40),
      );
      expect(r4.events.map((e) => e.type), [ActivityEventType.remainderReleased]);
      expect(r4.events.single.body, '国际形势报告 剩余 1 个报名名额');
      expect(r4.next.releaseGeneration['49917'], 2);
      expect(r4.next.lastNotifiedRemainder['49917'], 1);
      expect(rec.calls.length, 2);
      expect(rec.calls[0], '49917|名额已释放|国际形势报告 剩余 2 个报名名额');
      expect(rec.calls[1], '49917|名额已释放|国际形势报告 剩余 1 个报名名额');
    });

    test('余位只增不减时若未满员也会提醒，但剩余名额未解析时绝不猜测', () {
      final monitor = ActivityMonitor();
      final s0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: 'A1', state: RegistrationState.available, registerCount: 20, remainder: 30)],
        now: _now,
        clock: () => _now,
      ).next;
      // remainder 无法解析（null）：即使人数看起来增加了也不提醒。
      final s1 = monitor.evaluateDetailed(
        previous: s0,
        current: [_act(aid: 'A1', state: RegistrationState.available, allowedNum: 100, registerCount: 40, remainder: null)],
        now: _now.add(const Duration(minutes: 5)),
        clock: () => _now,
      );
      expect(s1.events, isEmpty);
     // 重新解析到余位 33 > 上轮 30：提醒。
      // 上一轮人数未知，无法确认期间没有再次减少，不据此推断“释放”。
      final s2 = monitor.evaluateDetailed(
        previous: s1.next,
        current: [_act(aid: 'A1', state: RegistrationState.available, registerCount: 17, remainder: 33)],
        now: _now.add(const Duration(minutes: 10)),
        clock: () => _now,
      );
      expect(s2.events, isEmpty);
      // 上轮已知 33，本轮 36 > 33：余位增加，提醒。
      final s3 = monitor.evaluateDetailed(
        previous: s2.next,
        current: [_act(aid: 'A1', state: RegistrationState.available, registerCount: 14, remainder: 36)],
        now: _now.add(const Duration(minutes: 15)),
        clock: () => _now,
      );
      expect(s3.events.map((e) => e.type), [ActivityEventType.remainderReleased]);
      expect(s3.events.single.body, contains('剩余 36 个报名名额'));
      expect(s3.next.lastNotifiedRemainder['A1'], 36);
    });

    test('报名开放：未开放变为可报名时提醒，已报名不误报', () {
      final monitor = ActivityMonitor();
      DateTime t(int m) => _now.add(Duration(minutes: m));
      final s0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: 'A1', state: RegistrationState.notOpen, registrationStart: t(60))],
        now: t(0),
        clock: () => t(0),
      ).next;
      final s1 = monitor.evaluateDetailed(
        previous: s0,
        current: [_act(aid: 'A1', state: RegistrationState.available)],
        now: t(60),
        clock: () => t(60),
      );
      expect(s1.events.map((e) => e.type), [ActivityEventType.registrationOpened]);
      expect(s1.events.single.title, '报名已开放');
      // 已报名 →（接口刷新回）可报名：不误报开放。
      final s2 = monitor.evaluateDetailed(
        previous: s1.next,
        current: [_act(aid: 'A1', state: RegistrationState.registered, registered: true)],
        now: t(70),
        clock: () => t(70),
      ).next;
      final s3 = monitor.evaluateDetailed(
        previous: s2,
        current: [_act(aid: 'A1', state: RegistrationState.available)],
        now: t(80),
        clock: () => t(80),
      );
      expect(s3.events.map((e) => e.type), isNot(contains(ActivityEventType.registrationOpened)));
    });

    test('改期提醒：开始或结束时间变化时触发', () {
      final monitor = ActivityMonitor();
      DateTime t(int m) => _now.add(Duration(minutes: m));
      final s0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: 'A1', startTime: DateTime.utc(2026, 5, 20, 11))],
        now: t(0),
        clock: () => t(0),
      ).next;
      final same = monitor.evaluateDetailed(
        previous: s0,
        current: [_act(aid: 'A1', startTime: DateTime.utc(2026, 5, 20, 11))],
        now: t(10),
        clock: () => t(10),
      );
      expect(same.events, isEmpty);
      final moved = monitor.evaluateDetailed(
        previous: same.next,
        current: [_act(aid: 'A1', name: '青年发展专题报告', startTime: DateTime.utc(2026, 5, 21, 11))],
        now: t(20),
        clock: () => t(20),
      );
      expect(moved.events.map((e) => e.type), [ActivityEventType.rescheduled]);
      expect(moved.events.single.title, '活动改期');
      expect(moved.events.single.body, '青年发展专题报告 时间已调整');
    });

    test('即将截止：进入窗口才提醒，同一截止时间仅一次', () {
      final monitor = ActivityMonitor(deadlineWindow: const Duration(hours: 24));
      DateTime t(int h) => _now.add(Duration(hours: h));
      final regEnd = t(30);
      final s0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: 'A1', registrationEnd: regEnd)],
        now: t(0),
        clock: () => t(0),
      ).next;
      // 距截止 30h > 24h：不提醒。
      final s1 = monitor.evaluateDetailed(
        previous: s0,
        current: [_act(aid: 'A1', registrationEnd: regEnd)],
        now: t(1),
        clock: () => t(1),
      );
      expect(s1.events, isEmpty);
      // 距截止 20h ≤ 24h：提醒一次。
      final at10 = monitor.evaluateDetailed(
        previous: s1.next,
        current: [_act(aid: 'A1', registrationEnd: regEnd)],
        now: t(10),
        clock: () => t(10),
      );
      expect(at10.events.map((e) => e.type), [ActivityEventType.deadlineApproaching]);
      expect(at10.events.single.title, '报名即将截止');
      expect(at10.events.single.body, contains('将于'));
      expect(at10.events.single.body, contains('截止'));
      // 再次评估：不重复。
      final at11 = monitor.evaluateDetailed(
        previous: at10.next,
        current: [_act(aid: 'A1', registrationEnd: regEnd)],
        now: t(11),
        clock: () => t(11),
      );
      expect(at11.events, isEmpty);
      // 超过截止时间：不再提醒。
      final late = monitor.evaluateDetailed(
        previous: at11.next,
        current: [_act(aid: 'A2', registrationEnd: t(1))],
        now: t(5),
        clock: () => t(5),
      );
      expect(late.events.where((e) => e.type == ActivityEventType.deadlineApproaching), isEmpty);
    });

    test('积分到账：首轮仅建基线，之后状态从未发放变为已发放才提醒', () {
      final rec = _Recorder();
      final monitor = ActivityMonitor(onNotify: rec.call);
      final pending = ActivityScoreEntry(aid: 'S1', title: '形势与政策', configuredScore: 5, pending: true, statusName: '待发放');
      final awarded = ActivityScoreEntry(aid: 'S1', title: '形势与政策', configuredScore: 5, awardedScore: 5, pending: false, statusName: '已发放');
      final r0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act()],
        now: _now,
        clock: () => _now,
        scores: [pending],
      );
      expect(r0.events, isEmpty);
      expect(r0.next.scoresInitialized, isTrue);
      expect(r0.next.scoreKnown['S1']!['awarded'], isFalse);
      final r1 = monitor.evaluateDetailed(
        previous: r0.next,
        current: [_act()],
        now: _now.add(const Duration(hours: 1)),
        clock: () => _now,
        scores: [awarded],
      );
      expect(r1.events.map((e) => e.type), [ActivityEventType.scoreArrived]);
      expect(r1.events.single.title, '活动积分到账');
      expect(r1.events.single.body, '形势与政策 5 分');
      expect(r1.events.single.aid, 'S1');
      final r2 = monitor.evaluateDetailed(
        previous: r1.next,
        current: [_act()],
        now: _now.add(const Duration(hours: 2)),
        clock: () => _now,
        scores: [awarded],
      );
      expect(r2.events, isEmpty);
      expect(rec.calls.length, 1);
    });

    test('订阅过滤只评估匹配的活动', () {
      final monitor = ActivityMonitor(filter: const ActivityFilter(keyword: '人工智能', category: '学术讲座', campus: '中关村校区', minScore: 3));
      final r0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act()],
        now: _now,
        clock: () => _now,
      );
      final r1 = monitor.evaluateDetailed(
        previous: r0.next,
        current: [
          _act(aid: 'X1', name: '人工智能前沿通识讲座', category: '通识讲座'),
          _act(aid: 'X2', name: '人工智能前沿通识讲座', category: '学术讲座', campus: '通州校区'),
          _act(aid: 'X3', name: '人工智能前沿通识讲座', category: '学术讲座', partakeScore: 1),
          _act(aid: 'X4', name: '人工智能前沿通识讲座', category: '学术讲座'),
          _act(),
        ],
        now: _now.add(const Duration(minutes: 10)),
        clock: () => _now,
      );
      expect(r1.events.map((e) => e.aid), ['X4']);
      expect(r1.next.known.containsKey('X1'), isFalse);
      expect(r1.next.known.containsKey('X4'), isTrue);
    });

    test('默认过滤排除已结束活动，includeEnded 后才评估', () {
      SchoolActivity ended(String aid) => _act(aid: aid, status: ActivityStatus.ended, state: RegistrationState.closed);
      final defaultMonitor = ActivityMonitor();
      final b0 = defaultMonitor.evaluateDetailed(previous: null, current: [_act()], now: _now, clock: () => _now).next;
      final r1 = defaultMonitor.evaluateDetailed(previous: b0, current: [_act(), ended('E1')], now: _now.add(const Duration(minutes: 1)), clock: () => _now);
      expect(r1.events, isEmpty);
      final withEnded = ActivityMonitor(filter: const ActivityFilter(includeEnded: true));
      final r2 = withEnded.evaluateDetailed(previous: b0, current: [_act(), ended('E1')], now: _now.add(const Duration(minutes: 1)), clock: () => _now);
      expect(r2.events.map((e) => e.type), [ActivityEventType.newlyPublished]);
    });

    test('onNotify 抛异常不会中断评估与状态更新', () {
      var calls = 0;
      final monitor = ActivityMonitor(onNotify: (t, b, a) { calls++; throw StateError('boom'); });
      final s0 = monitor.evaluateDetailed(previous: null, current: [_act()], now: _now, clock: () => _now).next;
      final r1 = monitor.evaluateDetailed(previous: s0, current: [_act(), _act(aid: 'N1')], now: _now.add(const Duration(minutes: 1)), clock: () => _now);
      expect(calls, 1);
      expect(r1.events.length, 1);
      expect(r1.next.known.containsKey('N1'), isTrue);
    });

    test('监控状态 JSON 往返后仍保持基线与去重语义', () {
      final monitor = ActivityMonitor();
      DateTime t(int m) => _now.add(Duration(minutes: m));
      final s0 = monitor.evaluateDetailed(
        previous: null,
        current: [_act(aid: 'A1', state: RegistrationState.full, registerCount: 80, remainder: 0)],
        now: t(0),
        clock: () => t(0),
      ).next;
      final raw = jsonEncode(s0.toJson());
      final restored = ActivityMonitorState.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
      expect(restored.initialized, isTrue);
      expect(restored.fullSinceLastRelease.contains('A1'), isTrue);
      final r1 = monitor.evaluateDetailed(
        previous: restored,
        current: [_act(aid: 'A1', state: RegistrationState.available, registerCount: 79, remainder: 1)],
        now: t(10),
        clock: () => t(10),
      );
      expect(r1.events.map((e) => e.type), [ActivityEventType.remainderReleased]);
      final again = ActivityMonitorState.fromJson(Map<String, dynamic>.from(jsonDecode(jsonEncode(r1.next.toJson())) as Map));
      final r2 = monitor.evaluateDetailed(
        previous: again,
        current: [_act(aid: 'A1', state: RegistrationState.available, registerCount: 79, remainder: 1)],
        now: t(20),
        clock: () => t(20),
      );
      expect(r2.events, isEmpty);
      expect(again.releaseGeneration['A1'], 1);
    });

    test('evaluate 与 eventsFor 兼容入口返回一致', () {
      final monitor = ActivityMonitor();
      final s0 = monitor.evaluate(null, [_act(registerCount: 80, remainder: 0, state: RegistrationState.full)], _now);
      final events = monitor.eventsFor(
        previous: s0,
        current: [_act(registerCount: 79, remainder: 1)],
        now: _now.add(const Duration(minutes: 5)),
      );
      expect(events.map((e) => e.type), [ActivityEventType.remainderReleased]);
    });
  });

  group('提醒策略与运行器', () {
    test('静默时段按北京时间判断并支持跨午夜', () {
      const policy = ActivityReminderPolicy(quietHours: [(23, 7)]);
      // 北京时间 23:30 → UTC 15:30
      expect(policy.isQuiet(DateTime.utc(2026, 5, 12, 15, 30)), isTrue);
      // 北京时间 02:00 → UTC 18:00（前一天）
      expect(policy.isQuiet(DateTime.utc(2026, 5, 11, 18)), isTrue);
      // 北京时间 07:00 → UTC 23:00 前一天：区间右开，不静默。
      expect(policy.isQuiet(DateTime.utc(2026, 5, 11, 23)), isFalse);
      // 北京时间 12:00 → UTC 04:00：不静默。
      expect(policy.isQuiet(DateTime.utc(2026, 5, 12, 4)), isFalse);
      expect(const ActivityReminderPolicy().isQuiet(DateTime.utc(2026, 5, 11, 18)), isFalse);
    });

    test('watchedIds 包含提醒、已加入以及本轮已报名或带提醒的活动', () {
      const policy = ActivityReminderPolicy();
      const sub = ActivitySubscription(reminderAids: {'R1'}, joinedAids: {'J1'});
      final watched = policy.watchedIds(sub, [
        _act(aid: 'A1', registered: true),
        _act(aid: 'A2', reminders: {ActivityReminderKind.remainderReminder}),
        _act(aid: 'A3'),
      ]);
      expect(watched, containsAll(<String>['R1', 'J1', 'A1', 'A2']));
      expect(watched.contains('A3'), isFalse);
    });

    test('运行器只通知关注的活动，静默时段不回调也不产出事件', () {
      final rec = _Recorder();
      final monitor = ActivityMonitor(onNotify: rec.call);
      final runner = ActivityReminderRunner(monitor: monitor);
      const sub = ActivitySubscription(reminderAids: {'W1'});
      DateTime t(int m) => _now.add(Duration(minutes: m));
      final r0 = runner.run(
        previous: null,
        current: [_act(aid: 'W1', state: RegistrationState.full, registerCount: 80, remainder: 0), _act(aid: 'U1')],
        subscription: sub,
        now: t(0),
        clock: () => t(0),
      );
      expect(r0.events, isEmpty);
      final r1 = runner.run(
        previous: r0.next,
        current: [_act(aid: 'W1', state: RegistrationState.available, registerCount: 79, remainder: 1), _act(aid: 'U1'), _act(aid: 'U2')],
        subscription: sub,
        now: t(10),
        clock: () => t(10),
      );
      expect(r1.events.map((e) => e.aid), ['W1']);
      expect(rec.calls.length, 1);
      expect(rec.calls.single, startsWith('W1|名额已释放|'));
      // 静默时段：UTC 15:30 = 北京 23:30，不回调、事件为空。
      final runnerQuiet = ActivityReminderRunner(monitor: monitor, policy: const ActivityReminderPolicy(quietHours: [(23, 7)]));
      final quiet = runnerQuiet.run(
        previous: r1.next,
        current: [_act(aid: 'W1', state: RegistrationState.full, registerCount: 80, remainder: 0), _act(aid: 'U1'), _act(aid: 'U2')],
        subscription: sub,
        now: DateTime.utc(2026, 5, 12, 15, 30),
        clock: () => DateTime.utc(2026, 5, 12, 15, 30),
      );
      expect(quiet.events, isEmpty);
      final later = runnerQuiet.run(
        previous: quiet.next,
        current: [_act(aid: 'W1', state: RegistrationState.available, registerCount: 79, remainder: 1), _act(aid: 'U1'), _act(aid: 'U2')],
        subscription: sub,
        now: DateTime.utc(2026, 5, 13, 1), // 北京 09:00
        clock: () => DateTime.utc(2026, 5, 13, 1),
      );
      expect(later.events.map((e) => e.aid), ['W1']);
      expect(rec.calls.length, 2);
    });
  });

  group('ActivityMonitorScheduler 独立调度', () {
    test('默认不启动；start 后定时 tick，stop 释放 timer 不再触发', () {
      fakeAsync((async) {
        var ticks = 0;
        final scheduler = ActivityMonitorScheduler(
          interval: const Duration(minutes: 10),
          clock: () => _now,
          tick: (now) async { ticks++; expect(now, _now); },
        );
        expect(scheduler.isRunning, isFalse);
        expect(scheduler.hasTimer, isFalse);
        async.elapse(const Duration(minutes: 30));
        expect(ticks, 0);
        scheduler.start();
        expect(scheduler.isRunning, isTrue);
        expect(scheduler.hasTimer, isTrue);
        async.elapse(const Duration(minutes: 29));
        expect(ticks, 2);
        scheduler.stop();
        expect(scheduler.isRunning, isFalse);
        expect(scheduler.hasTimer, isFalse);
        async.elapse(const Duration(hours: 2));
        expect(ticks, 2);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('triggerTick 只在运行中生效，tick 异常被吞掉不终止调度', () {
      fakeAsync((async) {
        var ticks = 0;
        final scheduler = ActivityMonitorScheduler(
          interval: const Duration(minutes: 5),
          clock: () => _now,
          tick: (now) async { ticks++; throw StateError('network down'); },
        );
        scheduler.triggerTick();
        async.flushMicrotasks();
        expect(ticks, 0);
        scheduler.start();
        scheduler.triggerTick();
        async.flushMicrotasks();
        expect(ticks, 1);
        scheduler.triggerTick();
        async.flushMicrotasks();
        expect(ticks, 2);
        async.elapse(const Duration(minutes: 5));
        expect(ticks, 3);
        scheduler.stop();
        expect(async.pendingTimers, isEmpty);
      });
    });
  });

  group('runMonitorOnce 持久化与去重', () {
    late Directory dir;
    setUp(() { dir = Directory.systemTemp.createTempSync('activity_monitor_test_'); });
    tearDown(() { if (dir.existsSync()) dir.deleteSync(recursive: true); });

    test('首轮写基线，次轮满员释放只通知一次并落盘去重', () async {
      final rec = _Recorder();
      final service = ActivityService(account: 'monitor-user', storeDir: dir.path);
      final monitor = ActivityMonitor(onNotify: rec.call);
      final full = [_act(aid: '49917', state: RegistrationState.full, registerCount: 80, remainder: 0)];
      final released = [_act(aid: '49917', state: RegistrationState.available, registerCount: 79, remainder: 1)];
      final e0 = await service.runMonitorOnce(activities: full, now: _now, monitor: monitor);
      expect(e0, isEmpty);
      expect(service.readMonitorState(), isNotNull);
      final e1 = await service.runMonitorOnce(activities: released, now: _now.add(const Duration(minutes: 10)), monitor: monitor);
      expect(e1.map((e) => e.type), [ActivityEventType.remainderReleased]);
      expect(rec.calls.length, 1);
      final e2 = await service.runMonitorOnce(activities: released, now: _now.add(const Duration(minutes: 20)), monitor: monitor);
      expect(e2, isEmpty);
      expect(rec.calls.length, 1);
    });

    test('监控状态确实写入注入目录，重启服务后仍去重', () async {
      final rec = _Recorder();
      final full = [_act(aid: '49917', state: RegistrationState.full, registerCount: 80, remainder: 0)];
      final released = [_act(aid: '49917', state: RegistrationState.available, registerCount: 79, remainder: 1)];
      final service = ActivityService(account: 'monitor-user', storeDir: dir.path);
      service.writeCache(ActivityCachedData(activities: full));
      final e0 = await service.runMonitorOnce(now: _now, monitor: ActivityMonitor(onNotify: rec.call));
      expect(e0, isEmpty);
      expect(File(service.store.monitorPath).existsSync(), isTrue);
      service.writeCache(ActivityCachedData(activities: released));
      final e1 = await service.runMonitorOnce(now: _now.add(const Duration(minutes: 10)), monitor: ActivityMonitor(onNotify: rec.call));
      expect(e1.map((e) => e.type), [ActivityEventType.remainderReleased]);
      // 重新创建 service（模拟应用重启）读取落盘状态：同余位不再通知。
      final service2 = ActivityService(account: 'monitor-user', storeDir: dir.path);
      final e2 = await service2.runMonitorOnce(now: _now.add(const Duration(minutes: 20)), monitor: ActivityMonitor(onNotify: rec.call));
      expect(e2, isEmpty);
      expect(rec.calls.length, 1);
    });
  });
}
