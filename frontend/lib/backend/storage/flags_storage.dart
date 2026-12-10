/// 开发者开关（feature flags）持久化层（`feature_flags.json`）。
///
/// 1:1 移植自 `backend/storage/flags.py`：
/// - 独立文件 `feature_flags.json`，不混入 `settings.json`。
/// - 读：缺失键或非 bool 值时以 `defaultFlags` 补齐，且仅在确实补齐时才回写。
/// - 写：整体覆盖 + 原子写，仅保留 `defaultFlags` 内已声明的键。
library;

import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.storage.flags');

/// 开发者开关持久化存储。
class FlagsStorage {
  FlagsStorage._();

  /// `feature_flags.json` 路径。
  static String get flagsFile =>
      CacheStorage.getDataFilePath('feature_flags.json');

  /// 默认开关表（每次访问返回新副本）。
  static Map<String, bool> get defaultFlags => <String, bool>{
        // 1. 界面调谐
        'Enable_PYFA_EvyGrde': false, // 1.1 解除方案计算页的账号年级限制
        'Show_Feature_0A1B': false, // 1.2 预留
        'Enable_Feature_1A2C': false, // 1.3 预留
        'Enable_Feature_2B3D': true, // 1.4 预留（唯一默认开启）
        // 2. 功能遥测（只记录状态，暂不接入业务）
        'Disable_Flag_Ntce114': false, // 2.1
        'Disable_PYFA_Show': false, // 2.2
        'Disable_DsabPg': false, // 2.3
        'Disable_BluPg': false, // 2.4
        'Disable_Ntce': false, // 2.5
        'Disable_Resv06': false, // 2.6
        'Disable_Resv07': false, // 2.7
        'Disable_Resv08': false, // 2.8
        'Disable_Resv09': false, // 2.9
        'Disable_Resv10': false, // 2.10
        'Disable_Resv11': false, // 2.11
        'Disable_Resv12': false, // 2.12
        'Disable_Resv13': false, // 2.13
        'Disable_Resv14': false, // 2.14
        'Disable_Resv15': false, // 2.15
        'Flag-1100': true, // 职业规划学时查询
        'Flag-1101': true, // 形势与政策积分查询
      };

  /// 读取原始 JSON；任何异常均返回空 Map。
  static Map<String, dynamic> _readRaw() {
    final file = File(flagsFile);
    if (!file.existsSync()) {
      return <String, dynamic>{};
    }
    try {
      final data = jsonDecode(file.readAsStringSync(encoding: utf8));
      if (data is! Map) {
        _logger.error('feature_flags.json 顶层结构异常，回退默认开关');
        return <String, dynamic>{};
      }
      return Map<String, dynamic>.from(data);
    } catch (e) {
      _logger.error('读取 feature_flags.json 失败，回退默认开关: $e');
      return <String, dynamic>{};
    }
  }

  /// 返回完整开关表（`defaultFlags` 全键 + 磁盘值）。
  ///
  /// 仅当磁盘缺键或值非 bool 时补齐默认并回写；内容完整时不写盘。
  static Map<String, bool> loadFlags() {
    final raw = _readRaw();
    final flags = defaultFlags;
    var changed = false;

    for (final name in flags.keys.toList()) {
      final diskVal = raw[name];
      if (raw.containsKey(name) && diskVal is bool) {
        flags[name] = diskVal;
      } else {
        changed = true;
      }
    }

    if (changed) {
      try {
        CacheStorage.atomicWriteJson(flagsFile, flags);
        _logger.info('feature_flags.json 已补齐缺失开关并回写');
      } catch (e) {
        _logger.warning('回写 feature_flags.json 失败: $e');
      }
    }

    return flags;
  }

  /// 整体覆盖写入；仅保留 `defaultFlags` 内的键，缺失键补默认值。
  static void saveFlags(Map<String, bool> flags) {
    final payload = defaultFlags;
    for (final entry in flags.entries) {
      if (payload.containsKey(entry.key)) {
        payload[entry.key] = entry.value;
      }
    }
    CacheStorage.atomicWriteJson(flagsFile, payload);
    _logger.info('feature_flags.json 已写入（${payload.length} 个开关）');
  }

  /// 设置单个开关并返回写入后的完整开关表；未知键直接忽略。
  static Map<String, bool> setFlag(String name, bool value) {
    final flags = loadFlags();
    if (defaultFlags.containsKey(name)) {
      flags[name] = value;
      saveFlags(flags);
    }
    return flags;
  }

  /// 读取单个开关；未知键视为关闭。
  static bool flagEnabled(String name) {
    return loadFlags()[name] ?? false;
  }
}
