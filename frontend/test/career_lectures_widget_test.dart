import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'dart:async';
import 'package:grademonitor/views/career_lectures/career_lectures_page.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_models.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/career_lectures_provider.dart';
import 'package:grademonitor/providers/career_practice_provider.dart';
import 'package:grademonitor/views/activities/activities_page.dart';
import 'package:grademonitor/views/activities/activity_card_layout.dart';
import 'package:grademonitor/views/activities/activity_common_widgets.dart';
import 'package:grademonitor/views/activities/activity_detail_layout.dart';
import 'package:grademonitor/widgets/section_switch.dart';

import 'support/career_lecture_test_client.dart';

const campusMessage = '由于职业平台没有接入数智化改革新统一身份验证平台，您必须在校园网下才可以访问相关信息或重试登录。';
const bigId = '2132745189015465985';
// 1 x 1 透明 PNG，只用于验证已验证的字节交给共用海报组件，不访问网络。
final transparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.respond);

  final Future<ResponseBody> Function(RequestOptions options) respond;
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _apiJson(Object body, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json; charset=utf-8'],
      },
    );

ApiClient _withStubAdapter(
  Future<ResponseBody> Function(RequestOptions options) respond,
) {
  final api = ApiClient();
  final prev = api.dio.httpClientAdapter;
  api.dio.httpClientAdapter = _StubAdapter(respond);
  addTearDown(() => api.dio.httpClientAdapter = prev);
  return api;
}

Widget host(
  CareerLectureService service, {
  ApiClient? practiceApi,
  int initialTab = 0,
  ValueChanged<String>? onCareer,
  ValueChanged<String>? onScan,
}) => ProviderScope(
  overrides: [
    careerLectureServiceProvider.overrideWithValue(service),
    if (practiceApi != null)
      careerPracticeApiProvider.overrideWithValue(practiceApi),
  ],
  child: MaterialApp(
    theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
    home: ActivitiesPage(
      showDemoData: true,
      autoRefresh: false,
      initialTab: initialTab,
      onScanQr: onScan,
      onOpenCareerOfficial: onCareer,
    ),
  ),
);

void main() {
  setUp(() { UnifiedAuthService.instance.careerEnabled.value=true; });
  tearDown(() { UnifiedAuthService.instance.careerEnabled.value=false; });
  testWidgets('关闭职业功能保留标签和纯文本，进入时不联网',(tester) async {
    UnifiedAuthService.instance.careerEnabled.value=false;
    final fake=FakeCareerClient(onPost:(_,__) async=>careerListOk([],total:0),onGet:(_)async=>throw const SocketException('offline'));
    await tester.pumpWidget(host(CareerLectureService(client:fake,posterCache:null),initialTab:1));
    await tester.pumpAndSettle();
    expect(find.text('职业实践'),findsOneWidget);
    expect(find.text('请前往设置-高级内开启'),findsOneWidget);
    expect(fake.posts,isEmpty);
  });
  testWidgets('桌面讲座详情不遮挡侧栏和标题', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 720);
    addTearDown(tester.view.reset);
    final client = FakeCareerClient(
      onPost: (_, __) async => careerListOk([], total: 0),
      onGet: (_) async => throw const SocketException('offline'),
    );
    final controller = CareerLectureController(service: CareerLectureService(client: client, posterCache: null));
    addTearDown(controller.dispose);
    var tapped = false;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Row(children: [
      SizedBox(width: 212, child: TextButton(onPressed: () => tapped = true, child: const Text('侧栏'))),
      Expanded(child: EmbeddedContentNavigator(child: Builder(builder: (context) =>
        TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => CareerLectureDetailPage(controller: controller,
            lecture: const CareerLecture(id: '1', title: '测试讲座')),
        )), child: const Text('打开讲座'))))),
    ]))));
    await tester.tap(find.text('打开讲座'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(BackButton)).dx, greaterThanOrEqualTo(212));
    expect(tester.getTopLeft(find.text('测试讲座')).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.byType(AppBar)).dy));
    await tester.tap(find.text('侧栏'));
    expect(tapped, isTrue);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('打开讲座'), findsOneWidget);
  });

  testWidgets('390 宽职业主路径、搜索刷新隔离、海报图片与官网详情', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final secondTitle = '求职面试工作坊';
    final fake = FakeCareerClient(
      onPost: (_, body) async => body['search'] == '求职'
          ? careerListOk([careerRow('2', title: secondTitle)], total: 1)
          : careerListOk([
              careerRow(bigId, title: '职业规划成长营'),
              careerRow('2', title: '简历工作坊'),
            ], total: 2),
      onGet: (uri) async => careerDetailOk(
        careerRow(
          uri.queryParameters['id']!,
          title: secondTitle,
          enrollStart: '2026-12-18 09:00:00',
          enrollEnd: '2026-12-19 23:59:00',
        ),
      ),
      onBytes: (_) async => Uint8List.fromList(transparentPng),
    );
    final service = CareerLectureService(client: fake, posterCache: null);
    final opened = <String>[];
    final practiceApi = _withStubAdapter((options) async {
      final id = options.queryParameters['id']?.toString() ?? '';
      return _apiJson(<String, dynamic>{
        'detail': careerRow(
          id,
          title: secondTitle,
          enrollStart: '2026-12-18 09:00:00',
          enrollEnd: '2026-12-19 23:59:00',
        ),
      });
    });
    addTearDown(service.close);
    await tester.pumpWidget(
      host(
        service,
        practiceApi: practiceApi,
        onCareer: opened.add,
        onScan: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    final tabSwitch = find.byType(SectionSwitch<int>);
    for (final label in ['形策讲座', '职业实践', '我的成绩']) {
      expect(
        find.descendant(of: tabSwitch, matching: find.text(label)),
        findsOneWidget,
      );
    }
    expect(fake.posts, isEmpty, reason: '未进入职业标签不请求官网');
    expect(find.byTooltip('扫码签到'), findsOneWidget);
    expect(find.text('形势与政策类'), findsOneWidget);
    await tester.tap(
      find.descendant(of: tabSwitch, matching: find.text('职业实践')),
    );
    await tester.pumpAndSettle();
    expect(fake.posts, hasLength(1));
    expect(fake.posts.single, {
      'current': 1,
      'size': 6,
      'search': '',
      'type': '',
      'field': '',
      'startTime': '',
      'endTime': '',
      'state': '',
    });
    expect(find.byTooltip('扫码签到'), findsNothing);
    expect(find.byType(FilterChip), findsNothing);
    expect(find.text('形势与政策类'), findsNothing);
    // 已移除「讲座列表 / 报名」二级切换，直接展示统一活动列表。
    expect(find.text('讲座列表'), findsNothing);
    expect(find.text('报名'), findsNothing);
    final card = find.byKey(const ValueKey('career-card-$bigId'));
    expect(card, findsOneWidget);
    expect(tester.widget(card), isA<ActivityCardLayout>());
    expect(
      find.descendant(of: card, matching: find.text('职业规划成长营')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('2 学时')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('学生就业创业指导中心')),
      findsOneWidget,
    );
    final range = activityDateRangeText(
      DateTime(2026, 12, 20, 14),
      DateTime(2026, 12, 20, 16, 30),
    );
    expect(
      find.descendant(of: card, matching: find.text(range)),
      findsOneWidget,
    );
    expect(fake.byteRequests, isNotEmpty);
    expect(
      fake.byteRequests.every(
        (u) => u.host == 'career.ruc.edu.cn' && u.scheme == 'https',
      ),
      isTrue,
    );
    final posterImage = find.descendant(of: card, matching: find.byType(Image));
    expect(posterImage, findsOneWidget);
    expect(tester.widget<Image>(posterImage).fit, BoxFit.cover);
    // 搜索只影响职业数据源，并重新从第一页请求。
    await tester.tap(find.byTooltip('搜索讲座'));
    await tester.pumpAndSettle();
    expect(find.text('搜索职业规划讲座'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '求职');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();
    expect(fake.posts, hasLength(2));
    expect(fake.posts.last['search'], '求职');
    expect(fake.posts.last['current'], 1);
    expect(find.text(secondTitle), findsOneWidget);
    expect(find.text('职业规划成长营'), findsNothing);
    // 打开统一详情页：支持原生报名/取消报名，并始终保留「前往官网」备用入口。
    final searchedCard = find.byKey(const ValueKey('career-card-2'));
    await tester.tap(
      find.descendant(of: searchedCard, matching: find.text(secondTitle)),
    );
    await tester.pumpAndSettle();
    expect(find.text('活动详情'), findsOneWidget);
    final adapter = practiceApi.dio.httpClientAdapter as _StubAdapter;
    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.path, '/api/career/practice/detail');
    expect(adapter.requests.single.queryParameters['id'], '2');
    final detail = find.byKey(const ValueKey('career-practice-detail-layout'));
    expect(tester.widget(detail), isA<ActivityDetailLayout>());
    expect(
      find.descendant(of: detail, matching: find.text('活动详情')),
      findsNothing,
    );
    expect(
      find.descendant(of: detail, matching: find.text(secondTitle)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划简介')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划正文')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.textContaining('报名时间')),
      findsOneWidget,
    );
    final detailImage = find.descendant(
      of: detail,
      matching: find.byType(Image),
    );
    expect(detailImage, findsOneWidget);
    expect(tester.widget<Image>(detailImage).fit, BoxFit.contain);
    await tester.tap(
      find.byKey(const ValueKey('career-practice-open-official-fallback')),
    );
    await tester.pumpAndSettle();
    expect(opened, ['2']);
    await tester.pageBack();
    await tester.pumpAndSettle();
    // 切回发现页，原筛选与工具栏入口恢复；职业搜索状态仍保留。
    await tester.tap(
      find.descendant(of: tabSwitch, matching: find.text('形策讲座')),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('扫码签到'), findsOneWidget);
    expect(find.text('形势与政策类'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索讲座'));
    await tester.pumpAndSettle();
    expect(find.text('搜索讲座'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '人工智能');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, '人工智能'), findsOneWidget);
    expect(fake.posts, hasLength(2));
    await tester.tap(
      find.descendant(of: tabSwitch, matching: find.text('职业实践')),
    );
    await tester.pumpAndSettle();
    expect(find.text(secondTitle), findsOneWidget);
    expect(fake.posts, hasLength(2));
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(fake.posts, hasLength(3));
    expect(fake.posts.last['search'], '求职');
    expect(fake.posts.last['current'], 1);
    expect(find.text(secondTitle), findsOneWidget);
    await tester.tap(
      find.descendant(of: tabSwitch, matching: find.text('形策讲座')),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, '人工智能'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(fake.posts, hasLength(3), reason: '刷新发现讲座不请求职业平台');
    expect(find.widgetWithText(InputChip, '人工智能'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final pointsEnabled in [true, false]) {
    testWidgets('320 窄屏三个分段可触达且职业全名可读，活动积分开关 $pointsEnabled', (tester) async {
      final before = Map<String, bool>.from(
        FeatureGateService.instance.states.value,
      );
      FeatureGateService.instance.applyLocal({
        FeatureGateService.flag1108ActivityPoints: pointsEnabled,
      });
      addTearDown(() => FeatureGateService.instance.applyLocal(before));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = FakeCareerClient(
        onPost: (_, __) async => careerListOk([careerRow(bigId)], total: 1),
        onGet: (uri) async => careerDetailOk(careerRow(bigId)),
      );
      final service = CareerLectureService(client: fake, posterCache: null);
      addTearDown(service.close);
      await tester.pumpWidget(host(service, onScan: (_) {}, onCareer: (_) {}));
      await tester.pumpAndSettle();
      final tabSwitch = find.byType(SectionSwitch<int>);
      final widget = tester.widget<SectionSwitch<int>>(tabSwitch);
      final labels = ['形策讲座', '职业实践', '我的成绩'];
      expect(widget.sections.map((s) => s.label).toList(), labels);
      expect(widget.expand, isTrue);
      expect(widget.scrollable, isFalse);
      for (var i = 0; i < labels.length; i++) {
        final finder = find.descendant(
          of: tabSwitch,
          matching: find.text(labels[i]),
        );
        expect(finder, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: '${labels[i]} 不应被截断',
        );
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        final rect = tester.getRect(finder);
        expect(
          rect.left,
          greaterThanOrEqualTo(0),
          reason: '${labels[i]} 左侧应可触达',
        );
        expect(
          rect.right,
          lessThanOrEqualTo(320),
          reason: '${labels[i]} 右侧应可触达',
        );
        await tester.tap(finder);
        await tester.pumpAndSettle();
        final tabs = tester.widget<TabBarView>(find.byType(TabBarView));
        expect((tabs.controller as TabController).index, i);
      }
      expect(fake.posts, hasLength(1));
      final careerLabel = find.descendant(
        of: tabSwitch,
        matching: find.text('职业实践'),
      );
      await tester.ensureVisible(careerLabel);
      await tester.pumpAndSettle();
      await tester.tap(careerLabel);
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('career-card-$bigId')), findsOneWidget);
      expect(fake.posts, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('网络失败提示重试；首次刷新与鉴权/服务故障都保留已加载列表', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<HttpSessionResponse> Function(Uri, Map<String, dynamic>) outcome =
        (_, __) async => throw const SocketException('offline');
    final fake = FakeCareerClient(
      onPost: (u, b) => outcome(u, b),
      onGet: (_) async => throw const SocketException('offline'),
    );
    final service = CareerLectureService(client: fake, posterCache: null);
    final opened = <String>[];
    addTearDown(service.close);
    await tester.pumpWidget(host(service, initialTab: 1, onCareer: opened.add));
    await tester.pumpAndSettle();
    expect(find.text(campusMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('career-retry')), findsOneWidget);
    expect(find.text('职业规划成长营'), findsNothing);
    outcome = (_, __) async =>
        careerListOk([careerRow(bigId, title: '职业规划成长营')]);
    await tester.tap(find.byKey(const ValueKey('career-retry')));
    await tester.pumpAndSettle();
    expect(find.text('职业规划成长营'), findsOneWidget);
    expect(fake.posts, hasLength(2));
    outcome = (_, __) async => throw const SocketException('offline');
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('职业规划成长营'), findsOneWidget);
    expect(find.text(campusMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('career-error-notice')), findsOneWidget);
    outcome = (_, __) async =>
        careerResponse({'code': 403, 'msg': 'forbidden'});
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('职业规划成长营'), findsOneWidget);
    expect(find.text(campusMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('career-retry')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('career-open-official')));
    expect(opened, ['']);
    outcome = (_, __) async => careerResponse('', status: 503);
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('职业规划成长营'), findsOneWidget);
    expect(find.text(campusMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('career-retry')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次鉴权或服务失败均显示校园网提示、登录入口与重试', (tester) async {
    final fake = FakeCareerClient(
      onPost: (_, __) async =>
          careerResponse({'code': 401, 'msg': 'unauthorized'}),
      onGet: (_) async => careerResponse('', status: 401),
    );
    final service = CareerLectureService(client: fake, posterCache: null);
    final opened = <String>[];
    addTearDown(service.close);
    await tester.pumpWidget(host(service, initialTab: 1, onCareer: opened.add));
    await tester.pumpAndSettle();
    expect(find.text(campusMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('career-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('career-open-official')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('career-open-official')));
    expect(opened, ['']);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final failing = FakeCareerClient(
      onPost: (_, __) async => careerResponse('', status: 502),
      onGet: (_) async => careerResponse('', status: 502),
    );
    final failingService = CareerLectureService(client: failing, posterCache: null);
    addTearDown(failingService.close);
    await tester.pumpWidget(
      host(failingService, initialTab: 1, onCareer: opened.add),
    );
    await tester.pumpAndSettle();
    expect(find.text(campusMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('career-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('career-open-official')), findsOneWidget);
    expect(failing.posts, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情未返回/失败时保留列表字段与始终可用的正确官网链接', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<ResponseBody>();
    final listed = careerRow(
      bigId,
      title: '职业规划成长营',
      coverImage: '/missing.jpg',
      description: '',
      includeEnroll: false,
      period: 3,
    );
    final second = careerRow('2', title: '暂无海报', coverImage: '', period: null);
    final fake = FakeCareerClient(
      onPost: (_, __) async => careerListOk([listed, second], total: 2),
      onGet: (_) async => throw const SocketException('offline'),
    );
    final practiceApi = _withStubAdapter((_) => pending.future);
    final service = CareerLectureService(client: fake, posterCache: null);
    final opened = <String>[];
    addTearDown(service.close);
    await tester.pumpWidget(
      host(
        service,
        practiceApi: practiceApi,
        initialTab: 1,
        onCareer: opened.add,
      ),
    );
    await tester.pumpAndSettle();
    for (final id in [bigId, '2']) {
      final card = find.byKey(ValueKey('career-card-$id'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.byType(ActivityPoster)),
        findsOneWidget,
      );
      final imgFinder = find.descendant(
        of: card,
        matching: find.byType(Image),
      );
      expect(imgFinder, findsOneWidget);
      final img = tester.widget<Image>(imgFinder).image;
      expect(img, isA<AssetImage>());
      expect((img as AssetImage).assetName, 'assets/error.png');
    }
    expect(find.byKey(const ValueKey('career-card-2')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('career-card-2')),
        matching: find.textContaining('学时'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('career-card-$bigId')),
        matching: find.text('3 学时'),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('career-card-$bigId')),
        matching: find.text('查看详情'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const ValueKey('career-practice-detail-loading')),
      findsOneWidget,
    );
    final detail = find.byKey(const ValueKey('career-practice-detail-layout'));
    expect(
      find.descendant(of: detail, matching: find.text('职业规划成长营')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划简介')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('career-practice-open-official-fallback')),
          )
          .onPressed,
      isNotNull,
    );
    final detailImgFinder = find.descendant(
      of: find.byType(ActivityDetailLayout),
      matching: find.byType(Image),
    );
    expect(detailImgFinder, findsOneWidget);
    final detailImg = tester.widget<Image>(detailImgFinder).image;
    expect(detailImg, isA<AssetImage>());
    expect((detailImg as AssetImage).assetName, 'assets/error.png');
    pending.complete(
      _apiJson(
        <String, dynamic>{
          'detail': <String, dynamic>{
            'kind': 'network',
            'message': '无法连接职业发展平台，请确认已连接校园网',
          },
        },
        status: 503,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('career-practice-detail-loading')),
      findsNothing,
    );
    expect(find.text('无法连接职业发展平台，请确认已连接校园网'), findsOneWidget);
    expect(
      find.descendant(of: detail, matching: find.text('职业规划成长营')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划简介')),
      findsOneWidget,
    );
    expect(find.text('3 学时'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('career-practice-open-official-fallback')),
    );
    await tester.pumpAndSettle();
    expect(opened, [bigId]);
    expect(fake.posts, hasLength(1), reason: '详情失败不重排或修改列表');
    final adapter = practiceApi.dio.httpClientAdapter as _StubAdapter;
    expect(adapter.requests.single.queryParameters['id'], bigId);
    expect(
      careerLectureOfficialUri(opened.single).toString(),
      'https://career.ruc.edu.cn/stu/#/competency-act-page?id=$bigId',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('统一详情页支持直接报名与取消报名，不支持表单时保留官网入口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var enrolled = false;
    final practiceApi = _withStubAdapter((options) async {
      final path = options.path;
      if (path == '/api/career/practice/detail') {
        return _apiJson(<String, dynamic>{
          'detail': <String, dynamic>{
            'id': bigId,
            'title': '职业规划成长营',
            'startTime': '2026-12-20 14:00:00',
            'endTime': '2026-12-20 16:30:00',
            'location': '学生就业创业指导中心',
            'period': 2,
            'enrollState': 'opening',
            'enrollStartTime': '2026-12-01 09:00:00',
            'enrollEndTime': '2026-12-30 23:59:00',
            'enrollFlag': 'yes',
            'enroll': enrolled
                ? <String, dynamic>{'processStatus': 'passed'}
                : null,
            'formJson': <Map<String, dynamic>>[
              <String, dynamic>{
                'question': '姓名',
                'type': 'text',
                'isNumber': false,
                'required': true,
                'value': '张三',
              },
            ],
          },
        });
      }
      if (path == '/api/career/practice/enroll') {
        enrolled = true;
        return _apiJson(<String, dynamic>{
          'success': true,
          'message': '报名已提交',
        });
      }
      if (path == '/api/career/practice/remove') {
        enrolled = false;
        return _apiJson(<String, dynamic>{
          'success': true,
          'message': '已取消报名',
        });
      }
      return _apiJson(<String, dynamic>{});
    });
    final fake = FakeCareerClient(
      onPost: (_, _) async =>
          careerListOk([careerRow(bigId, title: '职业规划成长营')], total: 1),
      onGet: (_) async => careerDetailOk(careerRow(bigId)),
    );
    final service = CareerLectureService(client: fake, posterCache: null);
    final opened = <String>[];
    addTearDown(service.close);
    await tester.pumpWidget(
      host(
        service,
        practiceApi: practiceApi,
        initialTab: 1,
        onCareer: opened.add,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('career-card-$bigId')));
    await tester.pumpAndSettle();
    // 报名
    final enrollBtn = find.byKey(const ValueKey('career-practice-enroll-button'));
    expect(enrollBtn, findsOneWidget);
    expect(
      find.byKey(const ValueKey('career-practice-open-official-fallback')),
      findsOneWidget,
    );
    await tester.ensureVisible(enrollBtn);
    await tester.tap(enrollBtn);
    await tester.pumpAndSettle();
    expect(find.text('确认报名'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '确认提交'));
    await tester.pumpAndSettle();
    // 取消报名
    final removeBtn = find.byKey(const ValueKey('career-practice-remove-button'));
    expect(removeBtn, findsOneWidget);
    await tester.ensureVisible(removeBtn);
    await tester.tap(removeBtn);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, '取消报名'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '取消报名'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('career-practice-enroll-button')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
