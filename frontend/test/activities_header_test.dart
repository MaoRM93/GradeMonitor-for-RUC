import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_time.dart';
import 'package:grademonitor/views/activities/activities_page.dart';
import 'package:grademonitor/views/activities/activity_detail_page.dart';
import 'package:grademonitor/views/activities/activity_common_widgets.dart';
import 'package:grademonitor/providers/activities_provider.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_service.dart';

import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/widgets/section_switch.dart';
import 'package:grademonitor/widgets/toast_host.dart';

void main() {
  testWidgets('讲座页从标题栏搜索，报名按钮使用高对比文字', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
          home: const ActivitiesPage(showDemoData: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('我的成绩'), findsOneWidget);
    expect(find.byType(ActivityStatusChip), findsNothing);
    expect(find.byTooltip('收藏'), findsNothing);
    expect(find.text('收藏'), findsNothing);
    final buttonText = find
        .descendant(of: find.byType(FilledButton), matching: find.text('查看详情'))
        .first;
    final context = tester.element(buttonText);
    expect(
      DefaultTextStyle.of(context).style.color,
      Theme.of(context).colorScheme.onPrimary,
    );
    expect(tester.widget<Text>(buttonText).style?.color, isNull);

    await tester.tap(find.byTooltip('搜索讲座'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '人工智能');
    await tester.tap(find.widgetWithText(FilledButton, '搜索'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, '人工智能'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面卡片按钮贴底且不受标题和剩余名额行数影响', (tester) async {
    final service = ActivityService(inMemoryStore: true);
    final controller = ActivityController(service: service);
    addTearDown(controller.dispose);
    addTearDown(service.close);
    final activities = [
      const SchoolActivity(
        aid: '1',
        name: '较长的讲座标题，应该显示为两行，按钮依旧与其他桌面讲座卡片对齐',
        registrationState: RegistrationState.available,
        registerCount: 14,
        remainder: 46,
        location: '明德书院',
      ),
      const SchoolActivity(
        aid: '2',
        name: '短标题',
        registrationState: RegistrationState.full,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              for (final activity in activities)
                SizedBox(
                  width: 266,
                  height: 370,
                  child: ActivityCard(
                    activity: activity,
                    controller: controller,
                    service: service,
                    selected: false,
                    onOpenOfficial: (_) {},
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final filled = tester.getRect(find.byType(FilledButton));
    final outlined = tester.getRect(find.byType(OutlinedButton));
    expect(filled.top, outlined.top);
    expect(filled.bottom, outlined.bottom);
    expect(filled.bottom, 358);
    expect(find.byType(ActivityStatusChip), findsNothing);
    expect(find.byTooltip('收藏'), findsNothing);
    expect(find.text('收藏'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final width in [780.0, 1152.0]) {
    testWidgets('宽屏讲座列表不显示左上角状态标签与收藏控件 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
            home: const ActivitiesPage(showDemoData: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ActivityStatusChip), findsNothing);
      expect(find.byTooltip('收藏'), findsNothing);
      expect(find.text('收藏'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('桌面端可报名按钮显示查看详情且进入详情页不遮盖左侧边栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1152, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
          home: Scaffold(
            body: Row(
              children: [
                const SizedBox(width: 212, child: Center(child: Text('左侧边栏'))),
                Expanded(
                  child: ActivitiesPage(
                    embedded: true,
                    showDemoData: true,
                    onOpenOfficial: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('左侧边栏'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '立即报名'), findsNothing);
    final detailButtons = find.widgetWithText(FilledButton, '查看详情');
    expect(detailButtons, findsWidgets);

    await tester.tap(detailButtons.first);
    await tester.pumpAndSettle();

    expect(find.byType(ActivityDetailPage), findsOneWidget);
    expect(find.text('活动详情'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('左侧边栏'), findsOneWidget);
    expect(
      tester.getRect(find.byType(ActivityDetailPage)).left,
      greaterThanOrEqualTo(212),
    );

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(ActivityDetailPage), findsNothing);
    expect(find.text('学务中心'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [390.0, 1152.0]) {
    testWidgets('讲座页左侧对齐且切换栏下方留有安全距离 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
            home: const Scaffold(
              body: ActivitiesPage(embedded: true, showDemoData: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final expectedLeft = width < 720 ? 16.0 : 28.0;
      final titleLeft = tester.getTopLeft(find.text('学务中心')).dx;
      final switchRect = tester.getRect(find.byType(SectionSwitch<int>));
      final chipLeft = tester
          .getTopLeft(find.widgetWithText(FilterChip, '形势与政策类'))
          .dx;
      final cardLeft = tester.getTopLeft(find.byType(ActivityCard).first).dx;
      final tabViewTop = tester.getTopLeft(find.byType(TabBarView)).dy;

      expect(titleLeft, expectedLeft);
      expect(switchRect.left, expectedLeft);
      expect(chipLeft, expectedLeft);
      expect(cardLeft, expectedLeft);
      expect(tabViewTop - switchRect.bottom, greaterThanOrEqualTo(12.0));
      expect(tester.takeException(), isNull);
    });
  }

  for (final width in [390.0, 1152.0]) {
    testWidgets('讲座标题对齐 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = ActivityService(inMemoryStore: true);
      addTearDown(service.close);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ActivitiesPage(
                embedded: true,
                autoRefresh: false,
                service: service,
                onScanQr: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final title = find.text('学务中心');
      expect(tester.getTopLeft(title).dx, width < 720 ? 16 : 28);
      if (width >= 720) expect(tester.getTopLeft(title).dy, 44);
      expect(tester.widget<Text>(title).style?.fontSize, width < 720 ? 26 : 28);
      expect(tester.takeException(), isNull);
    });
  }
  for (final width in [390.0, 1152.0]) {
    testWidgets('详情标题、海报与简介在 $width 下正确排列', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final service = ActivityService(inMemoryStore: true);
      final controller = ActivityController(service: service);
      addTearDown(controller.dispose);
      addTearDown(service.close);
      await tester.pumpWidget(
        MaterialApp(
          home: ActivityDetailPage(
            activity: const SchoolActivity(
              aid: '49924',
              name: '学术史回溯专题讲座',
              posterUrl: 'https://xwzx.ruc.edu.cn/data/poster.png',
              location: '明德书院',
              partakeScore: 5,
              abstractText: '讲座简介正文',
              registrationState: RegistrationState.available,
            ),
            controller: controller,
            service: service,
            onOpenOfficial: (_) {},
          ),
        ),
      );
      final title = tester.getRect(find.text('学术史回溯专题讲座').first);
      final poster = tester.getRect(find.byType(ActivityPoster));
      final score = tester.getRect(find.text('参与分 5'));
      final introHeading = tester.getRect(find.text('简介'));
      final intro = tester.getRect(find.text('讲座简介正文'));
      final officialBtn = tester.getRect(
        find.byKey(const ValueKey('activity-detail-open-official')),
      );
      final enrollBtn = tester.getRect(
        find.byKey(const ValueKey('activity-detail-primary-action')),
      );
      if (width >= 600) {
        expect(poster.left, greaterThan(title.right));
        expect(officialBtn.top, greaterThanOrEqualTo(score.bottom));
        expect(enrollBtn.top, greaterThanOrEqualTo(score.bottom));
        expect(introHeading.top, greaterThan(officialBtn.bottom));
        expect(introHeading.top, greaterThan(enrollBtn.bottom));
        // 二级页保留共用毛玻璃标题栏与返回按钮，桌面内嵌也不另起顶层页面。
        expect(find.text('活动详情'), findsOneWidget);
        expect(find.byType(AppBar), findsOneWidget);
        expect(
          find.ancestor(
            of: find.byType(BackButton),
            matching: find.byType(Material),
          ),
          findsWidgets,
        );
      } else {
        expect(poster.top, greaterThan(title.bottom));
        expect(officialBtn.top, greaterThan(intro.bottom));
        expect(find.text('活动详情'), findsOneWidget);
      }
      expect(intro.top, greaterThan(poster.bottom));
      expect(find.text('在学务中心中查看'), findsOneWidget);
      expect(find.text('官方页面'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ActivityPoster),
          matching: find.byType(Text),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(ActivityPoster),
          matching: find.byType(Icon),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('详情页隐藏“积分未分配”状态但保留积分数值与已发放状态', (tester) async {
    final service = ActivityService(inMemoryStore: true);
    final controller = ActivityController(service: service);
    addTearDown(controller.dispose);
    addTearDown(service.close);
    await tester.pumpWidget(
      MaterialApp(
        home: ActivityDetailPage(
          activity: const SchoolActivity(
            aid: '50001',
            name: '隐藏未分配积分测试',
            partakeScore: 2,
            scoreStatusName: '积分未分配',
            registrationState: RegistrationState.available,
          ),
          controller: controller,
          service: service,
          onOpenOfficial: (_) {},
        ),
      ),
    );
    expect(find.text('参与分 2'), findsOneWidget);
    expect(find.textContaining('积分未分配'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面端双行讲座名称不被垂直截断且未加载海报显示圆角灰色占位', (tester) async {
    final service = ActivityService(inMemoryStore: true);
    final controller = ActivityController(service: service);
    addTearDown(controller.dispose);
    addTearDown(service.close);
    const activity = SchoolActivity(
      aid: '60001',
      name: '现实情境中的蒙提霍尔问题：公平规范如何塑造集体学习',
      category: '形势与政策',
      partakeScore: 5,
      location: '立德楼',
      registerCount: 32,
      remainder: 28,
      registrationState: RegistrationState.available,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 280,
            height: 280 / 0.68,
            child: ActivityCard(
              activity: activity,
              controller: controller,
              service: service,
              selected: false,
              onOpenOfficial: (_) {},
            ),
          ),
        ),
      ),
    );
    final titleFinder = find.text(activity.name);
    expect(titleFinder, findsOneWidget);
    final titleRect = tester.getRect(titleFinder);
    expect(titleRect.height, greaterThanOrEqualTo(36.0));
    expect(
      find.descendant(
        of: find.byType(ActivityPoster),
        matching: find.byType(Text),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(ActivityPoster),
        matching: find.byType(ClipRRect),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动积分展示讲座分与研讨分，不展示自定义目标和积分明细', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
          home: const ActivitiesPage(showDemoData: true, initialTab: 2),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('活动积分'), findsOneWidget);
    expect(find.text('已报名'), findsWidgets);
    expect(find.text('候补中'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('已参加'), findsNothing);
    expect(find.text('提醒中'), findsNothing);
    expect(find.text('讲座分'), findsOneWidget);
    expect(find.text('研讨分'), findsOneWidget);
    expect(find.text('12 分'), findsOneWidget);
    expect(find.text('8 分'), findsOneWidget);
    // 移动端讲座分和研讨分同一行显示，下方美育提示左对齐
    final lectureRect = tester.getRect(
      find.byKey(const ValueKey('activity-points-lecture-card')),
    );
    final seminarRect = tester.getRect(
      find.byKey(const ValueKey('activity-points-seminar-card')),
    );
    final disclaimerFinder = find.byKey(
      const ValueKey('activity-points-disclaimer'),
    );
    final disclaimerRect = tester.getRect(disclaimerFinder);
    expect(lectureRect.top, closeTo(seminarRect.top, 0.5));
    expect(seminarRect.left, greaterThan(lectureRect.right));
    expect(disclaimerRect.left, closeTo(lectureRect.left, 0.5));
    expect(tester.widget<Text>(disclaimerFinder).textAlign, TextAlign.left);
    expect(find.text('个人目标'), findsNothing);
    expect(find.text('积分明细'), findsNothing);
    expect(find.text('累计积分'), findsNothing);
    expect(find.text('待发放'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击候补后记录余位提醒并提示', (tester) async {
    final dir = Directory.systemTemp.createTempSync('gm-waitlist-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final service = ActivityService(storeDir: dir.path);
    final controller = ActivityController(service: service);
    addTearDown(controller.dispose);
    addTearDown(service.close);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: toastNavigatorKey,
        home: Scaffold(
          body: ActivityCard(
            activity: const SchoolActivity(
              aid: '70001',
              name: '满员提醒测试',
              registrationState: RegistrationState.full,
            ),
            controller: controller,
            service: service,
            selected: false,
            onOpenOfficial: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.text('候补'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(controller.isWaitlistOn('70001'), isFalse);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(controller.isWaitlistOn('70001'), isTrue);
    expect(controller.isReminderOn('70001'), isTrue);
    expect(find.text('已开启候补提醒'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('查看讲座详情并退回后清除卡片选中高亮状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final theme = AppTheme.lightThemeFor(ThemePreset.classicBlue);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: theme,
          home: const ActivitiesPage(showDemoData: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final firstBtn = find.descendant(
      of: find.byType(ActivityCard).first,
      matching: find.text('查看详情'),
    );
    await tester.tap(firstBtn);
    await tester.pumpAndSettle();
    expect(find.byType(ActivityDetailPage), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(ActivityDetailPage), findsNothing);
    final firstCardMaterial = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(ActivityCard).first,
            matching: find.byType(Material),
          )
          .first,
    );
    expect(
      firstCardMaterial.color,
      isNot(theme.colorScheme.primaryContainer.withValues(alpha: 0.45)),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面端讲座卡片高度紧凑且年月日与时刻换行完整展示', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final start = DateTime.utc(2026, 12, 24, 6, 30); // 北京时间 14:30
    final end = DateTime.utc(2026, 12, 24, 8, 0); // 北京时间 16:00
    expect(formatBeijingCardRange(start, end), '2026-12-24\n14:30–16:00');
    expect(
      formatBeijingCardRange(start, DateTime.utc(2026, 12, 25, 4, 0)),
      '2026-12-24 14:30\n至 2026-12-25 12:00',
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
          home: Scaffold(
            body: Row(
              children: [
                const SizedBox(width: 212),
                Expanded(
                  child: ActivitiesPage(
                    embedded: true,
                    showDemoData: true,
                    onOpenOfficial: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byType(ActivityCard).first;
    final cardRect = tester.getRect(cardFinder);
    expect(cardRect.height, lessThanOrEqualTo(210.0));
    expect(cardRect.height, greaterThanOrEqualTo(170.0));

    final timeFinder = find.descendant(
      of: cardFinder,
      matching: find.text('2026-05-14\n14:00–16:00'),
    );
    expect(timeFinder, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(timeFinder);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });
}
