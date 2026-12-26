import 'package:grademonitor/views/welcome/agreement_consent.dart';
import 'dart:convert';
import 'dart:io';
import 'package:grademonitor/providers/unified_auth_provider.dart';

import 'package:dio/dio.dart' as dio;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/login_manager.dart'
    show AuthState, TeachingAuth;
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/network/websocket_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/service/nav_signal.dart';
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

import 'support/test_storage_isolation.dart';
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

class _AuthedAdapter implements dio.HttpClientAdapter {
  _AuthedAdapter(this._fallback);
  final dio.HttpClientAdapter _fallback;

  @override
  Future<dio.ResponseBody> fetch(
    dio.RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    if (options.path.startsWith('/api/developer/')) {
      return Future.value(
        dio.ResponseBody.fromString(
          '{"success":true,"flags":{},"records":[]}',
          200,
          headers: {
            dio.Headers.contentTypeHeader: [dio.Headers.jsonContentType],
          },
        ),
      );
    }
    if (options.path.endsWith('/session/status')) {
      return Future.value(
        dio.ResponseBody.fromString(
          jsonEncode({'available': true, 'state': 'authenticated'}),
          200,
          headers: {
            dio.Headers.contentTypeHeader: [dio.Headers.jsonContentType],
          },
        ),
      );
    }
    return _fallback.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

class _StubCampusAuth extends UnifiedAuthController {
  _StubCampusAuth() : super(ApiClient());
  @override
  Future<void> refresh() async {}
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

// 静态布局测试关闭持续循环的横幅动效，保留页面转场和滚动。
Widget _settingsWithoutMotion() => Builder(
  builder: (context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: const SettingsPage(),
  ),
);

void main() {
  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('gm_mobile_ui_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    AppPrefsStorage.debugFilePath = '${tempDir.path}/mobile_prefs.json';
    AppPrefsStorage.reload();
    AgreementConsent.accept();
    UiPrefsService.debugFilePath = '${tempDir.path}/ui_prefs.json';
    SettingsStorage.saveSettings(<String, dynamic>{
      ...SettingsStorage.defaultSettingsWithoutPassword,
      'welcome_completed': true,
      'unified_auth': jsonEncode(
        UnifiedAuthRecord(
          account: '2024000001',
          mySessionSaved: true,
          vSessionSaved: true,
          lastActiveAuthUtc: DateTime.now().toUtc(),
        ).toJson(),
      ),
      'username': '2024000001',
    });
  });

  tearDownAll(() {
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    AppPrefsStorage.debugFilePath = null;
    AppPrefsStorage.reload();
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
        unifiedAuthProvider.overrideWith((_) => _StubCampusAuth()),
        webSocketProvider.overrideWithValue(_SilentWs()),
        monitorProvider.overrideWith((_) => _StubMonitorNotifier()),
        gradesProvider.overrideWith((_) => _StubGradesNotifier(sampleCourses)),
        rankProvider.overrideWith((_) => _StubRankNotifier(sampleRank)),
        settingsProvider.overrideWith((_) => _StubSettingsNotifier()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: child),
    );
  }

  testWidgets('手机窄屏 AppNavigation 使用底部导航栏并隐藏通知转发入口', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final prevMigration = AppPrefsStorage.readInt(
      AppPrefsStorage.authMigrationCompletedBuild,
      fallback: 0,
    );
    await tester.runAsync(() async {
      AppPrefsStorage.write(
        AppPrefsStorage.authMigrationCompletedBuild,
        AuthPolicy.requiredAuthMigrationBuild,
      );
    });
    addTearDown(() async {
      AppPrefsStorage.write(
        AppPrefsStorage.authMigrationCompletedBuild,
        prevMigration == 0 ? null : prevMigration,
      );
    });

    await tester.pumpWidget(wrapPhone(const AppNavigation()));
    await tester.pumpAndSettle();

    expect(find.text('首页'), findsWidgets);
    expect(find.text('成绩单'), findsOneWidget);
    expect(find.text('讲座'), findsOneWidget);
    expect(find.text('学业'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('通知转发'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('版本标识切换后保留原点击区域与五击开发者入口', (tester) async {
    tester.view.physicalSize = const Size(1320, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final oldBuild = AppPrefsStorage.readInt(
      AppPrefsStorage.authMigrationCompletedBuild,
      fallback: 0,
    );
    AppPrefsStorage.write(
      AppPrefsStorage.authMigrationCompletedBuild,
      AuthPolicy.requiredAuthMigrationBuild,
    );
    addTearDown(() {
      UpdateService.isBetaBuild.value = false;
      AppPrefsStorage.write(
        AppPrefsStorage.authMigrationCompletedBuild,
        oldBuild == 0 ? null : oldBuild,
      );
    });
    await tester.pumpWidget(wrapPhone(const AppNavigation()));
    await tester.pumpAndSettle();
    final hit = tester.getRect(find.text('Release'));
    UpdateService.isBetaBuild.value = true;
    await tester.pump();
    expect(find.text('Beta'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      await tester.tapAt(hit.centerLeft + const Offset(1, 0));
    }
    await tester.pumpAndSettle();
    expect(find.text('Login'), findsOneWidget);
  });

  testWidgets('开发者入口默认隐藏，解锁后位于通用与高级之间', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = ApiClient().dio;
    final adapter = api.httpClientAdapter;
    api.httpClientAdapter = _AuthedAdapter(adapter);
    addTearDown(() {
      api.httpClientAdapter = adapter;
      developerOptionsEnabled.value = false;
    });
    await tester.pumpWidget(wrapPhone(_settingsWithoutMotion()));
    await tester.pumpAndSettle();
    final dev = find.byKey(const ValueKey('settings_category_developer'));
    expect(dev, findsNothing);
    developerOptionsEnabled.value = true;
    await tester.pumpAndSettle();
    expect(dev, findsOneWidget);
    expect(
      tester.getTopLeft(dev).dy,
      greaterThan(tester.getTopLeft(find.text('通用')).dy),
    );
    expect(
      tester.getBottomLeft(dev).dy,
      lessThan(tester.getTopLeft(find.text('高级')).dy),
    );
    expect(find.text('关闭开发者选项'), findsNothing);
    await tester.ensureVisible(dev);
    await tester.tap(dev);
    await tester.pumpAndSettle();
    expect(find.text('开发者选项'), findsOneWidget);
    expect(find.text('关闭开发者选项'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(dev, findsOneWidget);
    await tester.ensureVisible(dev);
    await tester.tap(dev);
    await tester.pumpAndSettle();
    // 关闭操作等待 UiPrefsService 将可见状态写回临时目录。
    await tester.runAsync(() async {
      await tester.tap(find.text('关闭开发者选项'));
      for (var i = 0; i < 100 && developerOptionsEnabled.value; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(developerOptionsEnabled.value, isFalse);
    expect(find.text('通用'), findsOneWidget);
    expect(dev, findsNothing);
  });

  testWidgets('手机窄屏 DashboardPage 1-2-2 Bento Grid 无溢出渲染', (tester) async {
    // 经典概览回归：新版默认首页为课表，统计卡需显式开启经典概览。
    DashboardPage.debugForceClassicOverview = true;
    addTearDown(() => DashboardPage.debugForceClassicOverview = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapPhone(const DashboardPage()));
    await tester.pumpAndSettle();

    expect(find.text('首页'), findsOneWidget);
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

  testWidgets('通知模式分行展示标题和小字说明', (tester) async {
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
          home: _settingsWithoutMotion(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings_category_notifications')));
    await tester.pumpAndSettle();
    for (final (title, description) in [
      ('完整模式', '显示课程名称、成绩与位次'),
      ('简洁模式', '仅显示有成绩或位次更新'),
    ]) {
      final heading = find.text(title);
      final detail = find.text(description);
      expect(heading, findsOneWidget);
      expect(detail, findsOneWidget);
      expect(tester.getTopLeft(detail).dy, greaterThan(tester.getTopLeft(heading).dy));
      expect(tester.widget<Text>(detail).style!.fontSize!,
          lessThan(tester.widget<Text>(heading).style!.fontSize!));
    }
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
          home: _settingsWithoutMotion(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 打开“通用”子页面，反复切换仅查看与完整模式 6 次
    await tester.tap(find.byKey(const ValueKey('settings_category_general')));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('仅查看与管理'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('完整模式').first);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    // 打开“显示”子页面，检查显示效果与功能模块分离
    await tester.tap(find.byKey(const ValueKey('settings_category_display')));
    await tester.pumpAndSettle();

    expect(find.text('显示效果'), findsOneWidget);
    expect(find.text('功能模块'), findsNothing);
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
          home: _settingsWithoutMotion(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings_category_display')));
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

  // 旧导航持久化值 scheme 应迁移到「学业发展」并自动选中方案计算标签。
  testWidgets('旧导航 scheme 迁移到学业发展并选中方案计算标签', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppPrefsStorage.debugFilePath = '${tempDir.path}/app_prefs_nav_test.json';
    addTearDown(() {
      AppPrefsStorage.debugFilePath = null;
      AppPrefsStorage.reload();
    });
    await tester.runAsync(() async {
      AppPrefsStorage.reload();
      AgreementConsent.accept();
      AppPrefsStorage.write('navigation_destination', 'scheme');
      AppPrefsStorage.write(
        AppPrefsStorage.authMigrationCompletedBuild,
        AuthPolicy.requiredAuthMigrationBuild,
      );
    });

    await tester.pumpWidget(wrapPhone(const AppNavigation()));
    await tester.pumpAndSettle(const Duration(milliseconds: 300));

    // 迁移后偏好值被改写为新目的地的 name
    expect(AppPrefsStorage.readString('navigation_destination'), 'planning');
    // 页面进入学业发展（页面标题可见）
    expect(find.text('学业发展'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'SettingsPage 顶部含圆角主题横幅，分组按账号/自动检测/显示设置/通用/高级排列并支持账号渠道与Beta更新开关',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final prevAuth = TeachingAuth.state.value;
      TeachingAuth.state.value = AuthState.authenticated;
      final prevAdapter = ApiClient().dio.httpClientAdapter;
      ApiClient().dio.httpClientAdapter = _AuthedAdapter(prevAdapter);
      final prevDebugPath = AppPrefsStorage.debugFilePath;
      final tmp = Directory.systemTemp.createTempSync('settings_beta_pref_');
      AppPrefsStorage.debugFilePath = '${tmp.path}/prefs.json';
      AppPrefsStorage.reload();
      UpdateService().setCurrentVersionForTesting('111.0.0.103');
      addTearDown(() {
        ApiClient().dio.httpClientAdapter = prevAdapter;
        TeachingAuth.state.value = prevAuth;
        AppPrefsStorage.debugFilePath = prevDebugPath;
        AppPrefsStorage.reload();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            monitorProvider.overrideWith((_) => _StubMonitorNotifier()),
            settingsProvider.overrideWith(
              (_) => _StubSettingsNotifier(
                AppSettings(
                  username: '2024200029',
                  hasPassword: true,
                  loginMode: 'cas',
                ),
              ),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: _settingsWithoutMotion(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 顶部 ColorOS 风格圆角横幅居中展示版本号，无“版本号：”前缀
      final banner = find.byKey(const ValueKey('settings_about_banner'));
      final versionText = find.byKey(const ValueKey('settings_about_version'));
      expect(banner, findsOneWidget);
      expect(versionText, findsOneWidget);
      expect(find.text('111.0.0.103'), findsOneWidget);
      expect(find.textContaining('版本号：'), findsNothing);
      expect(
        (tester.getCenter(versionText).dx - tester.getCenter(banner).dx).abs(),
        lessThan(2.0),
      );

      // 顶部“检查更新”按钮：主题色填充 FilledButton，仅文字无 icon
      final checkBtnFinder = find.byKey(
        const ValueKey('settings_about_check_update_btn'),
      );
      expect(checkBtnFinder, findsOneWidget);
      expect(
        find.descendant(of: checkBtnFinder, matching: find.text('检查更新')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: checkBtnFinder, matching: find.byType(Icon)),
        findsNothing,
      );

      addTearDown(() => UpdateService.updateAvailable.value = false);
      UpdateService.updateAvailable.value = true;
      await tester.pumpAndSettle();
      final dot = find.byKey(const ValueKey('settings_update_dot'));
      final upgrade = find.text('升级到新版本');
      expect(
        find.descendant(of: checkBtnFinder, matching: upgrade),
        findsOneWidget,
      );
      expect(tester.getCenter(dot).dx, lessThan(tester.getCenter(upgrade).dx));
      UpdateService.updateAvailable.value = false;
      await tester.pumpAndSettle();
      expect(dot, findsNothing);
      expect(find.widgetWithText(FilledButton, '检查更新'), findsOneWidget);

      // 主页分组顺序：账号与登录 -> 自动检测 -> 显示设置 -> 通用 -> 高级
      final accKey = find.byKey(const ValueKey('settings_category_account'));
      final monKey = find.byKey(const ValueKey('settings_category_monitor'));
      final dispKey = find.byKey(const ValueKey('settings_category_display'));
      final genKey = find.byKey(const ValueKey('settings_category_general'));
      final advKey = find.byKey(const ValueKey('settings_category_advanced'));
      expect(find.text('账号与登录'), findsOneWidget);
      expect(find.text('学号、账号验证、退出登录'), findsOneWidget);
      expect(find.text('自动检测'), findsOneWidget);
      expect(find.text('监控内容、监控时间、轮询间隔'), findsOneWidget);
      expect(find.text('显示设置'), findsOneWidget);
      expect(find.text('主题色、深色模式'), findsOneWidget);
      expect(find.text('通用'), findsOneWidget);
      expect(find.text('工作模式、权限'), findsOneWidget);
      expect(find.text('高级'), findsOneWidget);
      expect(find.text('功能开关、检测匹配'), findsOneWidget);
      expect(find.textContaining('·'), findsNothing);
      expect(find.text('立即检查'), findsNothing);
      expect(
        tester.getTopLeft(accKey).dy,
        lessThan(tester.getTopLeft(monKey).dy),
      );
      expect(
        tester.getTopLeft(monKey).dy,
        lessThan(tester.getTopLeft(dispKey).dy),
      );
      expect(
        tester.getTopLeft(dispKey).dy,
        lessThan(tester.getTopLeft(genKey).dy),
      );
      expect(
        tester.getTopLeft(genKey).dy,
        lessThan(tester.getTopLeft(advKey).dy),
      );

      // 高级设置图标为单齿轮且具有非透明/非表面色圆形底色
      expect(find.byIcon(Icons.settings_rounded), findsOneWidget);
      final advCircle = tester.widget<Container>(
        find.descendant(of: advKey, matching: find.byType(Container)).first,
      );
      final advDecoration = advCircle.decoration! as BoxDecoration;
      expect(advDecoration.color, isNotNull);
      expect(advDecoration.color, isNot(Colors.transparent));

      // 进入账号子页面，展示学号、登录渠道、切换入口及退出登录
      await tester.tap(accKey);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('settings_account_student_id')),
        findsOneWidget,
      );
      // 统一登录后账号页展示脱敏学号，不再让用户选择 CAS / 教务直连 / 传统登录
      expect(find.text('2024200029'), findsNothing);
      expect(find.text('CAS 统一身份验证'), findsNothing);
      expect(find.text('传统登录'), findsNothing);
      expect(find.byKey(const ValueKey('settings_account_my')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings_account_v')), findsNothing);
      expect(find.text('数智'), findsOneWidget);
      expect(find.text('微'), findsNothing);
      expect(
        find.textContaining(RegExp('人大|ruc', caseSensitive: false)),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings_account_passwords_shared')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings_account_clear_credentials')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('settings_account_edit_credentials')),
        findsNothing,
      );
      final logout = tester.widget<FilledButton>(
        find.byKey(const ValueKey('settings_account_logout')),
      );
      expect(logout.style!.shape!.resolve({}), isA<StadiumBorder>());
      expect(
        logout.style!.backgroundColor!.resolve({}),
        const Color(0xFFC62828),
      );
      expect(logout.style!.foregroundColor!.resolve({}), Colors.white);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('settings_category_notifications')),
      );
      await tester.pumpAndSettle();
      expect(find.text('日程提醒'), findsOneWidget);
      expect(find.text('20分钟'), findsOneWidget);
      expect(find.text('课程提醒'), findsOneWidget);
      expect(find.text('职业讲座提醒'), findsOneWidget);
      expect(find.text('学务活动提醒'), findsOneWidget);
      expect(find.text('自定义日程提醒'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // 进入通用子页面，检查更新与“检查 Beta 版更新”开关存在且可持久化
      await tester.scrollUntilVisible(genKey, 200);
      await tester.tap(genKey);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings_check_beta_updates')),
        200,
      );
      expect(find.text('立即检查'), findsOneWidget);
      expect(find.text('检查 Beta 版更新'), findsOneWidget);
      expect(
        AppPrefsStorage.readBool(
          AppPrefsStorage.updateCheckBetaUpdates,
          fallback: false,
        ),
        isFalse,
      );
      await tester.tap(
        find.byKey(const ValueKey('settings_check_beta_updates')),
      );
      await tester.pumpAndSettle();
      expect(
        AppPrefsStorage.readBool(
          AppPrefsStorage.updateCheckBetaUpdates,
          fallback: false,
        ),
        isTrue,
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // 验证自动检测最短间隔 600 秒
      await tester.tap(monKey);
      await tester.pumpAndSettle();
      expect(find.text('600s'), findsOneWidget);
      expect(find.text('300s'), findsNothing);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // 验证高级页含显示寒暑假学期开关
      await tester.scrollUntilVisible(advKey, 200);
      await tester.tap(advKey);
      await tester.pumpAndSettle();
      expect(find.text('经典概览'), findsOneWidget);
      expect(find.text('显示寒暑假学期'), findsOneWidget);
      final enable = find.byKey(const ValueKey('flag-oobe-test_enable'));
      final preview = find.byKey(const ValueKey('flag-oobe-test_immediate'));
      await tester.ensureVisible(enable);
      await tester.tap(enable);
      await tester.pumpAndSettle();
      await tester.ensureVisible(preview);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.text('选择预览内容'), findsOneWidget);
      expect(find.text('新版本介绍'), findsNothing);
      expect(find.text('首次使用'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(preview, findsOneWidget);
      await tester.tap(enable);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('桌面宽屏 SettingsPage 顶部横幅左右铺满且版本号保持水平居中', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    UpdateService().setCurrentVersionForTesting('111.0.0.103');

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
          home: _settingsWithoutMotion(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final banner = find.byKey(const ValueKey('settings_about_banner'));
    final versionText = find.byKey(const ValueKey('settings_about_version'));
    expect(tester.getSize(banner).width, greaterThan(1000));
    expect(
      (tester.getCenter(versionText).dx - tester.getCenter(banner).dx).abs(),
      lessThan(2.0),
    );
    final checkBtn = find.byKey(
      const ValueKey('settings_about_check_update_btn'),
    );
    expect(checkBtn, findsOneWidget);
    final btnSize = tester.getSize(checkBtn);
    expect(btnSize.width, greaterThanOrEqualTo(140));
    expect(btnSize.height, greaterThanOrEqualTo(38));
    final filledBtn = tester.widget<FilledButton>(checkBtn);
    expect(
      filledBtn.style?.shape?.resolve(<WidgetState>{}),
      isA<StadiumBorder>(),
    );
    expect(tester.takeException(), isNull);
  });
}
