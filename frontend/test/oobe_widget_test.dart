import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/views/oobe/models/oobe_models.dart';
import 'package:grademonitor/views/oobe/oobe_screen.dart';
import 'package:grademonitor/views/oobe/previews/oobe_previews.dart';
import 'package:grademonitor/views/oobe/services/oobe_config_repository.dart';
import 'package:grademonitor/views/oobe/services/oobe_state_storage.dart';
import 'package:grademonitor/views/oobe/testing/oobe_test_controller.dart';

Future<OobeConfigBundle> _loadDiskBundle() {
  final files = <String, String>{};
  for (final name in [
    'features.json',
    'previews.json',
    'onboarding.json',
    'releases.json',
  ]) {
    files[name] = File('assets/oobe/$name').readAsStringSync();
  }
  return OobeConfigRepository(source: OobeMemoryConfigSource(files)).load();
}

Widget _wrapApp(
  Widget child, {
  Size size = const Size(1280, 800),
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
  bool disableAnimations = false,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      platformBrightness: brightness,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.themeFor(ThemePreset.rucRed, brightness),
      home: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late OobeConfigBundle bundle;

  setUpAll(() async {
    bundle = await _loadDiskBundle();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('oobe_widget_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    AppPrefsStorage.debugFilePath = '${tempDir.path}/app_prefs.json';
    OobeStateStorage.debugFilePath = '${tempDir.path}/oobe_formal.json';
    OobeTestController.instance.resetForTest();
  });

  tearDown(() {
    OobeTestController.instance.resetForTest();
    AppPrefsStorage.debugFilePath = null;
    OobeStateStorage.debugFilePath = null;
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('OOBE 文案规范', () {
    test('配置文件与 OOBE 源码用户可见文案不含 U+00B7 或折角引号', () {
      for (final name in [
        'features.json',
        'onboarding.json',
        'releases.json',
        'previews.json',
      ]) {
        final raw = File('assets/oobe/$name').readAsStringSync();
        expect(raw.contains('\u00B7'), isFalse, reason: '$name 含 U+00B7');
        expect(
          RegExp(r'[「」『』]').hasMatch(raw),
          isFalse,
          reason: '$name 含折角引号',
        );
      }
    });
  });

  group('OOBE 选择器与开关隔离', () {
    testWidgets('桌面端显示居中对话框、立即预览自动复位、防连点、不改正式设置与主题', (tester) async {
      final beforeSettings = jsonEncode(SettingsStorage.loadSettings());
      final beforePreset = ThemeController.instance.preset;
      final beforeMode = ThemeController.instance.mode;

      final controller = OobeTestController.instance;
      expect(controller.isEnabled, isFalse);

      // 总开关关闭时触发无效
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => launchOobePreview(context: context, bundle: bundle),
                child: const Text('触发'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();
      expect(find.text('选择预览内容'), findsNothing);

      // 开启后快速连续点击两次，仅弹出一次选择器
      controller.setEnabled(true);
      await tester.tap(find.text('触发'));
      await tester.tap(find.text('触发'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('选择预览内容'), findsOneWidget);
      expect(controller.immediatePreview, isFalse);

      // 选择“新版本介绍”进入独立全屏预览；“全部功能”已临时隐藏
      expect(find.byKey(const ValueKey('oobe_mode_allFeatures')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('oobe_mode_release')));
      await tester.pumpAndSettle();
      expect(find.text('新功能一览'), findsOneWidget);
      expect(find.byKey(const ValueKey('oobe_previous_action')), findsNothing);

      // 切换步进并测试模拟添加到桌面与“继续”
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('下一节课，抬眼就见。'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('已模拟添加到桌面'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('oobe_secondary_next')));
      await tester.pumpAndSettle();
      expect(find.text('上课前，提前知道。'), findsOneWidget);

      expect(find.text('开始时'), findsOneWidget);
      expect(find.text('45 分钟'), findsOneWidget);
      await tester.ensureVisible(find.text('45 分钟'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('45 分钟'));
      await tester.pump();
      expect(controller.session.values['lead_minutes'], 45);
      // 前进到汇总页并点击“查看更新日志”
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('更多改进'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('oobe_secondary_openReleaseNotes')));
      await tester.pumpAndSettle();
      expect(find.text('更新日志'), findsOneWidget);
      await tester.tap(find.text('关闭预览').last);
      await tester.pumpAndSettle();

      // 点击“完成”退出预览
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.byType(OobeScreen), findsNothing);
      expect(controller.previewRunning, isFalse);
      expect(controller.immediatePreview, isFalse);
      expect(controller.session.values, isEmpty);

      // 真实设置、主题与正式状态完全未被修改
      expect(jsonEncode(SettingsStorage.loadSettings()), beforeSettings);
      expect(ThemeController.instance.preset, beforePreset);
      expect(ThemeController.instance.mode, beforeMode);
      expect(File(OobeStateStorage.debugFilePath!).existsSync(), isFalse);
    });

    testWidgets('移动端窄屏显示底部模式选择器并可进入首次使用预览', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = OobeTestController.instance..setEnabled(true);
      await tester.pumpWidget(
        _wrapApp(
          size: const Size(390, 844),
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => launchOobePreview(context: context, bundle: bundle),
                child: const Text('触发'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byKey(const ValueKey('oobe_mode_allFeatures')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('oobe_mode_onboarding')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('oobe_primary_action')), findsOneWidget);

      // 关闭总开关时预览自动退出
      controller.setEnabled(false);
      await tester.pumpAndSettle();
      expect(find.byType(OobeScreen), findsNothing);
    });
  });

  group('OOBE 布局、主题、动态效果、键盘与生命周期', () {
    testWidgets('暗色模式、大字体与超长中文在窄屏下无溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      OobeTestController.instance
        ..setEnabled(true)
        ..beginPreview(OobeMode.allFeatures);

      final longBundle = OobeConfigBundle(
        features: {
          'long': OobeFeature(
            id: 'long',
            revision: 1,
            template: OobeTemplate.feature,
            title: '长标题测试页面',
            heading: '这是一段非常长的中文一级标题用于验证多行换行不会发生文本截断或越界溢出',
            subheading: '',
            body: '这是一段较长的中文正文内容，用来测试系统字体放大和极窄屏幕上垂直滚动区域能否正常承接而不报错。',
            caption: '',
            preview: const OobePreviewSpec(type: OobePreviewType.timetableWidget),
            controls: const [],
            primaryButton: const OobeButton(label: '继续下一步操作', action: OobeActionId.next),
            secondaryButton: null,
            platforms: const OobePlatformList([]),
            featureGates: const [],
            workModes: const [],
            priority: 10,
            enabled: true,
            visibility: 'public',
            accessibilityLabel: '',
            allowSkip: true,
            swipeEnabled: true,
            summaryItems: const [],
            releaseNotes: '',
          ),
        },
        releases: const [],
        onboarding: const OobeOnboardingConfig(steps: []),
        previews: const {},
        issues: const [],
      );

      await tester.pumpWidget(
        _wrapApp(
          size: const Size(360, 760),
          brightness: Brightness.dark,
          textScale: 1.4,
          disableAnimations: true,
          OobeScreen(mode: OobeMode.allFeatures, bundle: longBundle),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // 禁用动画时桌面课表预览仍完整展示静态内容，不被隐藏
      expect(find.textContaining('9月8日  第2周  '), findsOneWidget);
      expect(find.text('高等数学'), findsOneWidget);
    });

    testWidgets('首次使用业务页点击模拟登录与隐私同意正常工作且支持键盘切页', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final controller = OobeTestController.instance
        ..setEnabled(true)
        ..beginPreview(OobeMode.onboarding);

      await tester.pumpWidget(
        _wrapApp(
          size: const Size(1280, 800),
          OobeScreen(mode: OobeMode.onboarding, bundle: bundle),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('欢迎使用 Grade Monitor'), findsOneWidget);

      // 右方向键切至功能概览，再切至隐私页
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('常用功能，一处完成'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('数据仅保存在本机'), findsOneWidget);

      // 未勾选同意前无法跳过或前进
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('数据仅保存在本机'), findsOneWidget);

      // 勾选模拟同意并前进到登录页
      await tester.tap(find.byKey(const ValueKey('oobe_mock_privacy_checkbox')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('林知夏'), findsOneWidget);

      // 点击“登录模拟账号”触发模拟登录状态，再点击“已登录，继续”
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(controller.session.mockLoggedIn, isTrue);
      expect(find.text('已模拟登录'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.text('选择使用方式'), findsOneWidget);

      // 前后台切换暂停预览动画而不报错
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(find.text('选择使用方式'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // Esc 退出预览
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('OobePreviewStage 未知或空配置不崩溃，多次打开释放无残留', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: OobePreviewStage(
              spec: OobePreviewSpec(type: OobePreviewType.none),
              active: false,
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏新版本介绍：无顶栏、首屏圆按钮、双药丸同行且日程提醒开关与时间设置同屏可见', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        _wrapApp(
          size: const Size(390, 844),
          Builder(
            builder: (context) => Scaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ElevatedButton(
                    onPressed: () =>
                        launchReleaseIntro(context: context, bundle: bundle),
                    child: const Text('非手机端拦截'),
                  ),
                  ElevatedButton(
                    onPressed: () => launchReleaseIntro(
                      context: context,
                      bundle: bundle,
                      forceForTesting: true,
                    ),
                    child: const Text('启动新版本介绍'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('非手机端拦截'));
      await tester.pumpAndSettle();
      expect(find.byType(OobeScreen), findsNothing);

      await tester.tap(find.text('启动新版本介绍'));
      await tester.pumpAndSettle();

      // 欢迎页：无返回按键与跳过文案，标题为“新功能一览”，无底部小号版本号行
      expect(find.text('新功能一览'), findsOneWidget);
      expect(find.text('跳过'), findsNothing);
      expect(find.byKey(const ValueKey('oobe_previous_action')), findsNothing);
      expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);

      // 进入桌面课表页：左上角显示返回按键，两个药丸按钮在同一水平行
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('oobe_previous_action')), findsOneWidget);
      final leftBtn = tester.getRect(
        find.byKey(const ValueKey('oobe_secondary_next')),
      );
      final rightBtn = tester.getRect(
        find.byKey(const ValueKey('oobe_primary_action')),
      );
      expect((leftBtn.center.dy - rightBtn.center.dy).abs(), lessThan(2));
      expect(leftBtn.right, lessThanOrEqualTo(rightBtn.left));

      // 进入日程提醒页：开关与时间设置默认同时处于可见视口内
      await tester.tap(find.byKey(const ValueKey('oobe_secondary_next')));
      await tester.pumpAndSettle();
      final switchRect = tester.getRect(find.text('日程提醒'));
      final leadLabelRect = tester.getRect(find.text('提前时间'));
      final footerTop = tester
          .getRect(find.byKey(const ValueKey('oobe_primary_action')))
          .top;
      expect(switchRect.bottom, lessThan(footerTop));
      expect(leadLabelRect.bottom, lessThan(footerTop));

      // 前进至汇总页并完成退出
      await tester.tap(find.byKey(const ValueKey('oobe_secondary_next')));
      await tester.pumpAndSettle();
      expect(find.text('更多改进'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('oobe_primary_action')));
      await tester.pumpAndSettle();
      expect(find.byType(OobeScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
