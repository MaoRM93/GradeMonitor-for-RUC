library;

import '../storage/app_prefs_storage.dart';

import 'dart:async';
import '../../core/service/nav_signal.dart';

import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/service/schedule/schedule_widget_bridge.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/notification_service.dart';

final AppLogger _logger = AppLogger('backend.service.auth_reminder');

/// 认证提醒服务（单例）。
class AuthReminderService {
  AuthReminderService({
    UnifiedAuthService? auth,
    NotificationService? notifications,
    ScheduleWidgetBridge? bridge,
  }) : _auth = auth ?? UnifiedAuthService.instance,
       _notifications = notifications ?? NotificationService(),
       _bridge = bridge ?? ScheduleWidgetBridge();

  static final AuthReminderService instance = AuthReminderService();

  static const reauthTitle = '数智人大登录即将到期';
  static const reauthBody = '登录满 7 天后将暂停监控，请前往设置重新登录数智人大。';
  static const _hours = [144, 156];
  static String _key(int slot) => 'scheduled_auth_reminder_$slot';

  final UnifiedAuthService _auth;
  final NotificationService _notifications;
  final ScheduleWidgetBridge _bridge;

  Timer? _dueTimer;
  bool _notifiedThisSession = false;

  /// 可注入的时钟（测试用）。
  DateTime Function() clock = DateTime.now;

  /// 可注入的投递实现（测试用）；为空时走 [NotificationService]。
  Future<void> Function(String title, String body, String payload)?
  deliverOverride;

  /// 登录成功后调用：重算下次提醒时间并登记应用内定时器。
  Future<void> onLoginSuccess() async {
    _notifiedThisSession = false;
    _reschedule();
    await _bridge.cancelAuthNotifications();
    try {
      if (deliverOverride == null) await _notifications.cancelAuth();
    } catch (_) {}
    final record = _auth.loadRecord();
    final last = record.lastActiveAuthUtc;
    if (last == null || deliverOverride != null) return;
    for (var i = 0; i < _hours.length; i++) {
      final due = last.add(Duration(hours: _hours[i]));
      if (await _notifications.scheduleAuth(
        due,
        reauthTitle,
        reauthBody,
        slot: i,
      )) {
        AppPrefsStorage.write(_key(i), record.cycleId);
      }
    }
  }

  Future<AuthCheckResult> check({bool allowNotify = true}) async {
    final record = _auth.loadRecord();
    final now = clock().toUtc();
    final last = record.lastActiveAuthUtc;
    if (record.account.isEmpty || last == null) return AuthCheckResult.none;
    if (AuthPolicy.isReauthDue(last, nowUtc: now)) {
      // 启动时由导航层判断，运行中由本周期的计时器或恢复检查触发一次。
      if (_dueTimer != null) {
        dispose();
        requestAuthDeepLink(const AuthDeepLinkTarget(route: 'reauth'));
      }
      return AuthCheckResult.due;
    }
    _reschedule();
    final slot = _hours.lastIndexWhere(
      (h) => now.difference(last).inHours >= h,
    );
    if (!allowNotify || slot < 0) return AuthCheckResult.ok;
    final due = last.add(Duration(hours: _hours[slot]));
    if (record.lastReminderCycle == record.cycleId &&
        record.lastReminderUtc?.isBefore(due) == false)
      return AuthCheckResult.ok;
    _auth.saveRecord(
      record.copyWith(lastReminderCycle: record.cycleId, lastReminderUtc: now),
    );
    if (deliverOverride != null ||
        AppPrefsStorage.read(_key(slot)) != record.cycleId) {
      await _deliver(
        title: reauthTitle,
        body: reauthBody,
        payload: NotificationService.reminderPayload,
      );
    }
    _notifiedThisSession = true;
    return AuthCheckResult.notified;
  }

  /// 退出登录 / 切换账号：取消全部认证提醒。
  Future<void> cancelAll() async {
    _dueTimer?.cancel();
    _dueTimer = null;
    _notifiedThisSession = false;
    await _bridge.cancelAuthNotifications();
    try {
      if (deliverOverride == null) await _notifications.cancelAuth();
    } catch (_) {}
  }

  /// 释放资源。
  void dispose() {
    _dueTimer?.cancel();
    _dueTimer = null;
  }

  // ------------------------------------------------------------------ 内部

  Future<void> _deliver({
    required String title,
    required String body,
    required String payload,
  }) async {
    try {
      final override = deliverOverride;
      if (override != null) {
        await override(title, body, payload);
        return;
      }
      await _notifications.show(
        title,
        body,
        kind: 'auth_reauth',
        payload: payload,
      );
    } catch (error) {
      _logger.warning('认证提醒投递失败: $error');
    }
  }

  /// 登记一个指向下次到期时刻的应用内定时器（不使用轮询）。
  void _reschedule() {
    _dueTimer?.cancel();
    _dueTimer = null;
    final record = _auth.loadRecord();
    final last = record.lastActiveAuthUtc;
    if (last == null) return;
    final now = clock().toUtc();
    final target = [
      ..._hours.map((h) => last.add(Duration(hours: h))),
      AuthPolicy.nextReauthAt(last),
    ].firstWhere((t) => t.isAfter(now), orElse: () => now);
    if (!target.isAfter(now)) {
      // 已到期：交给 check() 在下一个安全时机处理，避免在这里递归提醒。
      return;
    }
    final delay = target.difference(now);
    if (delay > const Duration(days: 30)) return;
    _dueTimer = Timer(delay, () {
      if (_auth.loadRecord().cycleId != record.cycleId) return;
      unawaited(check());
    });
  }

  /// 当前是否有待触发的应用内提醒定时器（测试/诊断用）。
  bool get hasPendingTimer => _dueTimer?.isActive ?? false;

  /// 本次会话是否已经提醒过。
  bool get notifiedThisSession => _notifiedThisSession;
}

/// 一次认证状态校验的结果。
enum AuthCheckResult {
  /// 无需提醒。
  ok,

  /// 已满七天，需重新登录。
  due,

  /// 本次已投递提醒。
  notified,

  /// 没有可用的认证记录。
  none,
}
