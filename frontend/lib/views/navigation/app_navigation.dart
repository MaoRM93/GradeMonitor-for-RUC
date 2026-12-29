import 'dart:async';

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/theme/app_theme.dart';
import '../../core/network/api_client.dart';
import '../dashboard/dashboard_page.dart';
import '../grades/grades_page.dart';
import '../academic_planning/academic_planning_page.dart';
import '../activities/activities_page.dart';
import '../portal/portal_page.dart';
import '../checkin/qr_scan_page.dart';
import '../../backend/service/checkin/checkin_verifier.dart';
import '../../providers/activities_provider.dart';
import '../../providers/planning_provider.dart';
import '../../providers/timetable_provider.dart';
import '../settings/settings_page.dart';
import '../oobe/testing/oobe_test_controller.dart';
import '../forwarders/notification_forwarders_page.dart';
import 'developer_login_dialog.dart';
import '../welcome/welcome_flow.dart';
import '../welcome/agreement_consent.dart';
import '../../backend/storage/settings_storage.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/harmony_immersive_glow.dart';
import '../../widgets/window_controls.dart';
import '../../widgets/beta_badge.dart';
import '../../core/service/update_service.dart';
import '../../core/service/nav_signal.dart' hide academicPlanningTabRequest;
import '../../core/service/nav_signal.dart'
    as nav_signal
    show academicPlanningTabRequest;
import '../../core/service/session_service.dart';
import '../../backend/auth/legacy_auth_migration.dart';
import '../../backend/auth/unified_auth_service.dart';
import '../../backend/service/portal/portal_webview_service.dart';
import '../../providers/unified_auth_provider.dart';
import '../auth/force_login_page.dart';
import '../auth/reauth_page.dart';
import '../../backend/storage/app_prefs_storage.dart';
import '../../providers/settings_provider.dart';

enum NavDestination {
  dashboard(
    icon: Icons.dashboard_rounded,
    outlinedIcon: Icons.dashboard_outlined,
    label: '首页',
  ),
  grades(
    icon: Icons.school_rounded,
    outlinedIcon: Icons.school_outlined,
    label: '成绩单',
  ),
  activities(
    icon: Icons.campaign_rounded,
    outlinedIcon: Icons.campaign_outlined,
    label: '学务中心',
    flag: FeatureGateService.flag1105Activities,
  ),
  services(
    icon: Icons.apps_rounded,
    outlinedIcon: Icons.apps_outlined,
    label: '服务',
  ),
  planning(
    icon: Icons.assignment_rounded,
    outlinedIcon: Icons.assignment_outlined,
    label: '学业发展',
    beta: true,
  ),
  forwarders(
    icon: Icons.send_to_mobile_rounded,
    outlinedIcon: Icons.send_to_mobile_outlined,
    label: '通知转发',
  ),
  settings(
    icon: Icons.settings_rounded,
    outlinedIcon: Icons.settings_outlined,
    label: '设置',
  );

  final IconData icon;
  final IconData outlinedIcon;
  final String label;

  /// 绑定的功能组开关；为空表示不受开关控制。
  final String? flag;

  /// 是否在名称后挂 Beta 标签（功能仍在打磨、口径可能调整）。
  final bool beta;
  const NavDestination({
    required this.icon,
    required this.outlinedIcon,
    required this.label,
    this.flag,
    this.beta = false,
  });

  IconData iconFor({required bool selected}) => selected ? icon : outlinedIcon;
}

const _navigationGroups = <List<NavDestination>>[
  [NavDestination.dashboard, NavDestination.grades, NavDestination.activities],
  [NavDestination.planning, NavDestination.forwarders],
  [NavDestination.settings],
];

/// 导航目的地持久化键（独立于旧 settings.json，不覆盖旧设置）。
const String _navPrefsKey = 'navigation_destination';

/// 旧版本导航持久化值到新目的地的迁移映射。
NavDestination? _migrateLegacyDestination(String raw) {
  switch (raw) {
    case 'scheme':
      nav_signal.academicPlanningTabRequest.value = 'scheme';
      return NavDestination.planning;
    case 'progress':
      nav_signal.academicPlanningTabRequest.value = 'progress';
      return NavDestination.planning;
    case 'forwarders':
      return NavDestination.forwarders;
  }
  for (final d in NavDestination.values) {
    if (d.name == raw) return d;
  }
  return null;
}

/// SVG 中的黑色字形跟随明暗反相；单独标记为洋红的 i 点跟随当前主题主色。
class _LogoColorMapper extends ColorMapper {
  const _LogoColorMapper({required this.ink, required this.accent});

  final Color ink;
  final Color accent;

  @override
  Color substitute(
    String? id,
    String elementName,
    String attributeName,
    Color color,
  ) {
    if (color.toARGB32() == const Color(0xFFFF00FF).toARGB32()) {
      return accent;
    }
    if (color.toARGB32() == const Color(0xFF000000).toARGB32()) return ink;
    return color;
  }
}

class AppNavigation extends ConsumerStatefulWidget {
  const AppNavigation({super.key});

  static void Function(NavDestination)? _navigate;

  /// 供子页面请求主壳切换顶层导航标签（如从首页「全部服务」切到服务页）。
  static bool navigateTo(NavDestination dest) {
    final fn = _navigate;
    if (fn == null) return false;
    fn(dest);
    return true;
  }

  @override
  ConsumerState<AppNavigation> createState() => _AppNavigationState();
}

class _AppNavigationState extends ConsumerState<AppNavigation> {
  NavDestination _currentDest = NavDestination.dashboard;
  int _versionTapCount = 0;
  DateTime _lastVersionTap = DateTime.now();
  bool _welcomeChecked = false;

  /// 欢迎流程阶段：checking=检查中（用同色底遮挡主界面防闪烁），
  /// welcome=欢迎向导展示中，main=进入主界面
  String _welcomePhase = 'checking';

  /// 本会话是否已自动弹过“发现新版本”（避免每小时重复打扰）
  bool _autoUpdatePrompted = false;

  /// 统一认证是否已到 7 天周期，需要主动重新认证。
  bool _reauthRequired = false;
  late final AppLifecycleListener _authLifecycle;
  bool get _localGate {
    final record = UnifiedAuthService.instance.loadRecord();
    return record.account.isEmpty || UnifiedAuthService.reauthRequired();
  }

  /// 148 版本强制重新登录尚未完成（增量更新后拦截进入主界面）。
  bool _forceReloginRequired = false;

  /// 本会话是否已弹过“预发行版本”告警（只弹一次）
  bool _preReleasePrompted = false;

  late final void Function(NavDestination) _registeredNavigate;

  @override
  void initState() {
    super.initState();
    _registeredNavigate = _selectDestination;
    AppNavigation._navigate = _registeredNavigate;
    // 自动检查（开启程序/每小时）发现更新 → 弹“发现新版本”
    UpdateService.updateFound.addListener(_onAutoUpdateFound);
    // 当前版本高于最新 Release → 弹“您可能在使用预发行版本”
    UpdateService.preReleaseFound.addListener(_onPreReleaseFound);
    // 设置页退出登录 → 切回欢迎向导重新登录
    SessionService.logoutSignal.addListener(_onLoggedOut);
    // 跨页面导航请求（仪表板“查看完整成绩 →”等）
    navRequest.addListener(_onNavRequest);
    // 系统重新登录通知的深链：直接跳到重新认证页
    _authLifecycle = AppLifecycleListener(onResume: _checkReauthGate);
    authDeepLinkSignal.addListener(_onAuthDeepLink);
    // 监听远端功能遥测开关变化，确保底栏/侧栏与受控页即时启停
    FeatureGateService.instance.states.addListener(_onFeatureGatesChanged);
    OobeTestController.instance.addListener(_resumeDeferredEvents);
    _restoreLastDestination();
    // 冷启动时通知可能早于导航监听器到达，优先展示首页课表。
    if (scheduleDeepLinkSignal.value?.route == 'exam' &&
        navRequest.value == AppNavTarget.dashboard) {
      _currentDest = NavDestination.dashboard;
      navRequest.value = null;
    }
    // 首帧渲染后再检查欢迎页，确保 context 可用
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _onAuthDeepLink();
      _checkWelcomeWithRetry();
      // 启动时的静默检查可能在监听挂上前已完成，补查一次
      _onAutoUpdateFound();
      _onPreReleaseFound();
      unawaited(_checkReauthGate());
    });
  }

  /// 自动检查发现新版本：欢迎流程结束后弹一次（每会话至多一次）
  void _onAutoUpdateFound() {
    if (OobeTestController.instance.previewRunning) return;
    final result = UpdateService.updateFound.value;
    if (result == null || _autoUpdatePrompted) return;
    if (_welcomePhase != 'main') return;
    if (!mounted) return;
    _autoUpdatePrompted = true;
    showUpdateFoundDialog(context, result);
  }

  /// 启动检查发现当前版本高于最新正式 Release：欢迎流程结束后弹一次红色告警
  void _onPreReleaseFound() {
    if (OobeTestController.instance.previewRunning) return;
    final result = UpdateService.preReleaseFound.value;
    if (result == null || _preReleasePrompted) return;
    if (_welcomePhase != 'main') return;
    if (!mounted) return;
    _preReleasePrompted = true;
    showPreReleaseDialog(context, result);
  }

  @override
  void dispose() {
    _iosTabBarChannel?.setMethodCallHandler(null);
    _iosTabBarChannel = null;
    if (identical(AppNavigation._navigate, _registeredNavigate)) {
      AppNavigation._navigate = null;
    }
    OobeTestController.instance.removeListener(_resumeDeferredEvents);
    UpdateService.updateFound.removeListener(_onAutoUpdateFound);
    UpdateService.preReleaseFound.removeListener(_onPreReleaseFound);
    SessionService.logoutSignal.removeListener(_onLoggedOut);
    navRequest.removeListener(_onNavRequest);
    _authLifecycle.dispose();
    authDeepLinkSignal.removeListener(_onAuthDeepLink);
    FeatureGateService.instance.states.removeListener(_onFeatureGatesChanged);
    super.dispose();
  }

  bool _previewActive = false;
  void _resumeDeferredEvents() {
    final wasActive = _previewActive;
    _previewActive = OobeTestController.instance.previewRunning;
    if (!wasActive || _previewActive) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onNavRequest();
      _onAutoUpdateFound();
      _onPreReleaseFound();
    });
  }

  void _onFeatureGatesChanged() {
    if (mounted) setState(() {});
  }

  /// 点击系统“校园账号需要重新登录”通知后跳转到重新认证页。
  void _onAuthDeepLink() {
    final target = authDeepLinkSignal.value;
    if (target == null) return;
    authDeepLinkSignal.value = null;
    Navigator.of(context).popUntil((r) => r.isFirst);
    if (!mounted) return;
    setState(() {
      _reauthRequired = true;
    });
  }

  /// 校验统一认证是否已到 7 天周期（启动、恢复前台、深链都会走到这里）。
  Future<void> _checkReauthGate() async {
    if (!mounted || _reauthRequired || _forceReloginRequired) return;
    if (!_localGate) await ref.read(unifiedAuthProvider.notifier).refresh();
    if (mounted &&
        _welcomePhase == 'main' &&
        _localGate &&
        !_forceReloginRequired) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      setState(() => _reauthRequired = true);
    }
  }

  void _onReauthCompleted() {
    setState(() {
      _reauthRequired = false;
    });
    unawaited(ref.read(unifiedAuthProvider.notifier).refresh());
  }

  void _onForceReloginCompleted() {
    ForceReloginMigration.markCompleted();
    setState(() {
      _forceReloginRequired = false;
      _reauthRequired = false;
    });
    unawaited(ref.read(unifiedAuthProvider.notifier).refresh());
    ref.invalidate(timetableControllerProvider);
    ref.invalidate(activityControllerProvider);
    ref.read(planningOverlayProvider.notifier).reload();
    _onAutoUpdateFound();
    _onPreReleaseFound();
  }

  /// 启动时恢复上次停留的导航目的地；旧值 scheme/progress 迁移到学业规划。
  void _restoreLastDestination() {
    try {
      final raw = AppPrefsStorage.readString(_navPrefsKey);
      if (raw.isEmpty) return;
      final dest = _migrateLegacyDestination(raw);
      if (dest != null) {
        _currentDest = dest;
        if (raw == 'scheme' || raw == 'progress') {
          AppPrefsStorage.write(_navPrefsKey, dest.name);
        }
      }
    } catch (_) {
      // 偏好损坏时保持默认仪表板
    }
  }

  void _selectDestination(NavDestination dest) {
    if (_currentDest == dest) return;
    setState(() => _currentDest = dest);
    try {
      AppPrefsStorage.write(_navPrefsKey, dest.name);
    } catch (_) {
      // 偏好写入失败不影响导航
    }
  }

  /// 响应跨页面导航请求：切换左侧导航目的地
  void _onNavRequest() {
    // 内部 OOBE 预览是只读测试会话，屏蔽真实页面跳转与导航偏好写入。
    if (OobeTestController.instance.previewRunning) return;
    final target = navRequest.value;
    if (target == null) return;
    navRequest.value = null;
    if (!mounted) return;
    final dest = switch (target) {
      AppNavTarget.dashboard => NavDestination.dashboard,
      AppNavTarget.grades => isCompactLayout(context)
          ? NavDestination.planning
          : NavDestination.grades,
      AppNavTarget.scheme => NavDestination.planning,
      AppNavTarget.planning => NavDestination.planning,
      AppNavTarget.planningProgress => NavDestination.planning,
      AppNavTarget.activities => NavDestination.activities,
      AppNavTarget.forwarders => NavDestination.forwarders,
      AppNavTarget.settings => NavDestination.settings,
      AppNavTarget.careerPractice => NavDestination.activities,
      AppNavTarget.reauth => NavDestination.settings,
    };
    if (target == AppNavTarget.reauth) {
      setState(() {
        _reauthRequired = true;
      });
      return;
    }
    if (target == AppNavTarget.grades && isCompactLayout(context)) {
      nav_signal.academicPlanningTabRequest.value = 'grades';
    } else if (target == AppNavTarget.scheme) {
      nav_signal.academicPlanningTabRequest.value = 'scheme';
    } else if (target == AppNavTarget.planningProgress) {
      nav_signal.academicPlanningTabRequest.value = 'progress';
    }
    if (dest == _currentDest) return;
    _selectDestination(dest);
  }

  /// 设置页退出登录后：清理新业务内存状态并回到欢迎向导，让用户重新登录。
  void _onLoggedOut() {
    if (!mounted) return;
    // 清理课表/活动/学业规划内存状态，避免残留上一账号数据或密码仓库。
    unawaited(PortalWebViewService.instance.clearForAccountChange());
    ref.read(timetableControllerProvider.notifier).switchAccount('');
    ref.invalidate(activityServiceProvider);
    ref.invalidate(activityControllerProvider);
    ref.read(planningOverlayProvider.notifier).reload();
    setState(() {
      _currentDest = NavDestination.dashboard;
      _welcomePhase = 'welcome';
    });
    try {
      AppPrefsStorage.write(_navPrefsKey, NavDestination.dashboard.name);
    } catch (_) {}
  }

  /// 带重试的欢迎页检查（后端可能需要几秒才启动完毕）
  Future<void> _checkWelcomeWithRetry() async {
    if (_welcomeChecked) return;
    const maxRetries = 20;
    const retryDelay = Duration(milliseconds: 500);

    for (int i = 0; i < maxRetries; i++) {
      try {
        final api = ApiClient();
        final resp = await api.getWelcomeStatus();
        final data = resp.data as Map<String, dynamic>;
        final welcomeCompleted = data['welcome_completed'] as bool? ?? false;
        final showWelcomeAlways = data['show_welcome_always'] as bool? ?? false;

        _welcomeChecked = true;

        if (mounted) {
          // 检查完成后一次性决定去向，避免主界面先渲染再被欢迎页覆盖
          final forceRelogin = ForceReloginMigration.needsRelogin();
          final phase = AgreementConsent.phase(
            completed: welcomeCompleted,
            always: showWelcomeAlways,
          );
          setState(() {
            _welcomePhase = phase;
            _forceReloginRequired = phase != 'welcome' && forceRelogin;
          });
          // 直接进主界面时，启动静默检查可能早已完成（监听回调因当时还在
          // checking 阶段被跳过），这里补触发两个告警
          if (phase == 'main' && !forceRelogin) {
            if (_localGate) setState(() => _reauthRequired = true);
            _onAutoUpdateFound();
            _onPreReleaseFound();
          }
        }
        return; // 成功，退出重试
      } catch (_) {
        // 后端未就绪，继续重试
        if (i < maxRetries - 1) {
          await Future.delayed(retryDelay);
        }
      }
    }
    // 接口未就绪时仍从本地检查协议，不能绕过确认。
    if (mounted) {
      final forceRelogin = ForceReloginMigration.needsRelogin();
      final phase = AgreementConsent.phase(
        completed: SettingsStorage.loadSettings()['welcome_completed'] == true,
      );
      setState(() {
        _welcomePhase = phase;
        _forceReloginRequired = phase != 'welcome' && forceRelogin;
      });
      if (phase != 'main') return;
      if (!forceRelogin) {
        if (_localGate) setState(() => _reauthRequired = true);
        _onAutoUpdateFound();
        _onPreReleaseFound();
      }
    }
  }

  /// 功能组开关下线某一项后，整组可能变空；空组不渲染，否则会留下空隙。
  ///
  /// “仅查看与管理”工作模式下，通知转发没有意义（不会自动查询、不会推送），
  /// 入口一并隐藏，避免用户配置了通道却收不到任何消息。
  bool _isDestEnabled(NavDestination d) {
    if (d.flag != null && !featureEnabled(d.flag!)) return false;
    if (d == NavDestination.planning) {
      // 修读进度与方案计算全部关闭时才隐藏“学业规划”，避免误屏蔽方案计算（811/82）。
      final progressOn = featureEnabled(FeatureGateService.flag1025Progress);
      final schemeOn =
          featureEnabled(FeatureGateService.flag1020SchemeChooser) ||
          featureEnabled(FeatureGateService.flag1021CoreCard) ||
          featureEnabled(FeatureGateService.flag1022Inputs) ||
          featureEnabled(FeatureGateService.flag1023Result);
      return progressOn || schemeOn;
    }
    return true;
  }

  List<NavDestination>? _visibleGroup(int index, {required bool viewOnly}) {
    final group = _navigationGroups[index]
        .where(_isDestEnabled)
        .where((d) => !(viewOnly && d == NavDestination.forwarders))
        .toList();
    return group.isEmpty ? null : group;
  }

  Widget _buildPage(NavDestination dest) {
    switch (dest) {
      case NavDestination.dashboard:
        return const DashboardPage();
      case NavDestination.grades:
        return const GradesPage();
      case NavDestination.activities:
        return ActivitiesPage(
          embedded: true,
          onScanQr: featureEnabled(FeatureGateService.flag1109QrRecognition)
              ? (aid) {
                  // 联动当前已加载的活动列表与我的报名记录，向 CheckinVerifier 提供真实上下文。
                  showQrScanDialog(
                    context,
                    options: QrScanOptions(
                      contextProvider: (scannedAid) async {
                        final actState = ref.read(activityControllerProvider);
                        final targetAid = scannedAid.isNotEmpty
                            ? scannedAid
                            : aid;
                        final match = actState.activities
                            .where((a) => a.aid == targetAid)
                            .firstOrNull;
                        final myMatch = actState.myItems
                            .where((m) => m.aid == targetAid)
                            .firstOrNull;
                        final registered =
                            (match?.isRegistered ?? false) ||
                            (myMatch != null) ||
                            actState.subscription.joinedAids.contains(
                              targetAid,
                            );
                        final signed =
                            (match?.attended ?? false) ||
                            (myMatch?.signedIn ?? false);
                        return CheckinContext(
                          now: DateTime.now(),
                          registered: (match != null || myMatch != null)
                              ? registered
                              : null,
                          alreadySigned: (match != null || myMatch != null)
                              ? signed
                              : null,
                          activityStart: match?.startTime ?? myMatch?.startTime,
                          activityEnd: match?.endTime ?? myMatch?.endTime,
                        );
                      },
                    ),
                  );
                }
              : null,
        );
      case NavDestination.services:
        return const PortalPage(embedded: true);
      case NavDestination.planning:
        return const AcademicPlanningPage();
      case NavDestination.forwarders:
        return const NotificationForwardersPage();
      case NavDestination.settings:
        return const SettingsPage();
    }
  }

  void _onVersionTap() {
    // 已启用的设备不再重复弹出登录探测（也不应触发钥匙串访问）。
    if (developerOptionsEnabled.value) {
      requestNav(AppNavTarget.settings);
      return;
    }
    final now = DateTime.now();
    // Reset if more than 1 second since last tap
    if (now.difference(_lastVersionTap).inMilliseconds > 1000) {
      _versionTapCount = 0;
    }
    _lastVersionTap = now;
    _versionTapCount++;
    if (_versionTapCount >= 5) {
      _versionTapCount = 0;
      _showDeveloperUnlockDialog();
    }
  }

  void _showDeveloperUnlockDialog() {
    final api = ApiClient();
    showDialog(
      context: context,
      builder: (ctx) => DeveloperLoginDialog(api: api),
    );
  }

  /// 移动端底部导航栏可见目的地列表：
  /// 仅在移动端将“成绩单”并入“学业”首标签，并在“讲座”与“学业”之间加入“服务”（桌面端侧栏不受影响）。
  List<NavDestination> _mobileDestinations() {
    const ordered = <NavDestination>[
      NavDestination.dashboard,
      NavDestination.activities,
      NavDestination.services,
      NavDestination.planning,
      NavDestination.settings,
    ];
    return ordered.where(_isDestEnabled).toList();
  }

  /// 移动端导航栏使用精简短标签，严格遵循当前 M3 Expressive 规范。
  String _mobileLabel(NavDestination d) => switch (d) {
    NavDestination.dashboard => '首页',
    NavDestination.grades => '成绩单',
    NavDestination.activities => '讲座',
    NavDestination.services => '服务',
    NavDestination.planning => '学业',
    NavDestination.settings => '设置',
    NavDestination.forwarders => '转发',
  };

  IconData _mobileIcon(NavDestination d, {required bool selected}) =>
      d.iconFor(selected: selected);

  MethodChannel? _iosTabBarChannel;
  String _lastIosTabBarSig = '';
  bool _iosTabBarSyncInFlight = false;
  String? _pendingIosTabBarSig;
  Map<String, dynamic>? _pendingIosTabBarPayload;
  int _iosTabBarFailCount = 0;
  bool _iosTabBarFallbackToFlutter = false;

  Future<void> _flushIosTabBarSync(MethodChannel channel) async {
    if (_iosTabBarSyncInFlight) return;
    _iosTabBarSyncInFlight = true;
    try {
      while (mounted &&
          identical(_iosTabBarChannel, channel) &&
          _pendingIosTabBarSig != null &&
          _pendingIosTabBarSig != _lastIosTabBarSig &&
          !_iosTabBarFallbackToFlutter) {
        final sig = _pendingIosTabBarSig!;
        final payload = _pendingIosTabBarPayload!;
        try {
          await channel
              .invokeMethod<void>('update', payload)
              .timeout(const Duration(seconds: 2));
          if (mounted && identical(_iosTabBarChannel, channel)) {
            _lastIosTabBarSig = sig;
            _iosTabBarFailCount = 0;
          }
        } catch (_) {
          _iosTabBarFailCount++;
          if (_iosTabBarFailCount >= 3) {
            if (mounted) {
              setState(() => _iosTabBarFallbackToFlutter = true);
            } else {
              _iosTabBarFallbackToFlutter = true;
            }
            break;
          }
          break;
        }
      }
    } finally {
      _iosTabBarSyncInFlight = false;
    }
  }

  String _iosSymbol(NavDestination d, {required bool selected}) => switch (d) {
    NavDestination.dashboard => selected ? 'square.grid.2x2.fill' : 'square.grid.2x2',
    NavDestination.grades => selected ? 'doc.text.fill' : 'doc.text',
    NavDestination.activities => selected ? 'megaphone.fill' : 'megaphone',
    NavDestination.services => selected ? 'square.grid.3x3.fill' : 'square.grid.3x3',
    NavDestination.planning => selected ? 'graduationcap.fill' : 'graduationcap',
    NavDestination.settings => selected ? 'gearshape.fill' : 'gearshape',
    NavDestination.forwarders => selected ? 'arrow.triangle.branch' : 'arrow.triangle.branch',
  };

  Map<String, dynamic> _iosTabBarPayload(
    List<NavDestination> destinations,
    NavDestination activeDest,
  ) => <String, dynamic>{
    'selectedId': activeDest.name,
    'items': [
      for (final d in destinations)
        <String, String>{
          'id': d.name,
          'label': _mobileLabel(d),
          'symbol': _iosSymbol(d, selected: false),
          'selectedSymbol': _iosSymbol(d, selected: true),
        },
    ],
  };

  Widget _buildIosLiquidTabBar({
    required List<NavDestination> destinations,
    required NavDestination activeDest,
  }) {
    if (_iosTabBarFallbackToFlutter) {
      return NavigationBar(
        selectedIndex: destinations.indexOf(activeDest).clamp(0, destinations.length - 1),
        onDestinationSelected: (idx) => _selectDestination(destinations[idx]),
        destinations: [
          for (final d in destinations)
            NavigationDestination(
              icon: Icon(_mobileIcon(d, selected: false)),
              selectedIcon: Icon(_mobileIcon(d, selected: true)),
              label: _mobileLabel(d),
            ),
        ],
      );
    }
    final payload = _iosTabBarPayload(destinations, activeDest);
    final sig = '${activeDest.name}|${destinations.map((d) => d.name).join(',')}';
    final channel = _iosTabBarChannel;
    if (channel != null && sig != _lastIosTabBarSig) {
      _pendingIosTabBarSig = sig;
      _pendingIosTabBarPayload = payload;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_iosTabBarChannel, channel)) {
          unawaited(_flushIosTabBarSync(channel));
        }
      });
    }
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return SizedBox(
      height: kBottomNavigationBarHeight + bottomInset,
      child: UiKitView(
        viewType: 'com.grademonitor.app/ios_tab_bar',
        creationParams: payload,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: (viewId) {
          _iosTabBarChannel?.setMethodCallHandler(null);
          final ch = MethodChannel('com.grademonitor.app/ios_tab_bar_$viewId');
          _iosTabBarChannel = ch;
          _lastIosTabBarSig = sig;
          _pendingIosTabBarSig = null;
          _pendingIosTabBarPayload = null;
          _iosTabBarFailCount = 0;
          ch.setMethodCallHandler((call) async {
            if (!mounted || !identical(_iosTabBarChannel, ch)) return;
            if (call.method == 'onSelect' && call.arguments is String) {
              final id = call.arguments as String;
              for (final d in NavDestination.values) {
                if (d.name == id) {
                  _selectDestination(d);
                  break;
                }
              }
            }
          });
        },
      ),
    );
  }

  /// HarmonyOS 手机竖屏沉浸光感悬浮底部导航栏（纯 Dart 自绘近似 HDS 效果）。
  Widget _buildOhosGlowTabBar({
    required List<NavDestination> destinations,
    required NavDestination activeDest,
  }) {
    final currentIndex = destinations.indexOf(activeDest);
    return HarmonyImmersiveGlowNavigationBar(
      currentIndex: currentIndex >= 0 ? currentIndex : 0,
      onTap: (index) {
        if (index >= 0 && index < destinations.length) {
          _selectDestination(destinations[index]);
        }
      },
      materialLevel: HarmonyGlowMaterialLevel.gentle,
      items: destinations
          .map(
            (dest) => HarmonyGlowNavigationItem(
              icon: Icon(dest.outlinedIcon),
              activeIcon: Icon(dest.icon),
              label: dest.label,
            ),
          )
          .toList(growable: false),
    );
  }

  Widget _buildMobileBottomBar({
    required List<NavDestination> destinations,
    required NavDestination activeDest,
    required Color barSurface,
    required Color onBarSurface,
    required Color selectedSurface,
  }) {
    return Material(
      elevation: 0,
      color: barSurface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Row(
            children: [
              for (final dest in destinations)
                Expanded(
                  child: _MobileNavItem(
                    icon: _mobileIcon(dest, selected: dest == activeDest),
                    label: _mobileLabel(dest),
                    selected: dest == activeDest,
                    onColor: onBarSurface,
                    selectedColor: selectedSurface,
                    onTap: () => _selectDestination(dest),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileLeftRail({
    required List<NavDestination> destinations,
    required NavDestination activeDest,
    required Color barSurface,
    required Color onBarSurface,
    required Color selectedSurface,
  }) {
    return Material(
      elevation: 0,
      color: barSurface,
      child: SafeArea(
        right: false,
        child: SizedBox(
          width: 76,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final dest in destinations)
                  Expanded(
                    child: Center(
                      child: _MobileNavItem(
                        icon: _mobileIcon(dest, selected: dest == activeDest),
                        label: _mobileLabel(dest),
                        selected: dest == activeDest,
                        onColor: onBarSurface,
                        selectedColor: selectedSurface,
                        onTap: () => _selectDestination(dest),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final viewOnly = ref.watch(settingsProvider).workMode == 'view';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final compact = isCompactLayout(context);
    final useMobileMenu = isMobilePlatform;
    final tones = Theme.of(context).backgrounds;
    final railSurface = tones.navigationSurface;
    final railOnSurface = colorScheme.onSurface;
    final selectedSurface = tones.selectedSurface;

    final mobileDests = _mobileDestinations();
    final destFlagDisabled = !_isDestEnabled(_currentDest);
    final effectiveDest =
        destFlagDisabled ||
            (useMobileMenu &&
                (_currentDest == NavDestination.forwarders ||
                    _currentDest == NavDestination.grades))
        ? (useMobileMenu && _currentDest == NavDestination.grades
              ? NavDestination.planning
              : NavDestination.dashboard)
        : _currentDest;
    final showMobileNav =
        useMobileMenu &&
        compact &&
        _welcomePhase == 'main' &&
        !_forceReloginRequired &&
        !_reauthRequired &&
        featureEnabled(FeatureGateService.flag1051SideNav);
    final showMobileLeftRail =
        useMobileMenu &&
        !compact &&
        _welcomePhase == 'main' &&
        !_forceReloginRequired &&
        !_reauthRequired &&
        featureEnabled(FeatureGateService.flag1051SideNav);

    final overlayStyle =
        (isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: railSurface,
              systemNavigationBarIconBrightness: isDark
                  ? Brightness.light
                  : Brightness.dark,
              statusBarIconBrightness: isDark
                  ? Brightness.light
                  : Brightness.dark,
              statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
            );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        extendBody: (Platform.isIOS || isOhosPlatform) && showMobileNav,
        // 自绘标题栏已移除：内容直接铺满整个窗口，
        // Windows 的最小化/最大化/关闭改为右上角悬浮胶囊（WindowControlsOverlay），
        // 窗口拖拽由顶部透明拖拽带（WindowDragStrip）接管；
        // macOS 不使用这两个浮层，继续走系统原生红绿灯与原生拖拽。
        bottomNavigationBar: showMobileNav
            ? (Platform.isIOS
                  ? _buildIosLiquidTabBar(
                      destinations: mobileDests,
                      activeDest: effectiveDest,
                    )
                  : isOhosPlatform
                  ? _buildOhosGlowTabBar(
                      destinations: mobileDests,
                      activeDest: effectiveDest,
                    )
                  : _buildMobileBottomBar(
                      destinations: mobileDests,
                      activeDest: effectiveDest,
                      barSurface: railSurface,
                      onBarSurface: railOnSurface,
                      selectedSurface: selectedSurface,
                    ))
            : null,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: _welcomePhase == 'checking'
                  ? ColoredBox(
                      color: tones.background,
                      child: const Center(
                        child: CircularProgressIndicator(
                          semanticsLabel: '正在启动',
                        ),
                      ),
                    )
                  : _welcomePhase == 'welcome' || _welcomePhase == 'agreement'
                  // 欢迎向导占满整个窗口（iPhone 激活式逐页设置）
                  ? WelcomeFlow(
                      agreementOnly: _welcomePhase == 'agreement',
                      onCompleted: () {
                        setState(() {
                          _welcomePhase = 'main';
                          _reauthRequired = _localGate;
                        });
                        // 欢迎流程中若静默检查已发现更新/预发行，进入主界面后补弹
                        _onAutoUpdateFound();
                        _onPreReleaseFound();
                      },
                    )
                  // 148 版本起强制重新登录（增量更新用户不可跳过，直至完成登录）
                  : _forceReloginRequired
                  ? ForceLoginPage(onCompleted: _onForceReloginCompleted)
                  // 7 天周期到期：强制回到统一重新认证页
                  : _reauthRequired
                  ? ReauthPage(onCompleted: _onReauthCompleted)
                  : showMobileLeftRail
                  ? Row(
                      children: [
                        _buildMobileLeftRail(
                          destinations: mobileDests,
                          activeDest: effectiveDest,
                          barSurface: railSurface,
                          onBarSurface: railOnSurface,
                          selectedSurface: selectedSurface,
                        ),
                        Expanded(
                          child: effectiveDest == NavDestination.services ||
                                  effectiveDest == NavDestination.dashboard
                              ? EmbeddedContentNavigator(
                                  key: ValueKey(effectiveDest),
                                  child: _buildPage(effectiveDest),
                                )
                              : _buildPage(effectiveDest),
                        ),
                      ],
                    )
                  : compact
                  ? (effectiveDest == NavDestination.services ||
                            effectiveDest == NavDestination.dashboard
                        ? EmbeddedContentNavigator(
                            key: ValueKey(effectiveDest),
                            child: _buildPage(effectiveDest),
                          )
                        : _buildPage(effectiveDest))
                  : Row(
                      children: [
                        // Flag-1051：左侧导航栏可被远程静默下线。
                        // 下线后内容区占满整窗，当前页面保持不变。
                        if (featureEnabled(FeatureGateService.flag1051SideNav))
                          Material(
                            color: railSurface,
                            child: SizedBox(
                              width: 212,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(top: 48),
                                      child: Center(
                                        child: SizedBox(
                                          width: 164,
                                          child: SvgPicture.asset(
                                            'assets/grade_monitor_logo.svg',
                                            colorMapper: _LogoColorMapper(
                                              ink: colorScheme.onSurface,
                                              accent: colorScheme.primary,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 66),
                                    Expanded(
                                      child: Transform.translate(
                                        offset: const Offset(0, -58),
                                        child: Center(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              for (
                                                var index = 0;
                                                index <
                                                    _navigationGroups.length;
                                                index++
                                              ) ...[
                                                if (_visibleGroup(
                                                      index,
                                                      viewOnly: viewOnly,
                                                    )
                                                    case final group?) ...[
                                                  _NavGroup(
                                                    destinations: group,
                                                    current: effectiveDest,
                                                    onColor: railOnSurface,
                                                    groupColor:
                                                        colorScheme.surface,
                                                    selectedColor:
                                                        selectedSurface,
                                                    onSelect:
                                                        _selectDestination,
                                                  ),
                                                  if (index !=
                                                      _navigationGroups.length -
                                                          1)
                                                    const SizedBox(height: 14),
                                                ],
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 14,
                                      ),
                                      child: Center(
                                        child: GestureDetector(
                                          onTap: _onVersionTap,
                                          behavior: HitTestBehavior.opaque,
                                          child: DefaultTextStyle.merge(
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: colorScheme.onSurface
                                                  .withValues(alpha: .48),
                                            ),
                                            child: ValueListenableBuilder<bool>(
                                              valueListenable:
                                                  UpdateService.isBetaBuild,
                                              builder: (_, beta, _) => Stack(
                                                alignment: Alignment.center,
                                                children: [
                                                  // 两种状态都保留 Release 的点击宽度。
                                                  Visibility(
                                                    visible: !beta,
                                                    maintainSize: true,
                                                    maintainAnimation: true,
                                                    maintainState: true,
                                                    child: const Text(
                                                      'Release',
                                                    ),
                                                  ),
                                                  if (beta) const Text('Beta'),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        Expanded(
                          child: ColoredBox(
                            color: Theme.of(context).scaffoldBackgroundColor,
                            child: effectiveDest == NavDestination.dashboard
                                ? const EmbeddedContentNavigator(
                                    child: DashboardPage(),
                                  )
                                : _buildPage(effectiveDest),
                          ),
                        ),
                      ],
                    ),
            ),
            // 顶部透明拖拽带：拖动移窗 / 双击最大化（Windows 专用）
            const WindowDragStrip(),
            // 右上角悬浮的最小化 / 最大化 / 关闭（Windows 专用）
            const WindowControlsOverlay(),
          ],
        ),
      ),
    );
  }
}

class _NavGroup extends StatelessWidget {
  const _NavGroup({
    required this.destinations,
    required this.current,
    required this.onColor,
    required this.groupColor,
    required this.selectedColor,
    required this.onSelect,
  });

  final List<NavDestination> destinations;
  final NavDestination current;
  final Color onColor;
  final Color groupColor;
  final Color selectedColor;
  final ValueChanged<NavDestination> onSelect;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var index = 0; index < destinations.length; index++) ...[
          _NavItem(
            destination: destinations[index],
            selected: current == destinations[index],
            first: index == 0,
            last: index == destinations.length - 1,
            onColor: onColor,
            groupColor: groupColor,
            selectedColor: selectedColor,
            onTap: () => onSelect(destinations[index]),
          ),
          if (index != destinations.length - 1) const SizedBox(height: 4),
        ],
      ],
    );
  }
}

class _NavItem extends StatelessWidget {
  final NavDestination destination;
  final bool selected;
  final bool first;
  final bool last;
  final Color onColor;
  final Color groupColor;
  final Color selectedColor;
  final VoidCallback onTap;
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.first,
    required this.last,
    required this.onColor,
    required this.groupColor,
    required this.selectedColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = AppShape.segmented(first: first, last: last);
    final textColor = selected ? onColor : onColor.withValues(alpha: .68);
    return Material(
      color: selected ? selectedColor : groupColor,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        splashColor: onColor.withValues(alpha: .10),
        highlightColor: onColor.withValues(alpha: .05),
        child: SizedBox(
          height: 62,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(
                  destination.iconFor(selected: selected),
                  size: 20,
                  color: textColor,
                ),
                const SizedBox(width: 13),
                Flexible(
                  child: Text(
                    destination.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                      color: textColor,
                    ),
                  ),
                ),
                if (destination.beta &&
                    featureEnabled(
                      FeatureGateService.flag1056ProgressBetaBadge,
                    )) ...[
                  const SizedBox(width: 6),
                  const BetaBadge(
                    fontSize: 9,
                    padding: EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 移动端底部导航单项：与桌面侧栏共享表面与选中胶囊语义，无阴影。
/// 按压反馈仅作用于图标处的小胶囊，不渲染包裹整项的外层大水波纹。
class _MobileNavItem extends StatefulWidget {
  const _MobileNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onColor,
    required this.selectedColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final Color onColor;
  final Color selectedColor;
  final VoidCallback onTap;

  @override
  State<_MobileNavItem> createState() => _MobileNavItemState();
}

class _MobileNavItemState extends State<_MobileNavItem> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.selected
        ? widget.onColor
        : widget.onColor.withValues(alpha: .66);
    final pillColor = widget.selected
        ? (_pressed
              ? Color.alphaBlend(
                  widget.onColor.withValues(alpha: .08),
                  widget.selectedColor,
                )
              : widget.selectedColor)
        : (_pressed
              ? widget.onColor.withValues(alpha: .10)
              : Colors.transparent);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onTapDown: (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedScale(
              scale: _pressed ? .92 : 1.0,
              duration: Duration(milliseconds: _pressed ? 80 : 210),
              curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.selected ? 16 : 14,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: pillColor,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Icon(widget.icon, size: 21, color: fg),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: widget.selected ? FontWeight.w500 : FontWeight.w400,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
