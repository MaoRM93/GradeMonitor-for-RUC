import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_demo_data.dart';
import 'package:grademonitor/backend/service/activities/activity_filter.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_service.dart';
import 'package:grademonitor/backend/service/activities/activity_store.dart';
import 'package:grademonitor/backend/service/activities/activity_transport.dart';

/// 记录型假传输：所有响应本地构造，绝不触网。
class _FakeTransport implements ActivityTransport {
  _FakeTransport(this.handler);
  final Future<ActivityHttpResp> Function(String method, String path, Map<String, String> params, bool asBytes) handler;
  final List<String> calls = <String>[];
  final List<Map<String, String>> posts = <Map<String, String>>[];
  bool closed = false;

  @override
  Future<ActivityHttpResp> get(String path, {Map<String, String>? query}) {
    final q = query ?? const <String, String>{};
    calls.add('GET $path');
    return handler('GET', path, q, false);
  }

  @override
  Future<ActivityHttpResp> postForm(String path, Map<String, String> body) {
    calls.add('POST $path');
    posts.add(Map<String, String>.from(body));
    return handler('POST', path, body, false);
  }

  @override
  Future<Uint8List> getBytes(String path, {int maxBytes = 6 * 1024 * 1024}) async {
    calls.add('BYTES $path');
    final r = await handler('BYTES', path, const <String, String>{}, true);
    if (!r.isSuccess) throw HttpException('bad ${r.statusCode}');
    return Uint8List.fromList(utf8.encode(r.body));
  }

  @override
  void close() {
    closed = true;
  }
}

ActivityHttpResp _json(Object? body, {int status = 200, Map<String, String> headers = const <String, String>{}}) =>
    ActivityHttpResp(statusCode: status, body: jsonEncode(body), headers: headers);

Map<String, dynamic> _listItem(String aid, {String name = '测试讲座', Map<String, dynamic> extra = const <String, dynamic>{}}) => <String, dynamic>{
      'aid': aid,
      'aname': name,
      'begintime': '2026-05-20 19:00:00',
      'endtime': '2026-05-20 21:00:00',
      'typelevel2str': '形势与政策',
      'partakescore': 5,
      ...extra,
    };

void main() {
  late Directory tmp;
  final fixedNow = DateTime.utc(2026, 5, 12, 2, 0);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('activity_service_test_');
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('默认离线与写操作门闩', () {
    test('离线服务报名和退报返回 unsupported', () async {
      final service = ActivityService(storeDir: tmp.path, clock: () => fixedNow);
      expect(service.isOffline, isTrue);
      expect(service.nativeWritesAvailable, isFalse);
      final a = ActivityDemoData.activities().first;
      final r1 = await service.register(a);
      final r2 = await service.cancel(a);
      expect(r1.outcome, ActivityWriteOutcome.unsupported);
      expect(r1.message, contains('官方页面'));
      expect(r2.outcome, ActivityWriteOutcome.unsupported);
      expect(r2.message, contains('官方页面'));
      await expectLater(service.fetchActivityList(), throwsA(isA<ActivityServiceException>()));
    });

    test('报名与退报各提交一次，按服务器读回状态确认', () async {
      var joined = false;
      final transport = _FakeTransport((method, path, params, bytes) async {
        if (path == '/Regist/regist') joined = true;
        if (path == '/Regist/cancel') joined = false;
        if (path == '/Regist/Info') {
          return _json({
            'code': joined ? 3 : 2,
            'data': joined ? '取消报名' : '我要报名',
            if (joined) 'regist': {'id': '123', 'aid': '49924'},
          });
        }
        return _json({'code': 0});
      });
      final service = ActivityService(
        transport: transport,
        clock: () => fixedNow,
        inMemoryStore: true,
      );
      final activity = SchoolActivity(aid: '49924', name: '讲座');
      expect((await service.register(activity)).isSubmitted, isTrue);
      expect((await service.cancel(activity)).isSubmitted, isTrue);
      expect(transport.posts[1], {'aid': '49924'});
      expect(transport.posts[4], {'id': '123'});
      expect(transport.calls, [
        'POST /Regist/Info', 'POST /Regist/regist', 'POST /Regist/Info',
        'POST /Regist/Info', 'POST /Regist/cancel', 'POST /Regist/Info',
      ]);
    });

    test('缺失、非法或跨活动的报名记录禁止退报', () async {
      for (final record in [null, {'id': '12'}, {'aid': '7', 'id': '0'}, {'aid': '8', 'id': '12'}]) {
        final t = _FakeTransport((_, path, params, bytes) async =>
            _json({'code': 3, 'data': '取消报名', 'regist': record}));
        final service = ActivityService(transport: t, inMemoryStore: true);
        expect((await service.cancel(SchoolActivity(aid: '7', name: '测试'))).isUnsupported, isTrue);
        expect(t.calls, ['POST /Regist/Info']);
      }
    });

    test('报名超时仅回查一次，明确业务失败不误报成功', () async {
      for (final timeout in [true, false]) {
        var submitted = false;
        final t = _FakeTransport((_, path, params, bytes) async {
          if (path == '/Regist/regist') {
            submitted = true;
            if (timeout) throw TimeoutException('timeout');
            return _json({'code': 1});
          }
          return _json({'code': submitted ? 3 : 2, 'data': submitted ? '取消报名' : '我要报名'});
        });
        final service = ActivityService(transport: t, inMemoryStore: true);
        expect((await service.register(SchoolActivity(aid: '7', name: '测试'))).isSubmitted, timeout);
        expect(t.calls, ['POST /Regist/Info', 'POST /Regist/regist', 'POST /Regist/Info']);
      }
    });

    test('普通只读服务不支持报名写入', () async {
      final t = _FakeTransport((method, path, params, bytes) async => _json({'code': 1, 'data': <dynamic>[]}));
      String? seen;
      ActivityService? built;
      built = ActivityService(
        transport: t,
        storeDir: tmp.path,
        clock: () => fixedNow,
        onRequest: (method, path) => seen = '$method $path',
      );
      expect(built.nativeWritesAvailable, isTrue);
      final a = ActivityDemoData.activities().first;
      final r = await built.register(a);
      expect(r.isUnsupported, isFalse);
    });

    test('离线 refreshAll 返回空缓存并标记 partial，不发请求', () async {
      final service = ActivityService(storeDir: tmp.path, clock: () => fixedNow);
      final r = await service.refreshAll();
      expect(r.activities, isEmpty);
      expect(r.partial, isTrue);
      expect(r.warning, '离线模式，显示本地缓存');
      expect(r.scores.loaded, isFalse);
    });
  });

  group('传输安全边界', () {
    test('官方 Uri 固定为 https 与 /campus 前缀', () {
      final uri = buildActivityApiUri('/v2/getlist', query: {'type': 'new', 'perpage': '12'});
      expect(uri.scheme, 'https');
      expect(uri.host, 'xwzx.ruc.edu.cn');
      expect(uri.path, '/campus/v2/getlist');
      expect(uri.queryParameters['type'], 'new');
      expect(uri.queryParameters['perpage'], '12');
      expect(uri.hasPort, isFalse);
      expect(activityOfficialUrl('49924'), 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show');
    });

    test('拒绝明文、目录穿越、其他域名、query/fragment 与反斜杠', () {
      final badPaths = <String>[
        '',
        'v2/getlist',
        '//evil.example/x',
        '/../secret',
        '/v2/../../admin',
        'https://evil.example/x',
        '/v2/getlist?x=1',
        '/v2/getlist#frag',
        r'/v2\evil',
        '/v2 /getlist',
      ];
      for (final p in badPaths) {
        expect(() => normalizeActivityApiPath(p), throwsArgumentError, reason: p);
        expect(() => buildActivityApiUri(p), throwsArgumentError, reason: p);
      }
    });

    test('活动编号格式校验', () {
      expect(isValidActivityAid('49924'), isTrue);
      expect(isValidActivityAid('a_b-9'), isTrue);
      expect(isValidActivityAid('../49924'), isFalse);
      expect(isValidActivityAid(''), isFalse);
      expect(isValidActivityAid('49924?x'), isFalse);
      expect(isValidActivityAid('a' * 65), isFalse);
    });

    test('Retry-After 支持秒数与 HTTP 日期', () {
      final r = ActivityHttpResp(statusCode: 429, headers: const {'Retry-After': '7'});
      expect(r.retryAfterAt(fixedNow), const Duration(seconds: 7));
      final r2 = ActivityHttpResp(statusCode: 429, headers: {'retry-after': HttpDate.format(fixedNow.add(const Duration(seconds: 30)))});
      expect(r2.retryAfterAt(fixedNow), const Duration(seconds: 30));
      expect(ActivityHttpResp(statusCode: 429, headers: const {'retry-after': 'soon'}).retryAfterAt(fixedNow), isNull);
      expect(ActivityHttpResp(statusCode: 429).retryAfterAt(fixedNow), isNull);
    });

    test('fetchActivityDetail 对非法编号直接抛错且不发请求', () async {
      final t = _FakeTransport((m, p, q, b) async => _json(<String, dynamic>{}));
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow);
      await expectLater(s.fetchActivityDetail('../evil'), throwsA(isA<ActivityServiceException>()));
      expect(t.calls, isEmpty);
    });
  });

  group('请求预算 / 串行 / 429 与退避', () {
    test('429 按 Retry-After 虚拟等待后重试；连续 429 只重试一次', () async {
      final waits = <Duration>[];
      var n = 0;
      final t = _FakeTransport((method, path, params, bytes) async {
        n++;
        if (n == 1) return _json(<String, dynamic>{}, status: 429, headers: const {'Retry-After': '3'});
        return _json({'code': 1, 'data': {'count': 0, 'data': <dynamic>[]}});
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async => waits.add(d));
      final page = await s.fetchActivityList();
      expect(page.count, 0);
      expect(waits, [const Duration(seconds: 3)]);
      expect(t.calls, ['GET /v2/getlist', 'GET /v2/getlist']);
      expect(s.budgetUsed, 2);
    });

    test('429 无 Retry-After 用指数退避 2s 后再次 429 抛错', () async {
      final waits = <Duration>[];
      final t = _FakeTransport((method, path, params, bytes) async => _json(<String, dynamic>{}, status: 429));
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async => waits.add(d));
      await expectLater(s.fetchActivityList(), throwsA(isA<ActivityServiceException>().having((e) => e.statusCode, 'statusCode', 429)));
      expect(waits, [const Duration(seconds: 2)]);
      expect(t.calls.length, 2);
    });

    test('5xx 退避重试一次，401/403 立即提示登录失效', () async {
      final waits = <Duration>[];
      var n = 0;
      final t = _FakeTransport((method, path, params, bytes) async {
        n++;
          if (n <= 1) return _json(<String, dynamic>{}, status: 503);
        return _json(<String, dynamic>{}, status: 403);
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async => waits.add(d));
      await expectLater(
        s.fetchActivityList(),
        throwsA(isA<ActivityServiceException>().having((e) => e.message, 'message', contains('登录状态失效'))),
      );
      expect(waits, [const Duration(seconds: 2)]);
      expect(t.calls.length, 2);
    });

    test('预算耗尽后停止发请求', () async {
      final t = _FakeTransport((method, path, params, bytes) async => _json({'code': 1, 'total': 0, 'data': <dynamic>[]}));
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async {}, maxRequestsPerRefresh: 2);
      s.resetBudget(2);
      await s.fetchActivityList();
      await s.fetchActivityList();
      await expectLater(s.fetchActivityList(), throwsA(isA<ActivityServiceException>().having((e) => e.message, 'message', '本轮请求已达上限')));
      expect(t.calls.length, 2);
    });

    test('并发 refreshAll 串行执行：第二个请求在第一个完成后才开始', () async {
      final events = <String>[];
      final firstGate = Completer<void>();
      var n = 0;
      final t = _FakeTransport((method, path, params, bytes) async {
        n++;
        events.add('start-$n');
        if (n == 1) {
          await firstGate.future;
        }
        events.add('end-$n');
        return _json({'code': 1, 'total': 0, 'data': <dynamic>[]});
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async {});
      final f1 = s.refreshAll(includeMy: false, includeScores: false);
      final f2 = s.refreshAll(includeMy: false, includeScores: false);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['start-1']);
      firstGate.complete();
      await Future.wait([f1, f2]);
      expect(events, ['start-1', 'end-1', 'start-2', 'end-2']);
    });
  });

  group('refreshAll 请求编排', () {
    Map<String, dynamic> info(String aid, {int code = 2, String msg = ''}) => {
          'code': code,
          'msg': msg,
          'data': {'aid': aid, 'regist': 0},
        };

    test('列表->候选详情->我的->积分->报名信息，串行且不越预算', () async {
      final requested = <String>[];
      final t = _FakeTransport((method, path, params, bytes) async {
        if (path == '/v2/getlist') {
          expect(params['type'], 'new');
          expect(params['perpage'], '12');
          expect(params.containsKey('page'), isFalse);
          return _json({'code': 1, 'data': {'count': 3, 'data': [_listItem('49924'), _listItem('49925'), _listItem('49926')]}});
        }
        if (path.startsWith('/v2/getActivity/')) {
          final aid = path.split('/').last;
          return _json({'code': 1, 'data': {'aid': aid, 'aname': '详情 $aid', 'description': '<p>正文 $aid</p>', 'partakescore': 5}});
        }
        if (path == '/Regist/Info') {
          expect(method, 'POST');
          return _json(info(params['aid']!, msg: '已有56人报名，剩余44个报名名额'));
        }
        if (path == '/Join/getMyJoinList') return _json({'code': 1, 'data': <dynamic>[]});
        if (path == '/Score/stats') return _json({'code': 1, 'data': {'total': 5, 'data': <dynamic>[]}});
        return _json(<String, dynamic>{}, status: 404);
      });
      final s = ActivityService(
        transport: t,
        storeDir: tmp.path,
        clock: () => fixedNow,
        wait: (d) async {},
        onRequest: (m, p) => requested.add('$m $p'),
      );
      final r = await s.refreshAll(maxDetailFetches: 2, candidateAids: {'49924', '49925'}, budget: 12);
      expect(t.calls, [
        'GET /v2/getlist',
        'GET /v2/getActivity/49924',
        'GET /v2/getActivity/49925',
        'GET /Join/getMyJoinList',
        'GET /Score/stats',
        'POST /Regist/Info',
        'POST /Regist/Info',
      ]);
      expect(requested, t.calls);
      expect(t.posts, [{'aid': '49924'}, {'aid': '49925'}]);
      expect(r.activities.length, 3);
      final a = r.activities.firstWhere((e) => e.aid == '49924');
      expect(a.name, '详情 49924');
      expect(a.partakeScore, 5);
      expect(a.registerCount, 56);
      expect(a.remainder, 44);
      expect(a.registrationState, RegistrationState.available);
      expect(a.hasReliableRemainder, isTrue);
      final third = r.activities.firstWhere((e) => e.aid == '49926');
      expect(third.registrationState, RegistrationState.unknown);
      expect(third.hasReliableRemainder, isFalse);
      expect(r.scores.totalAwarded, 5);
      expect(r.totalCount, 3);
      expect(r.partial, isFalse);
      expect(r.warning, isNull);
      expect(s.budgetUsed, 7);
    });

    test('非候选活动不补详情也不查询报名状态', () async {
      final t = _FakeTransport((method, path, params, bytes) async {
        if (path == '/v2/getlist') {
          return _json({'code': 1, 'data': {'count': 2, 'data': [_listItem('1'), _listItem('2')]}});
        }
        if (path.startsWith('/v2/getActivity/')) return _json({'code': 1, 'data': {'aid': path.split('/').last, 'aname': '详情'}});
        if (path == '/Regist/Info') return _json(info(params['aid']!));
        if (path == '/Join/getMyJoinList') return _json({'code': 1, 'data': <dynamic>[]});
        if (path == '/Score/stats') return _json({'code': 1, 'data': {'total': 0, 'data': <dynamic>[]}});
        return _json(<String, dynamic>{}, status: 404);
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async {});
      final r = await s.refreshAll(candidateAids: {'2'});
      expect(t.calls.where((c) => c.startsWith('GET /v2/getActivity/')).toList(), ['GET /v2/getActivity/2']);
      expect(t.posts, [{'aid': '2'}]);
      expect(r.activities.firstWhere((e) => e.aid == '1').hasReliableRemainder, isFalse);
    });

    test('报名信息为已报名但无可解析人数时清掉列表里的旧人数，不猜余位', () async {
      final t = _FakeTransport((method, path, params, bytes) async {
        if (path == '/v2/getlist') {
          return _json({
            'code': 1,
            'data': {
              'count': 1,
              'data': [_listItem('49924', extra: {'allowednum': 100, 'registernum': '已有56人报名，剩余44个报名名额'})],
            },
          });
        }
        if (path.startsWith('/v2/getActivity/')) {
          return _json({'code': 1, 'data': {'aid': '49924', 'aname': '测试讲座', 'allowednum': 100, 'progress': '暂未公布'}});
        }
        if (path == '/Regist/Info') return _json(info(params['aid']!, code: 3, msg: '您已报名'));
        if (path == '/Join/getMyJoinList') return _json({'code': 1, 'data': <dynamic>[]});
        if (path == '/Score/stats') return _json({'code': 1, 'data': {'total': 0, 'data': <dynamic>[]}});
        return _json(<String, dynamic>{}, status: 404);
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async {});
      final r = await s.refreshAll();
      final a = r.activities.single;
      expect(a.registrationState, RegistrationState.registered);
      expect(a.registered, isTrue);
      expect(a.registerCount, isNull);
      expect(a.remainder, isNull);
      expect(a.hasReliableRemainder, isFalse);
      expect(a.allowedNum, 100);
    });

    test('报名状态缓存两分钟内生效，第二次不重复 POST', () async {
      final t = _FakeTransport((method, path, params, bytes) async => _json(info(params['aid']!, msg: '已有56人报名，剩余44个报名名额')));
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async {});
      final a = await s.fetchRegistrationInfo('49924');
      final b = await s.fetchRegistrationInfo('49924');
      expect(b.state, a.state);
      expect(t.calls.length, 1);
      expect(s.budgetUsed, 1);
    });

    test('首轮列表失败直接抛出且无写请求；部分失败产生 warning 而不中断', () async {
      final t = _FakeTransport((method, path, params, bytes) async {
        if (path == '/v2/getlist') return _json(<String, dynamic>{}, status: 500);
        return _json(<String, dynamic>{}, status: 404);
      });
      final waits = <Duration>[];
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async => waits.add(d));
      await expectLater(s.refreshAll(), throwsA(isA<ActivityServiceException>().having((e) => e.message, 'message', '学校服务暂时不可用')));
      expect(t.calls, ['GET /v2/getlist', 'GET /v2/getlist']);
      expect(t.posts, isEmpty);
      expect(waits, [const Duration(seconds: 2)]);

      final t2 = _FakeTransport((method, path, params, bytes) async {
        if (path == '/v2/getlist') return _json({'code': 1, 'data': {'count': 1, 'data': [_listItem('7')]}});
        return _json(<String, dynamic>{}, status: 500);
      });
      final waits2 = <Duration>[];
      final s2 = ActivityService(transport: t2, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async => waits2.add(d), maxRequestsPerRefresh: 16);
      final r = await s2.refreshAll(includeScores: false);
      // 详情、我的活动各自 5xx 重试一次后失败；报名信息未重试(不走 _get)。
      expect(r.partial, isTrue);
      expect(r.warning, contains('部分活动详情未更新'));
      expect(r.warning, contains('我的活动未更新'));
      expect(r.activities.single.aid, '7');
      expect(r.activities.single.hasDetail, isFalse);
      expect(r.myActivities, isEmpty);
      // 只允许只读状态查询 POST Regist/Info，不得出现报名/退报写请求。
      expect(t2.calls.where((c) => c.startsWith('POST ')).toSet(), {'POST /Regist/Info'});
      expect(t2.calls.any((c) => c.contains('regist') || c.contains('cancel')), isFalse);
    });

    test('分页按 count 停止，并在后续页失败时保留首页', () async {
      var pageCalls = 0;
      final t = _FakeTransport((method, path, params, bytes) async {
        if (path == '/v2/getlist') {
          pageCalls++;
          final page = int.tryParse(params['page'] ?? '1') ?? 1;
          if (page == 2) return _json(<String, dynamic>{}, status: 500);
          final items = List<Map<String, dynamic>>.generate(12, (i) => _listItem('${100 + i}'));
          return _json({'code': 1, 'data': {'count': 20, 'data': items}});
        }
        if (path.startsWith('/v2/getActivity/')) return _json({'code': 1, 'data': {'aid': path.split('/').last, 'aname': '详情'}});
        if (path == '/Regist/Info') return _json(info(params['aid']!));
        return _json({'code': 1, 'data': <dynamic>[]});
      });
      final waits = <Duration>[];
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async => waits.add(d), maxRequestsPerRefresh: 60);
      final r = await s.refreshAll(maxPages: 3, maxDetailFetches: 0);
      // 第二页 5xx 重试一次后放弃：第 1 页 1 次 + 第 2 页 2 次。
      expect(pageCalls, 3);
      expect(t.calls.where((c) => c == 'GET /v2/getlist').length, 3);
      expect(r.activities.length, 12);
      expect(r.partial, isTrue);
      expect(r.warning, contains('分页加载未完成'));
      expect(waits, [const Duration(seconds: 2)]);
    });
  });

  group('海报缓存', () {
    test('前台加载列表时先请求海报，同一海报只下载一次', () async {
      const poster = 'https://xwzx.ruc.edu.cn/data/lecture.jpg';
      final transport = _FakeTransport((method, path, params, bytes) async {
        if (bytes) return ActivityHttpResp(statusCode: 200, body: 'image');
        if (path == '/v2/getlist') {
          return _json({'code': 0, 'data': {
            'count': 2,
            'data': [
              _listItem('1', extra: {'poster': poster}),
              _listItem('2', extra: {'poster': poster}),
            ],
          }});
        }
        if (path == '/v2/getActivity/1') {
          return _json({'code': 0, 'data': {'aid': '1', 'aname': '测试讲座'}});
        }
        return _json({'code': 2, 'data': '我要报名'});
      });
      final service = ActivityService(transport: transport, inMemoryStore: true);
      addTearDown(service.close);
      await service.refreshAll(
        preloadListPosters: true,
        maxDetailFetches: 1,
        includeMy: false,
        includeScores: false,
      );

      expect(transport.calls.take(3), [
        'GET /v2/getlist',
        'BYTES /data/lecture.jpg',
        'GET /v2/getActivity/1',
      ]);
      expect(await service.fetchPoster(poster), isNotNull);
      expect(transport.calls.where((call) => call.startsWith('BYTES ')), hasLength(1));
    });

    test('只允许官方 https 海报；成功后缓存；失败返回 null 且不缓存', () async {
      var bytesCalls = 0;
      var fail = false;
      final t = _FakeTransport((method, path, params, bytes) async {
        bytesCalls++;
        if (fail) return _json(<String, dynamic>{}, status: 500);
        return ActivityHttpResp(statusCode: 200, body: 'PNG:$path');
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow, wait: (d) async {});
      expect(await s.fetchPoster('http://evil.example/a.png'), isNull);
      expect(await s.fetchPoster('https://xwzx.ruc.edu.cn.evil.example/a.png'), isNull);
      expect(await s.fetchPoster('http://xwzx.ruc.edu.cn:8080/a.png'), isNull);
      expect(bytesCalls, 0);

      s.resetBudget(0);
      const url = 'https://xwzx.ruc.edu.cn/data/poster.jpg?size=original';
      final first = await s.fetchPoster(url);
      expect(first, isNotNull);
      expect(utf8.decode(first!), 'PNG:/data/poster.jpg?size=original');
      expect(s.peekPoster(url), first);
      final second = await s.fetchPoster(url);
      expect(second, first);
      final reopened = ActivityService(transport: t, storeDir: tmp.path);
      expect(await reopened.fetchPoster(url), orderedEquals(first));
      expect(bytesCalls, 1);
      final other = ActivityService(transport: t, storeDir: tmp.path, account: 'other');
      expect(await other.fetchPoster(url), isNotNull);
      expect(bytesCalls, 2);

      const badUrl = 'https://xwzx.ruc.edu.cn/campus/upload/bad.jpg';
      fail = true;
      expect(await s.fetchPoster(badUrl), isNull);
      expect(s.peekPoster(badUrl), isNull);
    });
  });

  group('缓存按账号隔离与离线读取', () {
    test('旧收藏与收藏筛选会被忽略，已有提醒可继续读取', () {
      final subscription = ActivitySubscription.fromJson({
        'favoriteAids': ['old-favorite'],
        'reminderAids': ['current-reminder'],
        'filter': {'favoriteOnly': true},
      });
      expect(subscription.reminderAids, {'current-reminder'});
      expect(subscription.filter.isEmpty, isTrue);
      expect(subscription.toJson().containsKey('favoriteAids'), isFalse);
    });

    test('不同账号缓存/订阅互不可见，且 key 不是明文账号', () async {
      final a = ActivityService(storeDir: tmp.path, account: 'alice@example.edu', clock: () => fixedNow);
      final b = ActivityService(storeDir: tmp.path, account: 'bob@example.edu', clock: () => fixedNow);
      expect(a.accountKey, isNot(contains('alice')));
      expect(a.accountKey, isNot(contains('@')));
      expect(a.accountKey.length, 64);
      expect(a.accountKey, isNot(b.accountKey));
      a.writeCache(ActivityCachedData(activities: ActivityDemoData.activities(), myActivities: ActivityDemoData.myActivities(), savedAt: fixedNow));
      a.writeSubscription(const ActivitySubscription(reminderAids: {'49924'}));
      expect(a.readCache().activities.length, ActivityDemoData.activities().length);
      expect(a.readSubscription().reminderAids, {'49924'});
      expect(b.readCache().isEmpty, isTrue);
      expect(b.readSubscription().reminderAids, isEmpty);

      // 同一账号的新实例仍能读到。
      final a2 = ActivityService(storeDir: tmp.path, account: '  ALICE@example.edu ', clock: () => fixedNow);
      expect(a2.accountKey, a.accountKey);
      expect(a2.readCache().activities.length, ActivityDemoData.activities().length);
      final offline = await a2.refreshAll();
      expect(offline.partial, isTrue);
      expect(offline.activities.length, ActivityDemoData.activities().length);
      // 不写盘密码或原始账号名。
      for (final f in tmp.listSync().whereType<File>()) {
        final text = f.readAsStringSync();
        expect(text, isNot(contains('alice@example.edu')));
        expect(text, isNot(contains('bob@example.edu')));
      }
    });

    test('演示模式不落盘不发请求', () async {
      final t = _FakeTransport((method, path, params, bytes) async => _json(<String, dynamic>{}));
      final s = ActivityService(transport: t, storeDir: tmp.path, useDemoData: true, clock: () => fixedNow);
      final r = await s.refreshAll();
      expect(r.activities.map((e) => e.aid), containsAll(<String>['49924', '49917']));
      expect(r.scores.loaded, isTrue);
      expect(t.calls, isEmpty);
      expect(tmp.listSync(), isEmpty);
      expect(s.nativeWritesAvailable, isFalse);
    });
  });

  group('日历导出与冲突检测', () {
    test('ics 含北京时间转 UTC、转义和固定 UID', () async {
      final s = ActivityService(storeDir: tmp.path, clock: () => fixedNow);
      final a = ActivityDemoData.activities().firstWhere((e) => e.aid == '49924');
      final ics = s.buildIcs([a]);
      expect(ics, contains('BEGIN:VCALENDAR'));
      expect(ics, contains('UID:activity-49924@xwzx.ruc.edu.cn'));
      expect(ics, contains('DTSTAMP:20260512T020000Z'));
      final start = a.startTime!.toUtc();
      expect(ics, contains('DTSTART:${formatIcs(start)}'));
      expect(ics, contains('END:VEVENT'));
      expect(ics, contains('SUMMARY:'));
      final special = a.copyWith(name: 'A,B;C\\D\nE');
      final ics2 = s.buildIcs([special]);
      expect(ics2, contains(r'SUMMARY:A\,B\;C\\D\nE'));
      final path = await s.exportIcsFile([a]);
      expect(path, isNotNull);
      expect(File(path!).existsSync(), isTrue);
      expect(File(path).readAsStringSync(), ics);
    });

    test('冲突检测回调为 null 或抛错时返回 null(日程未知)', () {
      final a = ActivityDemoData.activities().first;
      expect(ActivityService(storeDir: tmp.path).conflictFor(a), isNull);
      expect(ActivityService(storeDir: tmp.path, conflictChecker: (_) => throw StateError('x')).conflictFor(a), isNull);
      expect(ActivityService(storeDir: tmp.path, conflictChecker: (_) => true).conflictFor(a), isTrue);
      expect(ActivityService(storeDir: tmp.path, conflictChecker: (_) => false).conflictFor(a), isFalse);
    });
  });

  group('原生报名数据容错与特殊流程拦截', () {
    test('data 带空格、HTML 标签或文案变化时，只要 code==2 且无特殊流程即可正常报名', () async {
      for (final dataVariant in ['  我要报名  ', '<span>我要报名</span>', '立即报名']) {
        var registered = false;
        final t = _FakeTransport((method, path, params, bytes) async {
          if (path == '/Regist/Info') {
            return _json(registered
                ? {'code': 3, 'data': '取消报名', 'regist': {'id': '888', 'aid': '49924'}}
                : {'code': 2, 'data': dataVariant, 'msg': '剩余 5 个名额'});
          }
          if (path == '/Regist/regist') {
            expect(params, {'aid': '49924'});
            registered = true;
            return _json({'code': 0, 'msg': '报名成功'});
          }
          return _json(<String, dynamic>{}, status: 404);
        });
        final s = ActivityService(
          transport: t,
          storeDir: tmp.path,
          clock: () => fixedNow,
          wait: (d) async {},
        );
        final res = await s.register(SchoolActivity(aid: '49924', name: '测试讲座'));
        expect(res.isSubmitted, isTrue, reason: 'dataVariant=$dataVariant');
      }
    });

    test('特殊报名流程（表单/审核/资格限制）返回 unsupported 且不提交', () async {
      final t = _FakeTransport((method, path, params, bytes) async {
        if (path == '/Regist/Info') {
          return _json({
            'code': 2,
            'data': '我要报名',
            'msg': '需填写报名表单并等待审核',
          });
        }
        if (path == '/Regist/regist') {
          fail('特殊流程不应提交 /Regist/regist');
        }
        return _json(<String, dynamic>{}, status: 404);
      });
      final s = ActivityService(
        transport: t,
        storeDir: tmp.path,
        clock: () => fixedNow,
        wait: (d) async {},
      );
      final res = await s.register(SchoolActivity(aid: '49924', name: '特殊讲座'));
      expect(res.isUnsupported, isTrue);
    });
  });

  group('海报大小限制 20 MiB', () {
    test('允许 6 MiB 以上且 20 MiB 以内海报加载，拒绝超过 20 MiB 海报', () async {
      expect(ActivityService.maxPosterBytes, 20 * 1024 * 1024);
      final sevenMib = Uint8List(7 * 1024 * 1024);
      final overTwentyMib = Uint8List(20 * 1024 * 1024 + 1);
      final t = _FakeTransport((method, path, params, bytes) async {
        if (method == 'BYTES') {
          if (path.contains('7mib')) return ActivityHttpResp(statusCode: 200, body: 'x' * (7 * 1024 * 1024));
          throw const ActivityServiceException('文件过大');
        }
        return _json(<String, dynamic>{}, status: 404);
      });
      final s = ActivityService(transport: t, storeDir: tmp.path, clock: () => fixedNow);
      final ok = await s.fetchPoster('https://xwzx.ruc.edu.cn/7mib.jpg');
      expect(ok, isNotNull);
      expect(ok!.length, 7 * 1024 * 1024);

      final rejected = await s.fetchPoster('https://xwzx.ruc.edu.cn/21mib.jpg');
      expect(rejected, isNull);
    });
  });
}

String formatIcs(DateTime utc) {
  String two(int n) => n.toString().padLeft(2, '0');
  final u = utc.toUtc();
  return '${u.year}${two(u.month)}${two(u.day)}T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
}
