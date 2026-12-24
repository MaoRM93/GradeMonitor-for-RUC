/// iOS 平台原生能力桥：沙盒目录、Keychain 凭据镜像与 Quick Look PDF 预览。
///
/// 仅 iOS 生效，其它平台安全 no-op。Keychain 条目按应用 service `GradeMonitor`
/// 与既有 account 键隔离，可访问性为 `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 一次 Keychain 同步读取的状态（区分不存在、锁定与原生错误）。
enum SecureReadState {
  present,
  missing,
  unsupported,
  tempUnavailable,
  accessDenied,
  readFailed,
}

class SecureReadResult {
  const SecureReadResult(this.state, [this.value, this.errorCode]);

  final SecureReadState state;
  final String? value;
  final String? errorCode;

  bool get isError =>
      state == SecureReadState.tempUnavailable ||
      state == SecureReadState.accessDenied ||
      state == SecureReadState.readFailed;
}

/// 一批 Keychain 异步写入/删除操作的独立提交句柄。
///
/// 避免并发调用共享全局失败标志导致第一个等待者清零后第二个等待者误判成功。
class SecureWriteBatch {
  SecureWriteBatch(List<Future<bool>> futures)
    : _futures = List<Future<bool>>.unmodifiable(futures);

  final List<Future<bool>> _futures;

  /// 本批次包含的操作数量。
  int get length => _futures.length;

  /// 等待本批次全部操作完成，仅当全部返回 true 时返回 true。
  Future<bool> commit() async {
    if (_futures.isEmpty) return true;
    final results = await Future.wait<bool>(_futures);
    return results.every((ok) => ok);
  }
}

class IosPlatformService {
  IosPlatformService._();

  static final IosPlatformService instance = IosPlatformService._();

  static const MethodChannel channel = MethodChannel(
    'com.grademonitor.app/ios_platform',
  );

  /// 统一的 Keychain account 常量，供预加载与各存储模块共同引用。
  static const String keyJwPassword = 'jw-password';
  static const String keySessionCookies = 'session-cookies';
  static const String secretPrefix = 'secret_';
  static const String keyVPassword = '${secretPrefix}v-password';
  static const String keyAcademicCacheKey =
      '${secretPrefix}academic-cache-key-v1';
  static const String keyCareerOAuthCredentials =
      '${secretPrefix}career-oauth-credentials';
  static const String keyCareerOAuthSession =
      '${secretPrefix}career-oauth-session';
  static const String keyDeveloperToken = '${secretPrefix}developer-token';
  static const String keyDeveloperLogin = '${secretPrefix}developer-login';
  static const String keyDeveloperMngId = '${secretPrefix}developer-mngid';
  static const String keyDeveloperUserId = '${secretPrefix}developer-userid';
  static const String keyMirrorPublishToken =
      '${secretPrefix}mirror-publish-token';

  static String secretKey(String name) => '$secretPrefix$name';

  /// 本应用实际使用到的 Keychain account；启动时仅预加载这些条目。
  static const List<String> preloadedKeys = <String>[
    keyJwPassword,
    keySessionCookies,
    keyVPassword,
    keyAcademicCacheKey,
    keyCareerOAuthCredentials,
    keyCareerOAuthSession,
    keyDeveloperToken,
    keyDeveloperLogin,
    keyDeveloperMngId,
    keyDeveloperUserId,
    keyMirrorPublishToken,
  ];

  static final Set<String> _preloadedKeySet = Set<String>.unmodifiable(
    preloadedKeys,
  );

  /// 判断键是否已注册到预加载列表中。
  static bool isRegisteredKey(String key) => _preloadedKeySet.contains(key);

  static void _assertRegisteredKey(String key) {
    assert(
      _preloadedKeySet.contains(key),
      '未注册的 iOS Keychain 键名: $key，请先添加到 IosPlatformService.preloadedKeys',
    );
  }

  @visibleForTesting
  static bool? debugEnabledOverride;

  @visibleForTesting
  static Future<Directory> Function()? debugAppSupportProvider;

  @visibleForTesting
  static Future<Directory> Function()? debugTempProvider;

  static bool get _supported => debugEnabledOverride ?? Platform.isIOS;

  bool get isSupported => _supported;

  String? _dataDir;
  String? _tempRoot;
  String? get appDataDir => _dataDir;
  String? get tempDir => _tempRoot;

  bool _initialized = false;
  bool get isInitialized => _initialized;

  SecureReadState _loadState = SecureReadState.unsupported;
  SecureReadState get loadState => _loadState;
  bool get isSecureLoaded =>
      _loadState != SecureReadState.unsupported &&
      _loadState != SecureReadState.tempUnavailable &&
      _loadState != SecureReadState.accessDenied &&
      _loadState != SecureReadState.readFailed &&
      _loadState != SecureReadState.missing;

  final Map<String, String> _secureCache = <String, String>{};
  Future<void> _writeQueue = Future<void>.value();
  Future<bool>? _preloading;
  final Set<Future<bool>> _inflightOps = <Future<bool>>{};
  final List<List<Future<bool>>> _captureStack = <List<Future<bool>>>[];
  final List<Future<bool>> _unawaitedSinceCommit = <Future<bool>>[];

  /// 启动初始化：解析并缓存 Application Support / 临时目录，再预加载 Keychain。
  Future<void> init() async {
    if (!_supported || _initialized) return;
    await _ensureDirectories();
    await ensureSecureLoaded();
    _initialized = true;
  }

  Future<void> _ensureDirectories() async {
    if (_dataDir != null && _tempRoot != null) return;
    try {
      final support = debugAppSupportProvider != null
          ? await debugAppSupportProvider!()
          : await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'GradeMonitor'));
      if (!dir.existsSync()) dir.createSync(recursive: true);
      _dataDir = dir.path;
    } catch (e) {
      debugPrint('[IosPlatform] 解析 Application Support 目录失败: ${e.runtimeType}');
    }
    try {
      final temp = debugTempProvider != null
          ? await debugTempProvider!()
          : await getTemporaryDirectory();
      final dir = Directory(p.join(temp.path, 'GradeMonitor'));
      if (!dir.existsSync()) dir.createSync(recursive: true);
      _tempRoot = dir.path;
    } catch (e) {
      debugPrint('[IosPlatform] 解析临时目录失败: ${e.runtimeType}');
    }
  }

  Future<String?> resolvePersistentDir() async {
    if (!_supported) return null;
    await _ensureDirectories();
    return _dataDir;
  }

  Future<String?> resolveTempDir() async {
    if (!_supported) return null;
    await _ensureDirectories();
    return _tempRoot;
  }

  /// 预加载 Keychain 条目。锁定或原生错误时保留既有数据并允许之后重试。
  Future<bool> ensureSecureLoaded({bool force = false}) {
    if (!_supported) {
      _loadState = SecureReadState.unsupported;
      return Future<bool>.value(false);
    }
    if (!force && _loadState == SecureReadState.unsupported) {
      // 尚未加载过。
    } else if (!force &&
        (_loadState == SecureReadState.present ||
            _loadState == SecureReadState.missing)) {
      return Future<bool>.value(true);
    }
    final running = _preloading;
    if (running != null) return running;
    final future = _preload();
    _preloading = future;
    return future.whenComplete(() {
      if (identical(_preloading, future)) _preloading = null;
    });
  }

  Future<bool> _preload() async {
    try {
      final raw = await channel.invokeMapMethod<String, String>(
        'secureGetAll',
        <String, dynamic>{'keys': preloadedKeys},
      );
      final snapshot = <String, String>{};
      raw?.forEach((key, value) {
        if (preloadedKeys.contains(key) && value.isNotEmpty) {
          snapshot[key] = value;
        }
      });
      _secureCache
        ..clear()
        ..addAll(snapshot);
      _loadState = snapshot.isEmpty
          ? SecureReadState.missing
          : SecureReadState.present;
      return true;
    } on PlatformException catch (e) {
      switch (e.code) {
        case 'keychain_locked':
          _loadState = SecureReadState.tempUnavailable;
        case 'keychain_denied':
          _loadState = SecureReadState.accessDenied;
        default:
          _loadState = SecureReadState.readFailed;
      }
      debugPrint('[IosPlatform] Keychain 预加载失败: ${e.code}');
      return false;
    } on MissingPluginException {
      _loadState = SecureReadState.readFailed;
      debugPrint('[IosPlatform] Keychain 原生通道未注册');
      return false;
    } catch (e) {
      _loadState = SecureReadState.readFailed;
      debugPrint('[IosPlatform] Keychain 预加载异常: ${e.runtimeType}');
      return false;
    }
  }

  /// 重新读取 Keychain（用于锁定/错误恢复，或确认写入失败后的回滚）。
  Future<bool> reloadSecure({bool force = true}) async {
    if (!_supported) return false;
    await _writeQueue;
    return ensureSecureLoaded(force: force);
  }

  /// 判断当前是否已具备安全读写前提；未就绪时触发异步重试但不阻塞调用方。
  bool get secureReady =>
      _loadState == SecureReadState.present ||
      _loadState == SecureReadState.missing;

  /// 在同步代码块内捕获所有入队的 Keychain 写入/删除，返回独立提交句柄。
  SecureWriteBatch captureWrites(void Function() action) {
    final bucket = <Future<bool>>[];
    _captureStack.add(bucket);
    try {
      action();
    } finally {
      _captureStack.removeLast();
    }
    return SecureWriteBatch(bucket);
  }

  SecureReadResult readSecure(String key) {
    if (!_supported) {
      return const SecureReadResult(SecureReadState.unsupported);
    }
    _assertRegisteredKey(key);
    if (!secureReady) {
      final state = switch (_loadState) {
        SecureReadState.tempUnavailable => SecureReadState.tempUnavailable,
        SecureReadState.accessDenied => SecureReadState.accessDenied,
        _ => SecureReadState.readFailed,
      };
      return SecureReadResult(state, null, _loadState.name);
    }
    final value = _secureCache[key];
    if (value == null || value.isEmpty) {
      return const SecureReadResult(SecureReadState.missing);
    }
    return SecureReadResult(SecureReadState.present, value);
  }

  String? readSecureSync(String key) {
    final result = readSecure(key);
    return result.state == SecureReadState.present ? result.value : null;
  }

  bool writeSecureSync(String key, String value) {
    if (!_supported) return false;
    _assertRegisteredKey(key);
    if (value.isEmpty) return deleteSecureSync(key);
    if (!secureReady) return false;
    _secureCache[key] = value;
    _enqueuePut(key, value);
    return true;
  }

  Future<bool> putSecure(String key, String value) {
    if (!_supported) return Future<bool>.value(false);
    _assertRegisteredKey(key);
    if (value.isEmpty) return deleteSecure(key);
    if (!secureReady) return Future<bool>.value(false);
    _secureCache[key] = value;
    return _enqueuePut(key, value);
  }

  bool deleteSecureSync(String key) {
    if (!_supported) return true;
    _assertRegisteredKey(key);
    _secureCache.remove(key);
    _enqueueDelete(key);
    return true;
  }

  Future<bool> deleteSecure(String key) {
    if (!_supported) return Future<bool>.value(true);
    _assertRegisteredKey(key);
    _secureCache.remove(key);
    return _enqueueDelete(key);
  }

  void _trackOp(Future<bool> future) {
    _inflightOps.add(future);
    if (_captureStack.isEmpty) {
      _unawaitedSinceCommit.add(future);
    } else {
      for (final bucket in _captureStack) {
        bucket.add(future);
      }
    }
    future.whenComplete(() {
      _inflightOps.remove(future);
    });
  }

  Future<bool> _enqueuePut(String key, String value) {
    final completer = Completer<bool>();
    final future = completer.future;
    _trackOp(future);
    _writeQueue = _writeQueue.then((_) async {
      try {
        final ok = await channel.invokeMethod<bool>(
          'securePut',
          <String, dynamic>{'key': key, 'value': value},
        );
        final success = ok == true;
        if (success) {
          debugPrint('[IosPlatform] Keychain 持久化成功: $key');
        } else {
          debugPrint('[IosPlatform] Keychain 持久化失败: $key');
        }
        if (!completer.isCompleted) completer.complete(success);
      } catch (e) {
        debugPrint('[IosPlatform] Keychain 持久化异常 ($key): ${e.runtimeType}');
        if (!completer.isCompleted) completer.complete(false);
      }
    });
    return future;
  }

  Future<bool> _enqueueDelete(String key) {
    final completer = Completer<bool>();
    final future = completer.future;
    _trackOp(future);
    _writeQueue = _writeQueue.then((_) async {
      try {
        final ok = await channel.invokeMethod<bool>(
          'secureDelete',
          <String, dynamic>{'key': key},
        );
        final success = ok ?? true;
        if (!success) {
          debugPrint('[IosPlatform] Keychain 删除失败: $key');
        }
        if (!completer.isCompleted) completer.complete(success);
      } catch (e) {
        debugPrint('[IosPlatform] Keychain 删除异常 ($key): ${e.runtimeType}');
        if (!completer.isCompleted) completer.complete(false);
      }
    });
    return future;
  }

  /// 等待已经排队的 Keychain 写入/删除执行完毕，返回快照内操作是否全部成功。
  ///
  /// 注意：不再使用读取后清零的全局失败标志；并发等待者各自通过独立 Future
  /// 汇总结果。需要严格批次隔离时优先使用 [captureWrites]。
  Future<bool> commitSecureWrites() async {
    if (!_supported) return true;
    final snapshot = <Future<bool>>{
      ..._unawaitedSinceCommit,
      ..._inflightOps,
    }.toList(growable: false);
    if (snapshot.isEmpty) {
      await _writeQueue;
      return true;
    }
    final results = await Future.wait<bool>(snapshot);
    await _writeQueue;
    // 仅在队列已排空且没有仍在途的新操作时清理已完成历史记录，
    // 避免并发调用者提前清空其他调用者仍在等待的失败结果。
    if (_inflightOps.isEmpty) {
      _unawaitedSinceCommit.removeWhere(snapshot.contains);
    }
    return results.every((ok) => ok);
  }

  /// 兼容既有调用点：仅等待队列完成，不改变返回值。
  Future<void> flushSecureWrites() => _writeQueue;

  Future<String?> getOrCreateAcademicCacheKey({
    required bool allowCreate,
  }) async {
    if (!_supported) return null;
    try {
      final encoded = await channel.invokeMethod<String>(
        'secureGetOrCreateAcademicCacheKey',
        <String, dynamic>{'allowCreate': allowCreate},
      );
      if (encoded != null && encoded.isNotEmpty) {
        _secureCache[keyAcademicCacheKey] = encoded;
      }
      return encoded;
    } catch (e) {
      debugPrint('[IosPlatform] 获取缓存密钥失败: ${e.runtimeType}');
      return null;
    }
  }

  Future<bool> openPdfBytes({
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (!_supported) return false;
    try {
      return await channel.invokeMethod<bool>('openPdfBytes', <String, dynamic>{
            'fileName': fileName,
            'bytes': bytes,
          }) ??
          false;
    } catch (e) {
      debugPrint('[IosPlatform] Quick Look 打开 PDF 失败: ${e.runtimeType}');
      return false;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _dataDir = null;
    _tempRoot = null;
    _initialized = false;
    _loadState = SecureReadState.unsupported;
    _secureCache.clear();
    _writeQueue = Future<void>.value();
    _inflightOps.clear();
    _captureStack.clear();
    _unawaitedSinceCommit.clear();
    _preloading = null;
  }
}
