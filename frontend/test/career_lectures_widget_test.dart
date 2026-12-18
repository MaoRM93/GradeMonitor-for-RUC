import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_models.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/career_lectures_provider.dart';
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

Widget host(
  CareerLectureService service, {
  int initialTab = 0,
  ValueChanged<String>? onCareer,
  ValueChanged<String>? onScan,
}) => ProviderScope(
  overrides: [careerLectureServiceProvider.overrideWithValue(service)],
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
    final service = CareerLectureService(client: fake);
    final opened = <String>[];
    addTearDown(service.close);
    await tester.pumpWidget(
      host(service, onCareer: opened.add, onScan: (_) {}),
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
    // 打开详情后，在详情读取完成前也可以使用官网入口。
    final searchedCard = find.byKey(const ValueKey('career-card-2'));
    await tester.tap(
      find.descendant(of: searchedCard, matching: find.text(secondTitle)),
    );
    await tester.pumpAndSettle();
    expect(find.text('讲座详情'), findsOneWidget);
    expect(fake.gets, hasLength(1));
    expect(fake.gets.single.path, '/open/api/activity/guiding/show');
    expect(fake.gets.single.queryParameters['id'], '2');
    final detail = find.byKey(const ValueKey('career-detail-layout'));
    expect(tester.widget(detail), isA<ActivityDetailLayout>());
    expect(
      find.descendant(of: detail, matching: find.text('讲座详情')),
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
    expect(
      find.byKey(const ValueKey('career-detail-unavailable')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('career-detail-open-official')));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.text('需要下一步操作'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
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
      final service = CareerLectureService(client: fake);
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
    final service = CareerLectureService(client: fake);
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
    final service = CareerLectureService(client: fake);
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
    final failingService = CareerLectureService(client: failing);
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
    final pending = Completer<HttpSessionResponse>();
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
      onGet: (_) => pending.future,
    );
    final service = CareerLectureService(client: fake);
    final opened = <String>[];
    addTearDown(service.close);
    await tester.pumpWidget(host(service, initialTab: 1, onCareer: opened.add));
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
    expect(find.byKey(const ValueKey('career-detail-loading')), findsOneWidget);
    final detail = find.byKey(const ValueKey('career-detail-layout'));
    expect(
      find.descendant(of: detail, matching: find.text('职业规划成长营')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划简介')),
      findsOneWidget,
    );
    expect(find.text('报名时间 2026-12-18 09:00 至 2026-12-19 23:59'), findsNothing);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('career-detail-open-official')),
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
    pending.completeError(const SocketException('offline'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('career-detail-loading')), findsNothing);
    expect(
      find.byKey(const ValueKey('career-detail-unavailable')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划成长营')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: detail, matching: find.text('职业规划简介')),
      findsOneWidget,
    );
    expect(find.text('职业规划简介'), findsOneWidget);
    expect(find.text('3 学时'), findsOneWidget);
    expect(find.text('报名时间', findRichText: true), findsNothing);
    await tester.tap(find.byKey(const ValueKey('career-detail-open-official')));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.text('需要下一步操作'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(opened, [bigId]);
    expect(fake.posts, hasLength(1), reason: '详情失败不重排或修改列表');
    expect(fake.gets.single.queryParameters['id'], bigId);
    expect(
      careerLectureOfficialUri(opened.single).toString(),
      'https://career.ruc.edu.cn/stu/#/competency-act-page?id=$bigId',
    );
    expect(tester.takeException(), isNull);
  });
}
