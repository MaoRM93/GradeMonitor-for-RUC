import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:grademonitor/backend/storage/cache_storage.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_time.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_models.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/providers/career_lectures_provider.dart';

import 'support/career_lecture_test_client.dart';

void main() {
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('career-posters-');
    CacheStorage.testDataDirOverride = dir.path;
    addTearDown(() {
      CacheStorage.testDataDirOverride = null;
      dir.deleteSync(recursive: true);
    });
  });
  group('职业讲座数据源', () {
    const id = '2132745189015465985';
    test('列表、翻页和详情读取最新授权，退出后不复用旧令牌', () async {
      String? token = 'first';
      final client = FakeCareerClient(
        onPost: (_, _) async => careerListOk([careerRow(id)]),
        onGet: (_) async => careerDetailOk(careerRow(id)),
      );
      final service = CareerLectureService(client: client, readToken: () async => token);
      addTearDown(service.close);
      await service.fetchList();
      token = 'second';
      await service.fetchList(current: 2, search: '讲座');
      await service.fetchDetail(id);
      token = null;
      await expectLater(service.fetchList(), throwsA(isA<CareerLectureFailure>()));
      expect(client.tokens, ['first', 'second', 'second']);
    });

    test('再次进入必须重新验证，失败清空旧列表且不请求职业接口', () async {
      var checks = 0;
      final client = FakeCareerClient(
        onPost: (_, _) async => careerListOk([careerRow(id)]),
        onGet: (_) async => careerDetailOk(careerRow(id)),
      );
      final service = CareerLectureService(
        client: client,
        readToken: () async => ++checks == 1 ? 'first' : null,
      );
      final controller = CareerLectureController(service: service);
      addTearDown(service.close);
      addTearDown(controller.dispose);
      await controller.refresh();
      expect(controller.current.records, isNotEmpty);
      controller.enter();
      expect(controller.current.records, isEmpty);
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.error?.kind, CareerLectureFailureKind.auth);
      expect(client.posts, hasLength(1));
      await expectLater(service.fetchDetail(id), throwsA(isA<CareerLectureFailure>()));
      expect(client.gets, isEmpty);
    });

    test('列表保留字符串 ID、筛选字段和原响应分页，时间按北京时间解析', () async {
      final client = FakeCareerClient(
        onPost: (_, _) async =>
            careerListOk([careerRow(id, title: '京东集团企业参访', period: 3)]),
        onGet: (_) async => careerDetailOk(careerRow(id)),
      );
      final service = CareerLectureService(client: client);
      addTearDown(service.close);
      final page = await service.fetchList(current: 2, size: 6, search: ' 京东 ');
      expect(page.total, 1);
      expect(page.records.single.id, id);
      expect(page.records.single.id, isA<String>());
      expect(page.records.single.periodLabel, '3 学时');
      expect(
        formatBeijingDateTime(page.records.single.startTime),
        '2026-12-20 14:00',
      );
      expect(
        page.records.single.posterUrl,
        'https://career.ruc.edu.cn/static/images/202611/cover.jpg',
      );
      expect(client.posts.single, {
        'current': 2,
        'size': 6,
        'search': '京东',
        'type': '',
        'field': '',
        'startTime': '',
        'endTime': '',
        'state': '',
      });
    });

    test('列表返回业务错误、缺少 data 或 records 时不可用，不误判成空列表', () async {
      for (final response in [
        careerResponse({'code': 500, 'msg': 'busy'}),
        careerResponse({'code': 0, 'msg': 'success'}),
        careerResponse({'code': 0, 'data': <String, dynamic>{}}),
        careerResponse({
          'code': 0,
          'data': {'records': [], 'total': -1},
        }),
        careerResponse('<html></html>'),
      ]) {
        final service = CareerLectureService(
          client: FakeCareerClient(
            onPost: (_, _) async => response,
            onGet: (_) async => response,
          ),
        );
        await expectLater(
          service.fetchList(),
          throwsA(
            isA<CareerLectureFailure>().having(
              (e) => e.kind,
              'kind',
              CareerLectureFailureKind.unavailable,
            ),
          ),
        );
      }
      final numericId = CareerLectureService(
        client: FakeCareerClient(
          onPost: (_, _) async => careerResponse({
            'code': 0,
            'data': {
              'records': [careerRow('')..['id'] = 2132745189015465985],
              'total': 1,
            },
          }),
          onGet: (_) async => careerListOk([]),
        ),
      );
      addTearDown(numericId.close);
      await expectLater(
        numericId.fetchList(),
        throwsA(isA<CareerLectureFailure>()),
      );
    });

    test('列表传输失败分类，401/403、登录重定向与普通故障不混淆', () async {
      Future<CareerLectureFailureKind> kindOf(
        Future<HttpSessionResponse> Function() send,
      ) async {
        final service = CareerLectureService(
          client: FakeCareerClient(
            onPost: (_, _) => send(),
            onGet: (_) async => careerListOk([]),
          ),
        );
        try {
          await service.fetchList();
          fail('预期失败');
        } on CareerLectureFailure catch (e) {
          return e.kind;
        } finally {
          service.close();
        }
      }

      for (final status in [401, 403]) {
        expect(
          await kindOf(() async => careerResponse('', status: status)),
          CareerLectureFailureKind.auth,
        );
      }
      expect(
        await kindOf(
          () async => careerResponse(
            '',
            status: 302,
            headers: {
              'location': ['/oauth/authorization'],
            },
          ),
        ),
        CareerLectureFailureKind.auth,
      );
      expect(
        await kindOf(
          () async => careerResponse(
            '',
            status: 302,
            headers: {
              'location': ['https://v.ruc.edu.cn/login'],
            },
          ),
        ),
        CareerLectureFailureKind.auth,
      );
      expect(
        await kindOf(
          () async => careerResponse(
            '',
            status: 302,
            headers: {
              'location': ['/other'],
            },
          ),
        ),
        CareerLectureFailureKind.unavailable,
      );
      for (final status in [500, 503]) {
        expect(
          await kindOf(() async => careerResponse('', status: status)),
          CareerLectureFailureKind.unavailable,
        );
      }
      expect(
        await kindOf(() async => throw const SocketException('offline')),
        CareerLectureFailureKind.network,
      );
      expect(
        await kindOf(() async => throw TimeoutException('slow')),
        CareerLectureFailureKind.network,
      );
      expect(
        await kindOf(() async => throw const HandshakeException('certificate')),
        CareerLectureFailureKind.network,
      );
    });

    test('详情匿名 GET，隔离正文脚本和站外图片；缺失字段跳过', () async {
      final client = FakeCareerClient(
        onPost: (_, _) async => careerListOk([]),
        onGet: (_) async => careerDetailOk(
          careerRow(
            id,
            type: '引途计划',
            description:
                '<p>正文</p><script>alert(1)</script><img src="https://example.com/x">',
            enrollStart: null,
            enrollEnd: null,
          ),
        ),
      );
      final service = CareerLectureService(client: client);
      addTearDown(service.close);
      final detail = await service.fetchDetail(id);
      expect(
        client.gets.single.toString(),
        'https://career.ruc.edu.cn/open/api/activity/guiding/show?id=$id',
      );
      expect(detail.id, id);
      expect(detail.typeName, '引途计划');
      expect(detail.description, contains('正文'));
      expect(detail.description, isNot(contains('script')));
      expect(detail.description, isNot(contains('example.com')));
      expect(detail.enrollStartTime, isNull);
      expect(detail.enrollEndTime, isNull);
      expect(
        detail
            .withFallback(
              const CareerLecture(
                id: id,
                title: '列表标题',
                period: 3,
                coverImage: '/old.jpg',
              ),
            )
            .title,
        '职业规划讲座',
      );
    });

    test('详情不可用抛分类错误，官网详情链接保留字符串并按查询参数编码', () async {
      final service = CareerLectureService(
        client: FakeCareerClient(
          onPost: (_, _) async => careerListOk([]),
          onGet: (_) async => careerResponse('', status: 401),
        ),
      );
      addTearDown(service.close);
      await expectLater(
        service.fetchDetail(id),
        throwsA(
          isA<CareerLectureFailure>().having(
            (e) => e.kind,
            'kind',
            CareerLectureFailureKind.auth,
          ),
        ),
      );
      expect(
        careerLectureOfficialUri(id).toString(),
        'https://career.ruc.edu.cn/stu/#/competency-act-page?id=$id',
      );
      expect(
        careerLectureOfficialUri('a&b=c').toString(),
        'https://career.ruc.edu.cn/stu/#/competency-act-page?id=a%26b%3Dc',
      );
      expect(careerLecturePosterUrl('https://example.com/p.jpg'), isEmpty);
      expect(
        careerLecturePosterUrl('//career.ruc.edu.cn/p.jpg'),
        'https://career.ruc.edu.cn/p.jpg',
      );
    });

    test('海报只请求官方地址，去重在途请求并复用内存缓存，失败不缓存', () async {
      var calls = 0;
      final client = FakeCareerClient(
        onPost: (_, _) async => careerListOk([]),
        onGet: (_) async => careerListOk([]),
        onBytes: (uri) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return Uint8List.fromList(<int>[1, 2, 3]);
        },
      );
      final service = CareerLectureService(client: client);
      addTearDown(service.close);
      final a = service.fetchPoster('/p.jpg');
      final b = service.fetchPoster('https://career.ruc.edu.cn/p.jpg');
      expect((await a)?.length, 3);
      expect(await b, same(await a));
      expect(calls, 1);
      expect(service.peekPoster('/p.jpg'), same(await a));
      expect(calls, 1);
      expect(await service.fetchPoster('https://example.com/p.jpg'), isNull);
      expect(client.byteRequests.length, 1);
      final reopened = CareerLectureService(client: client);
      addTearDown(reopened.close);
      expect(await reopened.fetchPoster('/p.jpg'), orderedEquals([1, 2, 3]));
      expect(calls, 1);
      client.onBytes = (_) async => throw const SocketException('offline');
      expect(await service.fetchPoster('/fail.jpg'), isNull);
      expect(await service.fetchPoster('/fail.jpg'), isNull);
      expect(client.byteRequests.length, 3, reason: '失败结果不缓存，下一次仍可重试');
    });

    test('HttpCareerLectureClient 拒绝非官方域名、明文 HTTP 和关闭后的请求', () async {
      final session = HttpSession(trustEnv: false);
      final transport = HttpCareerLectureClient(session: session);
      expect(
        () =>
            transport.postJson(Uri.parse('https://jw.ruc.edu.cn/v1'), {'x': 1}),
        throwsArgumentError,
      );
      expect(
        () => transport.getJson(Uri.parse('http://career.ruc.edu.cn/open')),
        throwsArgumentError,
      );
      expect(
        () => transport.getBytes(Uri.parse('https://example.com/a.jpg')),
        throwsArgumentError,
      );
      transport.close();
      expect(
        () => transport.getJson(
          Uri.parse('https://career.ruc.edu.cn/open/api/activity/guiding/list'),
        ),
        throwsArgumentError,
      );
    });
  });

  group('职业讲座状态与分页', () {
    const id = '2132745189015465985';
    late List<Completer<HttpSessionResponse>> pending;
    late FakeCareerClient client;
    late CareerLectureService service;
    late CareerLectureController controller;
    setUp(() {
      pending = [];
      client = FakeCareerClient(
        onPost: (_, _) {
          final c = Completer<HttpSessionResponse>();
          pending.add(c);
          return c.future;
        },
        onGet: (_) async => careerDetailOk(careerRow(id)),
      );
      service = CareerLectureService(client: client);
      controller = CareerLectureController(service: service);
    });
    tearDown(() {
      controller.dispose();
      service.close();
    });

    test('首次进入只请求第一页，刷新保留旧内容；成功后释放请求并预取海报', () async {
      controller.ensureLoaded();
      controller.ensureLoaded();
      expect(client.posts.length, 1);
      expect(client.gets, isEmpty);
      expect(controller.current.loading, isTrue);
      pending
          .removeAt(0)
          .complete(careerListOk([careerRow(id), careerRow('2')], total: 2));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.page, 1);
      expect(controller.current.hasMore, isFalse);
      expect(controller.current.records.length, 2);
      unawaited(controller.refresh());
      expect(controller.current.refreshing, isTrue);
      expect(controller.current.records.length, 2);
      pending.removeAt(0).complete(careerResponse('', status: 503));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.records.length, 2);
      expect(
        controller.current.error?.kind,
        CareerLectureFailureKind.unavailable,
      );
      unawaited(controller.refresh());
      pending.removeAt(0).complete(careerListOk([careerRow('3')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.records.single.id, '3');
      expect(controller.current.page, 1);
      expect(controller.current.error, isNull);
    });

    test('切换搜索词回到第一页，晚到的旧列表或旧加载更多被丢弃', () async {
      controller.search('旧词');
      final old = pending.removeAt(0);
      controller.search('新词');
      expect(controller.current.page, 0);
      expect(controller.current.records, isEmpty);
      pending
          .removeAt(0)
          .complete(careerListOk([careerRow(id, title: '新词')], total: 2));
      await Future<void>.delayed(Duration.zero);
      old.complete(careerListOk([careerRow('旧响应')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.keyword, '新词');
      expect(controller.current.records.single.title, '新词');
      expect(client.posts.last['search'], '新词');
      controller.loadMore();
      controller.search('第三词');
      await Future<void>.delayed(Duration.zero);
      pending.removeAt(0).complete(careerListOk([careerRow('过期分页')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.keyword, '第三词');
      expect(controller.current.records, isEmpty);
      expect(controller.current.hasMore, isFalse);
    });

    test('下一页追加按 ID 去重，失败后重试不跳页且不清空当前数据', () async {
      controller.ensureLoaded();
      pending
          .removeAt(0)
          .complete(
            careerListOk([
              careerRow(id, title: '第一页'),
              careerRow(id),
              careerRow('2'),
            ], total: 4),
          );
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.records.map((e) => e.id), [id, '2']);
      expect(controller.current.hasMore, isTrue);
      unawaited(controller.loadMore());
      expect(client.posts.last['current'], 2);
      pending
          .removeAt(0)
          .complete(careerListOk([careerRow('3', title: '下一页')], total: 4));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.records.map((e) => e.id), [id, '2', '3']);
      expect(controller.current.page, 2);
      expect(controller.current.hasMore, isTrue);
      unawaited(controller.loadMore());
      expect(client.posts.last['current'], 3);
      pending.removeAt(0).complete(careerResponse('', status: 502));
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.moreLoadFailed, isTrue);
      expect(controller.current.page, 2);
      expect(controller.current.records.length, 3);
      unawaited(controller.retry());
      await Future<void>.delayed(Duration.zero);
      expect(client.posts.last['current'], 3);
      pending
          .removeAt(0)
          .complete(
            careerListOk([
              careerRow('3'),
              careerRow('4', title: '尾页'),
            ], total: 4),
          );
      await Future<void>.delayed(Duration.zero);
      expect(controller.current.records.map((e) => e.id), [id, '2', '3', '4']);
      expect(controller.current.moreLoadFailed, isFalse);
      expect(controller.current.hasMore, isFalse);
    });

    test('匿名详情失败不修改列表，也不触发登录或额外写操作', () async {
      controller.ensureLoaded();
      pending
          .removeAt(0)
          .complete(careerListOk([careerRow(id, title: '列表保留')]));
      await Future<void>.delayed(Duration.zero);
      client.onGet = (_) async => careerResponse('', status: 401);
      await expectLater(
        controller.loadDetail(controller.current.records.single),
        throwsA(
          isA<CareerLectureFailure>().having(
            (e) => e.kind,
            'kind',
            CareerLectureFailureKind.auth,
          ),
        ),
      );
      expect(controller.current.records.single.title, '列表保留');
      expect(client.posts.length, 1);
      expect(client.gets.single.queryParameters['id'], id);
    });
  });
}
