/// 旧版本认证数据迁移（可重复执行）。
///
/// 目标（见需求“十二、旧版本数据迁移”）：
/// 1. 保留原有学号；
/// 2. 保留仍然有效的原有认证会话，不因缺少微人大认证而清除教务登录状态；
/// 3. 按旧版本 `login_mode` 识别已保存凭据所属平台，不把旧密码自动用于另一平台；
/// 4. 旧版本没有可靠的“主动认证时间”时**不伪造**时间戳，只标记需要引导重新认证；
/// 5. 迁移成功后清理旧版本不安全凭据副本；
/// 6. 不触碰成绩、排名、课表、设置、订阅与本地历史数据。
library;

import 'dart:async';

import 'package:grademonitor/backend/auth/career_oauth_service.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/service/auth_reminder_service.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.auth.legacy_migration');

/// 一次迁移的结果（不含任何密码或令牌）。
class LegacyMigrationResult {
  const LegacyMigrationResult({
    this.ran = false,
    this.changed = false,
    this.account = '',
    this.loginMode = LoginManager.modeCas,
    this.sessionRetained = false,
    this.vPasswordMoved = false,
    this.needsManualReauth = false,
    this.purgedLegacyFiles = false,
  });

  /// 是否执行过迁移（已有记录且标记完成时为 false）。
  final bool ran;

  /// 本次是否真的写入了数据（用于避免重复写盘）。
  final bool changed;

  /// 迁移后的学号（脱敏前的原值，仅内存使用）。
  final String account;

  /// 旧版本登录方式（cas / jw / vruc）。
  final String loginMode;

  /// 是否保留了旧版本已有的认证会话。
  final bool sessionRetained;

  /// 是否把旧密码按平台归位到微人大独立密码槽。
  final bool vPasswordMoved;

  /// 旧版本缺少可靠的主动认证时间，需要引导用户完成一次重新认证。
  final bool needsManualReauth;

  /// 是否清理了旧版本不安全的兜底凭据文件。
  final bool purgedLegacyFiles;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ran': ran,
    'changed': changed,
    'login_mode': loginMode,
    'session_retained': sessionRetained,
    'v_password_moved': vPasswordMoved,
    'needs_manual_reauth': needsManualReauth,
    'purged_legacy_files': purgedLegacyFiles,
  };

  @override
  String toString() =>
      'LegacyMigrationResult(ran: $ran, changed: $changed, '
      'mode: $loginMode, session: $sessionRetained, '
      'vMoved: $vPasswordMoved, needsReauth: $needsManualReauth)';
}

/// 旧版本认证数据迁移器。
///
/// 每次启动都会调用，但只有记录中 `migrated_legacy` 为 false 时才真正执行，
/// 因此可以安全地重复执行。
class LegacyAuthMigration {
  LegacyAuthMigration({
    UnifiedAuthService? auth,
    CredentialBackend? backend,
  }) : _auth = auth ?? UnifiedAuthService.instance,
       _backend = backend ?? const SecureCredentialBackend();

  final UnifiedAuthService _auth;
  final CredentialBackend _backend;

  /// 是否需要执行迁移（供 UI / 诊断使用）。
  bool get needsMigration {
    final record = _auth.loadRecord();
    if (record.migratedLegacy) return false;
    return record.account.isNotEmpty || _legacyAccount().isNotEmpty;
  }

  String _legacyAccount() {
    try {
      return (SettingsStorage.loadSettings()['username'] ?? '')
          .toString()
          .trim();
    } catch (_) {
      return '';
    }
  }

  /// 执行迁移。任何异常都在内部消化，绝不阻塞启动。
  Future<LegacyMigrationResult> run() async {
    UnifiedAuthRecord record;
    try {
      record = _auth.loadRecord();
    } catch (error) {
      _logger.warning('读取统一认证记录失败，跳过迁移: ${error.runtimeType}');
      return const LegacyMigrationResult();
    }
    if (record.migratedLegacy) {
      return LegacyMigrationResult(
        account: record.account,
        loginMode: record.myLoginMode,
        sessionRetained: record.mySessionSaved,
      );
    }

    final legacyAccount = _legacyAccount();
    final account = record.account.isNotEmpty ? record.account : legacyAccount;
    if (account.isEmpty) {
      // 没有任何账号信息：不写记录，等用户首次登录。
      return const LegacyMigrationResult();
    }

    final settings = SettingsStorage.loadSettings();
    final rawMode = (settings['login_mode'] ?? '').toString();
    final legacyMode = LoginManager.normalizeMode(
      rawMode.isEmpty ? null : rawMode,
    );

    // 旧版本没有可靠的主动认证时间记录：保持 null，绝不伪造。
    final hadSession = SessionStore.hasSession();
    final sessionRetained = record.mySessionSaved || hadSession;

    var vPasswordMoved = false;
    var passwordsShared = record.passwordsShared;
    if (legacyMode == LoginManager.modeVruc) {
      // 旧版本用“传统登录”保存的密码属于微人大，不能自动用于数智人大。
      passwordsShared = false;
      try {
        final existing = await _backend.readSecret(
          UnifiedAuthService.vPasswordSecret,
        );
        if (existing == null || existing.isEmpty) {
          final legacyPassword = await _backend.readPassword();
          if (legacyPassword != null && legacyPassword.isNotEmpty) {
            vPasswordMoved = await _backend.writeSecret(
              UnifiedAuthService.vPasswordSecret,
              legacyPassword,
            );
            if (vPasswordMoved) {
              // 归位后不再在教务密码槽里保留同一份密码。
              await _backend.deletePassword();
            }
          }
        }
      } catch (error) {
        _logger.warning('迁移旧版本微人大密码失败: ${error.runtimeType}');
      }
    }

    final migrated = record.copyWith(
      account: account,
      passwordsShared: passwordsShared,
      mySessionSaved: sessionRetained,
      myLoginMode: legacyMode,
      migratedLegacy: true,
    );
    _auth.saveRecord(migrated);

    // 学号以旧版本为准补齐（不覆盖用户当前正在使用的学号）。
    if (legacyAccount.isEmpty) {
      SettingsStorage.updateSettings(<String, dynamic>{'username': account});
    }

    final purged = CredentialsStorage.purgeLegacyFallbackFiles();

    final needsManualReauth =
        migrated.lastActiveAuthUtc == null &&
        (sessionRetained || vPasswordMoved || legacyMode != LoginManager.modeCas);

    _logger.info(
      '旧版本认证数据迁移完成：account=${maskAccount(account)} '
      'mode=$legacyMode session=$sessionRetained '
      'vPasswordMoved=$vPasswordMoved needsReauth=$needsManualReauth '
      'purged=$purged',
    );

    return LegacyMigrationResult(
      ran: true,
      changed: true,
      account: account,
      loginMode: legacyMode,
      sessionRetained: sessionRetained,
      vPasswordMoved: vPasswordMoved,
      needsManualReauth: needsManualReauth,
      purgedLegacyFiles: purged,
    );
  }
}

/// 138 版本起的一次性强制重新登录迁移。
///
/// - 对全新安装与增量更新均生效：只要 [AppPrefsStorage.authMigrationClearedBuild]
///   低于 [AuthPolicy.requiredAuthMigrationBuild]，立即清除全部旧登录状态、
///   会话与保存凭据（**绝不删除**成绩、排名、课表、统计、通知及常规设置）。
/// - 只有用户完成新版完整登录流程后才会写入
///   [AppPrefsStorage.authMigrationCompletedBuild]；若中途杀进程重启，
///   仍会停留在强制登录页直到完成登录。
class ForceReloginMigration {
  ForceReloginMigration._();

  /// 是否尚未执行本版本的旧登录态清理。
  static bool needsClear({int? requiredBuild}) {
    final target = requiredBuild ?? AuthPolicy.requiredAuthMigrationBuild;
    return AppPrefsStorage.readInt(
          AppPrefsStorage.authMigrationClearedBuild,
          fallback: 0,
        ) <
        target;
  }

  /// 是否仍需强制完成本版本的完整登录流程。
  static bool needsRelogin({int? requiredBuild}) {
    final target = requiredBuild ?? AuthPolicy.requiredAuthMigrationBuild;
    return AppPrefsStorage.readInt(
          AppPrefsStorage.authMigrationCompletedBuild,
          fallback: 0,
        ) <
        target;
  }

  /// 用户已完成新版完整登录流程后调用，放行后续启动。
  static void markCompleted({int? requiredBuild}) {
    final target = requiredBuild ?? AuthPolicy.requiredAuthMigrationBuild;
    AppPrefsStorage.write(AppPrefsStorage.authMigrationCompletedBuild, target);
    AppPrefsStorage.write(AppPrefsStorage.authMigrationClearedBuild, target);
  }

  /// 启动时执行（幂等）：仅在尚未为目标版本清理时移除全部旧登录状态。
  ///
  /// 严格保留：
  /// - `accounts/<学号>/` 下的成绩、排名、排名学期、统计、最近变更等全部数据；
  /// - 课表、活动、通知历史、主题、监控策略、`welcome_completed` 等设置。
  static Future<bool> runIfNeeded({
    UnifiedAuthService? auth,
    int? requiredBuild,
    bool cancelReminders = true,
  }) async {
    final target = requiredBuild ?? AuthPolicy.requiredAuthMigrationBuild;
    if (!needsClear(requiredBuild: target)) {
      return false;
    }

    final service = auth ?? UnifiedAuthService.instance;

    Future<void> runStep(String label, Future<void> Function() action) async {
      try {
        await action();
      } catch (error) {
        _logger.warning('强制重登清理步骤 [$label] 失败: ${error.runtimeType}');
      }
    }

    await runStep('teaching_auth', () async {
      TeachingAuth.reset();
    });
    await runStep('temporary_credentials', () async {
      SettingsStorage.forgetTemporary();
    });
    await runStep('session_store', () async {
      await SessionStore.clearSessionAsync();
    });
    await runStep('password', () async {
      await CredentialsStorage.clearPasswordAsync();
    });
    await runStep('v_password', () async {
      CredentialsStorage.clearSecret(UnifiedAuthService.vPasswordSecret);
    });
    await runStep('unified_auth_and_career', () async {
      await service.clearAll();
    });
    await runStep('legacy_fallback_files', () async {
      CredentialsStorage.purgeLegacyFallbackFiles();
    });
    if (cancelReminders) {
      await runStep('auth_reminders', () async {
        await AuthReminderService.instance.cancelAll();
      });
    }
    await runStep('settings_auth_fields', () async {
      // 仅清除登录态字段，绝不修改 welcome_completed、工作模式、监控配置等。
      SettingsStorage.updateSettings(<String, dynamic>{
        'username': '',
        'remember_me': false,
      });
    });
    await runStep('active_account_pointer', () async {
      // 仅断开内存中的当前账号指针，accounts/<学号>/ 数据目录完全保留。
      CacheStorage.setActiveAccount(null);
    });

    // 记录已完成本版本清理（后续重启不再重复清理新登录态）；
    // 但不写入 authMigrationCompletedBuild，确保用户必须完成登录才放行。
    AppPrefsStorage.write(AppPrefsStorage.authMigrationClearedBuild, target);
    _logger.info('已执行 build=$target 强制重新登录清理（用户业务数据已保留）');
    return true;
  }
}
