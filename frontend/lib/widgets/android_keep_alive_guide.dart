import 'dart:io';

import 'package:flutter/material.dart';

import '../backend/service/monitor_service.dart';
import '../core/network/api_client.dart';
import '../core/service/android_platform_service.dart';
import '../core/service/feature_gate_service.dart';
import '../core/service/notification_service.dart';
import '../core/service/platform_info.dart';
import '../core/service/ui_prefs_service.dart';
import '../core/theme/app_theme.dart';
import 'expressive_switch.dart';
import 'feature_gate.dart';
import 'toast_host.dart';

/// Android 后台保活与通知权限实时检查清单。
///
/// 遵循 GradeMonitor 当前 M3 Expressive 设计规范：
/// - 分段式容器（首尾大圆角 20px，中间项小圆角 8px，项间 2px 底色缝隙）
/// - 表面色差表达层级，不使用阴影
/// - 纯线条图标（无底色块）与胶囊形态操作按钮（StadiumBorder）
/// - 从系统设置返回 App 时自动刷新权限与电池优化状态
class AndroidKeepAliveChecklist extends StatefulWidget {
  const AndroidKeepAliveChecklist({
    super.key,
    this.showChecklist = true,
    this.showForegroundToggle = false,
    this.showTestNotificationButton = false,
    this.onStatusChanged,
  });

  /// 是否展示权限与电池优化清单条目
  final bool showChecklist;

  /// 是否在清单末尾显示“后台常驻保活通知”开关
  final bool showForegroundToggle;

  /// 是否显示“发送测试通知”按钮
  final bool showTestNotificationButton;

  /// 权限或电池优化状态刷新后的回调
  final VoidCallback? onStatusChanged;

  @override
  State<AndroidKeepAliveChecklist> createState() =>
      _AndroidKeepAliveChecklistState();
}

class _AndroidKeepAliveChecklistState extends State<AndroidKeepAliveChecklist>
    with WidgetsBindingObserver {
  bool _loading = true;
  bool _notificationsEnabled = false;
  bool _ignoringBattery = false;
  bool _foregroundKeepAlive = true;
  bool _oemExpanded = false;
  bool _sendingTest = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FeatureGateService.instance.states.addListener(_onFeatureGatesChanged);
    _refreshStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FeatureGateService.instance.states.removeListener(_onFeatureGatesChanged);
    super.dispose();
  }

  void _onFeatureGatesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshStatus();
    }
  }

  Future<void> _refreshStatus() async {
    await UiPrefsService.ensureLoaded();
    final notif = await NotificationService().areAndroidNotificationsEnabled();
    if (Platform.isIOS) {
      if (!mounted) return;
      setState(() {
        _notificationsEnabled = notif;
        _ignoringBattery = true;
        _loading = false;
      });
      widget.onStatusChanged?.call();
      return;
    }
    final battery = await AndroidPlatformService.instance
        .isIgnoringBatteryOptimizations();
    final fg = UiPrefsService.readBoolPref(
      UiPrefsService.prefAndroidForegroundKeepAlive,
      fallback: true,
    );
    if (!mounted) return;
    setState(() {
      _notificationsEnabled = notif;
      _ignoringBattery = battery;
      _foregroundKeepAlive = fg;
      _loading = false;
    });
    widget.onStatusChanged?.call();
  }

  Future<void> _requestNotificationPermission() async {
    final granted = await NotificationService().requestAndroidPermission();
    if (!granted && Platform.isAndroid) {
      await AndroidPlatformService.instance.openNotificationSettings();
    }
    await _refreshStatus();
    if (!granted && mounted) {
      ToastHost().show('未开启通知权限，仍可正常查分；可在系统设置中随时允许通知');
    }
  }

  Future<void> _requestBatteryOptimization() async {
    await AndroidPlatformService.instance.requestIgnoreBatteryOptimizations();
    await _refreshStatus();
  }

  Future<void> _openAutoStart() async {
    final ok = await AndroidPlatformService.instance.openAutoStartSettings();
    if (!ok && mounted) {
      ToastHost().show('请手动在系统设置中找到 GradeMonitor 并允许后台运行');
    }
  }

  Future<void> _toggleForegroundKeepAlive(bool value) async {
    setState(() => _foregroundKeepAlive = value);
    await UiPrefsService.writeBoolPref(
      UiPrefsService.prefAndroidForegroundKeepAlive,
      value,
    );
    await MonitorService.instance.refreshAndroidBackgroundState();
    if (mounted) {
      ToastHost().show(value ? '已开启后台常驻保活通知' : '已关闭后台常驻保活通知');
    }
  }

  Future<void> _sendTestNotification() async {
    if (_sendingTest) return;
    setState(() => _sendingTest = true);
    try {
      if (!_notificationsEnabled) {
        await _requestNotificationPermission();
      }
      await ApiClient().sendTestNotification();
      if (mounted) ToastHost().show('已发送测试通知，请查看系统通知栏');
    } catch (_) {
      if (mounted) ToastHost().show('发送测试通知失败');
    } finally {
      if (mounted) setState(() => _sendingTest = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final guide = AndroidPlatformService.instance.oemGuide;

    final items = <Widget>[
      _buildCheckItem(
        cs,
        icon: Icons.notifications_outlined,
        title: '系统通知权限',
        statusText: _loading ? '检测中' : (_notificationsEnabled ? '已开启' : '未开启'),
        statusOk: _notificationsEnabled,
        subtitle: Platform.isIOS
            ? '成绩或排名更新时以横幅提醒；拒绝后仍可正常查分，可稍后开启。'
            : '成绩或排名更新时及时向手机通知栏推送提醒。',
        actionLabel: _notificationsEnabled
            ? (Platform.isIOS ? '重新检测' : '通知设置')
            : '立即开启',
        actionFilled: !_notificationsEnabled,
        onAction: _notificationsEnabled
            ? () {
                if (Platform.isIOS) {
                  _refreshStatus();
                } else {
                  AndroidPlatformService.instance.openNotificationSettings();
                }
              }
            : _requestNotificationPermission,
      ),
      if (!Platform.isIOS)
        _buildCheckItem(
          cs,
          icon: Icons.battery_saver_outlined,
          title: '忽略电池优化',
          statusText: _loading ? '检测中' : (_ignoringBattery ? '已忽略' : '建议开启'),
          statusOk: _ignoringBattery,
          subtitle: '避免息屏后系统省电机制冻结应用，显著提升定时监测的准时度。',
          actionLabel: _ignoringBattery ? '电池设置' : '一键开启',
          actionFilled: !_ignoringBattery,
          onAction: _ignoringBattery
              ? () => AndroidPlatformService.instance
                    .openBatteryOptimizationSettings()
              : _requestBatteryOptimization,
        ),
      if (!Platform.isIOS) _buildOemItem(cs, guide),
      if (!Platform.isIOS &&
          widget.showForegroundToggle &&
          (featureEnabled(FeatureGateService.flag1090AutoGrades) ||
              featureEnabled(FeatureGateService.flag1091AutoRank)))
        _buildForegroundToggleItem(cs),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showChecklist)
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(height: AppShape.gapInner),
            Material(
              color: AppShape.groupFill(cs),
              borderRadius: AppShape.segmented(
                first: i == 0,
                last: i == items.length - 1,
              ),
              clipBehavior: Clip.antiAlias,
              child: items[i],
            ),
          ],
        if (widget.showTestNotificationButton &&
            featureEnabled(FeatureGateService.flag1053Notification)) ...[
          if (widget.showChecklist) const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const ValueKey('settings_send_test_notification_btn'),
              onPressed: _sendingTest ? null : _sendTestNotification,
              icon: _sendingTest
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.notifications_active_outlined, size: 17),
              label: Text(_sendingTest ? '发送中…' : '发送一条测试通知'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildCheckItem(
    ColorScheme cs, {
    required IconData icon,
    required String title,
    required String statusText,
    required bool statusOk,
    required String subtitle,
    required String actionLabel,
    required bool actionFilled,
    required VoidCallback onAction,
  }) {
    final badgeColor = statusOk ? AppTheme.success : AppTheme.warning;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: .13),
                  borderRadius: AppShape.inner,
                ),
                child: Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: cs.onSurface.withValues(alpha: .62),
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: actionFilled
                ? FilledButton(
                    onPressed: onAction,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                    child: Text(
                      actionLabel,
                      style: const TextStyle(fontSize: 13),
                    ),
                  )
                : OutlinedButton(
                    onPressed: onAction,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: Text(
                      actionLabel,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildOemItem(ColorScheme cs, AndroidOemGuide guide) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.rocket_launch_outlined, size: 20, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '允许后台运行与自启动',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
              Text(
                guide.brandLabel.split('（').first,
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurface.withValues(alpha: .5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '当前设备：${guide.brandLabel}。部分系统会在锁屏后清理后台应用，建议放行自启动并在多任务列表加锁。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: cs.onSurface.withValues(alpha: .62),
            ),
          ),
          if (_oemExpanded) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppShape.insetFill(cs),
                borderRadius: AppShape.inner,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < guide.steps.length; i++) ...[
                    if (i > 0) const SizedBox(height: 6),
                    Text(
                      '${i + 1}. ${guide.steps[i]}',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: cs.onSurface.withValues(alpha: .82),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  InkWell(
                    onTap: () => openExternalUrl('https://dontkillmyapp.com/'),
                    child: Text(
                      '查看 dontkillmyapp.com 完整机型指南 ↗\uFE0E',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: cs.primary,
                        decoration: TextDecoration.underline,
                        decorationColor: cs.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              TextButton.icon(
                onPressed: () => setState(() => _oemExpanded = !_oemExpanded),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 34),
                ),
                icon: Icon(
                  _oemExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 18,
                ),
                label: Text(
                  _oemExpanded ? '收起步骤' : '查看本机型步骤',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              const Spacer(),
              OutlinedButton(
                onPressed: _openAutoStart,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: const Text('前往设置', style: TextStyle(fontSize: 13)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildForegroundToggleItem(ColorScheme cs) {
    return InkWell(
      onTap: () => _toggleForegroundKeepAlive(!_foregroundKeepAlive),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Icon(Icons.shield_outlined, size: 20, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '后台常驻保活通知',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '监控运行时在通知栏保留一条静默状态通知，可显著提升息屏存活率；关闭后仍会由系统定时任务兜底检查。',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.45,
                      color: cs.onSurface.withValues(alpha: .6),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            ExpressiveSwitch(
              value: _foregroundKeepAlive,
              onChanged: _toggleForegroundKeepAlive,
              height: 30,
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹出 Android 后台保活与通知配置抽屉（M3 Expressive 底部弹层）。
Future<void> showAndroidKeepAliveSheet(BuildContext context) {
  final cs = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: cs.surface,
    elevation: 0,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: AppShape.largeRadius),
    ),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      minChildSize: 0.5,
      maxChildSize: 0.94,
      builder: (ctx, scrollController) => Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: cs.onSurface.withValues(alpha: .18),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    Platform.isIOS ? '通知权限' : '后台运行与通知权限',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w500,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
              child: const AndroidKeepAliveChecklist(
                showForegroundToggle: true,
                showTestNotificationButton: true,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 仪表板顶部紧凑提醒条：当 Android 监控已开、但通知权限或电池优化未放行时显示。
class AndroidKeepAliveReminderBanner extends StatefulWidget {
  const AndroidKeepAliveReminderBanner({super.key});

  @override
  State<AndroidKeepAliveReminderBanner> createState() =>
      _AndroidKeepAliveReminderBannerState();
}

class _AndroidKeepAliveReminderBannerState
    extends State<AndroidKeepAliveReminderBanner>
    with WidgetsBindingObserver {
  bool _checked = false;
  bool _notifOk = true;
  bool _batteryOk = true;
  bool _dismissed = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      _check();
    }
  }

  @override
  void dispose() {
    if (Platform.isAndroid) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _check();
    }
  }

  Future<void> _check() async {
    final notif = await NotificationService().areAndroidNotificationsEnabled();
    final battery = await AndroidPlatformService.instance
        .isIgnoringBatteryOptimizations();
    if (!mounted) return;
    setState(() {
      _notifOk = notif;
      _batteryOk = battery;
      _checked = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid || !_checked || _dismissed) {
      return const SizedBox.shrink();
    }
    if (_notifOk && _batteryOk) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final missing = <String>[
      if (!_notifOk) '系统通知权限',
      if (!_batteryOk) '忽略电池优化',
    ].join('、');

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: .09),
        borderRadius: AppShape.outer,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.battery_saver_outlined, size: 22, color: cs.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '建议完成后台保活设置',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '尚未开启$missing，息屏后可能错过成绩提醒',
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSurface.withValues(alpha: .66),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: () async {
              await showAndroidKeepAliveSheet(context);
              await _check();
            },
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            child: const Text('去配置', style: TextStyle(fontSize: 12.5)),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _dismissed = true),
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: cs.onSurface.withValues(alpha: .45),
            ),
          ),
        ],
      ),
    );
  }
}
