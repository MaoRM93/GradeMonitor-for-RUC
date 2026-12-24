/// 数据清理服务：统一管理缓存清理、全量数据重置及分步失败上报。
library;

import 'dart:async';
import 'dart:io';

import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';

import '../auth/login_manager.dart';
import '../auth/unified_auth_service.dart';
import '../auth/session_store.dart';
import 'activities/activity_transport.dart';
import 'schedule/schedule_coordinator.dart';
import '../storage/app_prefs_storage.dart';
import '../storage/cache_storage.dart';
import '../storage/credentials_storage.dart';
import '../storage/notification_center.dart';
import '../storage/settings_storage.dart';
import 'account_lifecycle_service.dart';

/// 数据清理聚合结果。
class CleanupReport {
  final List<String> cleaned;
  final List<String> failed;
  final String message;

  bool get success => failed.isEmpty;

  const CleanupReport({
    this.cleaned = const <String>[],
    this.failed = const <String>[],
    required this.message,
  });

  Map<String, dynamic> toResponse() => <String, dynamic>{
    'success': success,
    'cleaned': cleaned,
    if (failed.isNotEmpty) 'failed': failed,
    'message': message,
  };
}

/// 数据清理服务（进程内单例）。
class DataCleanupService {
  DataCleanupService._();

  static final DataCleanupService instance = DataCleanupService._();

  final AppLogger _log = AppLogger('backend.service.data_cleanup');

  /// 清理当前账号缓存：
  /// 保留登录态与监控开关，同时递增缓存版本以作废清理前发起的在途查询，并取消依赖旧缓存的延迟通知。
  CleanupReport clearCurrentCache({
    required void Function() clearInMemoryCache,
  }) {
    AccountLifecycleService.instance.bumpCacheEpoch();
    clearInMemoryCache();

    final result = CacheStorage.clearAllCache();
    final msg = result.success
        ? '已清理 ${result.deleted.length} 个缓存文件'
        : '已清理 ${result.deleted.length} 个缓存文件，${result.failed.length} 个清理失败';
    return CleanupReport(
      cleaned: result.deleted,
      failed: result.failed,
      message: msg,
    );
  }

  /// 清空全部用户数据与缓存（恢复出厂设置）。
  Future<CleanupReport> clearAllData({
    required Future<void> Function() stopMonitors,
    required void Function() clearInMemoryCache,
    required void Function() purgeCaptchaSessions,
    required void Function() logoutDeveloper,
  }) async {
    final oldAccount = CacheStorage.activeAccount;
    AccountLifecycleService.instance.bumpSessionEpoch();
    CacheStorage.setActiveAccount(null);
    clearInMemoryCache();

    final cleaned = <String>[];
    final failed = <String>[];

    Future<void> runStep(String label, FutureOr<bool> Function() action) async {
      try {
        final ok = await action();
        if (!ok) {
          failed.add(label);
          _log.warning('清理步骤 [$label] 未完全成功');
        }
      } catch (e) {
        failed.add(label);
        _log.warning('清理步骤 [$label] 失败: ${e.runtimeType}');
      }
    }

    await runStep('schedule_cleanup', () async {
      await ScheduleCoordinator.instance.onLogout(oldAccount);
      return true;
    });

    await runStep('monitors_stop', () async {
      await stopMonitors();
      return true;
    });

    // 停监控后再次清空内存与激活账号，防止停止窗口期在途任务回填。
    CacheStorage.setActiveAccount(null);
    clearInMemoryCache();

    await runStep('xwzx_session', () {
      XwzxSessionCache.clear();
      return true;
    });
    await runStep('notification_center', () {
      NotificationCenter.clear();
      return true;
    });
    await runStep('captcha_sessions', () {
      purgeCaptchaSessions();
      return true;
    });
    await runStep('teaching_auth', () {
      TeachingAuth.reset();
      return true;
    });
    await runStep('temporary_settings', () {
      SettingsStorage.forgetTemporary();
      return true;
    });
    await runStep(
      'session_store',
      () => SessionStore.clearSessionAsync(
        reason: CredentialClearReason.dataCleanup,
        source: 'DataCleanupService.clearAllData',
      ),
    );
    await runStep(
      'credentials_password',
      () => CredentialsStorage.clearPasswordAsync(
        reason: CredentialClearReason.dataCleanup,
        source: 'DataCleanupService.clearAllData',
      ),
    );
    await runStep(
      'credentials_v_password',
      () => CredentialsStorage.clearSecretAsync(
        UnifiedAuthService.vPasswordSecret,
        reason: CredentialClearReason.dataCleanup,
        source: 'DataCleanupService.clearAllData',
      ),
    );
    await runStep(
      'career_secrets',
      () => UnifiedAuthService.instance.career.clearAll(),
    );
    await runStep('developer_auth', () {
      logoutDeveloper();
      return true;
    });
    await runStep(
      'secure_storage_commit',
      () => IosPlatformService.instance.commitSecureWrites(),
    );

    final cacheResult = CacheStorage.clearAllAccountsAndLegacyCache();
    cleaned.addAll(cacheResult.deleted);
    failed.addAll(cacheResult.failed);

    for (final fname in const <String>[
      'settings.json',
      'developer_notification_records.json',
      'notification_center.json',
      'app_prefs.json',
    ]) {
      final f = File(CacheStorage.getDataFilePath(fname));
      try {
        if (f.existsSync()) {
          f.deleteSync();
          cleaned.add(fname);
        }
      } catch (e) {
        failed.add(fname);
        _log.warning('删除数据文件 [$fname] 失败: ${e.runtimeType}');
      }
    }
    AppPrefsStorage.resetCache();

    // 清理扩展业务缓存：课表缓存/自定义日程、活动本地缓存与订阅、预计进度覆盖。
    void cleanDir(Directory dir, RegExp pattern) {
      try {
        if (!dir.existsSync()) return;
        for (final entity in dir.listSync()) {
          if (entity is File) {
            final name = entity.path.split(Platform.pathSeparator).last;
            if (pattern.hasMatch(name)) {
              try {
                entity.deleteSync();
                cleaned.add(name);
              } catch (e) {
                failed.add(name);
                _log.warning('删除扩展缓存 [$name] 失败: ${e.runtimeType}');
              }
            }
          }
        }
      } catch (e) {
        failed.add(dir.path);
        _log.warning('遍历扩展缓存目录失败: ${e.runtimeType}');
      }
    }

    final dataDir = CacheStorage.getDataDir();
    cleanDir(
      Directory('$dataDir${Platform.pathSeparator}timetable'),
      RegExp(r'\.json$'),
    );
    cleanDir(
      Directory(dataDir),
      RegExp(
        r'^(activity_[a-z0-9_]+_(cache|subscription|monitor|goal|lectures)|planning_overlay_[a-z0-9_]+)\.json$',
      ),
    );

    final msg = failed.isEmpty
        ? '已清理 ${cleaned.length} 个数据文件'
        : '已清理 ${cleaned.length} 个数据文件，${failed.length} 项清理失败';
    return CleanupReport(cleaned: cleaned, failed: failed, message: msg);
  }
}
