import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../backend/service/schedule/schedule_widget_bridge.dart';
import '../../backend/service/schedule/unified_schedule_service.dart';
import '../../backend/storage/settings_storage.dart';
import '../../core/service/notification_service.dart';
import '../../core/service/platform_info.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/theme/app_theme.dart';
import '../../widgets/toast_host.dart';
import '../../widgets/window_controls.dart';
import 'actions/oobe_test_actions.dart';
import 'content/oobe_terms.dart';
import 'controllers/oobe_session.dart';
import 'models/oobe_models.dart';
import 'previews/oobe_previews.dart';
import 'services/oobe_config_repository.dart';
import 'services/oobe_flow_resolver.dart';
import 'templates/feature_template.dart';
import 'templates/interactive_template.dart';
import 'templates/summary_template.dart';
import 'templates/welcome_template.dart';
import 'testing/oobe_test_controller.dart';

/// 仅供内部测试的界面文案；功能页标题、正文和按钮全部来自 JSON。
class OobeStrings {
  OobeStrings(this.bundle);
  final OobeConfigBundle bundle;
  String operator [](String key) => bundle.ui[key] ?? _fallback[key] ?? '';
  static const _fallback = {
    'testFlag': 'flag-oobe-test',
    'enableLabel': '启用 OOBE 测试',
    'previewLabel': '立即预览',
    'chooserTitle': '选择预览内容',
    'modeOnboardingLabel': '首次使用',
    'modeOnboardingDescription': '从欢迎开始，体验设置流程',
    'modeReleaseLabel': '新版本介绍',
    'modeReleaseDescription': '查看新功能与更新说明',
    'modeAllFeaturesLabel': '全部功能',
    'modeAllFeaturesDescription': '依次了解主要功能',
    'closeLabel': '关闭预览',
    'previousLabel': '上一步',
    'privacyReadLabel': '我已阅读并同意上述内容',
    'privacyAgreeLabel': '同意并继续',
    'privacySkipLabel': '暂不同意',
    'mockAccountLabel': '模拟账号',
    'studentIdLabel': '学号',
    'schoolLabel': '学校',
    'mockLoginLabel': '登录模拟账号',
    'loginStatusLabel': '已模拟登录',
    'loginContinueLabel': '已登录，继续',
    'loginSkipLabel': '暂不登录',
    'widgetAddedLabel': '已模拟添加到桌面',
    'releaseNotesTitle': '更新日志',
    'skipLabel': '跳过',
    'loadFailedLabel': '预览暂时无法打开，请再试一次',
    'emptyLabel': '暂无可预览的内容',
  };
}

/// 一次性的内部配置读取；任何异常都不会影响正常设置页。
Future<OobeConfigBundle?> loadOobeConfigSafely() async {
  try {
    return await OobeConfigRepository().load();
  } catch (_) {
    return null;
  }
}

String oobeModeLabel(OobeStrings s, OobeMode mode) => switch (mode) {
  OobeMode.onboarding => s['modeOnboardingLabel'],
  OobeMode.release => s['modeReleaseLabel'],
  OobeMode.allFeatures => s['modeAllFeaturesLabel'],
};

String oobeModeDescription(OobeStrings s, OobeMode mode) => switch (mode) {
  OobeMode.onboarding => s['modeOnboardingDescription'],
  OobeMode.release => s['modeReleaseDescription'],
  OobeMode.allFeatures => s['modeAllFeaturesDescription'],
};

IconData _modeIcon(OobeMode mode) => switch (mode) {
  OobeMode.onboarding => Icons.auto_awesome_rounded,
  OobeMode.release => Icons.new_releases_rounded,
  OobeMode.allFeatures => Icons.grid_view_rounded,
};

class _OobeChooserSurface extends StatelessWidget {
  const _OobeChooserSurface({required this.strings, required this.compact});
  final OobeStrings strings;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final list = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Text(
            strings['chooserTitle'],
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
        ),
        for (final mode in OobeMode.values)
          if (mode != OobeMode.allFeatures)
            Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: ListTile(
              key: ValueKey('oobe_mode_${mode.name}'),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              leading: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: .6),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _modeIcon(mode),
                  size: 21,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              title: Text(
                oobeModeLabel(strings, mode),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Text(
                oobeModeDescription(strings, mode),
                style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
              ),
              onTap: () => Navigator.of(context).pop(mode),
            ),
          ),
      ],
    );
    if (compact) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Material(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(28),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 18, 10, 10),
              child: SingleChildScrollView(child: list),
            ),
          ),
        ),
      );
    }
    return Material(
      color: scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 20, 12, 12),
        child: SingleChildScrollView(child: list),
      ),
    );
  }
}

/// 展示一次性选择器；移动端底部面板，桌面居中对话框。
Future<OobeMode?> showOobePreviewChooser(
  BuildContext context,
  OobeStrings strings,
) {
  final compact = isCompactLayout(context);
  if (compact) {
    return showModalBottomSheet<OobeMode>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _OobeChooserSurface(strings: strings, compact: true),
    );
  }
  return showDialog<OobeMode>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierColor: Colors.black38,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: _OobeChooserSurface(strings: strings, compact: false),
      ),
    ),
  );
}

/// 从“立即预览”进入选择器，再进入独立测试路由。
/// 快速重复触发、总开关关闭与生命周期异常都不会留下运行中的预览。
Future<void> launchOobePreview({
  required BuildContext context,
  OobeConfigBundle? bundle,
}) async {
  final controller = OobeTestController.instance;
  if (!controller.requestPreview()) return;
  if (!controller.consumeImmediatePreview()) return;
  OobeMode? picked;
  try {
    final loaded = bundle ?? await loadOobeConfigSafely();
    if (!context.mounted || !controller.isEnabled) {
      controller.closeChooser();
      return;
    }
    if (loaded == null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(OobeStrings(_emptyBundle)['loadFailedLabel'])),
      );
      return;
    }
    picked = await showOobePreviewChooser(context, OobeStrings(loaded));
    if (picked == null || !controller.isEnabled || !context.mounted) return;
    controller.beginPreview(picked);
    final navigator = Navigator.of(context, rootNavigator: true);
    // 路由退出或失败后恢复瞬时控件；独立会话只持有内存数据。
    final generation = controller.session.generation;
    try {
      await navigator.push<void>(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (ctx) => OobeScreen(
            mode: picked!,
            bundle: loaded,
            onClosed: () {
              if (controller.session.generation == generation)
                controller.finishPreview();
            },
          ),
        ),
      );
    } catch (_) {
      // 路由构建或系统返回异常时也由外层 finally 复位。
    }
  } catch (_) {
    // 预读配置失败或展示选择器异常，finally 统一复位。
  } finally {
    controller.closeChooser();
    if (picked != null) controller.finishPreview();
  }
}

/// 启动手机端“新版本介绍”完整流程（可写入真实设置）；桌面端直接跳过。
Future<void> launchReleaseIntro({
  required BuildContext context,
  OobeConfigBundle? bundle,
  @visibleForTesting bool forceForTesting = false,
}) async {
  if (!isMobilePlatform && !forceForTesting) return;
  try {
    final loaded = bundle ?? await loadOobeConfigSafely();
    if (loaded == null || !context.mounted) return;
    final resolution = const OobeFlowResolver().resolveTest(
      mode: OobeMode.release,
      bundle: loaded,
      platform: currentOobePlatform(),
      gateEnabled: FeatureGateService.instance.isEnabled,
    );
    if (resolution.isEmpty || !context.mounted) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    await navigator.push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) => OobeScreen(
          mode: OobeMode.release,
          bundle: loaded,
          applyRealSettings: true,
        ),
      ),
    );
  } catch (_) {
    // 配置缺失或路由异常时安全返回，避免阻塞主界面进入。
  }
}

const OobeConfigBundle _emptyBundle = OobeConfigBundle(
  features: {},
  releases: [],
  onboarding: OobeOnboardingConfig(steps: []),
  previews: {},
  issues: [],
);

/// 全屏 OOBE / 新版本介绍容器；默认测试模式不落盘，[applyRealSettings] 为真时写入真实设置。
class OobeScreen extends StatefulWidget {
  const OobeScreen({
    super.key,
    required this.mode,
    required this.bundle,
    this.onClosed,
    this.applyRealSettings = false,
  });
  final OobeMode mode;
  final OobeConfigBundle bundle;
  final VoidCallback? onClosed;
  final bool applyRealSettings;
  @override
  State<OobeScreen> createState() => _OobeScreenState();
}

class _OobeScreenState extends State<OobeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final OobeTestSessionState _testState;
  final OobePreviewThemeState _theme = OobePreviewThemeState();
  final FocusNode _rootFocus = FocusNode(debugLabel: 'oobe-root');
  late final AnimationController _motion;
  OobeSession? _session;
  late final String _platform = currentOobePlatform();
  late int _generation = _testState.generation;
  bool _exiting = false;
  bool _appActive = true;
  int _lastPage = -1;
  bool _lastReminderSwitch = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.applyRealSettings) {
      _testState = OobeTestSessionState()
        ..enabled = true
        ..beginPreview(widget.mode);
    } else {
      _testState = OobeTestController.instance.session;
    }
    _generation = _testState.generation;
    _motion = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1,
    );

    _theme.addListener(_onThemeChange);
    _buildSession();
    final generation = _testState.generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_session!.isEmpty || _testState.generation != generation) {
        _exit();
        return;
      }
    });
    _testState.addListener(_onTestStateChange);
    // 真实名称和版本只读，用于欢迎页标识；失败时保持可用的回退值。
    OobeAppMetadata.load()
        .then((_) {
          if (mounted) setState(() {});
        })
        .catchError((_) {});
  }

  void _buildSession() {
    final workMode = _testState.values['work_mode'] == 'view' ? 'view' : 'full';
    final resolved = const OobeFlowResolver().resolveTest(
      mode: widget.mode,
      bundle: widget.bundle,
      platform: _platform,
      workMode: workMode,
      gateEnabled: FeatureGateService.instance.isEnabled,
    );
    _session?.revision.removeListener(_onSessionChange);
    _session?.dispose();
    final session = OobeSession(
      mode: widget.mode,
      resolution: resolved,
      platform: _platform,
      testState: _testState,
      themeState: _theme,
    );
    session.onExitRequested = _exit;
    _session = session;
    _lastPage = session.currentIndex;
    session.revision.addListener(_onSessionChange);
  }

  void _onThemeChange() {
    if (!mounted) return;
    _testState.themeOverrideActive =
        _theme.preset != null || _theme.mode != null;
    setState(() {});
  }

  void _onSessionChange() {
    if (!mounted || _exiting) return;
    if (!widget.applyRealSettings &&
        (_testState.generation != _generation ||
            !_testState.enabled ||
            !OobeTestController.instance.isEnabled)) {
      _exit();
      return;
    }
    _animatePageChange();
    if (mounted) setState(() {});
  }

  void _animatePageChange() {
    final session = _session;
    if (session == null) return;
    final index = session.currentIndex;
    if (index == _lastPage) return;
    _lastPage = index;
    if (oobeMotionEnabled(context) && _appActive) {
      _motion.forward(from: 0);
    } else {
      _motion.value = 1;
    }
  }

  void _onTestStateChange() {
    if (!mounted || _exiting) return;
    final controller = OobeTestController.instance;
    if (!widget.applyRealSettings &&
        (_testState.generation != _generation ||
            !_testState.enabled ||
            !controller.isEnabled)) {
      _exit();
      return;
    }
    final reminderOn = _testState.values['reminder_enabled'] == true;
    if (reminderOn && !_lastReminderSwitch) {
      _lastReminderSwitch = true;
      unawaited(
        NotificationService().requestAndroidPermission().catchError((_) => true),
      );
    } else if (!reminderOn) {
      _lastReminderSwitch = false;
    }
    final page = _session?.currentPage;
    if (page != null && page.id == 'work_mode') {
      final mode = _testState.values['work_mode'] == 'view' ? 'view' : 'full';
      _session!.applyWorkMode(mode, widget.bundle);
    }
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    setState(() => _appActive = active);
    if (!active) {
      _motion.stop(canceled: false);
    } else if (!_motion.isCompleted && oobeMotionEnabled(context)) {
      _motion.forward();
    }
  }

  @override
  void didChangeAccessibilityFeatures() {
    // 系统开启减弱动态效果时立即收敛到静态最终态。
    if (!mounted) return;
    if (oobeMotionEnabled(context)) {
    } else {
      _motion.value = 1;
    }
    setState(() {});
  }

  void _exit() {
    if (_exiting || !mounted) return;
    _exiting = true;
    Navigator.of(context).maybePop();
  }

  OobeSession? get _activeSession {
    final s = _session;
    if (s == null || s.isEmpty) return null;
    return s;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _testState.removeListener(_onTestStateChange);
    if (widget.applyRealSettings) {
      _testState.dispose();
    }
    _theme.removeListener(_onThemeChange);
    final session = _session;
    _session = null;
    session?.revision.removeListener(_onSessionChange);
    session?.dispose();
    _theme.dispose();

    _motion.dispose();
    _rootFocus.dispose();
    // 先释放界面，再清空临时状态；若总开关仍开着，仅“立即预览”自动复位。
    widget.onClosed?.call();
    super.dispose();
  }

  /// 预览使用局部主题，不调用 ThemeController.setPreset/setMode，不写任何真实偏好。
  Widget _withLocalTheme(Widget child) {
    final presetOverride = _theme.preset;
    final modeOverride = _theme.mode;
    if (presetOverride == null && modeOverride == null) return child;
    return Builder(
      builder: (context) {
        final dark = switch (modeOverride ?? ThemeController.instance.mode) {
          ThemeMode.dark => true,
          ThemeMode.light => false,
          ThemeMode.system =>
            MediaQuery.platformBrightnessOf(context) == Brightness.dark,
        };
        final data = AppTheme.themeFor(
          presetOverride ?? ThemeController.instance.preset,
          dark ? Brightness.dark : Brightness.light,
        );
        final animate = oobeMotionEnabled(context) && _appActive;
        return AnimatedTheme(
          data: data,
          duration: animate ? const Duration(milliseconds: 280) : Duration.zero,
          child: child,
        );
      },
    );
  }

  /// 确保当前页面可继续；需要确认的页面由内容区阻止越级前进。
  void _nextOrdinary() {
    final session = _activeSession;
    if (session == null || !session.canGoNext) return;
    final page = session.currentPage!;
    if (_businessBlocksForward(page)) return;
    session.next();
  }

  bool _businessBlocksForward(OobePage page) {
    final config = page.config;
    if (config.template != OobeTemplate.business) return false;
    if (page.id == 'privacy') return !_testState.mockPrivacyAccepted;
    if (page.id == 'login') return !_testState.mockLoggedIn && !page.allowSkip;
    return false;
  }

  KeyEventResult _onRootKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent)
      return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _exit();
      return KeyEventResult.handled;
    }
    final session = _activeSession;
    if (session == null) return KeyEventResult.ignored;
    final focused = FocusManager.instance.primaryFocus;
    final editing = focused?.context?.widget is EditableText;
    final atRoot = focused == _rootFocus;
    if (key == LogicalKeyboardKey.arrowLeft && !editing) {
      if (session.currentIndex > 0) session.previous();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight && !editing) {
      _nextOrdinary();
      return KeyEventResult.handled;
    }
    // Enter 在按钮或输入框上有焦点时交给控件自身；根焦点上触发主操作。
    if (key == LogicalKeyboardKey.enter && atRoot) {
      _activatePrimaryByKeyboard();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _activatePrimaryByKeyboard() {
    final session = _activeSession;
    if (session == null) return;
    final page = session.currentPage!;
    if (page.config.template == OobeTemplate.business) {
      if (page.id == 'privacy') {
        if (_testState.mockPrivacyAccepted) _nextOrdinary();
        return;
      }
      if (page.id == 'login') {
        if (_testState.mockLoggedIn)
          _nextOrdinary();
        else
          session.adapter.mockLogin();
        return;
      }
    }
    final button =
        page.config.primaryButton ??
        const OobeButton(label: '', action: OobeActionId.next);
    _runAction(button.action, page);
  }

  void _runAction(OobeActionId action, OobePage page) {
    final session = _activeSession;
    if (session == null) return;
    if (action == OobeActionId.openReleaseNotes) {
      session.execute(action);
      _showReleaseNotes(page.config.releaseNotes);
      return;
    }
    if (action == OobeActionId.addWidget) {
      session.execute(action);
      if (widget.applyRealSettings) {
        unawaited(_persistDesktopWidgetEnabled());
      }
      return;
    }
    if (action == OobeActionId.enableReminder) {
      if (widget.applyRealSettings) {
        unawaited(_enableReminderAndAdvance(session));
      } else {
        unawaited(
          NotificationService().requestAndroidPermission().catchError(
            (_) => true,
          ),
        );
        _testState.values['reminder_enabled'] = true;
        session.execute(action);
      }
      return;
    }
    if (widget.applyRealSettings &&
        action == OobeActionId.finish &&
        _testState.values['reminder_enabled'] == true) {
      final rawLead = _testState.values['lead_minutes'];
      final leadMinutes = rawLead is int ? rawLead : 20;
      SettingsStorage.updateSettings({
        'schedule_reminder_enabled': true,
        'schedule_reminder_lead_minutes': leadMinutes,
      });
    }
    session.execute(action);
  }

  Future<void> _persistDesktopWidgetEnabled() async {
    try {
      SettingsStorage.updateSettings({'desktop_widget_enabled': true});
      await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(true);
      await UnifiedScheduleService().refreshFromLocalStorage();
    } catch (_) {}
  }

  Future<void> _enableReminderAndAdvance(OobeSession session) async {
    var granted = true;
    try {
      granted = await NotificationService().requestAndroidPermission();
    } catch (_) {
      granted = true;
    }
    if (!mounted) return;
    if (!granted) {
      _testState.setValue('reminder_enabled', false);
      ToastHost().show('未获得通知权限，请在系统设置中开启');
      return;
    }
    final rawLead = _testState.values['lead_minutes'];
    final leadMinutes = rawLead is int ? rawLead : 20;
    try {
      SettingsStorage.updateSettings({
        'schedule_reminder_enabled': true,
        'schedule_reminder_lead_minutes': leadMinutes,
      });
      _testState.values['reminder_enabled'] = true;
      await UnifiedScheduleService().refreshFromLocalStorage();
    } catch (_) {}
    if (!mounted) return;
    session.execute(OobeActionId.enableReminder);
  }

  Future<void> _showReleaseNotes(String notes) async {
    if (!mounted || notes.trim().isEmpty) return;
    final strings = OobeStrings(widget.bundle);
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text(
            strings['releaseNotesTitle'],
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
          ),
          backgroundColor: scheme.surfaceContainerHigh,
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              child: Text(
                notes,
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.7,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(strings['closeLabel']),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _activeSession;
    if (session == null || session.currentPage == null || _exiting) {
      return _withLocalTheme(
        _Shell(
          onClose: _exit,
          child: _EmptyPreview(
            strings: OobeStrings(widget.bundle),
            onClose: _exit,
          ),
        ),
      );
    }
    final page = session.currentPage!;
    final strings = OobeStrings(widget.bundle);
    final compact = isCompactLayout(context);
    final motion = oobeMotionEnabled(context) && _appActive;
    final curved = _motion.drive(CurveTween(curve: Curves.easeOutCubic));
    Widget content = _buildContent(page, session, compact, strings);
    content = _MotionFade(motion: motion, progress: curved, child: content);
    final preview = _buildPreview(page, session, compact);
    Widget layout;
    if (compact) {
      layout = Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              key: ValueKey('oobe_scroll_${page.id}_${session.currentIndex}'),
              padding: EdgeInsets.fromLTRB(
                24,
                session.currentIndex == 0 ? 20 : 8,
                24,
                16,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (preview != null) ...[
                    if (session.currentIndex == 0) const SizedBox(height: 16),
                    preview,
                    SizedBox(height: session.currentIndex == 0 ? 24 : 16),
                  ],
                  content,
                ],
              ),
            ),
          ),
          _Footer(
            page: page,
            session: session,
            testState: _testState,
            applyRealSettings: widget.applyRealSettings,
            strings: strings,
            compact: true,
            onAction: (a) => _runAction(a, page),
            onPrivacy: _onPrivacyAction,
            onLogin: _onLoginAction,
          ),
        ],
      );
    } else {
      layout = Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1220),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(44, 8, 44, 28),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 11, child: _PreviewPane(child: preview)),
                const SizedBox(width: 48),
                Expanded(
                  flex: 8,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          key: ValueKey(
                            'oobe_scroll_${page.id}_${session.currentIndex}',
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: content,
                          ),
                        ),
                      ),
                      _Footer(
                        page: page,
                        session: session,
                        testState: _testState,
                        applyRealSettings: widget.applyRealSettings,
                        strings: strings,
                        compact: false,
                        onAction: (a) => _runAction(a, page),
                        onPrivacy: _onPrivacyAction,
                        onLogin: _onLoginAction,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final swipe = page.swipeEnabled && page.template != OobeTemplate.business;
    Widget body = Focus(
      focusNode: _rootFocus,
      autofocus: true,
      onKeyEvent: _onRootKey,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragEnd: swipe
            ? (details) {
                final velocity = details.primaryVelocity ?? 0;
                if (velocity < -260) {
                  _nextOrdinary();
                } else if (velocity > 260 && session.currentIndex > 0) {
                  session.previous();
                }
              }
            : null,
        child: layout,
      ),
    );
    return _withLocalTheme(
      _Shell(
        onClose: _exit,
        onPrevious: session.currentIndex > 0 ? session.previous : null,
        previousLabel: strings['previousLabel'],
        child: body,
      ),
    );
  }

  void _onPrivacyAction(OobeActionId action) {
    final session = _activeSession;
    if (session == null) return;
    if (action == OobeActionId.next) {
      if (_testState.mockPrivacyAccepted) session.execute(OobeActionId.next);
    } else if (action == OobeActionId.skip) {
      // 隐私页必须明确同意才能继续；左上关闭仅退出测试预览。
    }
  }

  void _onLoginAction(OobeActionId action) {
    final session = _activeSession;
    if (session == null) return;
    if (action == OobeActionId.next) {
      if (_testState.mockLoggedIn) {
        session.execute(OobeActionId.next);
      } else {
        session.adapter.mockLogin();
      }
    } else if (action == OobeActionId.skip) {
      session.execute(OobeActionId.next);
    }
  }

  Widget? _buildPreview(OobePage page, OobeSession session, bool compact) {
    if (page.template == OobeTemplate.business)
      return _BusinessArt(login: page.id == 'login');
    final spec = page.config.preview;
    if (spec.type == OobePreviewType.none) return null;
    final maxHeight = compact ? 300.0 : 470.0;
    return OobePreviewStage(
      key: ValueKey(page.id),
      spec: spec,
      active: _appActive,
      maxHeight: maxHeight,
    );
  }

  Widget _buildContent(
    OobePage page,
    OobeSession session,
    bool compact,
    OobeStrings strings,
  ) {
    final config = page.config;
    switch (config.template) {
      case OobeTemplate.welcome:
        return WelcomeTemplate(
          config: session.mode == OobeMode.release
              ? config.copyWith(heading: '新功能一览')
              : config,
          appName: OobeAppMetadata.appName,
          version: OobeAppMetadata.version,
        );
      case OobeTemplate.feature:
        return FeatureTemplate(config: config);
      case OobeTemplate.interactive:
        return InteractiveTemplate(
          config: config,
          adapter: session.adapter,
          themeState: _theme,
        );
      case OobeTemplate.summary:
        return SummaryTemplate(config: config);
      case OobeTemplate.business:
        return _BusinessContent(
          page: page,
          config: config,
          strings: strings,
          state: _testState,
          adapter: session.adapter,
          onPrivacyChanged: (v) {
            session.adapter.setMockPrivacyAccepted(v);
          },
        );
    }
  }
}

/// 独立预览/新版本介绍的外壳；仅在非首页时于左上角显示返回按钮。
class _Shell extends StatelessWidget {
  const _Shell({
    required this.child,
    required this.onClose,
    this.onPrevious,
    this.previousLabel = '上一步',
  });
  final Widget child;
  final VoidCallback onClose;
  final VoidCallback? onPrevious;
  final String previousLabel;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final windows = usesInWindowControls;
    final media = MediaQuery.paddingOf(context);
    final top = windows
        ? kWindowControlsReservedHeight + 8
        : math.max(media.top, 0.0) + 8;
    final reservedRight = windows ? kWindowControlsReservedWidth : 0.0;
    return Scaffold(
      backgroundColor: scheme.surface,
      resizeToAvoidBottomInset: true,
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  stops: const [0, .48, 1],
                  colors: [
                    Color.alphaBlend(
                      scheme.primary.withValues(
                        alpha: scheme.brightness == Brightness.dark
                            ? .085
                            : .055,
                      ),
                      scheme.surface,
                    ),
                    scheme.surface,
                    Color.alphaBlend(
                      scheme.primary.withValues(alpha: .025),
                      scheme.surface,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.only(
                top: top,
                right: reservedRight,
                left: media.left,
                bottom: media.bottom,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (onPrevious != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: IconButton(
                          key: const ValueKey('oobe_previous_action'),
                          tooltip: previousLabel,
                          onPressed: onPrevious,
                          icon: Icon(
                            Icons.arrow_back_rounded,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  Expanded(child: child),
                ],
              ),
            ),
          ),
          if (windows) ...[
            const WindowDragStrip(),
            const WindowControlsOverlay(),
          ],
        ],
      ),
    );
  }
}

class _PreviewPane extends StatelessWidget {
  const _PreviewPane({required this.child});
  final Widget? child;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tint = Color.alphaBlend(
      scheme.primary.withValues(
        alpha: scheme.brightness == Brightness.dark ? .075 : .05,
      ),
      scheme.surfaceContainerLow,
    );
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 20),
      padding: const EdgeInsets.all(36),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(36),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tint,
            Color.alphaBlend(
              scheme.surfaceContainerHigh.withValues(alpha: .45),
              tint,
            ),
          ],
        ),
      ),
      child: Center(child: child == null ? const SizedBox.shrink() : child),
    );
  }
}

class _MotionFade extends StatelessWidget {
  const _MotionFade({
    required this.child,
    required this.motion,
    required this.progress,
  });
  final Widget child;
  final bool motion;
  final Animation<double> progress;
  @override
  Widget build(BuildContext context) {
    if (!motion) return child;
    return FadeTransition(
      opacity: Tween<double>(begin: .0, end: 1).animate(progress),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, .018),
          end: Offset.zero,
        ).animate(progress),
        child: child,
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({
    required this.page,
    required this.session,
    required this.testState,
    required this.applyRealSettings,
    required this.strings,
    required this.compact,
    required this.onAction,
    required this.onPrivacy,
    required this.onLogin,
  });
  final OobePage page;
  final OobeSession session;
  final OobeTestSessionState testState;
  final bool applyRealSettings;
  final OobeStrings strings;
  final bool compact;
  final void Function(OobeActionId) onAction;
  final void Function(OobeActionId) onPrivacy;
  final void Function(OobeActionId) onLogin;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final config = page.config;
    final isBusiness = config.template == OobeTemplate.business;
    final state = testState;
    OobeButton? primary = config.primaryButton;
    OobeButton? secondary = config.secondaryButton;
    var enabled = true;
    var primaryLabel =
        primary?.label ?? (session.canGoNext ? strings['continueLabel'] : '');
    OobeActionId primaryAction = primary?.action ?? OobeActionId.next;
    if (isBusiness && page.id == 'privacy') {
      primaryLabel = strings['privacyAgreeLabel'];
      primaryAction = OobeActionId.next;
      enabled = state.mockPrivacyAccepted;
      secondary = null;
    } else if (isBusiness && page.id == 'login') {
      if (state.mockLoggedIn) {
        primaryLabel = strings['loginContinueLabel'];
        primaryAction = OobeActionId.next;
      } else {
        primaryLabel = strings['mockLoginLabel'];
        primaryAction = OobeActionId.next;
      }
      secondary = page.allowSkip
          ? OobeButton(
              label: strings['loginSkipLabel'],
              action: OobeActionId.skip,
            )
          : null;
    }
    if (primaryAction == OobeActionId.addWidget &&
        state.values['widget_added'] == true) {
      primaryLabel =
          applyRealSettings ? '已添加到桌面' : strings['widgetAddedLabel'];
      enabled = false;
    }
    if (primaryAction == OobeActionId.next &&
        !session.canGoNext &&
        config.primaryButton == null)
      enabled = false;
    if (secondary?.action == OobeActionId.openReleaseNotes &&
        config.releaseNotes.trim().isEmpty) {
      secondary = null;
    }
    void fire(OobeButton? button) {
      if (button == null) return;
      if (isBusiness && page.id == 'privacy')
        onPrivacy(button.action);
      else if (isBusiness && page.id == 'login')
        onLogin(button.action);
      else
        onAction(button.action);
    }

    if (config.template == OobeTemplate.welcome) {
      final tooltipLabel =
          primaryLabel.isNotEmpty ? primaryLabel : strings['continueLabel'];
      return Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 24 : 0,
          12,
          compact ? 24 : 0,
          compact ? 24 : 8,
        ),
        child: Center(
          child: Semantics(
            button: true,
            label: tooltipLabel,
            child: FilledButton(
              key: const ValueKey('oobe_primary_action'),
              onPressed: enabled && tooltipLabel.isNotEmpty
                  ? () => fire(
                      OobeButton(label: primaryLabel, action: primaryAction),
                    )
                  : null,
              style: FilledButton.styleFrom(
                shape: const CircleBorder(),
                fixedSize: const Size(56, 56),
                padding: EdgeInsets.zero,
                backgroundColor: scheme.primary,
                foregroundColor: scheme.onPrimary,
                disabledBackgroundColor: scheme.onSurface.withValues(alpha: .12),
                disabledForegroundColor: scheme.onSurface.withValues(alpha: .45),
              ),
              child: const Icon(Icons.arrow_forward_rounded, size: 24),
            ),
          ),
        ),
      );
    }

    final primaryWidget = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 46),
      child: FilledButton(
        key: const ValueKey('oobe_primary_action'),
        onPressed: enabled && primaryLabel.isNotEmpty
            ? () => fire(OobeButton(label: primaryLabel, action: primaryAction))
            : null,
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          disabledBackgroundColor: scheme.onSurface.withValues(alpha: .12),
          disabledForegroundColor: scheme.onSurface.withValues(alpha: .45),
          textStyle: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
          ),
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            primaryLabel,
            maxLines: 1,
            softWrap: false,
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
    final secondaryWidget = secondary == null
        ? null
        : ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 46),
            child: OutlinedButton(
              key: ValueKey('oobe_secondary_${secondary.action.name}'),
              onPressed: () => fire(secondary),
              style: OutlinedButton.styleFrom(
                foregroundColor: scheme.onSurface,
                side: BorderSide(color: scheme.outlineVariant),
                textStyle: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
                shape: const StadiumBorder(),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  secondary.label,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          );
    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 24, 18),
        child: secondaryWidget != null
            ? Row(
                children: [
                  Expanded(child: secondaryWidget),
                  const SizedBox(width: 12),
                  Expanded(child: primaryWidget),
                ],
              )
            : SizedBox(width: double.infinity, child: primaryWidget),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (secondaryWidget != null) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 112),
              child: secondaryWidget,
            ),
            const SizedBox(width: 12),
          ],
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 132, maxWidth: 250),
            child: primaryWidget,
          ),
        ],
      ),
    );
  }
}

class _BusinessArt extends StatelessWidget {
  const _BusinessArt({required this.login});
  final bool login;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 190,
      height: 190,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: scheme.primaryContainer.withValues(alpha: .55),
      ),
      child: Icon(
        login ? Icons.account_circle_rounded : Icons.verified_user_rounded,
        size: 88,
        color: scheme.onPrimaryContainer,
      ),
    );
  }
}

class _BusinessContent extends StatelessWidget {
  const _BusinessContent({
    required this.page,
    required this.config,
    required this.strings,
    required this.state,
    required this.adapter,
    required this.onPrivacyChanged,
  });
  final OobePage page;
  final OobeFeature config;
  final OobeStrings strings;
  final OobeTestSessionState state;
  final OobeMockBusinessAdapter adapter;
  final ValueChanged<bool> onPrivacyChanged;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (config.heading.isNotEmpty)
          Text(
            config.heading,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              height: 1.26,
              color: scheme.onSurface,
            ),
          ),
        if (config.subheading.isNotEmpty) ...[
          if (config.heading.isNotEmpty) const SizedBox(height: 8),
          Text(
            config.subheading,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              height: 1.45,
              color: scheme.onSurface.withValues(alpha: .82),
            ),
          ),
        ],
        if (config.body.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            config.body,
            style: TextStyle(
              fontSize: 14.5,
              height: 1.65,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    if (page.id == 'privacy') {
      final md = MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
        h1: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
          height: 1.5,
        ),
        p: TextStyle(
          fontSize: 13.5,
          height: 1.7,
          color: scheme.onSurfaceVariant,
        ),
        strong: TextStyle(fontWeight: FontWeight.w700, color: scheme.onSurface),
        listBullet: TextStyle(
          fontSize: 13.5,
          height: 1.7,
          color: scheme.onSurfaceVariant,
        ),
        blockSpacing: 8,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          heading,
          const SizedBox(height: 16),
          Container(
            constraints: const BoxConstraints(maxHeight: 240),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow.withValues(alpha: .8),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: .35),
              ),
            ),
            child: SingleChildScrollView(
              child: MarkdownBody(data: oobeTermsText, styleSheet: md),
            ),
          ),
          const SizedBox(height: 10),
          CheckboxListTile(
            key: const ValueKey('oobe_mock_privacy_checkbox'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: state.mockPrivacyAccepted,
            onChanged: (v) => onPrivacyChanged(v ?? false),
            title: Text(
              strings['privacyReadLabel'],
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: scheme.onSurface,
              ),
            ),
            activeColor: scheme.primary,
            checkColor: scheme.onPrimary,
            dense: true,
          ),
        ],
      );
    }
    // 登录页面固定虚构身份，仅模拟登录状态；不显示或接收任何密码。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        heading,
        const SizedBox(height: 18),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: .82),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: .35),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer.withValues(alpha: .65),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      state.mockLoggedIn
                          ? Icons.person_rounded
                          : Icons.person_outline_rounded,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          strings['mockAccountLabel'],
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          OobeMockBusinessAdapter.mockStudentName,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (state.mockLoggedIn)
                    Icon(
                      Icons.check_circle_rounded,
                      size: 20,
                      color: AppGlobals.good,
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _InfoLine(
                      label: strings['studentIdLabel'],
                      value: OobeMockBusinessAdapter.mockStudentId,
                      scheme: scheme,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _InfoLine(
                      label: strings['schoolLabel'],
                      value: OobeMockBusinessAdapter.mockSchool,
                      scheme: scheme,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (state.mockLoggedIn)
                Text(
                  strings['loginStatusLabel'],
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppGlobals.good,
                  ),
                ),
            ],
          ),
        ),
        if (config.template == OobeTemplate.interactive)
          const SizedBox(height: 12),
      ],
    );
  }
}

class _InfoLine extends StatelessWidget {
  const _InfoLine({
    required this.label,
    required this.value,
    required this.scheme,
  });
  final String label;
  final String value;
  final ColorScheme scheme;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        label,
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
      const SizedBox(height: 2),
      Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
      ),
    ],
  );
}

class _EmptyPreview extends StatelessWidget {
  const _EmptyPreview({required this.strings, required this.onClose});
  final OobeStrings strings;
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.widgets_outlined,
            size: 50,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(height: 16),
          Text(
            strings['emptyLabel'],
            style: TextStyle(fontSize: 16, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          TextButton(onPressed: onClose, child: Text(strings['closeLabel'])),
        ],
      ),
    );
  }
}
