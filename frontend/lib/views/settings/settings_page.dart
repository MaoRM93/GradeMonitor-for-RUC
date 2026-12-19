import '../../widgets/secondary_app_bar.dart';
import '../../backend/auth/login_manager.dart' show TeachingAuth, AuthState;
import '../../backend/service/schedule/schedule_coordinator.dart';
import '../../backend/service/schedule/schedule_widget_bridge.dart';
import '../../backend/service/schedule/unified_schedule_service.dart';
import '../../backend/storage/feature_gates_storage.dart';
import '../../backend/storage/app_prefs_storage.dart';
import '../../backend/storage/settings_storage.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../../core/network/api_client.dart';
import '../../core/service/notification_service.dart';
import '../../core/service/platform_info.dart';
import '../../core/theme/app_theme.dart';
import '../../core/service/tray_service.dart';
import '../../core/service/session_service.dart';
import '../../core/service/feature_gate_service.dart';
import '../../widgets/android_keep_alive_guide.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/expressive_switch.dart';
import '../../core/logger/app_logger.dart';
import '../../core/service/update_installer.dart';
import '../../core/service/update_service.dart';
import '../../core/service/update_verifier.dart';
import '../../providers/settings_provider.dart';
import '../../providers/unified_auth_provider.dart';
import '../../providers/monitor_provider.dart';
import '../../widgets/note_banner.dart';
import '../../widgets/toast_host.dart';
import '../../core/service/nav_signal.dart';
import '../../core/service/ui_prefs_service.dart';
import '../navigation/developer_login_dialog.dart';
import '../forwarders/notification_forwarders_page.dart';
import 'developer_options.dart';
import 'settings_banner_background.dart';
import '../oobe/oobe_screen.dart';
import '../oobe/testing/oobe_test_controller.dart';

/// 系统设置页面（所有开关即时生效）
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _log = AppLogger('settings_ui');

  // 表单控制器
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _hidePassword = true;
  bool _rememberMe = false;
  bool _isLoggingIn = false;

  /// 后端是否已保存密码（仅用于提示文案，前端不再持有明文）
  bool _hasSavedPassword = false;

  /// 账号状态由教务认证中心驱动。
  /// 已登录时账号区只展示学号与“退出登录”，不再展示密码输入框；
  /// 退出后回退成登录表单，供用户重新登录。
  bool _loggedIn = false;
  bool _isLoggingOut = false;

  // 登录入口与验证码（与欢迎向导一致）
  List<LoginMode> _loginModes = const [];
  String _loginMode = 'cas';
  bool _modeNeedsCaptcha = false;
  bool _captchaRequiredByServer = false;
  final _captchaCtrl = TextEditingController();
  String _captchaId = '';
  String _captchaImage = '';
  bool _captchaLoading = false;

  bool get _showCaptcha => _modeNeedsCaptcha || _captchaRequiredByServer;

  /// 工作模式：full（自动检查 + 推送 + 查看与管理）/ view（仅查看与管理）
  String _workMode = 'full';
  int _workModeSeq = 0;

  bool get _viewOnly => _workMode == 'view';

  // 监控设置
  bool _autoMonitor = false;
  bool _rankMonitor = false;
  double _intervalValue = 600;
  bool _safeMode = true;
  TimeOfDay _startTime = const TimeOfDay(hour: 8, minute: 0);
  TimeOfDay _endTime = const TimeOfDay(hour: 23, minute: 0);

  // 通知设置
  String _notifyMode = '详细';
  bool _scheduleReminderEnabled = true;
  int _scheduleReminderLeadMinutes = 20;
  bool _scheduleReminderCourseEnabled = true;
  bool _scheduleReminderLectureEnabled = true;
  bool _scheduleReminderActivityEnabled = true;
  bool _scheduleReminderCustomEnabled = true;
  bool _desktopWidgetEnabled = false;
  bool _autoStart = false;
  bool _showMenubarIcon = true;
  bool _hideUnknownCourses = true;
  bool _loaded = false;
  bool _checkingAuth = false;

  bool _classicOverview = false;
  bool _showVacationSemesters = false;
  bool _checkBetaUpdates = false;
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  final ValueNotifier<int> _subPageRev = ValueNotifier<int>(0);
  bool _canPopHome = true;

  @override
  void setState(VoidCallback fn) {
    if (_deferSetStateWhileLocked(fn)) return;
    super.setState(fn);
    _subPageRev.value++;
  }

  /// 框架在 persistentCallbacks 阶段（build / finalizeTree）不允许标记重建。
  ///
  /// 不能直接调用 super.setState：OOBE 预览关闭等回调会在组件卸载过程中
  /// 触发本页的监听器，此时框架已锁树，直接 setState 会抛
  /// “setState() or markNeedsBuild() called when widget tree was locked”。
  /// 统一推迟到本帧结束后再执行，既保留刷新语义，也不会打断卸载流程。
  bool _deferSetStateWhileLocked(VoidCallback fn) {
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      return false;
    }
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      super.setState(fn);
      _subPageRev.value++;
    });
    return true;
  }

  Future<void> _checkAuth() async {
    final expected = TeachingAuth.epoch;
    try {
      final response = await ref.read(apiClientProvider).getSessionStatus();
      if (!mounted || expected != TeachingAuth.epoch) return;
      if (response.statusCode == 200) _onAuth();
    } catch (_) {
      // 连接暂时中断时保留现有账号显示。
    } finally {
      if (mounted) {
        setState(() => _checkingAuth = false);
        if (!_loggedIn && _loginModes.isNotEmpty) _syncModeCaptcha();
      }
    }
  }

  bool _developerEnabled = false;

  // 检查更新状态
  _UpdateStatus _updateStatus = _UpdateStatus.idle;
  String _updateMessage = '';

  // 移动端五连击版本号解锁开发者选项
  int _mobileVersionTaps = 0;
  DateTime _lastMobileVersionTap = DateTime.now();

  void _onMobileVersionTap() {
    if (_developerEnabled) return;
    final now = DateTime.now();
    if (now.difference(_lastMobileVersionTap).inMilliseconds > 1000) {
      _mobileVersionTaps = 0;
    }
    _lastMobileVersionTap = now;
    _mobileVersionTaps++;
    if (_mobileVersionTaps >= 5) {
      _mobileVersionTaps = 0;
      showDialog<void>(
        context: context,
        builder: (_) => DeveloperLoginDialog(api: ApiClient()),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    TeachingAuth.state.addListener(_onAuth);
    developerOptionsEnabled.addListener(_onDeveloperEnabled);
    FeatureGateService.instance.states.addListener(_onFeatureGatesChanged);
    // 内部测试入口独立于真实功能开关；读取本地值，默认关闭。
    OobeTestController.instance.addListener(_onOobeTestChanged);
    OobeTestController.instance.load();
    Future.microtask(_loadSettings);
  }

  void _onFeatureGatesChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onOobeTestChanged() {
    if (mounted) setState(() {});
  }



  void _onDeveloperEnabled() {
    if (mounted)
      setState(() => _developerEnabled = developerOptionsEnabled.value);
  }

  void _onAuth() {
    if (!mounted || !_loaded || _isLoggingIn || _isLoggingOut) return;
    final status = TeachingAuth.state.value;
    final before = _loggedIn;
    setState(() {
      _loggedIn = switch (status) {
        AuthState.authenticated => true,
        AuthState.offline ||
        AuthState.serverMaintenance ||
        AuthState.refreshing => _loggedIn,
        _ => false,
      };
    });
    if (before && !_loggedIn) _syncModeCaptcha();
  }

  String get _authMessage => switch (TeachingAuth.state.value) {
    AuthState.refreshing => '正在验证教务会话…',
    AuthState.offline => '网络暂不可用，已保留登录信息',
    AuthState.serverMaintenance => '教务系统维护中，稍后自动重试',
    AuthState.credentialsInvalid => '请检查账号和密码后重新登录',
    AuthState.captchaRequired => '需要验证码，请完成登录后继续监控',
    AuthState.loginRequired => '教务会话已失效，请重新登录',
    _ => '',
  };

  Future<void> _loadSettings() async {
    await ref.read(settingsProvider.notifier).fetchSettings();
    if (!mounted) return;
    _classicOverview = AppPrefsStorage.readBool(
      AppPrefsStorage.classicOverview,
      fallback: false,
    );
    _showVacationSemesters = AppPrefsStorage.readBool(
      AppPrefsStorage.timetableShowVacationSemesters,
      fallback: false,
    );
    _checkBetaUpdates = AppPrefsStorage.readBool(
      AppPrefsStorage.updateCheckBetaUpdates,
      fallback: false,
    );
    final s = ref.read(settingsProvider);
    _usernameCtrl.text = s.username;
    // 后端不再回传密码（安全存储），输入框留空；
    // 已保存密码时用 hint 提示"留空则保持原密码"。
    _passwordCtrl.text = '';
    _hasSavedPassword = s.hasPassword;
    _rememberMe = s.rememberMe;
    _hidePassword = true;
    _loggedIn =
        s.username.isNotEmpty &&
        (s.hasPassword || TeachingAuth.state.value == AuthState.authenticated);
    _checkingAuth = s.username.isNotEmpty;
    _autoMonitor = s.autoMonitorEnabled;
    _rankMonitor = s.rankMonitorEnabled;
    _safeMode = s.randomIntervalEnabled;
    // 设置里可能存有超出滑块范围（600–3600）的值（如开发者选项写入的 60 秒），
    // Slider 要求 value 处于 [min, max]，加载时收敛到合法区间
    _intervalValue = s.intervalSeconds.toDouble().clamp(600.0, 3600.0);
    final start = _parseTime(s.startTime);
    final end = _parseTime(s.endTime);
    _startTime = start;
    _endTime = end;
    _notifyMode = s.notifyMode;
    final rawSettings = SettingsStorage.loadSettings();
    _scheduleReminderEnabled = rawSettings['schedule_reminder_enabled'] != false;
    final rawLead = rawSettings['schedule_reminder_lead_minutes'];
    _scheduleReminderLeadMinutes =
        (rawLead is int ? rawLead : int.tryParse('$rawLead') ?? 20)
            .clamp(0, 1440);
    _scheduleReminderCourseEnabled =
        rawSettings['schedule_reminder_course_enabled'] != false;
    _scheduleReminderLectureEnabled =
        rawSettings['schedule_reminder_lecture_enabled'] != false;
    _scheduleReminderActivityEnabled =
        rawSettings['schedule_reminder_activity_enabled'] != false;
    _scheduleReminderCustomEnabled =
        rawSettings['schedule_reminder_custom_enabled'] != false;
    _desktopWidgetEnabled = rawSettings['desktop_widget_enabled'] == true;
    _autoStart = s.autoStart;
    _showMenubarIcon = s.showMenubarIcon;
    _hideUnknownCourses = s.hideUnknownCourses;
    _loginMode = s.loginMode;
    _workMode = s.workMode;
    _loaded = true;
    setState(() {});

    // 开发者状态可能触发钥匙串或 GitHub 身份复核，不能阻塞账号/监控设置的
    // 首帧，否则已经登录的用户会短暂看到“未登录”表单。
    unawaited(_restoreDeveloperVisibility());
    if (UpdateService().currentVersion.isEmpty) {
      unawaited(
        UpdateService().ensureCurrentVersion().then((v) {
          if (mounted && v.isNotEmpty) setState(() {});
        }),
      );
    }

    // 登录入口列表与验证码：失败不阻塞设置页
    if (_checkingAuth) unawaited(_checkAuth());
    _loadLoginModes();

    if (!s.showMenubarIcon) {
      await TrayService().destroy();
    }
  }

  Future<void> _restoreDeveloperVisibility() async {
    // 开发者分区一旦打开就常驻：只有点“关闭开发者选项”才会收起。
    // 这里绝不能请求后端 developer/status：它会读取钥匙串中的开发者凭据，
    // 导致普通启动也弹出 macOS 授权框。显示与敏感操作鉴权是两件事；后者
    // 仅在真正执行通知/下发等操作时才由后端进行。
    await UiPrefsService.ensureLoaded();
    _developerEnabled = UiPrefsService.readBoolPref(
      UiPrefsService.prefDevPanelPinned,
    );
    developerOptionsEnabled.value = _developerEnabled;
    if (mounted) setState(() {});
  }

  Widget _modeChip(String label, ThemeMode mode, ThemeController controller) {
    final selected = controller.mode == mode;
    final scheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      side: BorderSide.none,
      backgroundColor: scheme.surfaceContainer,
      selectedColor: scheme.secondaryContainer,
      labelStyle: TextStyle(
        color: selected ? scheme.primary : scheme.onSurface,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
      onSelected: (_) => controller.setMode(mode),
    );
  }

  TimeOfDay _parseTime(String t) {
    final parts = t.split(':');
    final h = int.tryParse(parts[0]) ?? 8;
    final m = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    return TimeOfDay(hour: h, minute: m);
  }

  String _formatTime(TimeOfDay t) {
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  /// 即时保存单个/多个设置字段
  Future<void> _saveSettings(Map<String, dynamic> changes) async {
    if (!_loaded) return;
    try {
      await ref.read(apiClientProvider).updateSettings(changes);
      // 同步本地 provider 状态
      final notifier = ref.read(settingsProvider.notifier);
      final current = ref.read(settingsProvider);
      final merged = AppSettings(
        username: current.username,
        // 密码不再进入设置对象（后端安全存储持有），保持 hasPassword 标记
        password: '',
        hasPassword: current.hasPassword,
        rememberMe: current.rememberMe,
        notifyMode: (changes['notify_mode'] as String?) ?? current.notifyMode,
        startTime: (changes['start_time'] as String?) ?? current.startTime,
        endTime: (changes['end_time'] as String?) ?? current.endTime,
        intervalSeconds:
            (changes['interval_seconds'] as int?) ?? current.intervalSeconds,
        autoStart: (changes['auto_start'] as bool?) ?? current.autoStart,
        autoMonitorEnabled:
            (changes['auto_monitor_enabled'] as bool?) ??
            current.autoMonitorEnabled,
        rankMonitorEnabled:
            (changes['rank_monitor_enabled'] as bool?) ??
            current.rankMonitorEnabled,
        showMenubarIcon:
            (changes['show_menubar_icon'] as bool?) ?? current.showMenubarIcon,
        hideUnknownCourses:
            (changes['hide_unknown_courses'] as bool?) ??
            current.hideUnknownCourses,
        randomIntervalEnabled:
            (changes['random_interval_enabled'] as bool?) ??
            current.randomIntervalEnabled,
        welcomeCompleted: current.welcomeCompleted,
        showWelcomeAlways: current.showWelcomeAlways,
        workMode: (changes['work_mode'] as String?) ?? current.workMode,
      );
      await notifier.saveSettings(merged);
    } catch (_) {}
  }

  /// 切换工作模式。切到“仅查看与管理”时同时停掉两路监控，
  /// 避免界面已经隐藏了开关、后台却还在自动查询。
  /// 使用递增序号串行保护并合并单次写入，防止反复快速切换时旧请求回写覆盖。
  Future<void> _onWorkModeChanged(String mode) async {
    if (mode == _workMode) return;
    final seq = ++_workModeSeq;
    setState(() {
      _workMode = mode;
      if (mode == 'view') {
        _autoMonitor = false;
        _rankMonitor = false;
      }
    });
    if (mode == 'view') {
      await _saveSettings({
        'work_mode': mode,
        'auto_monitor_enabled': false,
        'rank_monitor_enabled': false,
      });
      if (!mounted || seq != _workModeSeq) return;
      await ref.read(monitorProvider.notifier).stopMonitor();
    } else {
      await _saveSettings({'work_mode': mode});
      if (!mounted || seq != _workModeSeq) return;
      _syncMonitor();
    }
    await _reconcileScheduleReminders();
  }

  // ── 账号区 ──

  /// 未登录（刚退出登录、或凭据缺失）：显示登录表单
  Widget _buildLoginForm(ColorScheme colorScheme) {
    return Column(
      children: [
        // 登录入口选择（教务系统 / CAS / 传统）
        if (_loginModes.isNotEmpty)
          Row(
            children: [
              Text(
                '登录入口',
                style: TextStyle(
                  fontSize: 13,
                  color: colorScheme.onSurface.withValues(alpha: .6),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<String>(
                  value: _loginMode,
                  isExpanded: true,
                  dropdownColor: AppShape.overlayFill(colorScheme),
                  elevation: 8,
                  borderRadius: AppShape.inner,
                  underline: const SizedBox(),
                  items: _loginModes
                      .map(
                        (m) => DropdownMenuItem(
                          value: m.id,
                          child: Text(
                            m.needsCaptcha ? '${m.name}（需验证码）' : m.name,
                            style: const TextStyle(fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: _onLoginModeChanged,
                ),
              ),
            ],
          ),
        if (_loginModes.isNotEmpty) const SizedBox(height: 8),
        TextField(
          controller: _usernameCtrl,
          decoration: const InputDecoration(
            labelText: '学号',
            hintText: '输入教务系统学号',
            prefixIcon: Icon(Icons.badge_rounded, size: 20),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _passwordCtrl,
          obscureText: _hidePassword,
          style: _hidePassword ? const TextStyle(letterSpacing: -1.2) : null,
          keyboardType: TextInputType.visiblePassword,
          enableSuggestions: false,
          autocorrect: false,
          enableIMEPersonalizedLearning: false,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[\x00-\x7F]')),
          ],
          decoration: InputDecoration(
            labelText: '密码',
            hintText: _hasSavedPassword
                ? '已保存密码（留空则保持不变）'
                : '输入教务系统密码（仅英文/数字/符号）',
            labelStyle: const TextStyle(letterSpacing: 0),
            floatingLabelStyle: const TextStyle(letterSpacing: 0),
            hintStyle: const TextStyle(letterSpacing: 0),
            prefixIcon: const Icon(Icons.key_rounded, size: 20),
            suffixIcon: IconButton(
              icon: Icon(
                _hidePassword
                    ? Icons.visibility_off_rounded
                    : Icons.visibility_rounded,
                size: 20,
              ),
              onPressed: () => setState(() => _hidePassword = !_hidePassword),
            ),
          ),
        ),
        if (_showCaptcha) ...[
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _captchaCtrl,
                  keyboardType: TextInputType.visiblePassword,
                  enableSuggestions: false,
                  autocorrect: false,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
                  ],
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    labelText: '验证码',
                    hintText: '请输入验证码',
                    counterText: '',
                    prefixIcon: Icon(Icons.verified_rounded, size: 20),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              InkWell(
                borderRadius: AppShape.inner,
                onTap: _captchaLoading ? null : _refreshCaptcha,
                child: Container(
                  width: 116,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: AppShape.inner,
                    color: Colors.white,
                  ),
                  child: _captchaLoading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : _captchaImage.isEmpty
                      ? Text(
                          '点击获取',
                          style: TextStyle(
                            fontSize: 12,
                            color: colorScheme.onSurface.withValues(alpha: .55),
                          ),
                        )
                      : Image.memory(
                          base64Decode(
                            _captchaImage.contains(',')
                                ? _captchaImage.split(',').last
                                : _captchaImage,
                          ),
                          width: 108,
                          height: 42,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                        ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '看不清？点击图片刷新验证码',
              style: TextStyle(
                fontSize: 11.5,
                color: colorScheme.onSurface.withValues(alpha: .5),
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Checkbox(
              value: _rememberMe,
              onChanged: (v) => setState(() => _rememberMe = v ?? false),
            ),
            GestureDetector(
              onTap: () => setState(() => _rememberMe = !_rememberMe),
              child: Text(
                '记住密码',
                style: TextStyle(
                  fontSize: 13,
                  color: colorScheme.onSurface.withValues(alpha: .6),
                ),
              ),
            ),
            const Spacer(),
            FilledButton.icon(
              onPressed: _isLoggingIn ? null : _testLogin,
              icon: _isLoggingIn
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.login_rounded, size: 18),
              label: Text(
                _isLoggingIn ? '验证中...' : (_rememberMe ? '登录并保存' : '登录'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 退出登录：后端停监控 + 清除凭据 + 重置欢迎标记，前端切回欢迎向导
  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text(
          '将停止成绩监控并清除已保存的学号与密码。\n'
          '已缓存的成绩和排名会保留，不会删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isLoggingOut = true);
    try {
      await ref.read(apiClientProvider).logout();
      _log.info('已退出登录');

      // 同步前端状态：清空学号与密码标记，避免界面仍显示旧学号
      _usernameCtrl.text = '';
      _passwordCtrl.text = '';
      _hasSavedPassword = false;
      _rememberMe = false;
      final notifier = ref.read(settingsProvider.notifier);
      final current = ref.read(settingsProvider);
      await notifier.saveSettings(
        current.copyWith(
          username: '',
          password: '',
          hasPassword: false,
          rememberMe: false,
          welcomeCompleted: false,
        ),
      );
      // 停掉本地监控状态显示
      await ref.read(monitorProvider.notifier).fetchStatus();

      if (mounted) {
        setState(() => _loggedIn = false);
        ToastHost().show('已退出登录');
      }
      // 通知导航层切回欢迎向导，让用户重新登录
      SessionService.notifyLogout();
    } catch (e) {
      _log.error('退出登录失败', e);
      if (mounted) ToastHost().show('退出登录失败：$e');
    } finally {
      if (mounted) setState(() => _isLoggingOut = false);
    }
  }

  /// 切换监控启停，同步后台服务
  Future<void> _syncMonitor() async {
    try {
      if (_autoMonitor || _rankMonitor) {
        await ref.read(monitorProvider.notifier).startMonitor();
      } else {
        await ref.read(monitorProvider.notifier).stopMonitor();
      }
    } catch (_) {}
  }

  // ── 各个控件的即时保存回调 ──

  void _onAutoMonitorChanged(bool v) {
    _autoMonitor = v;
    setState(() {});
    _saveSettings({'auto_monitor_enabled': v});
    _syncMonitor();
  }

  void _onRankMonitorChanged(bool v) {
    _rankMonitor = v;
    setState(() {});
    _saveSettings({'rank_monitor_enabled': v});
    _syncMonitor();
  }

  void _onIntervalChanged(double v) {
    _intervalValue = v;
    setState(() {});
  }

  void _onIntervalChangeEnd(double v) {
    _saveSettings({'interval_seconds': v.toInt()});
  }

  void _onSafeModeChanged(bool v) {
    _safeMode = v;
    setState(() {});
    _saveSettings({'random_interval_enabled': v});
  }

  Future<void> _onStartTimeChanged(TimeOfDay t) async {
    _startTime = t;
    setState(() {});
    _saveSettings({'start_time': _formatTime(t)});
  }

  Future<void> _onEndTimeChanged(TimeOfDay t) async {
    _endTime = t;
    setState(() {});
    _saveSettings({'end_time': _formatTime(t)});
  }

  void _onNotifyModeChanged(String mode) {
    _notifyMode = mode;
    setState(() {});
    _saveSettings({'notify_mode': mode});
    SettingsStorage.updateSettings({'notify_mode': mode});
  }

  Future<void> _reconcileScheduleReminders() async {
    try {
      await ScheduleCoordinator.instance.syncAll();
    } catch (e) {
      _log.warning('重排日程提醒失败: ${e.runtimeType}');
      if (mounted) ToastHost().show('日程提醒同步失败，请稍后重试');
    }
  }

  Future<void> _onScheduleReminderEnabledChanged(bool v) async {
    _scheduleReminderEnabled = v;
    setState(() {});
    SettingsStorage.updateSettings({'schedule_reminder_enabled': v});
    if (v && Platform.isAndroid) {
      final granted = await NotificationService().requestAndroidPermission();
      if (!granted && mounted) {
        ToastHost().show('系统通知权限未开启，本地提醒可能无法弹出');
      }
    }
    await _reconcileScheduleReminders();
  }

  Future<void> _onScheduleReminderSubSwitchChanged(String key, bool v) async {
    switch (key) {
      case 'schedule_reminder_course_enabled':
        _scheduleReminderCourseEnabled = v;
      case 'schedule_reminder_lecture_enabled':
        _scheduleReminderLectureEnabled = v;
      case 'schedule_reminder_activity_enabled':
        _scheduleReminderActivityEnabled = v;
      case 'schedule_reminder_custom_enabled':
        _scheduleReminderCustomEnabled = v;
    }
    setState(() {});
    SettingsStorage.updateSettings({key: v});
    await _reconcileScheduleReminders();
  }

  String _formatLeadMinutes(int minutes) =>
      minutes == 0 ? '开始时' : '$minutes分钟';

  Future<void> _pickScheduleReminderLeadMinutes() async {
    const presets = <int>[0, 5, 10, 15, 20, 30, 45, 60];
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('提前时间'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final minutes in presets)
                  RadioListTile<int>(
                    value: minutes,
                    groupValue: presets.contains(_scheduleReminderLeadMinutes)
                        ? _scheduleReminderLeadMinutes
                        : null,
                    title: Text(_formatLeadMinutes(minutes)),
                    onChanged: (value) => Navigator.of(ctx).pop(value),
                  ),
                ListTile(
                  title: const Text('自定义'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(ctx).pop(-1),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
    if (selected == null || !mounted) return;
    int? finalMinutes = selected;
    if (selected == -1) {
      finalMinutes = await _promptCustomLeadMinutes();
    }
    if (finalMinutes == null || !mounted) return;
    _scheduleReminderLeadMinutes = finalMinutes;
    setState(() {});
    SettingsStorage.updateSettings({
      'schedule_reminder_lead_minutes': finalMinutes,
    });
    await _reconcileScheduleReminders();
  }

  Future<int?> _promptCustomLeadMinutes() async {
    final ctrl = TextEditingController(
      text: _scheduleReminderLeadMinutes.toString(),
    );
    String? errorText;
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('自定义提前时间'),
              content: TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: '提前分钟数（0 到 1440）',
                  suffixText: '分钟',
                  errorText: errorText,
                ),
                onChanged: (_) {
                  if (errorText != null) {
                    setDialogState(() => errorText = null);
                  }
                },
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final raw = ctrl.text.trim();
                    if (raw.isEmpty || raw.contains('.')) {
                      setDialogState(() => errorText = '请输入 0 到 1440 之间的整数');
                      return;
                    }
                    final parsed = int.tryParse(raw);
                    if (parsed == null || parsed < 0 || parsed > 1440) {
                      setDialogState(() => errorText = '请输入 0 到 1440 之间的整数');
                      return;
                    }
                    Navigator.of(ctx).pop(parsed);
                  },
                  child: const Text('确定'),
                ),
              ],
            );
          },
        );
      },
    );
    ctrl.dispose();
    return result;
  }

  Future<void> _onDesktopWidgetChanged(bool v) async {
    _desktopWidgetEnabled = v;
    setState(() {});
    SettingsStorage.updateSettings({'desktop_widget_enabled': v});
    await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(v);
    if (v) {
      await UnifiedScheduleService().refreshFromLocalStorage();
    }
  }

  void _onAutoStartChanged(bool v) {
    _autoStart = v;
    setState(() {});
    _saveSettings({'auto_start': v});
  }

  void _onMenubarIconChanged(bool v) {
    _showMenubarIcon = v;
    setState(() {});
    _saveSettings({'show_menubar_icon': v});
    if (v) {
      TrayService().init();
    } else {
      TrayService().destroy();
    }
  }

  void _onClassicOverviewChanged(bool value) {
    AppPrefsStorage.write(AppPrefsStorage.classicOverview, value);
    setState(() => _classicOverview = value);
  }

  void _onShowVacationSemestersChanged(bool value) {
    AppPrefsStorage.write(AppPrefsStorage.timetableShowVacationSemesters, value);
    setState(() => _showVacationSemesters = value);
  }

  void _onCheckBetaUpdatesChanged(bool value) {
    AppPrefsStorage.write(AppPrefsStorage.updateCheckBetaUpdates, value);
    setState(() => _checkBetaUpdates = value);
  }

  String _shortLoginModeLabel(String mode) => switch (mode) {
    'cas' => 'CAS',
    'jw' => '教务',
    'vruc' => '传统',
    _ => mode.toUpperCase(),
  };

  String _fullLoginModeLabel(String mode) => switch (mode) {
    'cas' => 'CAS 统一身份验证',
    'jw' => '教务系统',
    'vruc' => '传统登录',
    _ => mode,
  };

  void _onHideUnknownChanged(bool v) {
    _hideUnknownCourses = v;
    setState(() {});
    _saveSettings({'hide_unknown_courses': v});
  }

  /// 加载登录入口列表，并按当前入口决定是否预取验证码
  Future<void> _loadLoginModes() async {
    final modes = await ref.read(settingsProvider.notifier).fetchLoginModes();
    if (!mounted) return;
    var selected = _loginMode;
    if (modes.isNotEmpty && !modes.any((m) => m.id == selected)) {
      selected = modes
          .firstWhere((m) => m.recommended, orElse: () => modes.first)
          .id;
    }
    setState(() {
      _loginModes = modes;
      _loginMode = selected;
      _syncModeCaptcha();
    });
  }

  /// 入口变化后同步验证码状态
  void _syncModeCaptcha() {
    final hit = _loginModes.where((m) => m.id == _loginMode);
    _modeNeedsCaptcha = hit.isNotEmpty && hit.first.needsCaptcha;
    if (_showCaptcha && !_loggedIn) {
      _refreshCaptcha();
    } else {
      _captchaId = '';
      _captchaImage = '';
      _captchaCtrl.clear();
    }
  }

  void _onLoginModeChanged(String? id) {
    if (id == null || id == _loginMode) return;
    setState(() {
      _loginMode = id;
      _captchaRequiredByServer = false;
      _syncModeCaptcha();
    });
  }

  /// 拉取新验证码
  Future<void> _refreshCaptcha() async {
    if (_checkingAuth || _captchaLoading || _loggedIn) return;
    final requestedMode = _loginMode;
    setState(() => _captchaLoading = true);
    final result = await ref
        .read(settingsProvider.notifier)
        .fetchLoginCaptcha(_loginMode);
    if (!mounted) return;
    if (requestedMode != _loginMode || _loggedIn) {
      setState(() => _captchaLoading = false);
      if (!_loggedIn && _showCaptcha) _refreshCaptcha();
      return;
    }
    setState(() {
      _captchaLoading = false;
      if (result != null) {
        _captchaId = result.$1;
        _captchaImage = result.$2;
        _captchaCtrl.clear();
      } else {
        _captchaId = '';
        _captchaImage = '';
      }
    });
  }

  Future<void> _testLogin() async {
    setState(() {
      _isLoggingIn = true;
    });
    final result = await ref
        .read(settingsProvider.notifier)
        .login(
          _usernameCtrl.text.trim(),
          _passwordCtrl.text,
          mode: _loginMode,
          captcha: _captchaCtrl.text.trim(),
          captchaId: _captchaId,
          rememberMe: _rememberMe,
        );
    // 后端要求验证码（教务系统风控）：补出输入框并取码
    if (!result.success && result.captchaRequired && !_showCaptcha) {
      if (mounted) {
        setState(() {
          _captchaRequiredByServer = true;
          _syncModeCaptcha();
        });
      }
    } else if (!result.success && _showCaptcha) {
      _refreshCaptcha();
    }
    if (!mounted) return;
    if (result.success) {
      final notifier = ref.read(settingsProvider.notifier);
      final current = ref.read(settingsProvider);
      final updated = current.copyWith(
        username: _usernameCtrl.text.trim(),
        // 密码已由 login() 直接写入后端安全存储；此处不再回传，
        // 避免设置对象（密码为空）覆盖掉刚保存的凭据。
        hasPassword: _rememberMe,
        rememberMe: _rememberMe,
        loginMode: _loginMode,
        autoMonitorEnabled: _autoMonitor,
        rankMonitorEnabled: _rankMonitor,
        intervalSeconds: _intervalValue.toInt(),
        startTime: _formatTime(_startTime),
        endTime: _formatTime(_endTime),
        notifyMode: _notifyMode,
        autoStart: _autoStart,
        showMenubarIcon: _showMenubarIcon,
        hideUnknownCourses: _hideUnknownCourses,
      );
      await notifier.saveSettings(updated);
      if (!mounted) return;
      // 登录成功后账号区切换成“学号 + 退出登录”，并清空密码输入框
      _passwordCtrl.text = '';
      _hasSavedPassword = _rememberMe;
    }

    if (mounted) {
      ToastHost().show(result.message);
    }

    setState(() {
      _isLoggingIn = false;
      if (result.success) _loggedIn = true;
    });
  }

  // ── 检查更新 ──

  String get _versionDisplay {
    final v = UpdateService().currentVersion;
    return v.isEmpty ? '…' : v;
  }

  Future<void> _checkUpdate() async {
    // 程序已被禁用时直接 return
    if (UpdateService.disabled.value) return;

    setState(() {
      _updateStatus = _UpdateStatus.checking;
      _updateMessage = '检查中…';
    });

    final result = await UpdateService().checkForUpdate();
    if (!mounted) return;

    setState(() {
      if (!result.ok) {
        _updateStatus = _UpdateStatus.failed;
        _updateMessage = '检查失败：${result.error}';
      } else if (result.hasUpdate) {
        _updateStatus = _UpdateStatus.hasUpdate;
        _updateMessage = '检测到版本更新：${result.latestVersion}';
      } else {
        _updateStatus = _UpdateStatus.upToDate;
        _updateMessage = '当前已是最新版本。';
      }
    });

    if (result.ok && mounted) {
      if (result.hasUpdate) {
        _showUpdateDialog(result);
      } else {
        _showUpToDateDialog(result);
      }
    }
  }

  void _showUpdateDialog(UpdateCheckResult result) {
    showDialog<void>(
      context: context,
      builder: (_) => _UpdateInfoDialog(result: result),
    );
  }

  void _showUpToDateDialog(UpdateCheckResult result) {
    showDialog<void>(
      context: context,
      builder: (_) =>
          _UpToDateDialog(result: result, currentVersion: _versionDisplay),
    );
  }

  @override
  void dispose() {
    TeachingAuth.state.removeListener(_onAuth);
    developerOptionsEnabled.removeListener(_onDeveloperEnabled);
    FeatureGateService.instance.states.removeListener(_onFeatureGatesChanged);
    OobeTestController.instance.removeListener(_onOobeTestChanged);
    _subPageRev.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _captchaCtrl.dispose();
    super.dispose();
  }

  // ── 时间选择器 ──

  Future<void> _pickStartTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _startTime,
      helpText: '选择开始时间',
      builder: (ctx, child) => Localizations.override(
        context: ctx,
        delegates: const [_ZhMaterialLocalizationsDelegate()],
        child: child,
      ),
    );
    if (picked != null) await _onStartTimeChanged(picked);
  }

  Future<void> _pickEndTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _endTime,
      helpText: '选择结束时间',
      builder: (ctx, child) => Localizations.override(
        context: ctx,
        delegates: const [_ZhMaterialLocalizationsDelegate()],
        child: child,
      ),
    );
    if (picked != null) await _onEndTimeChanged(picked);
  }

  void _syncCanPopHome() {
    final canPop = !(_navKey.currentState?.canPop() ?? false);
    if (canPop != _canPopHome && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _canPopHome = !(_navKey.currentState?.canPop() ?? false));
      });
    }
  }

  void _openSubPage({
    required String title,
    required Widget Function(BuildContext context) builder,
  }) {
    _navKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (ctx) => _SettingsSubPageScaffold(
          title: title,
          revision: _subPageRev,
          contentBuilder: builder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _canPopHome,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _navKey.currentState?.maybePop();
      },
      child: HeroControllerScope.none(
        child: Navigator(
          key: _navKey,
          observers: [_SettingsNavObserver(_syncCanPopHome)],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: _buildSettingsHome,
          ),
        ),
      ),
    );
  }

  Widget _buildAboutHeroBanner(BuildContext context, bool compact) {
    final canCheck = featureEnabled(FeatureGateService.flag1060CheckUpdate);
    final colorScheme = Theme.of(context).colorScheme;

    return ClipRRect(
      key: const ValueKey('settings_about_banner'),
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        width: double.infinity,
        height: compact ? 236 : 216,
        child: Material(
          color: colorScheme.surface,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const Positioned.fill(child: SettingsBannerBackground()),
              Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 52),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SvgPicture.asset(
                        'assets/grade_monitor_logo.svg',
                        width: compact ? 188 : 220,
                        height: compact ? 28 : 34,
                        fit: BoxFit.contain,
                        colorFilter: ColorFilter.mode(
                          colorScheme.onSurface,
                          BlendMode.srcIn,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _versionDisplay,
                        key: const ValueKey('settings_about_version'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.4,
                          color: colorScheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (canCheck)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Center(
                    child: FilledButton(
                      key: const ValueKey('settings_about_check_update_btn'),
                      onPressed: _updateStatus == _UpdateStatus.checking
                          ? null
                          : _checkUpdate,
                      style: FilledButton.styleFrom(
                        backgroundColor: colorScheme.primary,
                        foregroundColor: colorScheme.onPrimary,
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 26,
                          vertical: 8,
                        ),
                        minimumSize: const Size(148, 40),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        _updateStatus == _UpdateStatus.checking
                            ? '检查中…'
                            : '检查更新',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsHome(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final compact = isCompactLayout(context);
    final hPad = compact ? 16.0 : 28.0;

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(hPad, compact ? 30 : 44, hPad, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '设置',
                style: TextStyle(
                  fontSize: compact ? 26 : 28,
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 18),

              // ---- ① 顶部版本与检查更新横幅 ----
              _buildAboutHeroBanner(context, compact),
              const SizedBox(height: 18),

              if (_authMessage.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(_authMessage),
                ),

              // ---- ② Android 17 分组入口 ----
              _SegmentedSettingsGroup(
                children: [
                  _SettingsCategoryTile(
                    key: const ValueKey('settings_category_account'),
                    icon: Icons.person_rounded,
                    iconBg: colorScheme.primaryContainer,
                    iconFg: colorScheme.onPrimaryContainer,
                    title: '账号与登录',
                    subtitle: '学号、登录方式、退出登录',
                    onTap: () => _openSubPage(
                      title: '账号与登录',
                      builder: _buildAccountSubPage,
                    ),
                  ),
                  _SettingsCategoryTile(
                    key: const ValueKey('settings_category_monitor'),
                    icon: Icons.search_rounded,
                    iconBg: colorScheme.secondaryContainer,
                    iconFg: colorScheme.onSecondaryContainer,
                    title: '自动检测',
                    subtitle: '监控内容、监控时间、轮询间隔',
                    onTap: () => _openSubPage(
                      title: '自动检测',
                      builder: _buildAutoDetectSubPage,
                    ),
                  ),
                  _SettingsCategoryTile(
                    key: const ValueKey('settings_category_display'),
                    icon: Icons.palette_rounded,
                    iconBg: colorScheme.tertiaryContainer,
                    iconFg: colorScheme.onTertiaryContainer,
                    title: '显示设置',
                    subtitle: '主题色、深色模式',
                    onTap: () => _openSubPage(
                      title: '显示设置',
                      builder: _buildDisplaySubPage,
                    ),
                  ),
                  _SettingsCategoryTile(
                    key: const ValueKey('settings_category_notifications'),
                    icon: Icons.notifications_rounded,
                    iconBg: colorScheme.secondaryContainer,
                    iconFg: colorScheme.onSecondaryContainer,
                    title: '通知',
                    subtitle: '日程提醒、提前时间、成绩通知',
                    onTap: () => _openSubPage(
                      title: '通知',
                      builder: _buildNotificationsSubPage,
                    ),
                  ),
                  _SettingsCategoryTile(
                    key: const ValueKey('settings_category_general'),
                    icon: Icons.tune_rounded,
                    iconBg: dark
                        ? const Color(0xFF19443D)
                        : const Color(0xFFD7F0EB),
                    iconFg: dark
                        ? const Color(0xFF9EE0D5)
                        : const Color(0xFF0E5A4F),
                    title: '通用',
                    subtitle: '工作模式、权限',
                    onTap: () => _openSubPage(
                      title: '通用',
                      builder: _buildGeneralSubPage,
                    ),
                  ),
                  if (_developerEnabled)
                    _SettingsCategoryTile(
                      key: const ValueKey('settings_category_developer'),
                      icon: Icons.code_rounded,
                      iconBg: colorScheme.secondaryContainer,
                      iconFg: colorScheme.onSecondaryContainer,
                      title: '开发者选项',
                      subtitle: '功能遥测、广播通知、轮询间隔',
                      onTap: () => _openSubPage(
                        title: '开发者选项',
                        builder: (_) => _developerEnabled
                            ? const DeveloperOptions()
                            : const SizedBox.shrink(),
                      ),
                    ),
                  _SettingsCategoryTile(
                    key: const ValueKey('settings_category_advanced'),
                    icon: Icons.settings_rounded,
                    iconBg: dark
                        ? const Color(0xFF33275E)
                        : const Color(0xFFE7E0FF),
                    iconFg: dark
                        ? const Color(0xFFD2C4FF)
                        : const Color(0xFF4B3799),
                    title: '高级',
                    subtitle: '功能开关、检测匹配',
                    onTap: () => _openSubPage(
                      title: '高级',
                      builder: _buildAdvancedSubPage,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // ── 版本与版权 ──
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text.rich(
                    textAlign: TextAlign.left,
                    TextSpan(
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.7,
                        color: colorScheme.onSurface.withValues(alpha: .25),
                      ),
                      children: [
                        TextSpan(
                          text: 'Version: $_versionDisplay\n',
                          recognizer: TapGestureRecognizer()
                            ..onTap = _onMobileVersionTap,
                        ),
                        const TextSpan(
                          text:
                              'Copyright © 2024-2030 GradeMonitor. All rights reserved.\n',
                        ),
                        TextSpan(
                          text: 'Github',
                          style: TextStyle(
                            color: colorScheme.primary.withValues(alpha: .5),
                            decoration: TextDecoration.underline,
                          ),
                          recognizer: TapGestureRecognizer()
                            ..onTap = () => UpdateService().openInBrowser(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  // ==================== 子页面内容 ====================

  Widget _buildAccountSubPage(BuildContext context) {
    if (!_loaded || (_checkingAuth && !_loggedIn)) {
      return const _SettingsGroup(
        padding: EdgeInsets.all(20),
        child: SizedBox(
          height: 84,
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    }
    return _UnifiedAccountSettings(
      loggedIn: _loggedIn,
      onLogout: _isLoggingOut ? null : _logout,
      onAuthChanged: () => unawaited(_checkAuth()),
      onOpenDeveloperLogin: () => _showSwitchChannelDialog(
        const LoginMode(
          id: 'cas',
          name: 'CAS 统一身份验证',
          description: '开发者诊断：保留旧登录入口',
          needsCaptcha: true,
          recommended: true,
        ),
      ),
    );
  }

  Future<void> _showSwitchChannelDialog(LoginMode target) async {
    final passCtrl = TextEditingController();
    final capCtrl = TextEditingController();
    var hidePass = true;
    var switching = false;
    var needsCaptcha = target.needsCaptcha;
    var capLoading = false;
    var capId = '';
    var capImage = '';
    var errText = '';

    Future<void> loadCaptcha(StateSetter setDialogState) async {
      setDialogState(() {
        capLoading = true;
        errText = '';
      });
      final result = await ref
          .read(settingsProvider.notifier)
          .fetchLoginCaptcha(target.id);
      if (!mounted) return;
      setDialogState(() {
        capLoading = false;
        if (result != null) {
          capId = result.$1;
          capImage = result.$2;
        }
      });
    }

    var initialized = false;
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) {
            if (!initialized) {
              initialized = true;
              if (needsCaptcha) {
                Future.microtask(() => loadCaptcha(setDialogState));
              }
            }
            final scheme = Theme.of(ctx).colorScheme;
            return AlertDialog(
              title: Text('切换至${_shortLoginModeLabel(target.id)}登录'),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '将以学号 ${_usernameCtrl.text.isEmpty ? "当前账号" : _usernameCtrl.text} 通过“${_fullLoginModeLabel(target.id)}”重新建立会话。',
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: passCtrl,
                      obscureText: hidePass,
                      decoration: InputDecoration(
                        labelText: '教务密码',
                        hintText: '请输入密码完成渠道验证',
                        prefixIcon: const Icon(Icons.key_rounded, size: 18),
                        suffixIcon: IconButton(
                          icon: Icon(
                            hidePass
                                ? Icons.visibility_off_rounded
                                : Icons.visibility_rounded,
                            size: 18,
                          ),
                          onPressed: () =>
                              setDialogState(() => hidePass = !hidePass),
                        ),
                      ),
                    ),
                    if (needsCaptcha) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: capCtrl,
                              decoration: const InputDecoration(
                                labelText: '验证码',
                                hintText: '请输入验证码',
                                prefixIcon: Icon(
                                  Icons.verified_rounded,
                                  size: 18,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          InkWell(
                            borderRadius: AppShape.inner,
                            onTap: capLoading
                                ? null
                                : () => loadCaptcha(setDialogState),
                            child: Container(
                              width: 108,
                              height: 44,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                borderRadius: AppShape.inner,
                                color: Colors.white,
                              ),
                              child: capLoading
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : capImage.isEmpty
                                  ? Text(
                                      '点击获取',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: scheme.onSurface.withValues(
                                          alpha: .55,
                                        ),
                                      ),
                                    )
                                  : Image.memory(
                                      base64Decode(
                                        capImage.contains(',')
                                            ? capImage.split(',').last
                                            : capImage,
                                      ),
                                      width: 100,
                                      height: 40,
                                      fit: BoxFit.contain,
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (errText.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        errText,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: switching ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: switching
                      ? null
                      : () async {
                          final pass = passCtrl.text;
                          if (pass.isEmpty) {
                            setDialogState(() => errText = '请输入教务密码');
                            return;
                          }
                          setDialogState(() {
                            switching = true;
                            errText = '';
                          });
                          final result = await ref
                              .read(settingsProvider.notifier)
                              .login(
                                _usernameCtrl.text.trim(),
                                pass,
                                mode: target.id,
                                captcha: capCtrl.text.trim(),
                                captchaId: capId,
                                rememberMe: _rememberMe,
                              );
                          if (!ctx.mounted) return;
                          if (result.success) {
                            if (mounted) {
                              setState(() {
                                _loginMode = target.id;
                                _hasSavedPassword = _rememberMe;
                              });
                              ToastHost().show(
                                '已切换至${_shortLoginModeLabel(target.id)}渠道',
                              );
                            }
                            Navigator.of(ctx).pop();
                            return;
                          }
                          setDialogState(() {
                            switching = false;
                            errText = result.message;
                            if (result.captchaRequired && !needsCaptcha) {
                              needsCaptcha = true;
                            }
                          });
                          if (needsCaptcha) {
                            unawaited(loadCaptcha(setDialogState));
                          }
                        },
                  child: Text(switching ? '切换中…' : '确认切换'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      passCtrl.dispose();
      capCtrl.dispose();
    }
  }

  Widget _buildNotificationsSubPage(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_viewOnly) {
      return const Text('仅查看与管理模式已暂停自动推送，可在通用中切换为完整模式。');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SegmentedSettingsGroup(
          children: [
            _SettingsToggleItem(
              key: const ValueKey('settings_schedule_reminder_enabled'),
              title: '日程提醒',
              value: _scheduleReminderEnabled,
              onChanged: _onScheduleReminderEnabledChanged,
            ),
            if (_scheduleReminderEnabled) ...[
              if (Platform.isAndroid)
                ListTile(
                  leading: const Icon(Icons.alarm_rounded),
                  title: const Text('系统提醒权限'),
                  subtitle: const Text('开启系统通知和精确闹钟可减少提醒延迟'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    final message = await NotificationService().requestSchedulePermissions();
                    if (!mounted) return;
                    ToastHost().show(message);
                    await _reconcileScheduleReminders();
                  },
                ),
              InkWell(
                key: const ValueKey('settings_schedule_reminder_lead_time'),
                onTap: _pickScheduleReminderLeadMinutes,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '提前时间',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Text(
                        _formatLeadMinutes(_scheduleReminderLeadMinutes),
                        style: TextStyle(
                          fontSize: 13,
                          color: colorScheme.onSurface.withValues(alpha: .62),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: colorScheme.onSurface.withValues(alpha: .45),
                      ),
                    ],
                  ),
                ),
              ),
              _SettingsToggleItem(
                key: const ValueKey('settings_schedule_reminder_course'),
                title: '课程提醒',
                value: _scheduleReminderCourseEnabled,
                onChanged: (v) => _onScheduleReminderSubSwitchChanged(
                  'schedule_reminder_course_enabled',
                  v,
                ),
              ),
              _SettingsToggleItem(
                key: const ValueKey('settings_schedule_reminder_lecture'),
                title: '职业讲座提醒',
                value: _scheduleReminderLectureEnabled,
                onChanged: (v) => _onScheduleReminderSubSwitchChanged(
                  'schedule_reminder_lecture_enabled',
                  v,
                ),
              ),
              _SettingsToggleItem(
                key: const ValueKey('settings_schedule_reminder_activity'),
                title: '学务活动提醒',
                value: _scheduleReminderActivityEnabled,
                onChanged: (v) => _onScheduleReminderSubSwitchChanged(
                  'schedule_reminder_activity_enabled',
                  v,
                ),
              ),
              _SettingsToggleItem(
                key: const ValueKey('settings_schedule_reminder_custom'),
                title: '自定义日程提醒',
                value: _scheduleReminderCustomEnabled,
                onChanged: (v) => _onScheduleReminderSubSwitchChanged(
                  'schedule_reminder_custom_enabled',
                  v,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 24),
        _SectionTitle(title: '成绩与排名通知', icon: Icons.notifications_rounded),
        const SizedBox(height: 12),
        _SegmentedSettingsGroup(
          children: ['详细', '简洁'].map((mode) {
            return InkWell(
              onTap: () => _onNotifyModeChanged(mode),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Radio<String>(
                      value: mode,
                      groupValue: _notifyMode,
                      onChanged: (value) =>
                          _onNotifyModeChanged(value ?? '详细'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        mode == '详细'
                            ? '完整模式：显示课程名称、成绩与位次'
                            : '简洁模式：仅显示有成绩或位次更新',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
        if (isCompactLayout(context) &&
            featureEnabled(FeatureGateService.flag1051SideNav)) ...[
          const SizedBox(height: 12),
          _SegmentedSettingsGroup(
            children: [
              InkWell(
                key: const ValueKey('settings_notification_forwarders_entry'),
                onTap: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => const NotificationForwardersPage(
                        showBackButton: true,
                      ),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.send_to_mobile_rounded,
                        size: 20,
                        color: colorScheme.onSurface.withValues(alpha: .72),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          '通知转发',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: colorScheme.onSurface.withValues(alpha: .45),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
        if (Platform.isAndroid &&
            featureEnabled(FeatureGateService.flag1053Notification)) ...[
          const SizedBox(height: 12),
          const AndroidKeepAliveChecklist(
            showChecklist: false,
            showTestNotificationButton: true,
          ),
        ],
      ],
    );
  }

  Widget _buildGeneralSubPage(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionTitle(title: '工作模式', icon: Icons.workspaces_rounded),
        const SizedBox(height: 12),
        _SegmentedSettingsGroup(
          children: [
            for (final mode in const [
              (
                'full',
                '完整模式',
                '程序将按照您的设置，为您开放查询、推送、分析自己学业状况的所有功能，使用不受限制。',
              ),
              ('view', '仅查看与管理', '为不需要随时关注的用户提供仅手动查询与分析的功能，自动查询与推送将被禁用。'),
            ])
              _WorkModeTile(
                title: mode.$2,
                subtitle: mode.$3,
                selected: _workMode == mode.$1,
                onTap: () => _onWorkModeChanged(mode.$1),
              ),
          ],
        ),
        if (isDesktopPlatform ||
            featureEnabled(FeatureGateService.flag1016HideUnknown)) ...[
          const SizedBox(height: 24),
          _SectionTitle(title: '通用设置', icon: Icons.settings_outlined),
          const SizedBox(height: 12),
          _SegmentedSettingsGroup(
            children: [
              if (isDesktopPlatform &&
                  featureEnabled(FeatureGateService.flag1055AutoStart))
                _SettingsToggleItem(
                  title: '开机自启动',
                  value: _autoStart,
                  onChanged: _onAutoStartChanged,
                ),
              if (isDesktopPlatform &&
                  featureEnabled(FeatureGateService.flag1052Tray))
                _SettingsToggleItem(
                  title: '菜单栏图标',
                  value: _showMenubarIcon,
                  onChanged: _onMenubarIconChanged,
                ),
              if (featureEnabled(FeatureGateService.flag1016HideUnknown))
                _SettingsToggleItem(
                  title: '隐藏未知课程',
                  value: _hideUnknownCourses,
                  onChanged: _onHideUnknownChanged,
                ),

              if (Platform.isWindows)
                _SettingsToggleItem(
                  key: const ValueKey('settings_desktop_widget_enabled'),
                  title: '桌面课表',
                  value: _desktopWidgetEnabled,
                  onChanged: _onDesktopWidgetChanged,
                ),
            ],
          ),
        ],
        if (featureEnabled(FeatureGateService.flag1060CheckUpdate)) ...[
          const SizedBox(height: 24),
          _SectionTitle(
            title: '检查更新',
            icon: Icons.system_update_alt_rounded,
          ),
          const SizedBox(height: 12),
          _SegmentedSettingsGroup(
            children: [
              Padding(
                padding: const EdgeInsets.all(18),
                child: Row(
                  children: [
                    Icon(
                      Icons.cloud_download_rounded,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '当前版本：$_versionDisplay',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              height: 1.3,
                              color: colorScheme.onSurface,
                            ),
                          ),
                          if (_updateStatus != _UpdateStatus.idle) ...[
                            const SizedBox(height: 6),
                            Text(
                              _updateMessage,
                              style: TextStyle(
                                fontSize: 12,
                                color: _updateStatus == _UpdateStatus.checking
                                    ? colorScheme.onSurface.withValues(
                                        alpha: .45,
                                      )
                                    : _updateStatus == _UpdateStatus.failed
                                    ? AppTheme.error
                                    : AppTheme.success,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: _updateStatus == _UpdateStatus.checking
                          ? null
                          : _checkUpdate,
                      icon: _updateStatus == _UpdateStatus.checking
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded, size: 16),
                      label: Text(
                        _updateStatus == _UpdateStatus.checking
                            ? '检查中…'
                            : '立即检查',
                      ),
                    ),
                  ],
                ),
              ),
              _SettingsToggleItem(
                key: const ValueKey('settings_check_beta_updates'),
                title: '检查 Beta 版更新',
                value: _checkBetaUpdates,
                onChanged: _onCheckBetaUpdatesChanged,
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildAutoDetectSubPage(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    if (_viewOnly) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NoteBanner.info(
            persistKey: 'settings_auto_detect_view_only',
            dismissible: false,
            title: '仅查看与管理模式',
            text: '当前处于仅查看与管理模式，自动检测已禁用；如需开启请前往“设置 > 通用”切换为完整模式。',
          ),
        ],
      );
    }
    return Column(
      key: const ValueKey('settings_section_full_only'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SectionTitle(title: '监控内容', icon: Icons.timer_rounded),
        const SizedBox(height: 12),
        _SegmentedSettingsGroup(
          children: [
            _SettingsToggleItem(
              title: '成绩自动监控',
              value: _autoMonitor,
              onChanged: _onAutoMonitorChanged,
            ),
            _SettingsToggleItem(
              title: '排名自动监控',
              value: _rankMonitor,
              onChanged: _onRankMonitorChanged,
            ),
          ],
        ),
        const SizedBox(height: 24),
        _SectionTitle(title: '监控时间', icon: Icons.schedule_rounded),
        const SizedBox(height: 12),
        _SettingsGroup(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              NoteBanner.info(
                persistKey: 'settings_monitor_time_tip',
                title: '提示',
                text:
                    '通常，教师会在8:00至20:00之间录入并发布成绩。'
                    '为避免给服务器造成过大负载，程序仅允许您最低设置 600 秒查询一次。',
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _TimeFieldCard(
                      title: '开始时间',
                      value: _startTime.format(context),
                      onTap: _pickStartTime,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '至',
                      style: TextStyle(
                        fontSize: 13,
                        color: colorScheme.onSurface.withValues(alpha: .45),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _TimeFieldCard(
                      title: '结束时间',
                      value: _endTime.format(context),
                      onTap: _pickEndTime,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '轮询间隔: ${_intervalValue.toInt()} 秒',
                      style: TextStyle(
                        fontSize: 13,
                        color: colorScheme.onSurface.withValues(alpha: .5),
                      ),
                    ),
                    Slider(
                      value: _intervalValue,
                      min: 600,
                      max: 3600,
                      divisions: 30,
                      label: '${_intervalValue.toInt()}秒',
                      onChanged: _onIntervalChanged,
                      onChangeEnd: _onIntervalChangeEnd,
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '600s',
                          style: TextStyle(
                            fontSize: 11,
                            color: colorScheme.onSurface.withValues(alpha: .3),
                          ),
                        ),
                        Text(
                          '3600s',
                          style: TextStyle(
                            fontSize: 11,
                            color: colorScheme.onSurface.withValues(alpha: .3),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              _SettingsToggleItem(
                title: '安全模式',
                subtitle: '在设定轮询间隔的 ±100 秒范围内随机取值查询，开启以降低账号被风控的风险。',
                value: _safeMode,
                onChanged: _onSafeModeChanged,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDisplaySubPage(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      key: const ValueKey('settings_section_display'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SectionTitle(title: '显示效果', icon: Icons.tune_rounded),
        const SizedBox(height: 12),
        _SegmentedSettingsGroup(
          children: [
            AnimatedBuilder(
              key: const ValueKey('settings_display_theme_preset'),
              animation: ThemeController.instance,
              builder: (context, _) {
                final controller = ThemeController.instance;
                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '主题色',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          for (final preset in AppTheme.availablePresets)
                            Builder(
                              builder: (context) {
                                final preview = AppTheme.previewColor(preset);
                                final selected = controller.preset == preset;
                                return InkWell(
                                  borderRadius: AppShape.inner,
                                  onTap: () => controller.setPreset(preset),
                                  child: SizedBox(
                                    width: 52,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 2,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          SizedBox(
                                            height: 30,
                                            child: Center(
                                              child: AnimatedContainer(
                                                duration: const Duration(
                                                  milliseconds: 220,
                                                ),
                                                width: selected ? 30 : 22,
                                                height: selected ? 30 : 22,
                                                decoration: BoxDecoration(
                                                  color: preview,
                                                  shape: BoxShape.circle,
                                                ),
                                                child:
                                                    preset == ThemePreset.dynamic
                                                    ? Icon(
                                                        Icons.auto_awesome_rounded,
                                                        size: selected ? 15 : 12,
                                                        color:
                                                            preview
                                                                    .computeLuminance() >
                                                                .45
                                                            ? Colors.black
                                                            : Colors.white,
                                                      )
                                                    : null,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 5),
                                          Text(
                                            preset.label,
                                            maxLines: 1,
                                            softWrap: false,
                                            overflow: TextOverflow.visible,
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: selected
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: selected
                                                  ? colorScheme.primary
                                                  : colorScheme.onSurface
                                                        .withValues(alpha: .62),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
            AnimatedBuilder(
              key: const ValueKey('settings_display_theme_mode'),
              animation: ThemeController.instance,
              builder: (context, _) {
                final controller = ThemeController.instance;
                return Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '深色模式',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _modeChip('启用', ThemeMode.dark, controller),
                          _modeChip('关闭', ThemeMode.light, controller),
                          _modeChip('跟随系统', ThemeMode.system, controller),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),

      ],
    );
  }

  Widget _buildAdvancedSubPage(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ..._buildModuleGatesSection(),
        const SizedBox(height: 12),
        _SegmentedSettingsGroup(
          children: [
            _SettingsToggleItem(
              title: '经典概览',
              subtitle: '首页优先显示成绩统计卡片',
              value: _classicOverview,
              onChanged: _onClassicOverviewChanged,
            ),
            if (featureEnabled(FeatureGateService.flag1116HideVacationSemesters))
              _SettingsToggleItem(
                key: const ValueKey('settings_show_vacation_semesters'),
                title: '显示寒暑假学期',
                subtitle: '开启后在选择学期列表中保留含“寒假/暑假”的空学期',
                value: _showVacationSemesters,
                onChanged: _onShowVacationSemestersChanged,
              ),
          ],
        ),
        if (Platform.isAndroid &&
            (featureEnabled(FeatureGateService.flag1090AutoGrades) ||
                featureEnabled(FeatureGateService.flag1091AutoRank) ||
                featureEnabled(FeatureGateService.flag1053Notification))) ...[
          const SizedBox(height: 24),
          _SectionTitle(
            title: '后台保活与通知权限',
            icon: Icons.battery_saver_outlined,
          ),
          const SizedBox(height: 12),
          const AndroidKeepAliveChecklist(
            showForegroundToggle: true,
            showTestNotificationButton: false,
          ),
        ],
      ],
    );
  }

  List<Widget> _buildModuleGatesSection() {
    final oobe = OobeTestController.instance;
    const modules = {
      'Flag-1103': '课表',
      'Flag-1104': '课表变动监控',
      'Flag-1105': '学务中心',
      'Flag-1107': '讲座订阅提醒',
      'Flag-1108': '活动积分',
      'Flag-1109': '签到码识别',
      'Flag-1111': '日程冲突检测',
      'Flag-1112': '预计进度规划',
    };
    return [
      _SectionTitle(title: '功能模块', icon: Icons.widgets_rounded),
      const SizedBox(height: 12),
      _SegmentedSettingsGroup(
        children: [
          for (final module in modules.entries)
            if (module.key == FeatureGateService.flag1104TimetableMonitor)
              ValueListenableBuilder<Map<String, bool>>(
                valueListenable: FeatureGateService.instance.states,
                builder: (context, gates, _) => _SettingsToggleItem(
                  title: module.value,
                  value: FeatureGatesStorage.timetableMonitorAvailable &&
                      gates[module.key] == true,
                  onChanged: !FeatureGatesStorage.timetableMonitorAvailable
                      ? null
                      : (enabled) async {
                          try {
                            await ref.read(apiClientProvider)
                                .setLocalFeatureGates({module.key: enabled});
                            await FeatureGateService.instance.ensureLoaded(force: true);
                            if (FeatureGateService.instance.isEnabled(module.key) != enabled) {
                              ToastHost().show('课表变动监控设置未生效');
                            }
                          } catch (_) {
                            ToastHost().show('课表变动监控设置保存失败');
                          }
                        },
                ),
              )
            else
              _SettingsToggleItem(
                title: module.value,
                value: FeatureGateService.instance.isEnabled(module.key),
                onChanged: null,
              ),
        ],
      ),
      const SizedBox(height: 16),
      _SectionTitle(
        key: const ValueKey('flag-oobe-test'),
        title: 'flag-oobe-test',
        icon: Icons.science_outlined,
      ),
      const SizedBox(height: 10),
      _SegmentedSettingsGroup(children: [
        _SettingsToggleItem(
          key: const ValueKey('flag-oobe-test_enable'),
          title: '启用 OOBE 测试',
          value: oobe.isEnabled,
          onChanged: oobe.setEnabled,
        ),
        _SettingsToggleItem(
          key: const ValueKey('flag-oobe-test_immediate'),
          title: '立即预览',
          value: oobe.immediatePreview,
          onChanged: oobe.isEnabled ? (_) => launchOobePreview(context: context) : null,
        ),
      ]),
    ];
  }
}

class _SettingsNavObserver extends NavigatorObserver {
  _SettingsNavObserver(this.onChanged);
  final VoidCallback onChanged;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => onChanged();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => onChanged();
}

/// Android 17 风格设置分类行：圆形图标底 + 标题副标题 + 右侧箭头。
class _SettingsCategoryTile extends StatelessWidget {
  const _SettingsCategoryTile({
    super.key,
    required this.icon,
    required this.iconBg,
    required this.iconFg,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconBg;
  final Color iconFg;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: iconBg,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 20, color: iconFg),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: colorScheme.onSurfaceVariant.withValues(alpha: .65),
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置子页面共用带模糊背景的标题栏。
class _SettingsSubPageScaffold extends StatelessWidget {
  const _SettingsSubPageScaffold({
    required this.title,
    required this.revision,
    required this.contentBuilder,
  });

  final String title;
  final ValueListenable<int> revision;
  final Widget Function(BuildContext context) contentBuilder;

  @override
  Widget build(BuildContext context) {
    final hPad = isCompactLayout(context) ? 16.0 : 28.0;
    return Scaffold(
      appBar: SecondaryAppBar(title: title),
      extendBodyBehindAppBar: true,
      body: ValueListenableBuilder<int>(
        valueListenable: revision,
        builder: (bodyContext, _, _) {
          final safe = MediaQuery.paddingOf(bodyContext);
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(hPad, safe.top + 12, hPad, safe.bottom + 32),
            child: contentBuilder(bodyContext),
          );
        },
      ),
    );
  }
}

/// 自动检查（开启程序/每小时）发现新版本时由主壳调用，弹同一个更新弹窗
void showUpdateFoundDialog(BuildContext context, UpdateCheckResult result) {
  showDialog<void>(
    context: context,
    builder: (_) => _UpdateInfoDialog(result: result),
  );
}

/// 展示“当前已是最新版本”弹窗（同时供单元测试直接校验排版与文案）
void showUpToDateDialog(
  BuildContext context,
  UpdateCheckResult result, {
  required String currentVersion,
}) {
  showDialog<void>(
    context: context,
    builder: (_) =>
        _UpToDateDialog(result: result, currentVersion: currentVersion),
  );
}

/// 当前版本高于 GitHub 最新 Release（预发行副本）时由主壳调用
void showPreReleaseDialog(BuildContext context, UpdateCheckResult result) {
  showDialog<void>(
    context: context,
    builder: (_) => _PreReleaseDialog(result: result),
  );
}

/// “您可能在使用预发行版本”弹窗
///
/// 触发条件：本机版本号 > GitHub 最新正式 Release 版本号，说明用户装的是
/// 开发者尚未正式发布的预览副本（或版本号被手动改过）。用红色警示样式，
/// 同时提供“下载正式版”直达最新 Release 页面。
class _PreReleaseDialog extends StatelessWidget {
  final UpdateCheckResult result;
  const _PreReleaseDialog({required this.result});

  @override
  Widget build(BuildContext context) {
    final current = UpdateService().currentVersion;
    final latest = result.latestVersion;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final danger = isDark ? const Color(0xFFFF6B6B) : const Color(0xFFD32F2F);

    final compact = isCompactLayout(context);

    return AlertDialog(
      insetPadding: compact
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 20)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      contentPadding: compact
          ? const EdgeInsets.fromLTRB(20, 20, 20, 16)
          : null,
      actionsPadding: compact ? const EdgeInsets.fromLTRB(20, 0, 20, 16) : null,
      // 底色跟随当前主题，避免浅色主题中的突兀白块。
      backgroundColor: Theme.of(context).colorScheme.surface,
      surfaceTintColor: Colors.transparent,
      content: SizedBox(
        width: compact ? double.maxFinite : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 图标独占一行且放大；标题换行到图标下方，两者均左对齐
              Icon(Icons.warning_rounded, color: danger, size: 56),
              const SizedBox(height: 14),
              Text(
                '您可能正在使用未发行的版本',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  height: 1.25,
                  color: danger,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                '您所使用的版本超过了当前开发者发布的最新版本。',
                style: TextStyle(fontSize: 13.5, height: 1.6),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  borderRadius: AppShape.inner,
                  color: danger.withValues(alpha: .07),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _kvRow('当前版本号', current.isEmpty ? '未知' : current, danger),
                    const SizedBox(height: 6),
                    _kvRow(
                      '最新正式版本',
                      latest.isEmpty ? '未知' : latest,
                      danger,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '如您正在使用开发者提供的预览副本，请忽略该消息；'
                '否则，请点击“下载正式版”按钮重新安装正式版本。',
                style: TextStyle(fontSize: 13.5, height: 1.6),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('好'),
        ),
        FilledButton.icon(
          // 去 GitHub 下载：主色蓝按钮（警示只体现在标题与版本信息上）
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF1565C0),
            foregroundColor: Colors.white,
          ),
          onPressed: () {
            Navigator.of(context).pop();
            UpdateService().openInBrowser(
              '${UpdateService.repoUrl}/releases/latest',
            );
          },
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text('下载正式版'),
        ),
      ],
    );
  }

  Widget _kvRow(String label, String value, Color color) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 148,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: color.withValues(alpha: .85),
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

/// “发现新版本”弹窗：
/// - 更新日志以 Markdown 渲染（配合 flutter_markdown_plus）
/// - 支持应用内直接下载安装包（不跳转浏览器），带进度与完成后定位
/// - 下载完成后可一键“退出即装”：解包校验 → 退出应用 → 自动替换安装并重启
///   （仅限本机可自动安装的场景，失败自动提示手动安装）
class _UpdateInfoDialog extends StatefulWidget {
  final UpdateCheckResult result;
  const _UpdateInfoDialog({required this.result});

  @override
  State<_UpdateInfoDialog> createState() => _UpdateInfoDialogState();
}

enum _DownloadPhase {
  idle,
  downloading,
  done,
  preparing,
  installing,
  manual,
  failed,
}

class _UpdateInfoDialogState extends State<_UpdateInfoDialog> {
  final _log = AppLogger('update_ui');

  late final ReleaseAsset? _asset = UpdateService().pickPlatformAsset(
    widget.result.assets,
  );

  _DownloadPhase _phase = _DownloadPhase.idle;
  double _progress = 0; // 0..1
  DateTime? _lastProgressUpdateAt;
  double _lastRenderedProgress = 0;
  String? _savedPath;
  String _errorText = '';

  /// 当前 failed 阶段是“签名校验未通过”而非下载失败
  bool _verifyFailed = false;

  /// 手动安装指引（自动安装不可用时的原因）
  String _installHint = '';

  bool get _busy =>
      _phase == _DownloadPhase.downloading ||
      _phase == _DownloadPhase.preparing ||
      _phase == _DownloadPhase.installing;

  /// 更新日志（已剔除机器用的签名清单块）
  String get _notesText =>
      UpdateVerifier.stripManifestBlocks(widget.result.releaseNotes);

  bool get _notesEmpty => _notesText.trim().isEmpty;

  /// 当前版本号文案（弹窗独立于设置页类，需自行计算）
  String get _versionDisplay {
    final v = UpdateService().currentVersion;
    return v.isEmpty ? '…' : v;
  }

  /// 未找到本平台安装包时可退回浏览器下载
  bool get _browserOnly => _asset == null;

  Future<void> _startDownload() async {
    if (_asset == null || _phase == _DownloadPhase.downloading) return;
    // Flag-1061：应用内下载可被远程静默下线，下线后降级为浏览器下载
    if (!featureEnabled(FeatureGateService.flag1061Download)) {
      UpdateService().openInBrowser('${UpdateService.repoUrl}/releases/latest');
      return;
    }
    setState(() {
      _phase = _DownloadPhase.downloading;
      _errorText = '';
      _verifyFailed = false;
      _progress = 0;
      _lastProgressUpdateAt = null;
      _lastRenderedProgress = 0;
    });
    try {
      final path = await UpdateService().downloadRelease(
        _asset,
        onProgress: (received, total) {
          if (!mounted) return;
          final progress = total > 0 ? received / total : 0.0;
          final now = DateTime.now();
          final elapsed = _lastProgressUpdateAt == null
              ? null
              : now.difference(_lastProgressUpdateAt!);
          final shouldRender =
              progress >= 1 ||
              elapsed == null ||
              elapsed >= const Duration(milliseconds: 150) ||
              progress - _lastRenderedProgress >= 0.005;
          if (!shouldRender) return;
          _lastProgressUpdateAt = now;
          _lastRenderedProgress = progress;
          setState(() => _progress = progress.clamp(0.0, 1.0));
        },
      );
      if (!mounted) return;
      setState(() {
        _phase = _DownloadPhase.done;
        _savedPath = path;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _DownloadPhase.failed;
        _errorText = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  /// “立即安装并重启”：**先做发布包签名校验** → 解包校验 → 退出应用
  /// → 看守脚本自动替换安装并重启。
  ///
  /// 签名校验失败（含“发布方未提供清单”）一律**拒绝自动安装**并降级为
  /// 手动安装：这可以挡住“GitHub 账号/Release 资产被替换”的供应链攻击，
  /// 因为它改不动写死在客户端里的 Ed25519 公钥。
  Future<void> _startInstall() async {
    if (_savedPath == null || _busy) return;
    // Flag-1062：自动安装替换可被远程静默下线，下线后只提示手动安装
    if (!featureEnabled(FeatureGateService.flag1062AutoInstall)) {
      setState(() {
        _phase = _DownloadPhase.manual;
        _installHint = '自动安装当前不可用，请手动安装已下载的安装包。';
      });
      return;
    }
    setState(() {
      _phase = _DownloadPhase.preparing;
      _installHint = '';
    });

    final manifest = widget.result.manifestFor(_asset);
    if (manifest == null) {
      setState(() {
        _phase = _DownloadPhase.manual;
        _installHint =
            '该版本未提供与本安装包对应的签名清单，无法验证完整性，'
            '已停止自动安装。请手动安装并自行确认来源。';
      });
      return;
    }

    // 签名校验是信任根，不是可远程关闭的产品功能。Flag-1063 仅保留为
    // 兼容编号/不可编辑的展示项，任何情况下都必须验证成功才可安装。
    final check = await UpdateVerifier.verifyDownloadedFile(
      _savedPath!,
      manifest,
    );
    if (!mounted) return;
    if (!check.ok) {
      setState(() {
        _phase = _DownloadPhase.failed;
        _errorText = '安装包校验失败：${check.reason}';
        _installHint =
            '校验未通过，已阻止自动安装。请删除该文件后重新下载，'
            '或前往官方下载页手动获取。';
        _verifyFailed = true;
      });
      return;
    }
    _log.info('安装包签名校验通过: ${manifest.file}');

    final outcome = await UpdateInstaller().prepareInstall(_savedPath!);
    if (!mounted) return;

    final plan = outcome.plan;
    if (plan == null) {
      if (Platform.isAndroid) {
        // Android APK 包名/证书/版本校验失败时清理文件，按安全校验失败态提示用户重下
        try {
          final f = File(_savedPath!);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
        setState(() {
          _phase = _DownloadPhase.failed;
          _errorText = '安装包校验失败：${outcome.reason}';
          _installHint = '校验未通过，已阻止安装并清理文件。请重新下载或前往官方下载页获取。';
          _verifyFailed = true;
        });
        return;
      }
      setState(() {
        _phase = _DownloadPhase.manual;
        _installHint = outcome.reason;
      });
      return;
    }

    setState(() => _phase = _DownloadPhase.installing);
    if (plan.isAndroid) {
      final status = await UpdateInstaller().quitAndInstall(plan);
      if (!mounted) return;
      if (status == 'launched') {
        setState(() {
          _phase = _DownloadPhase.done;
          _installHint = '已拉起系统安装器，请按系统提示完成更新。';
        });
        ToastHost().show('已打开系统安装器');
      } else if (status == 'need_permission') {
        setState(() {
          _phase = _DownloadPhase.done;
          _installHint = '请在系统设置中允许 GradeMonitor 安装未知应用，返回后再次点击“立即安装”。';
        });
      } else {
        setState(() {
          _phase = _DownloadPhase.manual;
          _installHint = '无法自动拉起系统安装器，请点击“前往下载页”通过浏览器下载安装。';
        });
      }
      return;
    }

    // 稍作停留让用户看到“即将重启”提示，随后应用将退出
    await Future.delayed(const Duration(milliseconds: 800));
    await UpdateInstaller().quitAndInstall(plan);
    // 到这一步应用应已退出；若未退出（异常），提供手动定位入口
    if (!mounted) return;
    setState(() {
      _phase = _DownloadPhase.manual;
      _installHint = '自动安装未能完成，请手动操作';
    });
  }

  @override
  Widget build(BuildContext context) {
    final compact = isCompactLayout(context);
    final maxNotesHeight = compact
        ? (MediaQuery.sizeOf(context).height * 0.52).clamp(260.0, 520.0)
        : 320.0;
    return AlertDialog(
      insetPadding: compact
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 20)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      titlePadding: compact ? const EdgeInsets.fromLTRB(20, 20, 20, 10) : null,
      contentPadding: compact ? const EdgeInsets.fromLTRB(20, 6, 20, 16) : null,
      actionsPadding: compact ? const EdgeInsets.fromLTRB(20, 0, 20, 16) : null,
      title: const Text('发现新版本'),
      content: SizedBox(
        width: compact ? double.maxFinite : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '新版本 ${widget.result.latestVersion} 已发布，'
                '当前版本 $_versionDisplay。',
                style: const TextStyle(fontSize: 14, height: 1.5),
              ),
              if (!_notesEmpty) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxNotesHeight),
                  child: SingleChildScrollView(
                    child: MarkdownBody(
                      data: _notesText,
                      softLineBreak: true,
                      styleSheet: _mdStyle(context),
                    ),
                  ),
                ),
              ],
              ..._buildDownloadSection(context),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后再说'),
        ),
        // 本平台无安装包时，浏览器是唯一途径；有安装包时降为次按钮
        TextButton(
          onPressed: () {
            UpdateService().openInBrowser(
              '${UpdateService.repoUrl}/releases/latest',
            );
          },
          child: const Text('前往下载页'),
        ),
        if (_asset != null)
          FilledButton.icon(
            onPressed: _busy ? null : _onPrimary,
            icon:
                _phase == _DownloadPhase.downloading ||
                    _phase == _DownloadPhase.preparing ||
                    _phase == _DownloadPhase.installing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_switchIcon(), size: 18),
            label: Text(_primaryLabel()),
          ),
      ],
    );
  }

  IconData _switchIcon() {
    switch (_phase) {
      case _DownloadPhase.done:
        return Icons.restart_alt_rounded;
      case _DownloadPhase.manual:
        return Icons.folder_open_rounded;
      case _DownloadPhase.failed:
        return Icons.refresh_rounded;
      default:
        return Icons.download_rounded;
    }
  }

  String _primaryLabel() {
    switch (_phase) {
      case _DownloadPhase.downloading:
        return '正在下载…';
      case _DownloadPhase.done:
        return Platform.isAndroid ? '立即安装' : '立即安装并重启';
      case _DownloadPhase.preparing:
        return '正在校验并准备安装…';
      case _DownloadPhase.installing:
        return Platform.isAndroid ? '正在拉起安装器…' : '即将重启安装…';
      case _DownloadPhase.manual:
        return Platform.isAndroid ? '前往下载页' : '打开所在文件夹';
      case _DownloadPhase.failed:
        return _verifyFailed ? '重新下载' : '重试下载';
      case _DownloadPhase.idle:
        return '直接下载';
    }
  }

  /// 主按钮行为随阶段变化
  Future<void> _onPrimary() async {
    switch (_phase) {
      case _DownloadPhase.idle:
      case _DownloadPhase.failed:
        await _startDownload();
      case _DownloadPhase.done:
        await _startInstall();
      case _DownloadPhase.manual:
        if (Platform.isAndroid) {
          await UpdateService().openInBrowser(
            '${UpdateService.repoUrl}/releases/latest',
          );
        } else if (_savedPath != null) {
          await UpdateService().revealInFileManager(_savedPath!);
        }
      case _DownloadPhase.downloading:
      case _DownloadPhase.preparing:
      case _DownloadPhase.installing:
        return;
    }
  }

  /// 下载进度 / 结果提示区
  List<Widget> _buildDownloadSection(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final asset = _asset;
    final nameLabel = asset?.name ?? '';
    final assetSizeMb = asset != null && asset.size > 0
        ? '（约 ${(asset.size / 1024 / 1024).toStringAsFixed(1)} MB）'
        : '';
    final sub = TextStyle(
      fontSize: 12.5,
      height: 1.5,
      color: cs.onSurface.withValues(alpha: .6),
    );
    if (_browserOnly) {
      return [
        const SizedBox(height: 10),
        Text('未找到本平台的自动下载安装包，请通过“前往下载页”手动下载。', style: sub),
      ];
    }
    switch (_phase) {
      case _DownloadPhase.idle:
        return [
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                Icons.save_alt_rounded,
                size: 14,
                color: cs.onSurface.withValues(alpha: .45),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  Platform.isAndroid
                      ? '将直接下载 $nameLabel$assetSizeMb 并在验签后拉起系统安装'
                      : '将直接下载 $nameLabel$assetSizeMb 到系统的“下载”文件夹',
                  style: sub,
                ),
              ),
            ],
          ),
        ];
      case _DownloadPhase.downloading:
        return [
          const SizedBox(height: 14),
          LinearProgressIndicator(value: _progress > 0 ? _progress : null),
          const SizedBox(height: 6),
          Text(
            _progress > 0 ? '${(_progress * 100).toStringAsFixed(0)}%' : '连接中…',
            style: sub,
          ),
        ];
      case _DownloadPhase.done:
        return [
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                Icons.check_circle_rounded,
                size: 16,
                color: AppTheme.success,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  Platform.isAndroid
                      ? '安装包已就绪：$nameLabel'
                      : '已下载到“下载”文件夹：$nameLabel',
                  style: sub,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 22),
            child: Text(
              _installHint.isNotEmpty
                  ? _installHint
                  : widget.result.manifestFor(_asset) != null
                  ? (Platform.isAndroid
                        ? '点击“立即安装”后，应用会先校验安装包的发布签名，通过后直接拉起系统安装器完成更新。'
                        : '点击“立即安装并重启”后，应用会先校验安装包的发布签名，'
                              '通过后自动完成安装并重新打开（安装过程中会短暂关闭）。')
                  : '该版本未提供与本安装包对应的签名清单，自动安装将被拒绝，'
                        '请手动安装并自行确认来源。',
              style: sub,
            ),
          ),
        ];
      case _DownloadPhase.preparing:
        return [
          const SizedBox(height: 10),
          LinearProgressIndicator(),
          const SizedBox(height: 6),
          Text('正在解包校验安装内容…', style: sub),
        ];
      case _DownloadPhase.installing:
        return [
          const SizedBox(height: 10),
          Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text('正在退出应用并自动替换安装，请勿关闭此窗口。', style: sub)),
            ],
          ),
        ];
      case _DownloadPhase.manual:
        return [
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: AppTheme.warning,
              ),
              const SizedBox(width: 6),
              Expanded(child: Text('自动安装未完成：$_installHint', style: sub)),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 22),
            child: Text(
              '已为你定位到下载文件：'
              'Windows 双击安装包完成升级；macOS 请将新版 App 替换现有位置。',
              style: sub,
            ),
          ),
        ];
      case _DownloadPhase.failed:
        return [
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 16,
                color: AppTheme.error,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _verifyFailed ? _errorText : '下载失败：$_errorText',
                  style: sub,
                ),
              ),
            ],
          ),
          if (_verifyFailed && _installHint.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 22),
              child: Text(_installHint, style: sub),
            ),
          ],
        ];
    }
  }

  /// Markdown 样式：贴合弹窗小字排版
  MarkdownStyleSheet _mdStyle(BuildContext context) =>
      _buildUpdateMarkdownStyle(context);
}

/// 当前已是最新版本弹窗：展示“当前已是最新版本”及当前版本的更新说明。
class _UpToDateDialog extends StatelessWidget {
  const _UpToDateDialog({required this.result, required this.currentVersion});

  final UpdateCheckResult result;
  final String currentVersion;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final compact = isCompactLayout(context);
    final maxNotesHeight = compact
        ? (MediaQuery.sizeOf(context).height * 0.56).clamp(280.0, 560.0)
        : 340.0;
    final rawNotes = result.currentReleaseNotes.trim().isNotEmpty
        ? result.currentReleaseNotes
        : result.releaseNotes;
    final notesText = UpdateVerifier.stripManifestBlocks(rawNotes).trim();
    return AlertDialog(
      insetPadding: compact
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 20)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      titlePadding: compact ? const EdgeInsets.fromLTRB(20, 20, 20, 10) : null,
      contentPadding: compact ? const EdgeInsets.fromLTRB(20, 6, 20, 16) : null,
      actionsPadding: compact ? const EdgeInsets.fromLTRB(20, 0, 20, 16) : null,
      title: Row(
        children: [
          const Icon(
            Icons.check_circle_outline_rounded,
            size: 22,
            color: AppTheme.success,
          ),
          const SizedBox(width: 8),
          const Expanded(child: Text('当前已是最新版本')),
        ],
      ),
      content: SizedBox(
        width: compact ? double.maxFinite : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前版本：$currentVersion',
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: cs.onSurface.withValues(alpha: .8),
                ),
              ),
              if (notesText.isNotEmpty) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxNotesHeight),
                  child: SingleChildScrollView(
                    child: MarkdownBody(
                      data: notesText,
                      softLineBreak: true,
                      styleSheet: _buildUpdateMarkdownStyle(context),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('好'),
        ),
      ],
    );
  }
}

/// 更新弹窗共用的 Markdown 样式：贴合弹窗小字排版
MarkdownStyleSheet _buildUpdateMarkdownStyle(BuildContext context) {
  final cs = Theme.of(context).colorScheme;
  final on = cs.onSurface;
  TextStyle base(String? weight) => TextStyle(
    fontSize: 12.5,
    height: 1.55,
    fontWeight: weight == null ? FontWeight.w400 : FontWeight.w700,
    color: on.withValues(alpha: .78),
  );
  return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
    a: TextStyle(
      fontSize: 12.5,
      color: cs.primary,
      decoration: TextDecoration.underline,
    ),
    p: base(null),
    h1: base('700').copyWith(fontSize: 18, color: on, height: 1.4),
    h2: base('700').copyWith(fontSize: 16, color: on, height: 1.4),
    h3: base('700').copyWith(fontSize: 14.5, color: on, height: 1.4),
    h4: base('700').copyWith(fontSize: 13.5, color: on),
    h5: base('700').copyWith(fontSize: 13, color: on),
    h6: base('700').copyWith(fontSize: 12.5, color: on),
    strong: base('700').copyWith(color: on),
    em: base(null).copyWith(fontStyle: FontStyle.italic),
    listBullet: base(null),
    blockSpacing: 8,
    horizontalRuleDecoration: BoxDecoration(
      border: Border(
        top: BorderSide(color: on.withValues(alpha: .18), width: 1),
      ),
    ),
    code: TextStyle(
      fontSize: 11.5,
      color: on.withValues(alpha: .9),
      fontFamily: 'monospace',
    ),
    codeblockDecoration: BoxDecoration(
      color: on.withValues(alpha: .07),
      borderRadius: AppShape.inner,
    ),
    blockquote: base(null).copyWith(color: on.withValues(alpha: .55)),
    blockquoteDecoration: BoxDecoration(
      border: Border(
        left: BorderSide(color: cs.primary.withValues(alpha: .5), width: 3),
      ),
    ),
  );
}

/// 检查更新状态（四态 + 空闲初始态）
enum _UpdateStatus { idle, checking, upToDate, hasUpdate, failed }

/// 设置页的单一内容组。
///
/// 不用描边或阴影切割内容，而用较深的表面色与 24px 外圆角建立层级；
/// 分区之间的留白负责说明它们属于不同的功能组。
class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: AppShape.groupFill(scheme),
        borderRadius: AppShape.outer,
      ),
      child: child,
    );
  }
}

/// Expressive 分段列表：项目彼此独立，以 2dp 页面底色间隙代替分割线。
class _SegmentedSettingsGroup extends StatelessWidget {
  const _SegmentedSettingsGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final items = children.where((child) => child is! SizedBox).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < items.length; index++) ...[
          _SegmentedSettingsItem(
            first: index == 0,
            last: index == items.length - 1,
            child: items[index],
          ),
          if (index != items.length - 1)
            const SizedBox(height: AppShape.gapInner),
        ],
      ],
    );
  }
}

class _SegmentedSettingsItem extends StatelessWidget {
  const _SegmentedSettingsItem({
    required this.first,
    required this.last,
    required this.child,
  });

  final bool first;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = AppShape.segmented(first: first, last: last);
    return Material(
      color: AppShape.groupFill(Theme.of(context).colorScheme),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// 工作模式选项：与登录入口同款单选卡（标题 + 说明 + 左侧单选圈）
class _WorkModeTile extends StatelessWidget {
  const _WorkModeTile({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: selected
              ? scheme.secondaryContainer
              : Colors.transparent,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 20,
                color: selected
                    ? scheme.primary
                    : scheme.onSurface.withValues(alpha: .35),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.5,
                      color: scheme.onSurface.withValues(alpha: .6),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsToggleItem extends StatelessWidget {
  const _SettingsToggleItem({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textHeight =
        (DefaultTextStyle.of(context).style.fontSize ?? 14) * 2.15;
    return InkWell(
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.45,
                        color: scheme.onSurface.withValues(alpha: .5),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 16),
            ExpressiveSwitch(
              value: value,
              onChanged: onChanged,
              height: textHeight,
            ),
          ],
        ),
      ),
    );
  }
}

/// 时间选择卡片：左上小标题、下方大号时间、右下角展开箭头。
/// 只靠底色与圆角成形，不画任何边框/分割线。
class _TimeFieldCard extends StatelessWidget {
  final String title;
  final String value;
  final VoidCallback onTap;

  const _TimeFieldCard({
    required this.title,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: AppShape.insetFill(colorScheme),
      borderRadius: AppShape.inner,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppShape.inner,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurface.withValues(alpha: .5),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        value,
                        style: TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w600,
                          height: 1.1,
                          letterSpacing: -.5,
                          color: colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 18,
                    color: colorScheme.onSurface.withValues(alpha: .38),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分区标题
class _SectionTitle extends StatelessWidget {
  final String title;
  final IconData icon;

  const _SectionTitle({super.key, required this.title, required this.icon});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 20, color: colorScheme.primary),
        const SizedBox(width: 10),
        Text(
          title,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: colorScheme.onSurface,
          ),
        ),
      ],
    );
  }
}

/// 时间选择弹窗中文文案（项目未引入 flutter_localizations，
/// 这里在 showTimePicker 的 builder 里局部覆盖 Material 默认英文文案）
class _ZhMaterialLocalizations extends DefaultMaterialLocalizations {
  const _ZhMaterialLocalizations();

  @override
  String get cancelButtonLabel => '取消';

  @override
  String get okButtonLabel => '好';

  @override
  String get timePickerDialHelpText => '选择时间';

  @override
  String get timePickerInputHelpText => '输入时间';

  @override
  String get timePickerHourModeAnnouncement => '选择小时';

  @override
  String get timePickerMinuteModeAnnouncement => '选择分钟';

  @override
  String get anteMeridiemAbbreviation => '上午';

  @override
  String get postMeridiemAbbreviation => '下午';
}

class _ZhMaterialLocalizationsDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const _ZhMaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture<MaterialLocalizations>(
        const _ZhMaterialLocalizations(),
      );

  @override
  bool shouldReload(
    covariant LocalizationsDelegate<MaterialLocalizations> old,
  ) => false;
}

/// 设置页的“校园账号”面板。
///
/// 认证状态完全来自统一认证协调器：数智人大与微人大各自独立，
/// 职业规划平台的授权状态单独展示。这里不出现 JWT、Cookie、
/// 接口名或功能开关编号等技术细节。
class _UnifiedAccountSettings extends ConsumerStatefulWidget {
  const _UnifiedAccountSettings({
    required this.loggedIn,
    required this.onLogout,
    required this.onAuthChanged,
    required this.onOpenDeveloperLogin,
  });

  final bool loggedIn;
  final Future<void> Function()? onLogout;
  final VoidCallback onAuthChanged;
  final VoidCallback onOpenDeveloperLogin;

  @override
  ConsumerState<_UnifiedAccountSettings> createState() =>
      _UnifiedAccountSettingsState();
}

class _UnifiedAccountSettingsState
    extends ConsumerState<_UnifiedAccountSettings> {

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(unifiedAuthProvider.notifier).refresh());
    });
  }

  String _formatLocal(DateTime? value) {
    if (value == null) return '—';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${value.month}月${value.day}日 ${two(value.hour)}:${two(value.minute)}';
  }

  Color _stateColor(ColorScheme scheme, PlatformAuthView view) {
    if (view.authenticated) return const Color(0xFF16A34A);
    if (view.needsAttention) return scheme.error;
    if (view.offline) return const Color(0xFFD97706);
    return scheme.onSurfaceVariant;
  }


  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final view = ref.watch(unifiedAuthProvider);
    final my = view.my;
    final v = view.v;

    if (view.loading && !view.hasAccount && !my.authenticated) {
      return const _SettingsGroup(
        padding: EdgeInsets.all(20),
        child: SizedBox(
          height: 84,
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    }

    final expiredPlatforms = [
      if (my.needsAttention || my.state == 'signedOut') '数智',
      if (v.needsAttention || v.state == 'signedOut') '微',
    ].join('、');
    final careerLabel = view.careerAuthorized
        ? '已授权'
        : (view.careerState == 'authorizationInvalid' ? '授权失效' : '未授权');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SectionTitle(title: '校园账号', icon: Icons.badge_rounded),
        const SizedBox(height: 12),
        _SettingsGroup(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor: scheme.primary.withValues(alpha: .12),
                child: Icon(
                  Icons.person_rounded,
                  size: 24,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '学号',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurface.withValues(alpha: .5),
                      ),
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      view.maskedAccount.isEmpty
                          ? (view.account.isEmpty ? '未绑定' : view.account)
                          : view.maskedAccount,
                      key: const ValueKey('settings_account_student_id'),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        letterSpacing: .5,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SegmentedSettingsGroup(
          children: [
            _AccountStatusRow(
              key: const ValueKey('settings_account_my'),
              title: '数智',
              stateText: my.label,
              stateColor: _stateColor(scheme, my),
              subtitle: my.errorMessage,
              details: [
                ('上次认证', _formatLocal(view.lastActiveAuthLocal)),
                ('下次认证', _formatLocal(view.nextReauthLocal)),
              ],
              actionLabel: my.authenticated || my.needsAttention
                  ? '重新验证'
                  : '去登录',
              onAction: () => requestAuthDeepLink(const AuthDeepLinkTarget(route:'reauth')),
            ),
            _AccountStatusRow(
              key: const ValueKey('settings_account_v'),
              title: '微',
              stateText: v.offline ? '登录状态待确认' : v.label,
              stateColor: _stateColor(scheme, v),
              subtitle: v.errorMessage,
              details: [('职业规划平台', careerLabel)],
              actionLabel: v.authenticated || v.needsAttention || v.sessionSaved
                  ? '重新验证'
                  : '去登录',
              onAction: () => requestAuthDeepLink(const AuthDeepLinkTarget(route:'reauth')),
            ),
            if (!view.secureStorageAvailable)
              const _SettingsNoteRow(
                icon: Icons.warning_amber_rounded,
                text: '请开启系统安全存储，以便保存登录信息。',
              ),
          ],
        ),
        if (view.needsReauth ||
            (view.hasAccount && expiredPlatforms.isNotEmpty)) ...[
          const SizedBox(height: 12),
          _SettingsGroup(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(Icons.schedule_rounded, size: 20, color: scheme.error),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    view.needsReauth
                        ? '校园账号需要重新登录，成绩、排名、课表与讲座的自动更新已暂停。'
                        : '$expiredPlatforms登录已失效，相关数据暂时无法更新。你仍可查看本地缓存，或手动重新登录。',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 24),
        if (widget.loggedIn)
          FilledButton.icon(
            key: const ValueKey('settings_account_logout'),
            onPressed: widget.onLogout == null
                ? null
                : () => unawaited(widget.onLogout!()),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC62828),
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(50),
              shape: const StadiumBorder(),
            ),
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: const Text('退出登录'),
          ),
      ],
    );
  }
}

class _AccountStatusRow extends StatelessWidget {
  const _AccountStatusRow({
    super.key,
    required this.title,
    required this.stateText,
    required this.stateColor,
    required this.actionLabel,
    required this.onAction,
    this.subtitle,
    this.details = const [],
  });

  final String title;
  final String stateText;
  final Color stateColor;
  final String? subtitle;
  final List<(String, String)> details;
  final String actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: stateColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    stateText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: stateColor,
                    ),
                  ),
                ],
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  style: TextStyle(fontSize: 12, color: scheme.error),
                ),
              ],
              for (final entry in details) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: Text(
                        entry.$1,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurface.withValues(alpha: .55),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        entry.$2,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: onAction,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    actionLabel,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsNoteRow extends StatelessWidget {
  const _SettingsNoteRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: const Color(0xFFD97706)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
