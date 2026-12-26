/// 账号生命周期服务：集中管理登录、退出登录、账号切换与会话/缓存版本校验。
library;

import 'package:grademonitor/core/logger/app_logger.dart';

import '../auth/login_manager.dart';
import '../auth/session_store.dart';
import '../auth/unified_auth_service.dart';
import '../auth/unified_auth_models.dart';
import 'activities/activity_transport.dart';
import 'auth_reminder_service.dart';
import 'schedule/schedule_coordinator.dart';
import 'timetable/exam_schedule_service.dart';
import '../storage/cache_storage.dart';
import '../storage/credentials_storage.dart';
import '../storage/notification_center.dart';
import '../storage/settings_storage.dart';
import 'notification_scheduler.dart';

/// 退出登录执行结果。
class LogoutResult {
  final bool success;
  final List<String> failedSteps;
  final Map<String, dynamic> settings;

  const LogoutResult({
    required this.success,
    this.failedSteps = const <String>[],
    required this.settings,
  });

  String get message =>
      success ? '已退出登录' : '已退出当前登录态，但部分本地清理未完成（${failedSteps.join(', ')}）';
}

/// 账号生命周期与会话版本中心（进程内单例）。
class AccountLifecycleService {
  AccountLifecycleService._();

  static final AccountLifecycleService instance = AccountLifecycleService._();

  final AppLogger _log = AppLogger('backend.service.account_lifecycle');

  int _sessionEpoch = 0;
  int _cacheEpoch = 0;

  /// 会话版本号（登录、切号、退出登录、清空数据、测试重置时递增）。
  int get sessionEpoch => _sessionEpoch;

  /// 缓存版本号（清理缓存以及任何会话变更时递增）。
  int get cacheEpoch => _cacheEpoch;

  /// 当前激活账号（未登录时为 `null`）。
  String? get activeAccount => CacheStorage.activeAccount;

  /// 是否处于已登录账号上下文。
  bool get hasActiveAccount => CacheStorage.hasActiveAccount;

  /// 启动或重置时从持久化设置同步当前激活账号。
  void syncFromSettings([Map<String, dynamic>? settings]) {
    final map = settings ?? SettingsStorage.publicSettings();
    final username = (map['username'] ?? '').toString().trim();
    CacheStorage.setActiveAccount(username);
  }

  /// 仅当当前未设置激活账号时同步（供无头后台任务初始化账号上下文）。
  void syncAccountIfUnset(String account) {
    final normalized = account.trim();
    if (normalized.isEmpty) return;
    if (!CacheStorage.hasActiveAccount) {
      CacheStorage.setActiveAccount(normalized);
    }
  }

  /// 仅递增缓存版本（用于清理缓存：使旧查询失效但不退出登录）。
  void bumpCacheEpoch() {
    _cacheEpoch++;
    NotificationScheduler.instance.cancelAll();
  }

  /// 递增会话与缓存版本，并取消全部延迟通知与旧账号考试待发通知。
  void bumpSessionEpoch() {
    final previousAccount = CacheStorage.activeAccount;
    _sessionEpoch++;
    _cacheEpoch++;
    NotificationScheduler.instance.cancelAll();
    ExamScheduleService.instance.onAccountChanged(
      previousAccount: previousAccount,
    );
  }

  /// 校验异步任务/回调发起时捕获的上下文是否依然有效。
  bool isValid({
    required int sessionEpoch,
    int? cacheEpoch,
    String? expectedAccount,
  }) {
    if (sessionEpoch != _sessionEpoch) return false;
    if (cacheEpoch != null && cacheEpoch != _cacheEpoch) return false;
    if (expectedAccount != null) {
      final expected = expectedAccount.trim();
      if (expected.isEmpty || (CacheStorage.activeAccount ?? '') != expected) {
        return false;
      }
    }
    return true;
  }

  /// 登录或切号成功：先使旧会话和旧缓存失效、清空旧账号内存，再切换到新账号目录并加载数据。
  void onLoginSuccess(
    String account, {
    required void Function() clearInMemoryCache,
    required void Function() reloadAccountCache,
  }) {
    bumpSessionEpoch();
    clearInMemoryCache();
    CacheStorage.setActiveAccount(account);
    reloadAccountCache();
  }

  /// 退出登录：优先立即使当前内存会话失效，再停监控与清理持久化凭据，绝不恢复旧登录态。
  Future<LogoutResult> logout({
    required Future<void> Function() stopMonitors,
    required void Function() clearInMemoryCache,
    required void Function() purgeCaptchaSessions,
  }) async {
    // 1. 立即使会话、在途任务与旧账号待发考试通知失效，防止等待停监控期间写入或展示旧数据。
    final oldAccount = CacheStorage.activeAccount;
    bumpSessionEpoch();
    CacheStorage.setActiveAccount(null);
    ExamScheduleService.instance.onAccountChanged(
      previousAccount: oldAccount,
    );
    clearInMemoryCache();
    XwzxSessionCache.clear();
    TeachingAuth.reset();
    SettingsStorage.forgetTemporary();

    final failedSteps = <String>[];

    Future<void> runStep(String step, Future<bool> Function() action) async {
      try {
        final ok = await action();
        if (!ok) {
          failedSteps.add(step);
        }
      } catch (e) {
        failedSteps.add(step);
        _log.warning('退出登录步骤 [$step] 失败: ${e.runtimeType}');
      }
    }

    await runStep('schedule_cleanup', () async {
      await ScheduleCoordinator.instance.onLogout(oldAccount);
      return true;
    });

    // 2. 停止自动监控与新业务调度。
    await runStep('monitor_stop', () async {
      await stopMonitors();
      return true;
    });

    // 3. 停监控后再次兜底清理内存与激活账号，防止停机窗口期在途任务回填。
    CacheStorage.setActiveAccount(null);
    clearInMemoryCache();

    // 4. 清理通知历史、验证码会话、持久化会话与系统凭据（绝不忽略返回值）。
    await runStep('notification_center', () async {
      NotificationCenter.clear();
      return true;
    });
    await runStep('captcha_sessions', () async {
      purgeCaptchaSessions();
      return true;
    });
    await runStep(
      'session_store',
      () => SessionStore.clearSessionAsync(
        reason: CredentialClearReason.userLogout,
        source: 'AccountLifecycleService.logout',
      ),
    );
    await runStep(
      'credentials_password',
      () => CredentialsStorage.clearPasswordAsync(
        reason: CredentialClearReason.userLogout,
        source: 'AccountLifecycleService.logout',
      ),
    );
    await runStep('credentials_v_password', () async {
      return CredentialsStorage.clearSecretAsync(
        UnifiedAuthService.vPasswordSecret,
        reason: CredentialClearReason.userLogout,
        source: 'AccountLifecycleService.logout',
      );
    });

    // 4.1 统一认证生命周期：取消认证提醒、清空账号记录与职业规划授权。
    // 退出登录后旧账号的提醒绝不能再弹出，微人大 / 职业规划凭据也必须一并清除。
    await runStep('auth_reminders', () async {
      await AuthReminderService.instance.cancelAll();
      return true;
    });
    await runStep(
      'career_authorization',
      () => UnifiedAuthService.instance.career.clearAll(),
    );
    await runStep('unified_auth_record', () async {
      UnifiedAuthService.instance.saveRecord(const UnifiedAuthRecord());
      UnifiedAuthService.instance.disposeCaptchaSessions();
      return true;
    });

    // 5. 清除登录配置状态；即使磁盘失败也不回退内存态。
    await runStep('settings', () async {
      final current = SettingsStorage.loadSettings();
      current['username'] = '';
      current['password'] = '';
      current['remember_me'] = false;
      current['welcome_completed'] = false;
      SettingsStorage.saveSettings(current);
      return true;
    });

    if (failedSteps.isEmpty) {
      _log.info('退出登录：会话、凭据与内存状态已全部清除');
    } else {
      _log.warning('退出登录：会话已失效，但存在未完成清理项: $failedSteps');
    }

    return LogoutResult(
      success: failedSteps.isEmpty,
      failedSteps: failedSteps,
      settings: SettingsStorage.publicSettings(),
    );
  }
}
