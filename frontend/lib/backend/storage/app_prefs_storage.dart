/// 独立于旧设置文件的轻量应用偏好存储。
///
/// 新功能（课表、讲座报名、学业规划模拟等）的界面偏好统一存到
/// `app_prefs.json`，不触碰旧 `settings.json`，避免覆盖老用户设置。
/// 写入采用原子替换；读取失败时回退默认值，绝不抛异常影响启动。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'cache_storage.dart';

/// 偏好变更信号：仪表板等页面据此立即刷新布局。
final ValueNotifier<int> appPrefsRevisionProvider = ValueNotifier<int>(0);

class AppPrefsStorage {
  AppPrefsStorage._();

  static const String _fileName = 'app_prefs.json';

  /// 测试用：把落盘路径改到临时文件。
  static String? debugFilePath;

  static Map<String, dynamic>? _cache;

  static String get _path =>
      debugFilePath ?? CacheStorage.getDataFilePath(_fileName);

  /// 偏好键常量（集中声明，避免拼写漂移）。
  /// 已废弃：经典概览不再对外开放，仅保留键名用于启动/读取时强制迁移回新版概览。
  static const String classicOverview = 'dashboard_classic_overview';
  static const String timetableMobileWeek = 'timetable_mobile_week_view';
  static const String timetableMobileTwoColumn = 'timetable_mobile_two_column';
  static const String timetableSelectedSemester = 'timetable_selected_semester';
  static const String timetableShowWeekend = 'timetable_show_weekend';
  static const String timetableShowNotCurrent = 'timetable_show_not_current';
  static const String timetableShowActivities = 'timetable_show_activities';
  static const String timetableShowLectures = 'timetable_show_lectures';
  static const String timetableCommuteMinutes = 'timetable_commute_minutes';
  static const String timetableLastWeek = 'timetable_last_week';
  static const String timetableShowVacationSemesters =
      'timetable_show_vacation_semesters';
  static const String portalHideUnavailableServices =
      'portal_hide_unavailable_services';
  static const String updateCheckBetaUpdates = 'update_check_beta_updates';
  static const String policyPointsCache = 'policy_points_scores_v1';
  static const String activitiesLayout = 'activities_layout';
  static const String activitiesIncludeEnded = 'activities_include_ended';
  static const String activitiesSort = 'activities_sort';
  static const String activitiesSubscriptions = 'activities_subscriptions';
  static const String activitiesPlanWeek = 'activities_plan_week';
  static const String activitiesPlanSemester = 'activities_plan_semester';
  static const String activitiesGoal = 'activities_goal';
  static const String authMigrationClearedBuild =
      'auth_migration_cleared_build';
  static const String authMigrationCompletedBuild =
      'auth_migration_completed_build';

  static Map<String, dynamic> _load() {
    final cached = _cache;
    if (cached != null) return cached;
    final result = <String, dynamic>{};
    try {
      final file = File(_path);
      if (file.existsSync()) {
        final raw = jsonDecode(file.readAsStringSync());
        if (raw is Map) {
          raw.forEach((k, v) {
            result[k.toString()] = v;
          });
        }
      }
    } catch (_) {
      // 文件损坏时按无偏好处理，下次写入自动重写。
    }
    _cache = result;
    return result;
  }

  /// 测试用：丢弃内存缓存后重新读取磁盘。
  static void reload() {
    _cache = null;
  }

  static Object? read(String key, [Object? fallback]) {
    final value = _load()[key];
    return value ?? fallback;
  }

  static bool readBool(String key, {bool fallback = false}) {
    final value = _load()[key];
    if (value is bool) return value;
    if (value is String) return value == 'true';
    return fallback;
  }

  static int readInt(String key, {int fallback = 0}) {
    final value = _load()[key];
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  static double readDouble(String key, {double fallback = 0}) {
    final value = _load()[key];
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  static String readString(String key, {String fallback = ''}) {
    final value = _load()[key];
    return value == null ? fallback : value.toString();
  }

  static List<String> readStringList(String key) {
    final value = _load()[key];
    if (value is List) return value.map((e) => e.toString()).toList();
    return const <String>[];
  }

  static Map<String, dynamic> readMap(String key) {
    final value = _load()[key];
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  /// 写入单个偏好（同步落盘、原子替换）；失败仅丢失偏好，不阻塞交互。
  static bool write(String key, Object? value) {
    final data = _load();
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
    return _flush();
  }

  static bool writeAll(Map<String, Object?> values) {
    final data = _load();
    values.forEach((k, v) {
      if (v == null) {
        data.remove(k);
      } else {
        data[k] = v;
      }
    });
    return _flush();
  }

  /// 清掉内存缓存（例如清理全部数据后），下次读取重新从磁盘加载。
  static void resetCache() {
    _cache = null;
  }

  static bool _flush() {
    try {
      CacheStorage.atomicWriteJson(_path, _load());
      appPrefsRevisionProvider.value++;
      return true;
    } catch (_) {
      return false;
    }
  }
}
