import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/theme/app_theme.dart';
import '../../core/network/api_client.dart';
import '../dashboard/dashboard_page.dart';
import '../grades/grades_page.dart';
import '../scheme/scheme_page.dart';
import '../progress/progress_page.dart';
import '../settings/settings_page.dart';
import '../forwarders/notification_forwarders_page.dart';
import 'developer_login_dialog.dart';
import '../welcome/welcome_flow.dart';
import '../../core/service/feature_gate_service.dart';
import '../../core/service/platform_info.dart';
import '../../widgets/feature_gate.dart';
import '../../widgets/window_controls.dart';
import '../../widgets/beta_badge.dart';
import '../../core/service/update_service.dart';
import '../../core/service/nav_signal.dart';
import '../../core/service/session_service.dart';
import '../../providers/settings_provider.dart';

enum NavDestination {
  dashboard(icon: Icons.dashboard, label: '仪表板'),
  grades(icon: Icons.school, label: '成绩单'),
  scheme(icon: Icons.calculate, label: '方案计算'),
  progress(
    icon: Icons.checklist_rtl,
    label: '修读进度',
    flag: FeatureGateService.flag1025Progress,
    beta: true,
  ),
  forwarders(icon: Icons.send_to_mobile_outlined, label: '通知转发'),
  settings(icon: Icons.settings, label: '设置');

  final IconData icon;
  final String label;

  /// 绑定的功能组开关；为空表示不受开关控制。
  final String? flag;

  /// 是否在名称后挂 Beta 标签（功能仍在打磨、口径可能调整）。
  final bool beta;
  const NavDestination({
    required this.icon,
    required this.label,
    this.flag,
    this.beta = false,
  });
}

const _navigationGroups = <List<NavDestination>>[
  [NavDestination.dashboard, NavDestination.grades],
  [NavDestination.scheme, NavDestination.progress, NavDestination.forwarders],
  [NavDestination.settings],
];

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

/// 桌面侧栏是否启用透明玻璃表面。
///
/// 仅 macOS 使用原生 NSVisualEffectView 侧栏；Windows 使用不透明侧栏，
/// 不启用 Acrylic 等窗口背景模糊。移动端始终使用紧凑布局，不经过此分支。
bool shouldUseSidebarGlass({
  required bool isMacOS,
  required bool compact,
  required String welcomePhase,
  required bool sideNavEnabled,
}) {
  return isMacOS && !compact && welcomePhase == 'main' && sideNavEnabled;
}

class AppNavigation extends ConsumerStatefulWidget {
  const AppNavigation({super.key});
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

  /// 本会话是否已弹过“预发行版本”告警（只弹一次）
  bool _preReleasePrompted = false;

  @override
  void initState() {
    super.initState();
    // 自动检查（开启程序/每小时）发现更新 → 弹“发现新版本”
    UpdateService.updateFound.addListener(_onAutoUpdateFound);
    // 当前版本高于最新 Release → 弹“您可能在使用预发行版本”
    UpdateService.preReleaseFound.addListener(_onPreReleaseFound);
    // 设置页退出登录 → 切回欢迎向导重新登录
    SessionService.logoutSignal.addListener(_onLoggedOut);
    // 跨页面导航请求（仪表板“查看完整成绩 →”等）
    navRequest.addListener(_onNavRequest);
    // 监听远端功能遥测开关变化，确保底栏/侧栏与受控页即时启停
    FeatureGateService.instance.states.addListener(_onFeatureGatesChanged);
    // 首帧渲染后再检查欢迎页，确保 context 可用
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkWelcomeWithRetry();
      // 启动时的静默检查可能在监听挂上前已完成，补查一次
      _onAutoUpdateFound();
      _onPreReleaseFound();
    });
  }

  /// 自动检查发现新版本：欢迎流程结束后弹一次（每会话至多一次）
  void _onAutoUpdateFound() {
    final result = UpdateService.updateFound.value;
    if (result == null || _autoUpdatePrompted) return;
    if (_welcomePhase != 'main') return;
    if (!mounted) return;
    _autoUpdatePrompted = true;
    showUpdateFoundDialog(context, result);
  }

  /// 启动检查发现当前版本高于最新正式 Release：欢迎流程结束后弹一次红色告警
  void _onPreReleaseFound() {
    final result = UpdateService.preReleaseFound.value;
    if (result == null || _preReleasePrompted) return;
    if (_welcomePhase != 'main') return;
    if (!mounted) return;
    _preReleasePrompted = true;
    showPreReleaseDialog(context, result);
  }

  @override
  void dispose() {
    UpdateService.updateFound.removeListener(_onAutoUpdateFound);
    UpdateService.preReleaseFound.removeListener(_onPreReleaseFound);
    SessionService.logoutSignal.removeListener(_onLoggedOut);
    navRequest.removeListener(_onNavRequest);
    FeatureGateService.instance.states.removeListener(_onFeatureGatesChanged);
    super.dispose();
  }

  void _onFeatureGatesChanged() {
    if (mounted) setState(() {});
  }

  /// 响应跨页面导航请求：切换左侧导航目的地
  void _onNavRequest() {
    final target = navRequest.value;
    if (target == null) return;
    navRequest.value = null;
    if (!mounted) return;
    final dest = switch (target) {
      AppNavTarget.dashboard => NavDestination.dashboard,
      AppNavTarget.grades => NavDestination.grades,
      AppNavTarget.scheme => NavDestination.scheme,
      AppNavTarget.settings => NavDestination.settings,
    };
    if (dest == _currentDest) return;
    setState(() => _currentDest = dest);
  }

  /// 设置页退出登录后：回到欢迎向导，让用户重新登录
  void _onLoggedOut() {
    if (!mounted) return;
    setState(() {
      _currentDest = NavDestination.dashboard;
      _welcomePhase = 'welcome';
    });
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
          final phase = (!welcomeCompleted || showWelcomeAlways)
              ? 'welcome'
              : 'main';
          setState(() => _welcomePhase = phase);
          // 直接进主界面时，启动静默检查可能早已完成（监听回调因当时还在
          // checking 阶段被跳过），这里补触发两个告警
          if (phase == 'main') {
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
    // 后端始终未就绪：按主界面继续（与旧行为一致）
    if (mounted) {
      setState(() => _welcomePhase = 'main');
      _onAutoUpdateFound();
      _onPreReleaseFound();
    }
  }

  /// 功能组开关下线某一项后，整组可能变空；空组不渲染，否则会留下空隙。
  ///
  /// “仅查看与管理”工作模式下，通知转发没有意义（不会自动查询、不会推送），
  /// 入口一并隐藏，避免用户配置了通道却收不到任何消息。
  List<NavDestination>? _visibleGroup(int index, {required bool viewOnly}) {
    final group = _navigationGroups[index]
        .where((d) => d.flag == null || featureEnabled(d.flag!))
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
      case NavDestination.scheme:
        return const SchemePage();
      case NavDestination.progress:
        return const ProgressPage();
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
  /// 隐藏“通知转发”入口（底层功能与代码保留），只保留核心学业与设置页。
  List<NavDestination> _mobileDestinations() {
    const ordered = <NavDestination>[
      NavDestination.dashboard,
      NavDestination.grades,
      NavDestination.scheme,
      NavDestination.progress,
      NavDestination.settings,
    ];
    return ordered
        .where((d) => d.flag == null || featureEnabled(d.flag!))
        .toList();
  }

  /// 移动端导航栏使用精简短标签与线条风格图标，严格遵循当前 M3 Expressive 规范。
  String _mobileLabel(NavDestination d) => switch (d) {
    NavDestination.dashboard => '仪表板',
    NavDestination.grades => '成绩单',
    NavDestination.scheme => '方案',
    NavDestination.progress => '进度',
    NavDestination.settings => '设置',
    NavDestination.forwarders => '转发',
  };

  IconData _mobileIcon(NavDestination d, {required bool selected}) =>
      switch (d) {
        NavDestination.dashboard =>
          selected ? Icons.dashboard_rounded : Icons.dashboard_outlined,
        NavDestination.grades =>
          selected ? Icons.school_rounded : Icons.school_outlined,
        NavDestination.scheme =>
          selected ? Icons.calculate_rounded : Icons.calculate_outlined,
        NavDestination.progress => Icons.checklist_rtl_rounded,
        NavDestination.settings =>
          selected ? Icons.settings_rounded : Icons.settings_outlined,
        NavDestination.forwarders => Icons.send_to_mobile_outlined,
      };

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
                    onTap: () {
                      if (_currentDest != dest) {
                        setState(() => _currentDest = dest);
                      }
                    },
                  ),
                ),
            ],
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
    final isRucRed = ThemeController.instance.preset == ThemePreset.rucRed;
    final compact = isCompactLayout(context);
    final navigationSurface = Color.alphaBlend(
      colorScheme.primary.withValues(alpha: isDark ? .14 : .08),
      colorScheme.surfaceContainerHighest,
    );
    final railSurface = isRucRed
        ? (isDark ? const Color(0xFF681915) : const Color(0xFF941E17))
        : navigationSurface;
    final railOnSurface = isRucRed
        ? const Color(0xFFFFF7F0)
        : colorScheme.onSurface;
    final selectedSurface = isRucRed
        ? const Color(0xFFB34C44)
        : colorScheme.primary.withValues(alpha: isDark ? .24 : .15);

    final mobileDests = _mobileDestinations();
    final destFlagDisabled =
        _currentDest.flag != null && !featureEnabled(_currentDest.flag!);
    final effectiveDest =
        destFlagDisabled ||
            (compact && _currentDest == NavDestination.forwarders)
        ? NavDestination.dashboard
        : _currentDest;
    final showMobileNav =
        compact &&
        _welcomePhase == 'main' &&
        featureEnabled(FeatureGateService.flag1051SideNav);

    // Windows 侧栏不透明：屏蔽背景模糊，macOS 保持原生透明材质。
    final glass = shouldUseSidebarGlass(
      isMacOS: Platform.isMacOS,
      compact: compact,
      welcomePhase: _welcomePhase,
      sideNavEnabled: featureEnabled(FeatureGateService.flag1051SideNav),
    );
    return Scaffold(
      backgroundColor: glass ? Colors.transparent : null,
      // 自绘标题栏已移除：内容直接铺满整个窗口，
      // Windows 的最小化/最大化/关闭改为右上角悬浮胶囊（WindowControlsOverlay），
      // 窗口拖拽由顶部透明拖拽带（WindowDragStrip）接管；
      // macOS 不使用这两个浮层，继续走系统原生红绿灯与原生拖拽。
      bottomNavigationBar: showMobileNav
          ? _buildMobileBottomBar(
              destinations: mobileDests,
              activeDest: effectiveDest,
              barSurface: railSurface,
              onBarSurface: railOnSurface,
              selectedSurface: selectedSurface,
            )
          : null,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: _welcomePhase == 'checking'
                ? ColoredBox(
                    color: colorScheme.surface,
                    child: const Center(
                      child: CircularProgressIndicator(semanticsLabel: '正在启动'),
                    ),
                  )
                : _welcomePhase == 'welcome'
                // 欢迎向导占满整个窗口（iPhone 激活式逐页设置）
                ? WelcomeFlow(
                    onCompleted: () {
                      setState(() => _welcomePhase = 'main');
                      // 欢迎流程中若静默检查已发现更新/预发行，进入主界面后补弹
                      _onAutoUpdateFound();
                      _onPreReleaseFound();
                    },
                  )
                : compact
                ? _buildPage(effectiveDest)
                : Row(
                    children: [
                      // Flag-1051：左侧导航栏可被远程静默下线。
                      // 下线后内容区占满整窗，当前页面保持不变。
                      if (featureEnabled(FeatureGateService.flag1051SideNav))
                        Material(
                          type: glass
                              ? MaterialType.transparency
                              : MaterialType.canvas,
                          color: glass
                              ? null
                              : (isDark
                                    ? const Color(0xFF252525)
                                    : const Color(0xFFF3F3F3)),
                          child: SizedBox(
                            width: 212,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 48),
                                    child: Center(
                                      child: SizedBox(
                                        width: 164,
                                        child: SvgPicture.asset(
                                          'assets/grade_monitor_logo.svg',
                                          colorMapper: _LogoColorMapper(
                                            ink: isDark
                                                ? Colors.white
                                                : colorScheme.onSurface,
                                            accent: isRucRed
                                                ? const Color(0xFFE9C680)
                                                : colorScheme.primary,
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
                                              index < _navigationGroups.length;
                                              index++
                                            ) ...[
                                              if (_visibleGroup(
                                                    index,
                                                    viewOnly: viewOnly,
                                                  )
                                                  case final group?)
                                                _NavGroup(
                                                  destinations: group,
                                                  current: _currentDest,
                                                  onColor:
                                                      colorScheme.onSurface,
                                                  groupColor: Colors.white
                                                      .withValues(
                                                        alpha: isDark
                                                            ? .09
                                                            : .46,
                                                      ),
                                                  selectedColor: colorScheme
                                                      .onSurface
                                                      .withValues(
                                                        alpha: isDark
                                                            ? .16
                                                            : .10,
                                                      ),
                                                  onSelect: (dest) => setState(
                                                    () => _currentDest = dest,
                                                  ),
                                                ),
                                              if (index !=
                                                  _navigationGroups.length - 1)
                                                const SizedBox(height: 14),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 14),
                                    child: Center(
                                      child: GestureDetector(
                                        onTap: _onVersionTap,
                                        child: Text(
                                          UpdateService.VerStatus.isEmpty
                                              ? '…'
                                              : UpdateService.VerStatus,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: colorScheme.onSurface
                                                .withValues(alpha: .48),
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
                          child: _buildPage(_currentDest),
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
                Icon(destination.icon, size: 20, color: textColor),
                const SizedBox(width: 13),
                Flexible(
                  child: Text(
                    destination.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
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
                fontWeight: widget.selected ? FontWeight.w700 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
