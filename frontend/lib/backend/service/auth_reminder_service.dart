/// 统一重新登录提醒调度。
///
/// 设计要点：
/// - 以 [AuthPolicy] 的 144 小时周期为准，只在**到期**后提醒。
/// - 首次到期立即提醒；长期未处理时最多每天白天提醒一次。
/// - 不引入秒级/分钟级常驻轮询：应用内只用一个指向“下次到期时间”的定时器，
///   并在启动、恢复前台、后台任务开始前做一次状态校验。
/// - 退出登录 / 切换账号时取消全部提醒。
library;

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

  static const String reauthTitle = '校园账号需要重新登录';
  static const String reauthBody = '认证已到期，成绩、排名、课表及讲座监控已暂停。点击重新登录，完成验证码后恢复监控。';
  static const String vExpiredTitle = '微账号登录已失效';
  static const String vExpiredBody = '请重新登录微账号，以继续使用职业实践相关服务。';

  /// 白天提醒的时间窗（本地时间，含起点不含终点）。
  static const int daytimeStartHour = 9;
  static const int daytimeEndHour = 22;

  final UnifiedAuthService _auth;
  final NotificationService _notifications;
  final ScheduleWidgetBridge _bridge;

  Timer? _dueTimer;
  bool _notifiedThisSession = false;
  String? _scheduledCycle;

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
    final due = record.nextReauthUtc;
    _scheduledCycle = null;
    if (deliverOverride == null &&
        due != null &&
        await _notifications.scheduleAuth(due, reauthTitle, reauthBody))
      _scheduledCycle = record.cycleId;
  }

  /// 启动 / 恢复前台 / 后台任务开始前的统一校验。
  ///
  /// [allowNotify] 为 false 时只刷新状态不投递通知（例如后台静默检查）。
  Future<AuthCheckResult> check({bool allowNotify = true}) async {
    final record = _auth.loadRecord();
    final now = clock().toUtc();
    if (record.account.isEmpty || record.lastActiveAuthUtc == null) {
      return AuthCheckResult.none;
    }
    if (!AuthPolicy.isReauthDue(record.lastActiveAuthUtc, nowUtc: now)) {
      _reschedule();
      return AuthCheckResult.ok;
    }

    if (allowNotify && _shouldNotify(record, now)) {
      await _notifyReauth(record, now);
      return AuthCheckResult.notified;
    }
    return AuthCheckResult.due;
  }

  /// 微人大单独失效时的提醒（每个失效周期只提示一次）。
  Future<void> notifyVSessionExpired({required String account}) async {
    final record = _auth.loadRecord();
    final now = clock().toUtc();
    final cycle = 'v-expired:${now.toIso8601String().substring(0, 10)}';
    if (record.lastReminderCycle == cycle) return;
    await _deliver(
      title: vExpiredTitle,
      body: vExpiredBody,
      payload: 'grademonitor://auth?route=reauth&platform=v',
    );
    _auth.saveRecord(
      record.copyWith(lastReminderCycle: cycle, lastReminderUtc: now),
    );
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

  bool _shouldNotify(UnifiedAuthRecord record, DateTime nowUtc) {
    final cycleId = record.cycleId;
    if (cycleId == null) return false;
    // 同一认证周期首次到期只提醒一次。
    if (record.lastReminderCycle != cycleId) {
      return true;
    }
    final last = record.lastReminderUtc;
    if (last == null) return _isDaytime(nowUtc);
    // 后续最多每天提醒一次。
    return nowUtc.difference(last) >= const Duration(hours: 24) &&
        _isDaytime(nowUtc);
  }

  bool _isDaytime(DateTime nowUtc) {
    final local = nowUtc.toLocal();
    return local.hour >= daytimeStartHour && local.hour < daytimeEndHour;
  }

  Future<void> _notifyReauth(UnifiedAuthRecord record, DateTime nowUtc) async {
    if (_scheduledCycle != record.cycleId ||
        record.lastReminderCycle == record.cycleId)
      await _deliver(
        title: reauthTitle,
        body: reauthBody,
        payload: 'grademonitor://auth?route=reauth',
      );
    if (_auth.loadRecord().cycleId != record.cycleId) return;
    _notifiedThisSession = true;
    _auth.saveRecord(
      record.copyWith(
        lastReminderCycle: record.cycleId,
        lastReminderUtc: nowUtc,
      ),
    );
  }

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
    var target = AuthPolicy.nextReauthAt(last);
    if (record.lastReminderCycle == record.cycleId &&
        record.lastReminderUtc != null) {
      target = record.lastReminderUtc!.add(const Duration(hours: 24));
    }
    if (!target.isAfter(now)) {
      // 已到期：交给 check() 在下一个安全时机处理，避免在这里递归提醒。
      return;
    }
    final delay = target.difference(now);
    if (delay > const Duration(days: 30)) return;
    _dueTimer = Timer(delay, () {
      if (_auth.loadRecord().cycleId == record.cycleId &&
          UnifiedAuthService.reauthRequired())
        requestAuthDeepLink(const AuthDeepLinkTarget(route: 'reauth'));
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

  /// 已到期，但本次不投递（不在白天 / 已提醒过）。
  due,

  /// 本次已投递提醒。
  notified,

  /// 没有可用的认证记录。
  none,
}
