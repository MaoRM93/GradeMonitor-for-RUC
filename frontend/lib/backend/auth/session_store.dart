/// 登录会话持久化（把 cookie 加密落盘，供监控循环与静默续期复用）。
///
/// 1:1 移植自 `backend/auth/session_store.py`，保持与 Python 版 100% 兼容的
/// 加密持久化格式：
/// - macOS：登录钥匙串（`service=GradeMonitor`, `account=session-cookies`）
/// - Windows：DPAPI 加密写入 `<数据目录>/session.json`
/// - 其它平台或降级：0600 权限文件 + Base64 编码写入 `<数据目录>/session.json`
///
/// 读失败一律返回 `null`，绝不抛异常打断 App 启动。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';

final AppLogger _logger = AppLogger('backend.auth.session_store');

/// 可注入的会话安全存储后端（用于测试隔离，禁止回退到正式系统存储）。
abstract class SessionStorageBackend {
  bool save(Map<String, dynamic> payload);
  Map<String, dynamic>? load();
  bool clear();
}

/// 纯内存会话存储后端（供自动化测试与隔离模拟使用）。
class InMemorySessionBackend implements SessionStorageBackend {
  Map<String, dynamic>? payload;
  int saveCalls = 0;
  int loadCalls = 0;
  int clearCalls = 0;

  @override
  bool save(Map<String, dynamic> payload) {
    saveCalls++;
    this.payload = Map<String, dynamic>.from(payload);
    return true;
  }

  @override
  Map<String, dynamic>? load() {
    loadCalls++;
    return payload == null ? null : Map<String, dynamic>.from(payload!);
  }

  @override
  bool clear() {
    clearCalls++;
    payload = null;
    return true;
  }
}

/// 登录会话持久化存储。
class SessionStore {
  SessionStore._();

  static const String sessionFileName = 'session.json';
  static const String keychainService = 'GradeMonitor';
  static const String keychainAccount = 'session-cookies';

  /// 测试专用会话安全存储后端覆盖；设置后完全绕过平台钥匙串 / DPAPI / Keystore / 文件。
  static SessionStorageBackend? testBackendOverride;

  /// 最近一次会话读取状态与变更元数据（不含 Cookie 或账号明文）。
  static CredentialReadState lastReadState = CredentialReadState.missing;
  static DateTime? lastStateChangeUtc;
  static String? lastStateError;
  static String? lastChangeSource;
  static CredentialClearReason? lastClearReason;

  static void _recordState({
    CredentialReadState? readState,
    String? source,
    CredentialClearReason? reason,
    String? error,
  }) {
    if (readState != null) {
      lastReadState = readState;
    }
    lastStateChangeUtc = DateTime.now().toUtc();
    if (source != null && source.isNotEmpty) {
      lastChangeSource = source;
    }
    if (reason != null) {
      lastClearReason = reason;
    }
    lastStateError = error;
  }

  static void _guardTestStorage(String op) {
    if (testBackendOverride == null &&
        (CredentialsStorage.blockRealStorage ||
            CacheStorage.testDataDirOverride != null)) {
      _logger.warning('测试环境未配置会话安全存储隔离，已拒绝执行 $op');
      throw StateError('测试环境未配置会话安全存储隔离，已拒绝访问正式系统安全存储 ($op)');
    }
  }

  static Map<String, dynamic>? _cache;
  static bool _loaded = false;

  static String _dataFile(String name) => CacheStorage.getDataFilePath(name);

  /// 清空进程内会话缓存（测试或强制重载时调用）。
  static void resetMemoryCache() {
    _cache = null;
    _loaded = false;
  }

  /// 重置测试隔离覆盖与状态元数据。
  static void resetTestOverrides() {
    testBackendOverride = null;
    memoryOnly = false;
    lastReadState = CredentialReadState.missing;
    lastStateChangeUtc = null;
    lastStateError = null;
    lastChangeSource = null;
    lastClearReason = null;
    resetMemoryCache();
  }

  // ---------------------------------------------------------------- 加解密

  /// macOS：写进登录钥匙串。
  static bool _macEncrypt(String plain) {
    try {
      final asciiPlain = _escapeNonAscii(plain);
      final updateResult = Process.runSync('security', <String>[
        'add-generic-password',
        '-U',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
        '-w',
        asciiPlain,
      ]);
      if (updateResult.exitCode == 0) {
        return true;
      }
      Process.runSync('security', const <String>[
        'delete-generic-password',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
      ]);
      final result = Process.runSync('security', <String>[
        'add-generic-password',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
        '-w',
        asciiPlain,
        '-U',
      ]);
      return result.exitCode == 0;
    } catch (e) {
      _logger.warning('写钥匙串失败: $e');
      return false;
    }
  }

  /// 将非 ASCII 字符转义为 `\uXXXX`，避免 macOS `security -w` 导出为十六进制串。
  static String _escapeNonAscii(String input) {
    final sb = StringBuffer();
    for (final unit in input.codeUnits) {
      if (unit <= 0x7F) {
        sb.writeCharCode(unit);
      } else {
        sb.write(r'\u');
        sb.write(unit.toRadixString(16).padLeft(4, '0'));
      }
    }
    return sb.toString();
  }

  /// macOS：从登录钥匙串读取；返回 `(文本, 是否明确不存在)`。
  static (String?, bool) _macDecrypt() {
    try {
      final result = Process.runSync('security', const <String>[
        'find-generic-password',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
        '-w',
      ]);
      if (result.exitCode != 0) {
        // 44 = errSecItemNotFound，其余状态（如钥匙串暂时锁定）允许后续重试
        return (null, result.exitCode == 44);
      }
      final text = result.stdout.toString().trim();
      return (text.isEmpty ? null : text, text.isEmpty);
    } catch (_) {
      return (null, false);
    }
  }

  /// Windows：调用 DPAPI 加密。
  static Uint8List? _dpapiEncrypt(String plain) {
    return CredentialsStorage.winDpapiProtect(
      Uint8List.fromList(utf8.encode(plain)),
    );
  }

  /// Windows：调用 DPAPI 解密。
  static String? _dpapiDecrypt(Uint8List blob) {
    final decrypted = CredentialsStorage.winDpapiUnprotect(blob);
    if (decrypted == null) return null;
    try {
      return utf8.decode(decrypted);
    } catch (_) {
      return null;
    }
  }

  /// POSIX 下以 0600 权限写入字节文件。
  static void _writeBytesRestricted(String path, Uint8List bytes) {
    final file = File(path);
    final parent = file.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    file.writeAsBytesSync(bytes, flush: true);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', <String>['600', path]);
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------- 底层读写（与 Python 版 1:1 兼容）

  /// 保存会话。
  ///
  /// [sessionCookies] 格式为 `{"jw": {name: value}, "cas": {name: value}}`。
  /// [loginMode] 为 `"jw"` / `"cas"` / `"vruc"`。
  static bool save(
    Map<String, dynamic> sessionCookies, {
    String loginMode = '',
    String username = '',
    List<StoredCookie>? cookies,
    String source = '',
  }) {
    final jwMap = _toStringMap(sessionCookies['jw']);
    final casMap = _toStringMap(sessionCookies['cas']);

    final payload = <String, dynamic>{
      'version': 1,
      'login_mode': loginMode,
      'jw': jwMap,
      'cas': casMap,
      if (username.isNotEmpty) 'username': username,
      'saved_at': DateTime.now().toIso8601String(),
      if (cookies != null && cookies.isNotEmpty)
        'cookies': cookies.map((c) => c.toJson()).toList(),
    };
    final override = testBackendOverride;
    if (override != null) {
      _cache = payload;
      _loaded = true;
      final ok = override.save(payload);
      if (ok) {
        _recordState(
          readState: CredentialReadState.present,
          source: source.isEmpty ? 'test_backend' : source,
        );
      }
      return ok;
    }
    _guardTestStorage('save');

    _cache = payload;
    _loaded = true;

    if (memoryOnly) {
      _recordState(
        readState: CredentialReadState.present,
        source: source.isEmpty ? 'memory_only' : source,
      );
      return true;
    }
    final plain = jsonEncode(payload);
    final path = _dataFile(sessionFileName);

    if (IosPlatformService.instance.isSupported) {
      if (IosPlatformService.instance.writeSecureSync(
        IosPlatformService.keySessionCookies,
        plain,
      )) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        } catch (_) {}
        _recordState(
          readState: CredentialReadState.present,
          source: source.isEmpty ? 'save' : source,
        );
        _logger.info(
          '会话保存成功，平台=ios，模式=$loginMode，来源=${source.isEmpty ? "unknown" : source}',
        );
        return true;
      }
      _recordState(
        readState: CredentialReadState.unavailable,
        source: source,
        error: 'ios_keychain_write_failed',
      );
      _logger.warning('iOS Keychain 写会话失败，拒绝降级为明文 Base64');
      return false;
    }

    if (Platform.isAndroid) {
      if (AndroidPlatformService.instance.writeSecureSync(
        keychainAccount,
        plain,
      )) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        } catch (_) {}
        _recordState(
          readState: CredentialReadState.present,
          source: source.isEmpty ? 'save' : source,
        );
        _logger.info(
          '会话保存成功，平台=android，模式=$loginMode，来源=${source.isEmpty ? "unknown" : source}',
        );
        return true;
      }
      _recordState(
        readState: CredentialReadState.unavailable,
        source: source,
        error: 'android_keystore_write_failed',
      );
      _logger.warning('Android Keystore 写会话失败，拒绝降级为明文 Base64');
      return false;
    }

    if (Platform.isMacOS) {
      if (_macEncrypt(plain)) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            file.deleteSync();
          }
        } catch (_) {}
        _recordState(
          readState: CredentialReadState.present,
          source: source.isEmpty ? 'save' : source,
        );
        _logger.info(
          '会话保存成功，平台=macos，模式=$loginMode，来源=${source.isEmpty ? "unknown" : source}',
        );
        return true;
      }
    }

    if (Platform.isWindows) {
      final blob = _dpapiEncrypt(plain);
      if (blob != null && blob.isNotEmpty) {
        try {
          _writeBytesRestricted(path, blob);
          _recordState(
            readState: CredentialReadState.present,
            source: source.isEmpty ? 'save' : source,
          );
          _logger.info(
            '会话保存成功，平台=windows，模式=$loginMode，来源=${source.isEmpty ? "unknown" : source}',
          );
          return true;
        } catch (e) {
          _recordState(
            readState: CredentialReadState.readFailed,
            source: source,
            error: e.runtimeType.toString(),
          );
          _logger.warning('写会话文件失败: ${e.runtimeType}');
          return false;
        }
      }
    }

    // 兜底：0600 + base64
    try {
      final encoded = ascii.encode(base64.encode(utf8.encode(plain)));
      _writeBytesRestricted(path, Uint8List.fromList(encoded));
      _recordState(
        readState: CredentialReadState.present,
        source: source.isEmpty ? 'save' : source,
      );
      return true;
    } catch (e) {
      _recordState(
        readState: CredentialReadState.readFailed,
        source: source,
        error: e.runtimeType.toString(),
      );
      _logger.warning('写会话文件失败: ${e.runtimeType}');
      return false;
    }
  }

  /// 读取会话；不存在或损坏返回 `null`。
  static Map<String, dynamic>? load() {
    final override = testBackendOverride;
    if (override != null) {
      final payload = override.load();
      _cache = payload;
      _loaded = true;
      _recordState(
        readState: payload != null
            ? CredentialReadState.present
            : CredentialReadState.missing,
      );
      return payload;
    }
    _guardTestStorage('load');

    if (_loaded) {
      return _cache;
    }

    _loaded = true;
    _cache = null;

    String? plain;
    var macItemNotFound = true;

    if (IosPlatformService.instance.isSupported) {
      final result = IosPlatformService.instance.readSecure(
        IosPlatformService.keySessionCookies,
      );
      switch (result.state) {
        case SecureReadState.present:
          plain = result.value;
        case SecureReadState.missing:
          plain = null;
        case SecureReadState.tempUnavailable:
        case SecureReadState.accessDenied:
        case SecureReadState.readFailed:
          _loaded = false;
          _recordState(
            readState: result.state == SecureReadState.tempUnavailable
                ? CredentialReadState.tempUnavailable
                : result.state == SecureReadState.accessDenied
                ? CredentialReadState.accessDenied
                : CredentialReadState.readFailed,
            error: 'ios_session_${result.state.name}',
          );
          _logger.warning('会话读取暂不可用（iOS Keychain），保留原数据并允许重试');
          return null;
        case SecureReadState.unsupported:
          plain = null;
      }
    } else if (Platform.isAndroid) {
      plain = AndroidPlatformService.instance.readSecureSync(keychainAccount);
    } else if (Platform.isMacOS) {
      final macResult = _macDecrypt();
      plain = macResult.$1;
      macItemNotFound = macResult.$2;
    }

    if (plain == null) {
      final path = _dataFile(sessionFileName);
      final file = File(path);
      if (!file.existsSync()) {
        if (Platform.isMacOS && !macItemNotFound) {
          _loaded = false;
          _recordState(
            readState: CredentialReadState.tempUnavailable,
            error: 'keychain_session_temp_unavailable',
          );
          _logger.warning('会话读取失败，钥匙串暂时不可用');
        } else {
          _recordState(readState: CredentialReadState.missing);
        }
        return null;
      }

      Uint8List raw;
      try {
        raw = file.readAsBytesSync();
      } catch (e) {
        _recordState(
          readState: CredentialReadState.readFailed,
          error: e.runtimeType.toString(),
        );
        return null;
      }

      if (Platform.isWindows) {
        final decrypted = _dpapiDecrypt(raw);
        if (decrypted != null) {
          plain = decrypted;
        }
      }
      if (plain == null) {
        try {
          final b64Text = ascii.decode(raw).trim();
          plain = utf8.decode(base64.decode(b64Text));
        } catch (_) {
          plain = utf8.decode(raw, allowMalformed: true);
        }
      }
    }

    try {
      final decoded = jsonDecode(plain);
      if (decoded is! Map) {
        _recordState(
          readState: CredentialReadState.corrupted,
          error: 'session_not_map',
        );
        return null;
      }
      final payload = Map<String, dynamic>.from(decoded);
      _cache = payload;
      _recordState(readState: CredentialReadState.present);
      return payload;
    } catch (_) {
      _recordState(
        readState: CredentialReadState.corrupted,
        error: 'session_json_decode_failed',
      );
      _logger.warning('会话数据无法解析，按未登录处理');
      return null;
    }
  }

  /// 清除会话（退出登录时调用）。
  static bool memoryOnly = false;

  static bool clear({
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) {
    final override = testBackendOverride;
    if (override != null) {
      memoryOnly = false;
      _cache = null;
      _loaded = true;
      final ok = override.clear();
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'test_backend' : source,
        reason: reason,
      );
      return ok;
    }
    _guardTestStorage('clear');

    memoryOnly = false;
    _cache = null;
    _loaded = true;

    var ok = true;
    if (IosPlatformService.instance.isSupported) {
      ok =
          IosPlatformService.instance.deleteSecureSync(
            IosPlatformService.keySessionCookies,
          ) &&
          ok;
    } else if (Platform.isAndroid) {
      ok =
          AndroidPlatformService.instance.deleteSecureSync(keychainAccount) &&
          ok;
    } else if (Platform.isMacOS) {
      try {
        final result = Process.runSync('security', const <String>[
          'delete-generic-password',
          '-s',
          keychainService,
          '-a',
          keychainAccount,
        ]);
        if (result.exitCode != 0 && result.exitCode != 44) {
          ok = false;
          _logger.warning('清理钥匙串会话失败（exitCode=${result.exitCode}）');
        }
      } catch (e) {
        ok = false;
        _logger.warning('清理钥匙串会话异常: ${e.runtimeType}');
      }
    }

    try {
      final path = _dataFile(sessionFileName);
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (e) {
      ok = false;
      _logger.warning('删除会话文件失败: ${e.runtimeType}');
    }
    _recordState(
      readState: CredentialReadState.missing,
      source: source.isEmpty ? 'clear' : source,
      reason: reason,
      error: ok ? null : 'clear_session_failed',
    );
    _logger.info(
      '会话清除${ok ? "成功" : "失败"}，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
    );
    return ok;
  }

  /// 异步清除已保存会话（确保 Android Keystore 等异步清理结果可被上层核验）。
  static Future<bool> clearSessionAsync({
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) async {
    final override = testBackendOverride;
    if (override != null) {
      memoryOnly = false;
      _cache = null;
      _loaded = true;
      final ok = override.clear();
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'test_backend' : source,
        reason: reason,
      );
      return ok;
    }
    _guardTestStorage('clearSessionAsync');

    memoryOnly = false;
    _cache = null;
    _loaded = true;

    var ok = true;
    if (IosPlatformService.instance.isSupported) {
      final deleted = await IosPlatformService.instance.deleteSecure(
        IosPlatformService.keySessionCookies,
      );
      ok = deleted && ok;
      try {
        final path = _dataFile(sessionFileName);
        final file = File(path);
        if (file.existsSync()) {
          file.deleteSync();
        }
      } catch (e) {
        ok = false;
        _logger.warning('删除会话文件失败: ${e.runtimeType}');
      }
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'clearSessionAsync' : source,
        reason: reason,
        error: ok ? null : 'ios_delete_session_failed',
      );
      _logger.info(
        '会话清除${ok ? "成功" : "失败"}，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
      );
      return ok;
    }
    if (Platform.isAndroid) {
      ok =
          await AndroidPlatformService.instance.deleteSecure(keychainAccount) &&
          ok;
      try {
        final path = _dataFile(sessionFileName);
        final file = File(path);
        if (file.existsSync()) {
          file.deleteSync();
        }
      } catch (e) {
        ok = false;
        _logger.warning('删除会话文件失败: ${e.runtimeType}');
      }
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'clearSessionAsync' : source,
        reason: reason,
        error: ok ? null : 'android_delete_session_failed',
      );
      _logger.info(
        '会话清除${ok ? "成功" : "失败"}，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
      );
      return ok;
    }
    return clear(reason: reason, source: source);
  }

  /// 把已保存的 cookie 灌进 [HttpSession]。
  ///
  /// [host] 为 `"jw.ruc.edu.cn"` 或 `"cas.ruc.edu.cn"`。
  /// 返回灌入的 cookie 数量。
  static int applyToSession(HttpSession session, String host) {
    final payload = load();
    if (payload == null) {
      return 0;
    }

    final key = host.startsWith('cas.') ? 'cas' : 'jw';
    final cookies = _toStringMap(payload[key]);
    if (cookies.isEmpty) {
      return 0;
    }

    final toImport = <StoredCookie>[];
    cookies.forEach((name, value) {
      if (name.isNotEmpty && value.isNotEmpty) {
        toImport.add(
          StoredCookie(name: name, value: value, domain: host, path: '/'),
        );
      }
    });

    session.importCookies(toImport);
    return toImport.length;
  }

  /// 从 [HttpSession] 抓取 jw / cas 两域的 cookie。
  static Map<String, Map<String, String>> snapshot(HttpSession session) {
    return <String, Map<String, String>>{
      'jw': session.getCookieDict(domain: 'jw.ruc.edu.cn'),
      'cas': session.getCookieDict(domain: 'cas.ruc.edu.cn'),
    };
  }

  // ---------------------------------------------------------------- 高层封装接口

  /// 持久化整个 [HttpSession] 的 Cookie 快照（同时兼容 Python 版 `jw`/`cas` 字段
  /// 与完整 `StoredCookie` 列表）。
  static bool saveSession(
    HttpSession session, {
    String loginMode = '',
    String username = '',
    String source = '',
  }) {
    final snap = snapshot(session);
    final exported = session.exportCookies();
    return save(
      snap,
      loginMode: loginMode,
      username: username,
      cookies: exported,
      source: source,
    );
  }

  /// 从本地存储恢复 Cookie 到 [HttpSession]。
  ///
  /// 若存在完整 `StoredCookie` 列表则优先通过 [HttpSession.importCookies] 恢复；
  /// 同时兼容 Python 版仅包含 `jw` / `cas` 字典的 `session.json`。
  /// 返回是否成功恢复了至少一条有效 Cookie。
  static bool loadSession(HttpSession session) {
    final payload = load();
    if (payload == null) {
      return false;
    }

    final imported = <StoredCookie>[];

    final rawCookies = payload['cookies'];
    if (rawCookies is List && rawCookies.isNotEmpty) {
      for (final item in rawCookies) {
        if (item is Map) {
          final cookie = StoredCookie.fromJson(Map<String, dynamic>.from(item));
          if (cookie.name.isNotEmpty &&
              cookie.value.isNotEmpty &&
              !cookie.isExpired) {
            imported.add(cookie);
          }
        }
      }
    }

    if (imported.isNotEmpty) {
      session.importCookies(imported);
      return true;
    }

    // 兼容 Python 版仅含 jw / cas 键值字典的格式
    final jwCount = applyToSession(session, 'jw.ruc.edu.cn');
    final casCount = applyToSession(session, 'cas.ruc.edu.cn');
    return (jwCount + casCount) > 0;
  }

  /// 获取已保存会话的摘要信息（不回传敏感 Cookie 值）；无会话返回 `null`。
  static Map<String, dynamic>? getSessionInfo() {
    final payload = load();
    if (payload == null) {
      return null;
    }

    final jwMap = _toStringMap(payload['jw']);
    final casMap = _toStringMap(payload['cas']);
    final rawCookies = payload['cookies'];
    final cookieCount = rawCookies is List
        ? rawCookies.length
        : (jwMap.length + casMap.length);

    return <String, dynamic>{
      'version': payload['version'] ?? 1,
      'login_mode': (payload['login_mode'] ?? '').toString(),
      'username': (payload['username'] ?? '').toString(),
      'saved_at': (payload['saved_at'] ?? '').toString(),
      'has_jw': jwMap.isNotEmpty,
      'has_cas': casMap.isNotEmpty,
      'has_castgc':
          casMap.containsKey('CASTGC') && (casMap['CASTGC'] ?? '').isNotEmpty,
      'jw_cookie_names': jwMap.keys.toList(),
      'cas_cookie_names': casMap.keys.toList(),
      'cookie_count': cookieCount,
    };
  }

  /// 清除已保存的会话（等价于 [clear]）。
  static bool clearSession({
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) => clear(reason: reason, source: source);

  /// 本地是否存在已保存的会话。
  static bool hasSession() {
    final payload = load();
    if (payload == null) {
      return false;
    }
    final jwMap = _toStringMap(payload['jw']);
    final casMap = _toStringMap(payload['cas']);
    if (jwMap.isNotEmpty || casMap.isNotEmpty) {
      return true;
    }
    final rawCookies = payload['cookies'];
    return rawCookies is List && rawCookies.isNotEmpty;
  }

  static Map<String, String> _toStringMap(dynamic raw) {
    if (raw is! Map) return <String, String>{};
    final result = <String, String>{};
    raw.forEach((key, value) {
      if (key != null && value != null) {
        result[key.toString()] = value.toString();
      }
    });
    return result;
  }
}
