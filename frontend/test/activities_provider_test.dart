import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grademonitor/backend/service/activities/activity_background_monitor.dart';
import 'package:grademonitor/backend/service/activities/activity_demo_data.dart';
import 'package:grademonitor/backend/service/activities/activity_filter.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_service.dart';
import 'package:grademonitor/backend/service/activities/activity_store.dart';
import 'package:grademonitor/backend/service/activities/activity_transport.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/providers/activities_provider.dart';
import 'support/test_storage_isolation.dart';

final DateTime _fixedNow = DateTime.utc(2026, 5, 12, 2);

class _FakeTransport implements ActivityTransport {
  _FakeTransport(this.handler);
  final Future<ActivityHttpResp> Function(String method, String path, Map<String, String> params) handler;
  final List<String> calls = <String>[];
  final List<Map<String, String>> posts = <Map<String, String>>[];
  bool closed = false;

  @override
  Future<ActivityHttpResp> get(String path, {Map<String, String>? query}) {
    calls.add('GET $path');
    return handler('GET', path, query ?? const <String, String>{});
  }

  @override
  Future<ActivityHttpResp> postForm(String path, Map<String, String> body) {
    calls.add('POST $path');
    posts.add(Map<String, String>.from(body));
    return handler('POST', path, body);
  }

  @override
  Future<Uint8List> getBytes(String path, {int maxBytes = 6 * 1024 * 1024}) async {
    calls.add('BYTES $path');
    return Uint8List(0);
  }

  @override
  void close() { closed = true; }
}

ActivityHttpResp _json(Object? body) => ActivityHttpResp(statusCode: 200, body: jsonEncode(body));

Map<String, dynamic> _schoolRow(String aid, {String name = '测试讲座', Map<String, dynamic> extra = const <String, dynamic>{}}) => <String, dynamic>{
  'aid': aid,
  'aname': name,
  'begintime': '2026-05-20 19:00:00',
  'endtime': '2026-05-20 21:00:00',
  'typelevel2str': '形势与政策',
  'campus': '中关村校区',
  'sponsors': '党委学生工作部',
  'location': '逸夫会议中心第一报告厅',
  'partakescore': 5,
  'allowednum': 100,
  'abstract': '摘要 $aid',
  ...extra,
};

/// 按 aid 返回不同报名信息的假后端，不发任何真实请求。
_FakeTransport _backend(Map<String, Map<String, dynamic>> infoByAid, {List<Map<String, dynamic>>? rows}) {
  final list = rows ?? infoByAid.keys.map((aid) => _schoolRow(aid)).toList();
  return _FakeTransport((method, path, params) async {
    if (path == '/v2/getlist') {
      return _json({'code': 1, 'data': {'count': list.length, 'data': list}});
    }
    if (path.startsWith('/v2/getActivity/')) {
      final aid = path.split('/').last;
      final row = list.firstWhere((r) => r['aid'] == aid, orElse: () => <String, dynamic>{'aid': aid});
      return _json({'code': 1, 'data': {...row, 'description': '<p>正文 $aid</p>', 'organizescore': 2, 'prizescore': 3, 'scorestatusname': '已发放', 'registbegintime': '2026-05-01 08:00:00', 'registendtime': '2026-05-14 24:00:00', 'progress': '暂无'}});
    }
    if (path == '/Regist/Info') {
      final aid = params['aid']!;
      return _json(infoByAid[aid] ?? {'code': 2, 'msg': '', 'data': {'aid': aid, 'regist': 0}});
    }
    if (path == '/Join/getMyJoinList') return _json({'code': 1, 'data': <dynamic>[]});
    if (path == '/Score/stats') return _json({'code': 1, 'data': {'total': 0, 'data': <dynamic>[]}});
    return ActivityHttpResp(statusCode: 404, body: '');
  });
}

void main() {
  late Directory tmp;
  final services = <ActivityService>[];
  ActivityService make({ActivityTransport? transport, String account = 'acct-a', String? dir, bool demo = false}) {
    final s = ActivityService(transport: transport, account: account, storeDir: dir ?? tmp.path, clock: () => _fixedNow, wait: (d) async {}, useDemoData: demo);
    services.add(s);
    return s;
  }
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('activity_provider_test_');
    CacheStorage.testDataDirOverride = tmp.path;
    CacheStorage.resetDataDirCache();
  });
  tearDown(() {
    for (final s in services) { s.close(); }
    services.clear();
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('离线默认与本地缓存', () {
    test('无缓存构造不发任何请求，默认离线，刷新只提示离线', () async {
      final service = make();
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      expect(c.current.activities, isEmpty);
      expect(c.current.offline, isTrue);
      expect(service.budgetUsed, 0);
      await c.refresh();
      expect(c.current.offline, isTrue);
      expect(c.current.warning, contains('离线'));
      expect(c.current.refreshing, isFalse);
      expect(service.budgetUsed, 0);
    });

    test('读取账号隔离的本地缓存作为初始状态', () async {
      final writer = make(account: 'acct-a', dir: tmp.path);
      writer.writeCache(ActivityCachedData(activities: ActivityDemoData.activities(), savedAt: _fixedNow));
      final other = make(account: 'acct-b', dir: tmp.path);
      final cOther = ActivityController(service: other);
      addTearDown(cOther.dispose);
      expect(cOther.current.activities, isEmpty);
      final c = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(c.dispose);
      expect(c.current.activities.map((a) => a.aid), contains('49924'));
      expect(c.current.hasData, isTrue);
      expect(c.current.offline, isTrue);
    });

    test('刷新合并本地提醒，持久化后新控制器可恢复', () async {
      final transport = _backend({
        '49924': {'code': 2, 'msg': '已有56人报名，剩余44个报名名额', 'data': {'aid': '49924', 'regist': 0}},
      });
      final service = make(transport: transport);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      c.setReminder('49924', enabled: true);
      await c.refresh();
      final a = c.current.activities.single;
      expect(a.reminders, contains(ActivityReminderKind.remainderReminder));
      expect(a.registrationState, RegistrationState.available);
      expect(a.partakeScore, 5);
      expect(a.organizeScore, 2);
      expect(a.prizeScore, 3);
      // POST 只有只读查询 Regist/Info，无任何报名/退报写操作。
      expect(transport.posts, [{'aid': '49924'}]);
      expect(transport.posts.every((p) => p.keys.toSet().contains('aid')), isTrue);
      expect(transport.calls.where((c) => c.contains('regist') || c.contains('cancel')), isEmpty);
      // 新控制器仅从本地恢复。
      final c2 = ActivityController(service: ActivityService(account: 'acct-a', storeDir: tmp.path, clock: () => _fixedNow));
      addTearDown(c2.dispose);
      expect(c2.isReminderOn('49924'), isTrue);
      expect(c2.current.activities.single.remainder, 44);
    });

    test('手动加载第二页并保留之前的活动', () async {
      final transport = _FakeTransport((method, path, query) async {
        if (path != '/v2/getlist') return _json({'code': 0, 'data': []});
        final page = query['page'] == '2' ? 2 : 1;
        final rows = page == 1
            ? [for (var i = 1; i <= 12; i++) _schoolRow('$i')]
            : [_schoolRow('12'), _schoolRow('13')];
        return _json({'code': 0, 'data': {'count': 13, 'data': rows}});
      });
      final c = ActivityController(service: make(transport: transport));
      addTearDown(c.dispose);
      await c.refresh();
      expect(c.canLoadMore, isTrue);
      await c.loadMore();
      expect(c.current.activities.length, 13);
      expect(c.canLoadMore, isFalse);
    });

    test('刷新失败写入 error 且不崩溃；同一时刻重复刷新只发一轮请求', () async {
      var listCalls = 0;
      final transport = _FakeTransport((m, p, q) async {
        if (p == '/v2/getlist') {
          listCalls++;
          if (listCalls <= 2) return ActivityHttpResp(statusCode: 500, body: '');
          return _json({'code': 1, 'data': {'count': 0, 'data': <dynamic>[]}});
        }
        return _json({'code': 1, 'data': <dynamic>[]});
      });
      final c = ActivityController(service: make(transport: transport));
      addTearDown(c.dispose);
      expect(c.current.error, isNull);
      await c.refresh();
      expect(c.current.error, isNotNull);
      expect(c.current.refreshing, isFalse);
      await c.refresh();
      expect(c.current.error, isNull);
      // 并发调用时第二次被忽略。
      final f1 = c.refresh();
      final f2 = c.refresh();
      await Future.wait([f1, f2]);
      expect(listCalls, 4); // 首轮失败重试一次 + 第二轮一次 + 并发那一轮一次（f2 立即返回）
    });

    test('演示模式加载本地示例数据，不发请求不落盘', () async {
      final service = make(demo: true);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      expect(c.current.activities, isEmpty); // 首次仍需显式刷新
      await c.refresh();
      expect(c.current.activities.length, greaterThanOrEqualTo(3));
      expect(service.budgetUsed, 0);
      final c2 = ActivityController(service: make(account: 'acct-a'));
      addTearDown(c2.dispose);
      expect(c2.current.activities, isEmpty);
    });
  });

  group('过滤与排序', () {
    test('关键词、类别、校区、主办方、积分、可报名、有积分、状态、已结束', () async {
      final service = make(demo: true);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      await c.refresh();
      List<String> ids() => c.filteredActivities.map((a) => a.aid).toList();
      expect(ids().last, '49926'); // 默认显示已结束活动，排在最后
      c.setFilter(const ActivityFilter(includeEnded: true));
      expect(ids(), contains('49926'));
      c.setFilter(const ActivityFilter(keyword: '人工智能'));
      expect(ids(), ['49925']);
      c.setFilter(const ActivityFilter(keyword: '党委学生工作部'));
      expect(ids(), contains('49924'));
      c.setFilter(const ActivityFilter(category: '形势与政策'));
      expect(ids(), contains('49924'));
      expect(c.filteredActivities.every((a) => a.category == '形势与政策'), isTrue);
      c.setFilter(const ActivityFilter(campus: '通州校区'));
      expect(ids(), ['49928']);
      c.setFilter(const ActivityFilter(sponsor: '党委学生工作部'));
      expect(ids(), contains('49924'));
      c.setFilter(const ActivityFilter(minScore: 5));
      final all = c.filteredActivities;
      expect(all, isNotEmpty);
      expect(all.every((a) => (a.partakeScore ?? 0) >= 5), isTrue);
      c.setFilter(const ActivityFilter(availableOnly: true));
      expect(c.filteredActivities.every((a) => a.effectiveRegistrationState == RegistrationState.available), isTrue);
      c.setFilter(const ActivityFilter(withScore: true));
      expect(c.filteredActivities.every((a) => a.hasScore), isTrue);
      c.setFilter(const ActivityFilter(registrationState: RegistrationState.full));
      expect(ids(), ['49917']);
      c.setFilter(const ActivityFilter(hasRemainder: true));
      expect(ids().every((id) => (c.current.activities.firstWhere((a) => a.aid == id).remainder ?? 0) > 0), isTrue);
      expect(ids(), isNot(contains('49929'))); // 未知余位不算有余位
    });

    test('无冲突筛选仅保留明确无冲突；conflictFor 为 null 或异常视为未知', () async {
      final service = ActivityService(useDemoData: true, clock: () => _fixedNow, storeDir: tmp.path, inMemoryStore: true, conflictChecker: (a) {
        if (a.aid == '49924') return true;
        if (a.aid == '49925') throw StateError('bad');
        if (a.aid == '49927') return null;
        return false;
      });
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      await c.refresh();
      c.setFilter(const ActivityFilter(conflictFree: true));
      final visible = c.filteredActivities.map((a) => a.aid).toList();
      expect(visible, isNot(contains('49924')));
      expect(visible, isNot(contains('49925')));
      expect(visible, isNot(contains('49927')));
      expect(visible, isNotEmpty);
      final a49925 = c.current.activities.firstWhere((a) => a.aid == '49925');
      expect(c.conflictFor(a49925), isNull);
      expect(service.conflictFor(ActivityDemoData.activities().first), isTrue);
      // 未注入冲突检测回调时一律未知。
      final a = ActivityDemoData.activities().first;
      expect(make(demo: true).conflictFor(a), isNull);
    });

    test('排序：开始时间、截止时间、余位、积分；未知排后', () async {
      final service = make(demo: true);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      await c.refresh();
      c.setFilter(const ActivityFilter(sort: ActivitySortOrder.scoreDesc));
      final scores = c.filteredActivities.map((a) => a.partakeScore ?? -1).toList();
      expect(scores, orderedEquals([...scores]..sort((a, b) => b.compareTo(a))));
      c.setFilter(const ActivityFilter(sort: ActivitySortOrder.remainderDesc));
      final rems = c.filteredActivities.map((a) => a.hasReliableRemainder ? a.remainder! : -1).toList();
      expect(rems, orderedEquals([...rems]..sort((a, b) => b.compareTo(a))));
      c.setFilter(const ActivityFilter(sort: ActivitySortOrder.startAsc));
      final starts = c.filteredActivities.map((a) => a.startTime).toList();
      for (var i = 1; i < starts.length; i++) {
        expect(starts[i - 1] == null && starts[i] != null, isFalse);
        if (starts[i - 1] != null && starts[i] != null) {
          expect(starts[i - 1]!.isAfter(starts[i]!), isFalse);
        }
      }
      c.setFilter(const ActivityFilter(sort: ActivitySortOrder.startDesc));
      final startsDesc = c.filteredActivities.map((a) => a.startTime).whereType<DateTime>().toList();
      for (var i = 1; i < startsDesc.length; i++) {
        expect(startsDesc[i - 1].isBefore(startsDesc[i]), isFalse);
      }
      c.setFilter(const ActivityFilter(sort: ActivitySortOrder.deadlineAsc));
      final ends = c.filteredActivities.map((a) => a.registrationEnd).toList();
      for (var i = 1; i < ends.length; i++) {
        expect(ends[i - 1] == null && ends[i] != null, isFalse);
      }
      c.setFilter(const ActivityFilter(sort: ActivitySortOrder.defaultOrder));
      expect(c.filteredActivities.map((a) => a.aid), unorderedEquals(ActivityDemoData.activities().map((a) => a.aid)));
      expect(c.filteredActivities.first.effectiveRegistrationState, RegistrationState.available);
      expect(c.filteredActivities.last.isEnded, isTrue);
    });

    test('时间筛选：今天 / 近七天按北京时间自然日和活动开始时间生效，且可持久化', () async {
      // 演示数据固定在 2026-05-12 19:00 北京时间（UTC 11:00）。
      final service = make(demo: true);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      await c.refresh();
      List<String> ids() => c.filteredActivities.map((a) => a.aid).toList();

      // 5 月 12 日没有示例活动开始 → 今天为空。
      c.setFilter(const ActivityFilter(timeScope: ActivityTimeScope.today));
      expect(ids(), isEmpty);
      // 近七天：从 5-12 00:00（北京时间）起 7×24 小时，5-13/14/15/16/17 在窗口内，5-19 不在。
      c.setFilter(const ActivityFilter(timeScope: ActivityTimeScope.nextSevenDays));
      expect(ids(), containsAll(<String>['49917', '49924', '49925', '49927', '49928']));
      expect(ids(), isNot(contains('49929')));
      expect(ids(), isNot(contains('49926'))); // 已结束仍被默认排除
      // 包含已结束 + 近七天：5-10 的已结束活动在窗口外。
      c.setFilter(const ActivityFilter(timeScope: ActivityTimeScope.nextSevenDays, includeEnded: true));
      expect(ids(), isNot(contains('49926')));
      // 取消时间筛选且包含已结束 → 全部回来。
      c.setFilter(const ActivityFilter(timeScope: ActivityTimeScope.all, includeEnded: true));
      expect(ids(), containsAll(<String>['49917', '49924', '49925', '49926', '49927', '49928', '49929']));
      // 今天：5-12 19:00 北京时间活动 → 开始落在今天。
      final now = DateTime.utc(2026, 5, 12, 11);
      final todayAct = SchoolActivity(
        aid: 'today',
        name: '今日讲座',
        startTime: DateTime.utc(2026, 5, 12, 10),
        endTime: DateTime.utc(2026, 5, 12, 12),
      );
      expect(activityMatchesTimeScope(todayAct, ActivityTimeScope.today, now), isTrue);
      // 跨天进行中的活动也算今天。
      final ongoing = SchoolActivity(
        aid: 'ongoing',
        name: '进行中',
        startTime: DateTime.utc(2026, 5, 11, 15),
        endTime: DateTime.utc(2026, 5, 12, 12),
      );
      expect(activityMatchesTimeScope(ongoing, ActivityTimeScope.today, now), isTrue);
      // 开始时间未知不匹配今天/近七天，但匹配不限。
      const unknown = SchoolActivity(aid: 'unknown', name: '时间待定');
      expect(activityMatchesTimeScope(unknown, ActivityTimeScope.today, now), isFalse);
      expect(activityMatchesTimeScope(unknown, ActivityTimeScope.nextSevenDays, now), isFalse);
      expect(activityMatchesTimeScope(unknown, ActivityTimeScope.all, now), isTrue);
      // 北京时间跨日边界：UTC 5-11 16:30 = 北京 5-12 00:30，属于今天；UTC 5-11 15:30 = 北京 5-11 23:30，不属于。
      final justAfterMidnight = SchoolActivity(aid: 'a', name: 'a', startTime: DateTime.utc(2026, 5, 11, 16, 30));
      final beforeMidnight = SchoolActivity(aid: 'b', name: 'b', startTime: DateTime.utc(2026, 5, 11, 15, 30));
      expect(activityMatchesTimeScope(justAfterMidnight, ActivityTimeScope.today, now), isTrue);
      expect(activityMatchesTimeScope(beforeMidnight, ActivityTimeScope.today, now), isFalse);
      // 窗口右端不含第 7 天之后的时刻：now=5-12 → 窗口 [5-12, 5-19) 北京；5-19 00:00 开始不在近七天，5-18 23:59 在。
      final day7 = SchoolActivity(aid: 'c', name: 'c', startTime: DateTime.utc(2026, 5, 18, 16));
      final day6 = SchoolActivity(aid: 'd', name: 'd', startTime: DateTime.utc(2026, 5, 18, 15, 59));
      expect(activityMatchesTimeScope(day7, ActivityTimeScope.nextSevenDays, now), isFalse);
      expect(activityMatchesTimeScope(day6, ActivityTimeScope.nextSevenDays, now), isTrue);

      // JSON 往返与持久化。
      const f = ActivityFilter(timeScope: ActivityTimeScope.nextSevenDays, keyword: '讲座');
      final roundTrip = ActivityFilter.fromJson(f.toJson());
      expect(roundTrip, f);
      expect(roundTrip.timeScope, ActivityTimeScope.nextSevenDays);
      expect(const ActivityFilter().isEmpty, isTrue);
      expect(f.isEmpty, isFalse);
      final persist = ActivityController(service: make(account: 'acct-time', dir: tmp.path));
      addTearDown(persist.dispose);
      persist.setFilter(f);
      persist.saveSubscription();
      final reloaded = ActivityController(service: make(account: 'acct-time', dir: tmp.path));
      addTearDown(reloaded.dispose);
      expect(reloaded.current.filter.timeScope, ActivityTimeScope.nextSevenDays);
    });
  });

  group('选择、订阅、提醒与目标', () {
    test('setFilter 不写盘，saveSubscription 才持久化订阅过滤器；提醒写盘', () async {
      final persist = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(persist.dispose);
      const f = ActivityFilter(category: '学术讲座', withScore: true);
      persist.setFilter(f);
      final fresh = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(fresh.dispose);
      expect(fresh.current.subscription.filter, ActivityFilter.empty);
      persist.saveSubscription();
      final reloaded = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(reloaded.dispose);
      expect(reloaded.current.subscription.filter, f);
      expect(reloaded.current.filter, f);
      make(account: 'acct-demo', dir: tmp.path).writeCache(ActivityCachedData(activities: ActivityDemoData.activities(), savedAt: _fixedNow));
      final c = ActivityController(service: make(account: 'acct-demo', dir: tmp.path));
      addTearDown(c.dispose);
      c.setReminder('49925', enabled: true);
      expect(c.isReminderOn('49925'), isTrue);
      final a = c.current.activities.firstWhere((e) => e.aid == '49925');
      expect(a.reminders, contains(ActivityReminderKind.remainderReminder));
      c.setReminder('49925', enabled: false);
      expect(c.isReminderOn('49925'), isFalse);
      expect(c.current.activities.firstWhere((e) => e.aid == '49925').reminders, isNot(contains(ActivityReminderKind.remainderReminder)));
      final r = ActivityController(service: make(account: 'acct-demo', dir: tmp.path));
      addTearDown(r.dispose);
      expect(r.isReminderOn('49925'), isFalse);
    });

    test('select / selectAndLoad：离线不发请求；详情选择保留在 state', () async {
      final c = ActivityController(service: make(demo: true));
      addTearDown(c.dispose);
      await c.refresh();
      expect(c.current.selectedAid, isNull);
      c.select('49924');
      expect(c.current.selectedAid, '49924');
      expect(c.current.selectedActivity?.aid, '49924');
      c.select(null);
      expect(c.current.selectedAid, isNull);
      expect(c.current.selectedActivity, isNull);
      await c.selectAndLoad('49927');
      expect(c.current.selectedAid, '49927');
      // 在线：selectAndLoad 只刷新单个活动，不触发报名/退报写操作。
      final transport = _backend({
        '49924': {'code': 2, 'msg': '已有56人报名，剩余44个报名名额', 'data': {'aid': '49924', 'regist': 0}},
      });
      final online = ActivityController(service: make(transport: transport));
      addTearDown(online.dispose);
      await online.refresh();
      final before = transport.calls.length;
      await online.selectAndLoad('49924');
      expect(transport.calls.length, greaterThan(before));
      expect(transport.calls.skip(before).where((c) => c.contains('regist') && !c.contains('Info')), isEmpty);
      expect(online.current.selectedActivity?.aid, '49924');
    });

    test('register/cancel 在未核实原生写时返回 unsupported 并保留状态', () async {
      final service = make(demo: true);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      await c.refresh();
      final a = c.current.activities.firstWhere((e) => e.aid == '49924');
      final before = c.current.subscription;
      final r = await c.register(a);
      expect(r.outcome, ActivityWriteOutcome.unsupported);
      final r2 = await c.cancel(a);
      expect(r2.outcome, ActivityWriteOutcome.unsupported);
      expect(c.current.subscription.reminderAids, before.reminderAids);
      expect(c.current.activities.firstWhere((e) => e.aid == '49924').registered, a.registered);
      expect(service.nativeWritesAvailable, isFalse);
    });

    test('Flag 门控：1107/1108 关闭时对应能力关闭，默认全开', () async {
      final enabled = make(demo: true);
      final c = ActivityController(service: enabled);
      addTearDown(c.dispose);
      expect(c.monitorEnabled && c.pointsEnabled, isTrue);
      final disabled = <String>{flag1107ActivitiesMonitor, flag1108ActivityPoints};
      final c2 = ActivityController(service: make(demo: true), gateEnabled: (flag) => !disabled.contains(flag));
      addTearDown(c2.dispose);
      expect(c2.monitorEnabled, isFalse);
      expect(c2.pointsEnabled, isFalse);
      await c2.refresh();
      expect(await c2.runMonitor(now: _fixedNow), isEmpty);
    });

    test('runMonitor 通过服务读写监控状态，首轮基线次轮事件', () async {
      final service = make(account: 'acct-a', dir: tmp.path);
      final c = ActivityController(service: service);
      addTearDown(c.dispose);
      await c.refresh();
      final e1 = await c.runMonitor(now: _fixedNow);
      expect(e1, isEmpty);
      expect(c.current.monitorState?.initialized, isTrue);
      final again = await c.runMonitor(now: _fixedNow.add(const Duration(minutes: 10)));
      expect(again, isEmpty);
    });

    test('个人目标可编辑并持久化，可清除', () async {
      final c = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(c.dispose);
      expect(c.current.personalGoal, isNull);
      c.setPersonalGoal(20);
      expect(c.current.personalGoal, 20);
      final r = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(r.dispose);
      expect(r.current.personalGoal, 20);
      c.setPersonalGoal(null);
      expect(c.current.personalGoal, isNull);
      final r2 = ActivityController(service: make(account: 'acct-a', dir: tmp.path));
      addTearDown(r2.dispose);
      expect(r2.current.personalGoal, isNull);
    });
  });

  group('离线演示回退（adoptDemoData）', () {
    test('离线且无缓存时可切换到只读演示数据；不落盘不发请求', () {
      final reader = make(account: 'demo-fallback-a');
      final c = ActivityController(service: reader);
      addTearDown(c.dispose);
      expect(c.current.hasData, isFalse);
      expect(c.service.isOffline, isTrue);
      final demo = ActivityService(useDemoData: true, clock: ActivityDemoData.demoNow, storeDir: '', inMemoryStore: true);
      addTearDown(demo.close);
      c.adoptDemoData(demo);
      expect(c.service, same(demo));
      expect(c.service.useDemoData, isTrue);
      expect(c.current.activities.map((a) => a.aid), containsAll(<String>['49924', '49917', '49927', '49928', '49929']));
      expect(c.current.myItems, isNotEmpty);
      expect(c.current.scores.loaded, isTrue);
      expect(demo.budgetUsed, 0);
      // 不写盘：同账号重新读取仍为空。
      final fresh = make(account: 'demo-fallback-a');
      expect(fresh.readCache().isEmpty, isTrue);
      expect(fresh.readSubscription().reminderAids, isEmpty);
      expect(fresh.readMonitorState(), isNull);
      expect(fresh.readPersonalGoal(), isNull);
    });

    test('已有真实缓存或非离线服务时不进入演示回退', () async {
      final seeded = make(account: 'demo-fallback-b');
      seeded.writeCache(ActivityCachedData(activities: [ActivityDemoData.activities().first.copyWith(name: '真实缓存活动')], savedAt: _fixedNow));
      final c = ActivityController(service: seeded);
      addTearDown(c.dispose);
      expect(c.current.hasData, isTrue);
      final demo = ActivityService(useDemoData: true, clock: ActivityDemoData.demoNow, storeDir: '', inMemoryStore: true);
      addTearDown(demo.close);
      c.adoptDemoData(demo);
      expect(c.service, same(seeded));
      expect(c.current.activities.single.aid, '49924');
      expect(c.current.activities.single.name, '真实缓存活动');
      // 在线服务（fake transport）不进入演示回退。
      final online = make(transport: _backend({'49924': {'code': 2, 'msg': ''}}), account: 'demo-fallback-c');
      final cOnline = ActivityController(service: online);
      addTearDown(cOnline.dispose);
      expect(online.isOffline, isFalse);
      cOnline.adoptDemoData(demo);
      expect(cOnline.service, same(online));
      expect(cOnline.current.activities, isEmpty);
    });
  });

  group('Riverpod provider', () {
    test('activityServiceProvider 默认接入官方 HTTPS 传输层（零构造期请求）；覆写后与 activitiesProvider 同源', () async {
      final isolationDir = Directory.systemTemp.createTempSync('activity_provider_isolation_');
      TestStorageIsolation.install(dataDir: isolationDir.path);
      addTearDown(() {
        TestStorageIsolation.uninstall(clearDataDirOverride: true);
        if (isolationDir.existsSync()) isolationDir.deleteSync(recursive: true);
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final defaults = container.read(activityServiceProvider);
      expect(defaults.hasTransport, isTrue);
      expect(defaults.isOffline, isFalse);
      expect(defaults.budgetUsed, 0);
      expect(defaults.nativeWritesAvailable, isTrue);
      expect(identical(activitiesProvider, activityControllerProvider), isTrue);
      final demo = make(demo: true);
      final overridden = ProviderContainer(overrides: [activityServiceProvider.overrideWithValue(demo)]);
      addTearDown(overridden.dispose);
      final sub = overridden.listen(activitiesProvider, (_, __) {});
      addTearDown(sub.close);
      final ctrl = overridden.read(activityControllerProvider.notifier);
      expect(ctrl.service, same(demo));
      expect(overridden.read(activitiesProvider).activities, isEmpty);
      await ctrl.refresh();
      expect(overridden.read(activitiesProvider).activities, isNotEmpty);
      expect(overridden.read(activitiesProvider).offline, isTrue);
    });
  });

  group('候补清理与并发状态完整性 (T01-T07)', () {
    test('T01-T04: 仅白名单已确认报名状态清理候补，空/待审核/失败/未知状态及分页缺失均保留', () async {
      final now = DateTime(2026, 6, 1, 10, 0);
      final futureStart = DateTime(2026, 6, 5, 14, 0);
      final act = (String aid) => SchoolActivity(
            aid: aid,
            name: '活动 $aid',
            startTime: futureStart,
            endTime: futureStart.add(const Duration(hours: 2)),
          );
      final service = ActivityService(
        account: 'wl-status-acct',
        storeDir: tmp.path,
        clock: () => now,
        transport: _backend({}),
      );
      addTearDown(service.close);

      // T02/T03: 空字符串、待审核、报名失败、未报名、未知新状态均保留
      for (final status in const ['', '待审核', '报名失败', '未报名', '已取消', '已退报', '神秘新状态']) {
        expect(isConfirmedMyActivityStatus(status), isFalse, reason: 'status="$status" 不应视为已确认报名');
      }
      // T04: 明确已确认报名状态返回 true
      for (final status in const ['已报名', '已参加', '已签到', '报名成功', '已通过']) {
        expect(isConfirmedMyActivityStatus(status), isTrue, reason: 'status="$status" 应视为已确认报名');
      }

      // T01: 第三页候补在仅刷新第一页时保留
      final ctrl = ActivityController(service: service);
      addTearDown(ctrl.dispose);
      expect(ctrl.addWaitlist(act('page3-aid')), isTrue);
      expect(ctrl.addWaitlist(act('pending-aid')), isTrue);

      ctrl.pruneWaitlistForTest(
        activities: [act('page1-aid')],
        myItems: [
          MyActivityItem(aid: 'pending-aid', name: '活动 pending-aid', statusName: '待审核'),
        ],
        isPartial: false,
      );
      expect(ctrl.isWaitlistOn('page3-aid'), isTrue);
      expect(ctrl.isWaitlistOn('pending-aid'), isTrue);

      // 已确认报名则清理
      ctrl.pruneWaitlistForTest(
        activities: [act('page1-aid')],
        myItems: [
          MyActivityItem(aid: 'pending-aid', name: '活动 pending-aid', statusName: '已报名'),
        ],
        isPartial: false,
      );
      expect(ctrl.isWaitlistOn('pending-aid'), isFalse);
      expect(ctrl.isWaitlistOn('page3-aid'), isTrue);
    });

    test('T05: 活动开始时间临界值按注入时钟判定', () {
      final now = DateTime(2026, 6, 1, 10, 0);
      final service = ActivityService(
        account: 'wl-clock-acct',
        storeDir: tmp.path,
        clock: () => now,
      );
      addTearDown(service.close);
      final ctrl = ActivityController(service: service);
      addTearDown(ctrl.dispose);

      final exactStart = SchoolActivity(aid: 'exact', name: '刚好开始', startTime: now);
      final laterStart = SchoolActivity(aid: 'later', name: '尚未开始', startTime: now.add(const Duration(seconds: 1)));
      expect(ctrl.addWaitlist(exactStart), isTrue);
      expect(ctrl.addWaitlist(laterStart), isTrue);

      ctrl.pruneWaitlistForTest(
        activities: [exactStart, laterStart],
        myItems: const [],
        isPartial: false,
      );
      expect(ctrl.isWaitlistOn('exact'), isFalse);
      expect(ctrl.isWaitlistOn('later'), isTrue);
    });

    test('T06-T07: ActivityStore.updateBackgroundState 保留并发字段且不误删重加的同 ID 候补', () {
      final now = DateTime(2026, 6, 1, 10, 0);
      final store = ActivityLocalStore(baseDir: tmp.path, account: 'wl-tx-acct');
      final e1 = WaitlistEntry(aid: 'A1', name: '活动1', addedAt: now, entryId: 'v1');
      store.updateBackgroundState((s) => s.copyWith(
            baselineEstablished: true,
            knownAids: {'K1'},
            waitlistItems: {'A1': e1},
          ));

      // 模拟后台更新 knownAids，同时前台删除并重加 A1（新 entryId: v2）
      store.updateBackgroundState((s) {
        final next = Map<String, WaitlistEntry>.from(s.waitlistItems)
          ..['A1'] = WaitlistEntry(aid: 'A1', name: '活动1', addedAt: now.add(const Duration(minutes: 1)), entryId: 'v2');
        return s.copyWith(waitlistItems: next);
      });
      store.updateBackgroundState((s) => s.copyWith(knownAids: {...s.knownAids, 'K2'}));

      // 旧清理任务试图按 v1 删除 A1，不应删除 v2
      store.updateBackgroundState((s) {
        final next = Map<String, WaitlistEntry>.from(s.waitlistItems);
        if (next['A1']?.entryId == 'v1') {
          next.remove('A1');
        }
        return s.copyWith(waitlistItems: next);
      });

      final finalState = store.readBackgroundState();
      expect(finalState.knownAids, containsAll(['K1', 'K2']));
      expect(finalState.waitlistItems['A1']?.entryId, 'v2');
    });
  });
}
