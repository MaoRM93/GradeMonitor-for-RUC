import 'dart:io';

import 'package:flutter/services.dart';

/// HarmonyOS (OHOS) 原生平台能力封装。
///
/// 通过 `MethodChannel('com.grademonitor.app/ohos_platform')` 与 ArkTS 插件通信，
/// 提供沙箱目录、设备形态（phone / tablet / 2in1）、安全存储读写、外链跳转及服务卡片快照同步。
/// 不会向任意网页暴露凭据，也不会在不支持的平台上伪造成功结果。
class OhosPlatformService {
  OhosPlatformService._();

  static final OhosPlatformService instance = OhosPlatformService._();

  static const MethodChannel _channel = MethodChannel(
    'com.grademonitor.app/ohos_platform',
  );

  /// 仅用于单元测试覆写运行平台判断。
  static bool? debugEnabledOverride;

  /// 当前是否运行在原生 HarmonyOS / OpenHarmony 平台。
  static bool get isSupported =>
      debugEnabledOverride ?? (Platform.operatingSystem == 'ohos');

  bool _initialized = false;
  String? _appDataDir;
  String? _cacheDir;
  String _deviceType = 'unknown';

  bool get isInitialized => _initialized;
  String? get appDataDir => _appDataDir;
  String? get cacheDir => _cacheDir;

  /// 设备形态：`phone`、`tablet`、`2in1`、`default` 或 `unknown`。
  String get deviceType => _deviceType;

  /// 初始化鸿蒙沙箱目录与设备形态信息（幂等）。
  Future<void> init() async {
    if (!isSupported || _initialized) return;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('init');
      _appDataDir = result?['filesDir'] as String?;
      _cacheDir = result?['cacheDir'] as String?;
      final rawDevice = result?['deviceType'] as String?;
      if (rawDevice != null && rawDevice.isNotEmpty) {
        _deviceType = rawDevice;
      }
      _initialized = true;
    } on PlatformException {
      _initialized = false;
    } on MissingPluginException {
      _initialized = false;
    }
  }

  /// 通过系统 Want 打开外部 http/https 链接。
  Future<bool> openUrl(String url) async {
    if (!isSupported) return false;
    final target = url.trim();
    final uri = Uri.tryParse(target);
    if (uri == null || !const <String>{'http', 'https'}.contains(uri.scheme)) {
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>(
        'openUrl',
        <String, dynamic>{'url': target},
      );
      return ok == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 从 Asset Store Kit / HUKS 读取安全存储项。
  Future<String?> readSecureValue(String key) async {
    if (!isSupported || key.trim().isEmpty) return null;
    try {
      return await _channel.invokeMethod<String>(
        'readSecureValue',
        <String, dynamic>{'key': key},
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 向 Asset Store Kit / HUKS 写入安全存储项（禁止明文降级）。
  Future<bool> writeSecureValue(String key, String value) async {
    if (!isSupported || key.trim().isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'writeSecureValue',
        <String, dynamic>{'key': key, 'value': value},
      );
      return ok == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 删除安全存储项。
  Future<bool> deleteSecureValue(String key) async {
    if (!isSupported || key.trim().isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'deleteSecureValue',
        <String, dynamic>{'key': key},
      );
      return ok == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 确保异步安全写入已落盘（切换账号或退出前调用）。
  Future<void> flushSecureWrites() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<void>('flushSecureWrites');
    } on PlatformException {
      // ignore
    } on MissingPluginException {
      // ignore
    }
  }

  /// 同步课表快照至鸿蒙服务卡片（FormKit）。
  Future<bool> updateScheduleWidgetSnapshot(
    Map<String, dynamic> snapshot,
  ) async {
    if (!isSupported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'updateScheduleWidget',
        snapshot,
      );
      return ok == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 退出或切换账号时清空鸿蒙服务卡片中的本地课表快照。
  Future<bool> clearScheduleWidgetSnapshot() async {
    if (!isSupported) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('clearScheduleWidget');
      return ok == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 重置测试状态（仅用于单元测试）。
  void debugReset() {
    _initialized = false;
    _appDataDir = null;
    _cacheDir = null;
    _deviceType = 'unknown';
  }
}
