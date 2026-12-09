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

final AppLogger _logger = AppLogger('backend.auth.session_store');

/// 登录会话持久化存储。
class SessionStore {
  SessionStore._();

  static const String sessionFileName = 'session.json';
  static const String keychainService = 'GradeMonitor';
  static const String keychainAccount = 'session-cookies';

  static Map<String, dynamic>? _cache;
  static bool _loaded = false;

  static String _dataFile(String name) => CacheStorage.getDataFilePath(name);

  /// 清空进程内会话缓存（测试或强制重载时调用）。
  static void resetMemoryCache() {
    _cache = null;
    _loaded = false;
  }

  // ---------------------------------------------------------------- 加解密

  /// macOS：写进登录钥匙串。
  static bool _macEncrypt(String plain) {
    try {
      Process.runSync(
        'security',
        const <String>[
          'delete-generic-password',
          '-s',
          keychainService,
          '-a',
          keychainAccount,
        ],
      );
      final result = Process.runSync(
        'security',
        <String>[
          'add-generic-password',
          '-s',
          keychainService,
          '-a',
          keychainAccount,
          '-w',
          plain,
          '-U',
        ],
      );
      return result.exitCode == 0;
    } catch (e) {
      _logger.warning('写钥匙串失败: $e');
      return false;
    }
  }

  /// macOS：从登录钥匙串读取。
  static String? _macDecrypt() {
    try {
      final result = Process.runSync(
        'security',
        const <String>[
          'find-generic-password',
          '-s',
          keychainService,
          '-a',
          keychainAccount,
          '-w',
        ],
      );
      if (result.exitCode != 0) {
        return null;
      }
      final text = result.stdout.toString().trim();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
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
    _cache = payload;
    _loaded = true;

    final plain = jsonEncode(payload);
    final path = _dataFile(sessionFileName);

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
        return true;
      }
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
        return true;
      }
    }

    if (Platform.isWindows) {
      final blob = _dpapiEncrypt(plain);
      if (blob != null && blob.isNotEmpty) {
        try {
          _writeBytesRestricted(path, blob);
          return true;
        } catch (e) {
          _logger.warning('写会话文件失败: $e');
          return false;
        }
      }
    }

    // 兜底：0600 + base64
    try {
      final encoded = ascii.encode(base64.encode(utf8.encode(plain)));
      _writeBytesRestricted(path, Uint8List.fromList(encoded));
      return true;
    } catch (e) {
      _logger.warning('写会话文件失败: $e');
      return false;
    }
  }

  /// 读取会话；不存在或损坏返回 `null`。
  static Map<String, dynamic>? load() {
    if (_loaded) {
      return _cache;
    }

    _loaded = true;
    _cache = null;

    String? plain;

    if (Platform.isAndroid) {
      plain = AndroidPlatformService.instance.readSecureSync(keychainAccount);
    } else if (Platform.isMacOS) {
      plain = _macDecrypt();
    }

    if (plain == null) {
      final path = _dataFile(sessionFileName);
      final file = File(path);
      if (!file.existsSync()) {
        return null;
      }

      Uint8List raw;
      try {
        raw = file.readAsBytesSync();
      } catch (_) {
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
        return null;
      }
      final payload = Map<String, dynamic>.from(decoded);
      _cache = payload;
      return payload;
    } catch (_) {
      _logger.warning('会话数据无法解析，按未登录处理');
      return null;
    }
  }

  /// 清除会话（退出登录时调用）。
  static void clear() {
    _cache = null;
    _loaded = true;

    if (Platform.isAndroid) {
      AndroidPlatformService.instance.deleteSecureSync(keychainAccount);
    } else if (Platform.isMacOS) {
      try {
        Process.runSync(
          'security',
          const <String>[
            'delete-generic-password',
            '-s',
            keychainService,
            '-a',
            keychainAccount,
          ],
        );
      } catch (_) {}
    }

    try {
      final path = _dataFile(sessionFileName);
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (e) {
      _logger.warning('删除会话文件失败: $e');
    }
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
          StoredCookie(
            name: name,
            value: value,
            domain: host,
            path: '/',
          ),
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
  }) {
    final snap = snapshot(session);
    final exported = session.exportCookies();
    return save(
      snap,
      loginMode: loginMode,
      username: username,
      cookies: exported,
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
          final cookie = StoredCookie.fromJson(
            Map<String, dynamic>.from(item),
          );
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
      'has_castgc': casMap.containsKey('CASTGC') &&
          (casMap['CASTGC'] ?? '').isNotEmpty,
      'jw_cookie_names': jwMap.keys.toList(),
      'cas_cookie_names': casMap.keys.toList(),
      'cookie_count': cookieCount,
    };
  }

  /// 清除已保存的会话（等价于 [clear]）。
  static void clearSession() => clear();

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
