/// 应用设置持久化（`settings.json`）。
///
/// 1:1 移植自 `backend/storage/settings.py`：
/// - 密码永不写入 `settings.json`，落盘前剥离并转存 [CredentialsStorage]。
/// - `loadSettings()` 自动迁移旧版本明文密码，并将安全存储中的密码回填进返回 Map。
/// - 对外展示需使用 `publicSettings()` 剥离明文密码。
library;

import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.storage.settings');

/// 应用设置存储。
class SettingsStorage {
  SettingsStorage._();

  /// 绝不写入 `settings.json` 的敏感字段。
  static String? _temporaryPassword;
  static String? _temporaryUser;
  static void forgetTemporary() {
    _temporaryPassword = null;
    _temporaryUser = null;
  }

  static const Set<String> _secretKeys = <String>{'password'};

  /// 已废弃字段：旧版本用于开发者门禁，读取时丢弃，不再写回。
  static const String _legacyDeveloperKey = 'developer_options_enabled';

  /// `settings.json` 路径。
  static String get settingsFile =>
      CacheStorage.getDataFilePath('settings.json');

  /// 默认设置（每次访问返回新副本；`password` 仅为内存占位，不落盘）。
  static Map<String, dynamic> get defaultSettings => <String, dynamic>{
    'username': '',
    'password': '',
    'remember_me': false,
    'login_mode': 'cas',
    'notify_mode': '详细',
    'start_time': '08:00',
    'end_time': '23:00',
    'interval_seconds': 600,
    'auto_start': false,
    'auto_monitor_enabled': false,
    'rank_monitor_enabled': false,
    'show_menubar_icon': true,
    'no_auto_query': false,
    'work_mode': 'full',
    'hide_unknown_courses': true,
    'random_interval_enabled': true,
    'welcome_completed': false,
    'show_welcome_always': false,
    'schedule_reminder_enabled': true,
    'schedule_reminder_lead_minutes': 20,
    'schedule_reminder_course_enabled': true,
    'schedule_reminder_lecture_enabled': true,
    'schedule_reminder_activity_enabled': true,
    'schedule_reminder_custom_enabled': true,
    'desktop_widget_enabled': false,
  };

  /// 不含 `password` 键的默认设置（用于初始化或保存非认证设置，避免误触凭据存储）。
  static Map<String, dynamic> get defaultSettingsWithoutPassword =>
      defaultSettings..remove('password');

  /// 读取 `settings.json` 原始内容（支持备份恢复，不做密码回填）。
  static Map<String, dynamic> _readRaw() {
    final raw = CacheStorage.readTextWithRecovery(
      settingsFile,
      validator: (text) {
        try {
          return jsonDecode(text) is Map;
        } catch (_) {
          return false;
        }
      },
    );
    if (raw == null) {
      if (!File(settingsFile).existsSync()) {
        _logger.debug('Settings file not found, using defaults');
      } else {
        _logger.error('settings.json 损坏且无法从备份恢复，按空设置处理');
      }
      return <String, dynamic>{};
    }
    try {
      final data = jsonDecode(raw);
      if (data is! Map) {
        _logger.error('settings.json 顶层结构异常，按空设置处理');
        return <String, dynamic>{};
      }
      return Map<String, dynamic>.from(data);
    } catch (e) {
      _logger.error('Failed to load settings: $e');
      return <String, dynamic>{};
    }
  }

  /// 将旧版本遗留在 `settings.json` 中的明文密码迁移到系统安全存储并抹除。
  static void _migratePlaintextPassword(Map<String, dynamic> raw) {
    final legacy = raw['password'];
    if (legacy is! String || legacy.isEmpty) {
      return;
    }
    _logger.info('检测到 settings.json 中的明文密码，正在迁移至系统安全存储');
    if (CredentialsStorage.savePassword(legacy)) {
      raw.remove('password');
      try {
        CacheStorage.atomicWriteJson(settingsFile, raw);
        _logger.info('明文密码已迁移，settings.json 已重写（不含密码）');
      } catch (e) {
        _logger.warning('重写 settings.json 失败（明文仍存在，请检查权限）: $e');
      }
    } else {
      _logger.warning('迁移明文密码失败，暂保留原状以免丢失凭据');
    }
  }

  /// 加载设置，缺失字段使用默认值补全，并将安全存储中的密码回填到 `password` 键。
  static Map<String, dynamic> loadSettings() {
    final raw = _readRaw();
    _migratePlaintextPassword(raw);

    final data = defaultSettings;
    for (final entry in raw.entries) {
      final key = entry.key;
      if (_secretKeys.contains(key)) {
        continue;
      }
      if (key == _legacyDeveloperKey) {
        continue;
      }
      data[key] = entry.value;
    }

    data['password'] =
        _temporaryUser != null && data['username'] == _temporaryUser
        ? _temporaryPassword
        : CredentialsStorage.loadPassword() ?? '';
    _logger.debug('Settings loaded successfully');
    return data;
  }

  /// 保存设置到 JSON 文件；密码转存系统安全存储，不落盘明文。
  ///
  /// 仅当 [settings] 显式包含 `password` 键时才触碰凭据存储：
  /// - 非空字符串 → 保存
  /// - 空字符串 → 清除
  /// 未提供 `password` 键时保持既有密码不变。
  static void saveSettings(Map<String, dynamic> settings) {
    final payload = <String, dynamic>{};
    for (final entry in settings.entries) {
      if (_secretKeys.contains(entry.key) || entry.key == _legacyDeveloperKey) {
        continue;
      }
      payload[entry.key] = entry.value;
    }

    if (settings.containsKey('password')) {
      final password = settings['password'];
      if (password is String) {
        forgetTemporary();
        if (password.isNotEmpty && settings['remember_me'] == false) {
          CredentialsStorage.clearPassword(
            reason: CredentialClearReason.rememberDisabled,
            source: 'SettingsStorage.saveSettings',
          );
          _temporaryUser = settings['username'] as String?;
          _temporaryPassword = password;
        } else if (password.isNotEmpty) {
          if (!CredentialsStorage.savePassword(
            password,
            source: 'SettingsStorage.saveSettings',
          )) {
            CredentialsStorage.clearPassword(
              reason: CredentialClearReason.storageFailure,
              source: 'SettingsStorage.saveSettings',
            );
            _temporaryUser = settings['username'] as String?;
            _temporaryPassword = password;
          }
        } else {
          CredentialsStorage.clearPassword(
            reason: CredentialClearReason.userRequested,
            source: 'SettingsStorage.saveSettings(empty)',
          );
        }
      }
    } else {
      _logger.debug('普通设置已保存，凭据未变更');
    }

    CacheStorage.atomicWriteJson(settingsFile, payload);
  }

  /// 增量更新设置并返回更新后的完整设置（含回填密码）。
  ///
  /// 若 [updates] 不含 `password` 键，则不会触碰安全存储中的既有密码。
  static Map<String, dynamic> updateSettings(Map<String, dynamic> updates) {
    final current = loadSettings();
    final merged = <String, dynamic>{...current, ...updates};
    if (!updates.containsKey('password')) {
      merged.remove('password');
    }
    saveSettings(merged);
    return loadSettings();
  }

  /// 可安全返回给前端的设置（密码置空并附带 `has_password` 标记）。
  static Map<String, dynamic> publicSettings() {
    final data = loadSettings();
    data['password'] = '';
    data['has_password'] = CredentialsStorage.hasPassword();
    return data;
  }

  /// 重置所有设置为默认值（同时清除已保存的密码）。
  static Map<String, dynamic> resetSettings() {
    saveSettings(defaultSettingsWithoutPassword);
    CredentialsStorage.clearPassword(
      reason: CredentialClearReason.userRequested,
      source: 'SettingsStorage.resetSettings',
    );
    return defaultSettings;
  }
}
