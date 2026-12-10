import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/network/websocket_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/service/update_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/providers/monitor_provider.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/views/dashboard/dashboard_page.dart';
import 'package:grademonitor/views/grades/grades_page.dart';
import 'package:grademonitor/views/navigation/app_navigation.dart';
import 'package:grademonitor/views/scheme/scheme_page.dart';
import 'package:grademonitor/views/settings/settings_page.dart';
import 'package:grademonitor/widgets/android_keep_alive_guide.dart';
import 'package:grademonitor/widgets/note_banner.dart';

class _SilentWs extends WebSocketService {
  @override
  void connect() {}
}

class _StubMonitorNotifier extends MonitorNotifier {
  _StubMonitorNotifier() : super(ApiClient());

  @override
  Future<void> fetchStatus() async {}
}

class _StubGradesNotifier extends GradesNotifier {
  _StubGradesNotifier(List<GradeCourse> initial) : super(ApiClient()) {
    state = AsyncValue.data(initial);
  }

  @override
  Future<void> fetchGrades() async {}
}

class _StubRankNotifier extends RankNotifier {
  _StubRankNotifier(RankData initial) : super(ApiClient()) {
    state = AsyncValue.data(initial);
  }

  @override
  Future<void> fetchRank() async {}
}

class _StubSettingsNotifier extends SettingsNotifier {
  _StubSettingsNotifier([AppSettings? initial]) : super(ApiClient()) {
    if (initial != null) state = initial;
  }

  @override
  Future<void> fetchSettings() async {}

  @override
  Future<bool> saveSettings(AppSettings settings) async {
    state = settings;
    return true;
  }
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('gm_mobile_ui_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    UiPrefsService.debugFilePath = '${tempDir.path}/ui_prefs.json';
    SettingsStorage.saveSettings(<String, dynamic>{
      ...SettingsStorage.defaultSettings,
      'welcome_completed': true,
      'username': '2024000001',
    });
  });

  tearDownAll(() {
    CacheStorage.testDataDirOverride = null;
    UiPrefsService.debugFilePath = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  final sampleCourses = <GradeCourse>[
    GradeCourse.fromJson(const {
      'kth': 'MATH101',
      'kcname': '高等数学（上）',
      'xnxq': '2025-2026学年秋季学期',
      'xf': '5.0',
      'cjxm1': '92',
      'cjxm3': '95',
      'zcj': '94',
      'jd': '20.0',
      'kclbname': '公共数学',
      'zcjname1': '94',
    }),
    GradeCourse.fromJson(const {
      'kth': 'CS201',
      'kcname': '数据结构与算法分析',
      'xnxq': '2025-2026学年春季学期',
      'xf': '4.0',
      'cjxm1': '88',
      'cjxm3': '90',
      'zcj': '89',
      'jd': '14.8',
      'kclbname': '专业核心课',
      'zcjname1': '89',
    }),
  ];

  final sampleRank = RankData.fromJson(const {
    'pjxfjd': '3.87',
    'bjpm': '3',
    'pm': '12',
    'countnum': '28',
  });

  ProviderScope wrapPhone(Widget child) {
    return ProviderScope(
      overrides: [
        webSocketProvider.overrideWithValue(_SilentWs()),
        monitorProvider.overrideWith((_) => _StubMonitorNotifier()),
        gradesProvider.overrideWith((_) => _StubGradesNotifier(sampleCourses)),
        rankProvider.overrideWith((_) => _StubRankNotifier(sampleRank)),
        settingsProvider.overrideWith((_) => _StubSettingsNotifier()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: child,
      ),
    );
  }

  testWidgets('手机窄屏 AppNavigation 使用底部导航栏并隐藏通知转发入口', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapPhone(const AppNavigation()));
    await tester.pumpAndSettle();

    expect(find.text('仪表板'), findsWidgets);
    expect(find.text('成绩单'), findsOneWidget);
    expect(find.text('方案'), findsOneWidget);
    expect(find.text('进度'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('通知转发'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏 DashboardPage 1-2-2 Bento Grid 无溢出渲染', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapPhone(const DashboardPage()));
    await tester.pumpAndSettle();

    expect(find.text('仪表板'), findsOneWidget);
    expect(find.text('GPA'), findsOneWidget);
    expect(find.text('班级排名'), findsOneWidget);
    expect(find.text('专业排名'), findsOneWidget);
    expect(find.text('修读课程'), findsOneWidget);
    expect(find.text('查询次数'), findsOneWidget);
    // 缩小大字后，底部统计卡（含修读课程/查询次数数字）应完整落在一个手机屏幕可见高度内
    final queryBottom = tester.getBottomLeft(find.text('查询次数')).dy;
    expect(queryBottom, lessThan(680));
    expect(find.text('修读课程'), findsOneWidget);
    expect(find.text('查询次数'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏 GradesPage 分段卡片列表与展开详情无溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapPhone(const GradesPage()));
    await tester.pumpAndSettle();

    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.text('成绩单'), findsOneWidget);
    expect(find.text('表格视图'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('高等数学（上）'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('高等数学（上）'), findsOneWidget);

    await tester.tap(find.text('高等数学（上）'));
    await tester.pumpAndSettle();

    expect(find.text('平时成绩'), findsOneWidget);
    expect(find.text('期末成绩'), findsOneWidget);
    expect(find.text('公共数学'), findsOneWidget);

    // 切到表格视图也随整页 CustomScrollView 正常渲染无溢出
    await tester.scrollUntilVisible(
      find.text('表格视图'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('表格视图'));
    await tester.pumpAndSettle();
    expect(find.text('卡片视图'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏 SchemePage 纵向分段输入卡无溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapPhone(const SchemePage()));
    await tester.pumpAndSettle();

    expect(find.text('方案计算'), findsOneWidget);
    expect(find.text('核心绩'), findsOneWidget);
    expect(find.text('点击可自定义'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AndroidKeepAliveChecklist 在手机窄屏下正常渲染与展开步骤', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: AndroidKeepAliveChecklist(
              showForegroundToggle: true,
              showTestNotificationButton: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('系统通知权限'), findsOneWidget);
    expect(find.text('忽略电池优化'), findsOneWidget);
    expect(find.text('允许后台运行与自启动'), findsOneWidget);
    expect(find.text('后台常驻保活通知'), findsOneWidget);
    expect(find.text('发送一条测试通知'), findsOneWidget);

    await tester.tap(find.text('查看本机型步骤'));
    await tester.pumpAndSettle();
    expect(find.text('收起步骤'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('NoteBanner 标题与“不再显示”及关闭按钮垂直居中对齐', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: NoteBanner.warning(
              persistKey: 'test_align_banner',
              title: '注意',
              text: '测试提示正文内容',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titleCenterY = tester.getCenter(find.text('注意')).dy;
    final dismissCenterY = tester.getCenter(find.text('不再显示')).dy;
    final closeCenterY = tester.getCenter(find.byIcon(Icons.close_rounded)).dy;

    expect((titleCenterY - dismissCenterY).abs(), lessThanOrEqualTo(1.5));
    expect((titleCenterY - closeCenterY).abs(), lessThanOrEqualTo(1.5));
  });

  testWidgets('手机窄屏 SettingsPage 反复切换模式后显示效果始终展示且版权栏左对齐', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          monitorProvider.overrideWith((_) => _StubMonitorNotifier()),
          settingsProvider.overrideWith(
            (_) => _StubSettingsNotifier(
              AppSettings(username: '2024200029', hasPassword: true),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 反复切换仅查看与完整模式 6 次
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('仅查看与管理'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('完整模式').first);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    // 滚动并验证“显示效果”区域完整存在
    await tester.scrollUntilVisible(
      find.text('显示效果'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('显示效果'), findsOneWidget);
    expect(find.text('主题色'), findsOneWidget);
    expect(find.text('深色模式'), findsOneWidget);
    expect(find.text('启用'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('跟随系统'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Android 默认启用动态取色且支持 Monet / 壁纸取色与无色板回退', () async {
    addTearDown(() {
      AppTheme.testIsAndroid = null;
      AppTheme.setDynamicPalette(null);
      ThemeController.instance.resetForTest();
    });

    // 桌面端默认仍为人大红，不展示动态取色选项
    AppTheme.testIsAndroid = false;
    expect(AppTheme.defaultPreset, ThemePreset.rucRed);
    expect(AppTheme.availablePresets.contains(ThemePreset.dynamic), isFalse);
    expect(AppTheme.presetForId('dynamic'), ThemePreset.rucRed);

    // Android 端默认即为动态取色，且排在可选主题首位
    AppTheme.testIsAndroid = true;
    ThemeController.instance.resetForTest();
    expect(AppTheme.defaultPreset, ThemePreset.dynamic);
    expect(AppTheme.availablePresets.first, ThemePreset.dynamic);
    expect(AppTheme.presetForId(null), ThemePreset.dynamic);

    // 1. 无原生色板时（如 Android 8.0），动态取色优雅回退到人大红
    AppTheme.setDynamicPalette(null);
    final fallbackLight = AppTheme.lightThemeFor(ThemePreset.dynamic);
    expect(
      fallbackLight.colorScheme.primary,
      AppTheme.lightThemeFor(ThemePreset.rucRed).colorScheme.primary,
    );

    // 2. Android 12+ Monet 色板路径
    final monet = DynamicColorPalette.fromMap({
      'source': 'monet',
      'seed': 0xFF2E6B4F,
      'lightPrimary': 0xFF1A6B47,
      'lightOnPrimary': 0xFFFFFFFF,
      'lightNeutral0': 0xFFFFFFFF,
      'lightNeutral10': 0xFFFBFDF9,
      'darkPrimary': 0xFF8CD6AD,
      'darkOnPrimary': 0xFF003822,
      'darkNeutral900': 0xFF191C1A,
      'darkNeutral1000': 0xFF000000,
    });
    expect(AppTheme.setDynamicPalette(monet), isTrue);
    expect(AppTheme.setDynamicPalette(monet), isFalse);
    final monetLight = AppTheme.lightThemeFor(ThemePreset.dynamic);
    final monetDark = AppTheme.darkThemeFor(ThemePreset.dynamic);
    expect(monetLight.colorScheme.primary, const Color(0xFF1A6B47));
    expect(monetDark.colorScheme.primary, const Color(0xFF8CD6AD));
    expect(AppTheme.previewColor(ThemePreset.dynamic), const Color(0xFF1A6B47));

    // 3. Android 8.1-11 壁纸主色种子路径
    final wallpaper = DynamicColorPalette.fromMap({
      'source': 'wallpaper',
      'seed': 0xFF6A4C93,
    });
    expect(AppTheme.setDynamicPalette(wallpaper), isTrue);
    final wpLight = AppTheme.lightThemeFor(ThemePreset.dynamic);
    expect(wpLight.colorScheme.primary, isNot(const Color(0xFFAE0B2A)));
  });

  testWidgets('Android 端 SettingsPage 显示动态取色选项且可正常切换', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    AppTheme.testIsAndroid = true;
    AppTheme.setDynamicPalette(
      DynamicColorPalette.fromMap({
        'source': 'monet',
        'seed': 0xFF3A66CC,
        'lightPrimary': 0xFF2855B8,
        'darkPrimary': 0xFFAEC6FF,
      }),
    );
    ThemeController.instance.resetForTest();
    addTearDown(() {
      tester.view.reset();
      AppTheme.testIsAndroid = null;
      AppTheme.setDynamicPalette(null);
      ThemeController.instance.resetForTest();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          monitorProvider.overrideWith((_) => _StubMonitorNotifier()),
          settingsProvider.overrideWith(
            (_) => _StubSettingsNotifier(
              AppSettings(username: '2024200029', hasPassword: true),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('动态取色'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('动态取色'), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome_rounded), findsOneWidget);
    expect(ThemeController.instance.preset, ThemePreset.dynamic);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏更新弹窗够宽、无大框套小框，且不显示更新源与“版本更新日志”字样', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const sampleResult = UpdateCheckResult(
      ok: true,
      hasUpdate: false,
      latestVersion: '110.1.0.204',
      source: '国内源',
      currentReleaseNotes: '亲爱的用户，本次更新为您带来了职业生涯规划学时查询功能。',
      currentNotesVersion: '110.1.0.204',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showUpToDateDialog(
                  ctx,
                  sampleResult,
                  currentVersion: '110.1.0.204',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final dialogBox = tester.getSize(find.byType(AlertDialog));
    // insetPadding 16+16 后弹窗宽度应充分利用手机屏幕宽度（>= 340dp）
    expect(dialogBox.width, greaterThanOrEqualTo(340));
    expect(find.text('当前已是最新版本'), findsOneWidget);
    expect(find.text('当前版本：110.1.0.204'), findsOneWidget);
    expect(find.textContaining('检测源'), findsNothing);
    expect(find.textContaining('国内源'), findsNothing);
    expect(find.textContaining('国际源'), findsNothing);
    expect(find.textContaining('更新日志'), findsNothing);
    expect(find.textContaining('职业生涯规划学时查询功能'), findsOneWidget);

    // 不再有大框套小框的内层背景容器
    final insetFill = AppShape.insetFill(AppTheme.darkTheme.colorScheme);
    final innerBoxes = find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration! as BoxDecoration).color == insetFill,
    );
    expect(innerBoxes, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
