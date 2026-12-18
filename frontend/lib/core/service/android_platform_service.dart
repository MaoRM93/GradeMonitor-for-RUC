import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 针对常见国产与主流 Android 厂商的后台保活设置指引。
class AndroidOemGuide {
  const AndroidOemGuide({
    required this.brandLabel,
    required this.steps,
  });

  final String brandLabel;
  final List<String> steps;
}

/// Android 平台原生能力与 Keystore 加密存储桥接服务。
///
/// 非 Android 平台调用所有方法均为安全 no-op，不触发任何平台通道。
class AndroidPlatformService {
  AndroidPlatformService._();

  static final AndroidPlatformService instance = AndroidPlatformService._();

  static const MethodChannel _channel = MethodChannel(
    'com.grademonitor.app/android_platform',
  );

  bool _initialized = false;
  bool get isInitialized => _initialized;

  String? _appDataDir;
  String? get appDataDir => _appDataDir;

  String _manufacturer = '';
  String _brand = '';
  String _model = '';
  int _sdkInt = 0;
  List<String> _bundledCurriculumGrades = const <String>[];
  Map<String, dynamic>? _cachedDynamicColorData;

  String get manufacturer => _manufacturer;
  String get brand => _brand;
  String get model => _model;
  int get sdkInt => _sdkInt;
  List<String> get bundledCurriculumGrades => _bundledCurriculumGrades;
  Map<String, dynamic>? get cachedDynamicColorData => _cachedDynamicColorData;

  /// Keystore 解密后的内存热缓存（支持同步读写 API，同时异步写穿回 Android Keystore）
  final Map<String, String> _secureCache = <String, String>{};
  Future<void> _writeQueue = Future<void>.value();

  /// 启动初始化：获取应用私有目录、设备信息，并从 Android Keystore 预加载密文。
  Future<void> init() async {
    if (!Platform.isAndroid) return;
    if (_initialized) return;

    try {
      final dir = await _channel.invokeMethod<String>('getAppDataDir');
      if (dir != null && dir.isNotEmpty) {
        _appDataDir = dir;
      }
    } catch (e) {
      debugPrint('[AndroidPlatform] getAppDataDir failed: $e');
    }

    try {
      final rawSecrets = await _channel.invokeMapMethod<String, String>(
        'secureGetAll',
      );
      _secureCache
        ..clear()
        ..addAll(rawSecrets ?? const <String, String>{});
    } catch (e) {
      debugPrint('[AndroidPlatform] secureGetAll failed: $e');
    }

    try {
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'getDeviceInfo',
      );
      if (info != null) {
        _manufacturer = (info['manufacturer'] ?? '').toString();
        _brand = (info['brand'] ?? '').toString();
        _model = (info['model'] ?? '').toString();
        _sdkInt = (info['sdkInt'] as num?)?.toInt() ?? 0;
      }
    } catch (e) {
      debugPrint('[AndroidPlatform] getDeviceInfo failed: $e');
    }

    try {
      final grades = await _channel.invokeListMethod<String>(
        'listBundledCurricula',
      );
      if (grades != null) {
        _bundledCurriculumGrades = List<String>.unmodifiable(grades);
      }
      await _channel.invokeMethod<bool>('clearTempCurricula');
    } catch (e) {
      debugPrint('[AndroidPlatform] listBundledCurricula failed: $e');
    }

    await fetchDynamicColorPalette();

    _initialized = true;
  }

  // ---------- Android Keystore 同步封装（异步写穿持久化） ----------

  String? readSecureSync(String key) {
    if (!Platform.isAndroid) return null;
    final value = _secureCache[key];
    return (value != null && value.isNotEmpty) ? value : null;
  }

  bool writeSecureSync(String key, String value) {
    if (!Platform.isAndroid) return false;
    if (value.isEmpty) {
      deleteSecureSync(key);
      return true;
    }
    _secureCache[key] = value;
    _enqueueWrite(() async {
      await _channel.invokeMethod<bool>('securePut', <String, dynamic>{
        'key': key,
        'value': value,
      });
    });
    return true;
  }

  Future<String?> getOrCreateAcademicCacheKey({required bool allowCreate}) {
    return _channel.invokeMethod<String>('secureGetOrCreateAcademicCacheKey', {
      'allowCreate': allowCreate,
    });
  }

  bool deleteSecureSync(String key) {
    if (!Platform.isAndroid) return true;
    _secureCache.remove(key);
    _enqueueWrite(() async {
      await _channel.invokeMethod<bool>('secureDelete', <String, dynamic>{
        'key': key,
      });
    });
    return true;
  }

  /// 异步删除 Keystore 条目并返回平台侧实际执行结果。
  Future<bool> deleteSecure(String key) async {
    _secureCache.remove(key);
    if (!Platform.isAndroid) return true;
    var ok = false;
    final task = _writeQueue.then((_) async {
      try {
        final deleted = await _channel.invokeMethod<bool>(
          'secureDelete',
          <String, dynamic>{'key': key},
        );
        ok = deleted ?? true;
      } catch (e) {
        debugPrint('[AndroidPlatform] secure delete failed: ${e.runtimeType}');
        ok = false;
      }
    });
    _writeQueue = task;
    await task;
    return ok;
  }

  /// 等待所有挂起的 Keystore 写入落盘（后台任务退出前调用）。
  Future<void> flushSecureWrites() => _writeQueue;

  void _enqueueWrite(Future<void> Function() task) {
    _writeQueue = _writeQueue.then((_) async {
      try {
        await task();
      } catch (e) {
        debugPrint('[AndroidPlatform] secure write failed: $e');
      }
    });
  }

  // ---------- 电池优化 / 通知 / 自启动系统引导 ----------

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>(
            'requestIgnoreBatteryOptimizations',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openBatteryOptimizationSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'openBatteryOptimizationSettings',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openAppDetailsSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAppDetailsSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openNotificationSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openNotificationSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openAutoStartSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAutoStartSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> areNotificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('areNotificationsEnabled') ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 在 Android 原生层为“成绩更新”和“排名更新”注册支持横幅弹出的高优先级通知渠道。
  Future<void> ensureBannerNotificationChannels() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('ensureBannerNotificationChannels');
    } catch (_) {}
  }

  /// 读取 Android 系统动态取色（Material You Monet 色板或壁纸主色）。
  Future<Map<String, dynamic>?> fetchDynamicColorPalette() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getDynamicColorPalette',
      );
      _cachedDynamicColorData = raw == null
          ? null
          : Map<String, dynamic>.unmodifiable(raw);
      return _cachedDynamicColorData;
    } catch (e) {
      debugPrint('[AndroidPlatform] getDynamicColorPalette failed: $e');
      return null;
    }
  }

  /// 调用 Android 系统原生 Toast 提示（手机端不再自绘 Toast 浮层）。
  Future<void> showToast(String message, {bool long = false}) async {
    if (!Platform.isAndroid || message.trim().isEmpty) return;
    try {
      await _channel.invokeMethod<bool>('showToast', <String, dynamic>{
        'message': message,
        'long': long,
      });
    } catch (_) {}
  }

  Future<bool> openUrl(String url) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openUrl', <String, dynamic>{
            'url': url,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 拉起 Android 系统包安装器安装已验签的 APK。
  /// 返回值：`'launched'`（已拉起）/ `'need_permission'`（已跳转授权未知来源安装）/ `'failed'`。
  Future<String> installApk(String apkPath) async {
    if (!Platform.isAndroid) return 'failed';
    try {
      return await _channel.invokeMethod<String>(
            'installApk',
            <String, dynamic>{'path': apkPath},
          ) ??
          'failed';
    } catch (_) {
      return 'failed';
    }
  }

  /// 调用 Android 原生 PackageManager 校验证书链与包名：
  /// 校验包名一致、签名证书 SHA-256 与当前已安装应用一致、且版本号未降级。
  Future<({bool ok, String reason})> verifyApkSignature(String apkPath) async {
    if (!Platform.isAndroid) return (ok: true, reason: '');
    try {
      final resp = await _channel.invokeMapMethod<String, dynamic>(
        'verifyApkSignature',
        <String, dynamic>{'path': apkPath},
      );
      if (resp == null) {
        return (ok: false, reason: '无法读取 APK 证书校验结果');
      }
      return (
        ok: resp['ok'] == true,
        reason: (resp['reason'] ?? '').toString(),
      );
    } catch (e) {
      return (ok: false, reason: 'APK 证书校验异常：$e');
    }
  }

  /// 读取打包在 Android APK `assets/curricula/<grade>.pdf.enc` 中的加密培养方案。
  Future<Uint8List?> readBundledCurriculum(String grade) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<Uint8List>(
        'readBundledCurriculum',
        <String, dynamic>{'grade': grade},
      );
    } catch (_) {
      return null;
    }
  }

  /// 将解密后的 PDF 字节通过 FileProvider 交给系统 PDF 查看器打开。
  Future<bool> openPdfBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'openPdfBytes',
            <String, dynamic>{'fileName': fileName, 'bytes': bytes},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> clearTempCurricula() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('clearTempCurricula');
    } catch (_) {}
  }

  // ---------- 前台保活服务与 WorkManager 后台调度 ----------

  Future<bool> startForegroundKeepAlive({String? title, String? text}) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'startForegroundKeepAlive',
            <String, dynamic>{
              'title': title ?? 'GradeMonitor 守护进程',
              'text': text ?? '当前在08:00-23:00期间每60分钟左右检查一次',
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> stopForegroundKeepAlive() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('stopForegroundKeepAlive') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isForegroundKeepAliveRunning() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'isForegroundKeepAliveRunning',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> scheduleBackgroundWork({required int intervalMinutes}) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'scheduleBackgroundWork',
            <String, dynamic>{
              'intervalMinutes': intervalMinutes < 15 ? 15 : intervalMinutes,
            },
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> cancelBackgroundWork() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('cancelBackgroundWork') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> setUiMonitorActive(bool active) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('setUiMonitorActive', <String, dynamic>{
        'active': active,
      });
    } catch (_) {}
  }

  Future<void> notifyBackgroundCheckComplete({bool ok = true}) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>(
        'backgroundCheckComplete',
        <String, dynamic>{'ok': ok},
      );
    } catch (_) {}
  }

  /// 根据当前监控配置同步 Android 后台保活策略：
  /// - WorkManager 周期兜底（进程被系统回收或重启后仍能按周期检查）
  /// - 可选前台保活服务（挂静默通知，提高国产系统锁屏后持续存活率）
  Future<void> syncBackgroundMonitor({
    required bool enabled,
    required int intervalSeconds,
    required bool foregroundKeepAlive,
    String startTime = '08:00',
    String endTime = '23:00',
  }) async {
    if (!Platform.isAndroid) return;
    if (!enabled) {
      await setUiMonitorActive(false);
      await stopForegroundKeepAlive();
      await cancelBackgroundWork();
      return;
    }

    final minutes = (intervalSeconds / 60).ceil().clamp(15, 1440);
    await scheduleBackgroundWork(intervalMinutes: minutes);

    if (foregroundKeepAlive) {
      final intervalMin = (intervalSeconds / 60).round();
      final bodyText = intervalMin >= 1
          ? '当前在$startTime-$endTime期间每$intervalMin分钟左右检查一次'
          : '当前在$startTime-$endTime期间每$intervalSeconds秒左右检查一次';
      await startForegroundKeepAlive(
        title: 'GradeMonitor 守护进程',
        text: bodyText,
      );
    } else {
      await stopForegroundKeepAlive();
    }
  }

  /// 按当前设备厂商返回定制化的后台保活设置步骤。
  AndroidOemGuide get oemGuide {
    final key = '${_manufacturer.toLowerCase()} ${_brand.toLowerCase()}';
    if (key.contains('xiaomi') ||
        key.contains('redmi') ||
        key.contains('poco')) {
      return const AndroidOemGuide(
        brandLabel: '小米 / Redmi（澎湃 OS / MIUI）',
        steps: [
          '在“省电策略”中将 GradeMonitor 设为“无限制”。',
          '在“自启动管理”中开启 GradeMonitor 允许自启动。',
          '在最近任务界面长按或下拉卡片，为 GradeMonitor 加上锁头防止一键清理。',
        ],
      );
    }
    if (key.contains('huawei') || key.contains('honor')) {
      return const AndroidOemGuide(
        brandLabel: '华为 / 荣耀（HarmonyOS / EMUI / MagicOS）',
        steps: [
          '进入“应用启动管理”，关闭 GradeMonitor 的“自动管理”。',
          '在弹出的手动管理中同时开启“允许自启动”“允许关联启动”“允许后台活动”。',
          '在电池优化设置中将 GradeMonitor 设为“不允许（忽略优化）”。',
          '进入“通知管理”，为“成绩更新”和“排名更新”开启“横幅”提醒，确保及时弹出。',
        ],
      );
    }
    if (key.contains('oppo') ||
        key.contains('realme') ||
        key.contains('oneplus')) {
      return const AndroidOemGuide(
        brandLabel: 'OPPO / 一加 / 真我（ColorOS）',
        steps: [
          '在“耗电管理”中开启“允许完全后台行为”与“允许应用自启动”。',
          '在“电池优化”中将 GradeMonitor 设为“不优化”。',
          '在多任务视图中点击右上角菜单将 GradeMonitor 锁定。',
        ],
      );
    }
    if (key.contains('vivo') || key.contains('iqoo')) {
      return const AndroidOemGuide(
        brandLabel: 'vivo / iQOO（OriginOS）',
        steps: [
          '在“电池 → 后台耗电管理”中将 GradeMonitor 设为“允许后台高耗电”。',
          '在“i 管家 → 应用管理 → 权限管理 → 自启动”中允许 GradeMonitor 自启动。',
          '在后台多任务界面下拉卡片锁定 GradeMonitor。',
        ],
      );
    }
    if (key.contains('samsung')) {
      return const AndroidOemGuide(
        brandLabel: '三星（One UI）',
        steps: [
          '进入“应用信息 → 电池”，将 GradeMonitor 设为“不受限制”。',
          '在“设备维护 → 电池 → 后台使用限制”中，将 GradeMonitor 加入“永不休眠的应用”。',
        ],
      );
    }
    return const AndroidOemGuide(
      brandLabel: 'Android 设备',
      steps: [
        '在系统电池设置中将 GradeMonitor 设为“不受限制 / 忽略电池优化”。',
        '若系统自带手机管家或自启动管理，请允许 GradeMonitor 后台运行与自启动。',
        '建议开启下方的“前台保活通知”，可大幅降低锁屏后进程被回收的概率。',
      ],
    );
  }
}
