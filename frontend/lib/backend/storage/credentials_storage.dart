/// 凭据安全存储（取代 settings.json 里的明文密码）。
///
/// 1:1 移植自 `backend/storage/credentials.py`，保持与老用户 Keychain 条目
/// （service=GradeMonitor, account=jw-password）、Windows DPAPI 二进制格式
/// （`credentials.bin` / `credentials_<name>.bin`）以及 0600 Base64 兜底文件
/// 100% 兼容。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:path/path.dart' as p;

final AppLogger _logger = AppLogger('backend.storage.credentials');

/// Win32 `DATA_BLOB` (`CRYPT_INTEGER_BLOB`) 结构体。
final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Void> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptProtectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Void> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Void> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Void> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

/// 凭据安全存储（macOS 钥匙串 / Windows DPAPI / 0600 Base64 兜底）。
class CredentialsStorage {
  CredentialsStorage._();

  /// 钥匙串条目标识（固定，升级后仍能找回旧密码）。
  static const String keychainService = 'GradeMonitor';
  static const String keychainAccount = 'jw-password';

  static const String _credFileName = 'credentials.bin';
  static const int _cryptProtectUiForbidden = 0x1;

  static final RegExp _secretNamePattern = RegExp(r'^[a-z0-9\-_]+$');

  // 进程内缓存（教务密码）
  static String? _cached;
  static bool _loaded = false;

  // 进程内缓存（命名密钥）
  static final Map<String, String?> _secretCache = <String, String?>{};
  static final Set<String> _secretLoaded = <String>{};

  /// 清空进程内凭据缓存（测试或强制重载时调用）。
  static void resetMemoryCache() {
    _cached = null;
    _loaded = false;
    _secretCache.clear();
    _secretLoaded.clear();
  }

  static String _dataFile(String name) => CacheStorage.getDataFilePath(name);

  static String _secretFile(String name) => _dataFile('credentials_$name.bin');

  /// 校验命名密钥名称（仅允许小写字母、数字、`-`、`_`）。
  static String _checkSecretName(String name) {
    final key = name.trim();
    if (key.isEmpty || !_secretNamePattern.hasMatch(key)) {
      throw ArgumentError('非法的密钥名: $name');
    }
    return key;
  }

  /// 查找 macOS `keychain_secret` 辅助程序路径（存在时返回绝对路径）。
  static String? findKeychainHelper() {
    final envHelper = Platform.environment['GRADEMONITOR_KEYCHAIN_HELPER'];
    if (envHelper != null && envHelper.isNotEmpty) {
      if (File(envHelper).existsSync()) {
        return envHelper;
      }
    }

    final roots = <Directory>[Directory.current];
    try {
      roots.add(File(Platform.resolvedExecutable).parent);
    } catch (_) {}

    const relativeCandidates = <String>[
      'backend/bin/keychain_secret',
      'bin/keychain_secret',
      'Resources/backend/bin/keychain_secret',
    ];

    for (final start in roots) {
      var dir = start;
      for (var i = 0; i < 8; i++) {
        for (final rel in relativeCandidates) {
          final candidate = File(p.join(dir.path, rel));
          if (candidate.existsSync()) {
            return candidate.path;
          }
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    }
    return null;
  }

  /// POSIX 下以 0600 权限写入字节文件。
  static void _writeBytesRestricted(String path, Uint8List bytes) {
    final file = File(path);
    final parent = file.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    if (!Platform.isWindows) {
      if (!file.existsSync()) {
        file.createSync();
      }
      try {
        Process.runSync('chmod', <String>['600', path]);
      } catch (_) {}
    }
    file.writeAsBytesSync(bytes, flush: true);
  }

  // ---------------------------------------------------------------- macOS 钥匙串

  static String? _macFind() {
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
      if (result.exitCode == 0) {
        return _stripTrailingNewlines(result.stdout.toString());
      }
      return null;
    } catch (e) {
      _logger.warning('读取钥匙串失败: $e');
      return null;
    }
  }

  static bool _macSave(String password) {
    try {
      // -U：已存在则更新，避免重复条目
      final result = Process.runSync(
        'security',
        <String>[
          'add-generic-password',
          '-U',
          '-s',
          keychainService,
          '-a',
          keychainAccount,
          '-w',
          password,
        ],
      );
      return result.exitCode == 0;
    } catch (e) {
      _logger.warning('写入钥匙串失败: $e');
      return false;
    }
  }

  static bool _macClear() {
    try {
      final result = Process.runSync(
        'security',
        const <String>[
          'delete-generic-password',
          '-s',
          keychainService,
          '-a',
          keychainAccount,
        ],
      );
      // 0 = 删除成功, 44 = errSecItemNotFound（条目本就不存在）
      if (result.exitCode == 0 || result.exitCode == 44) {
        return true;
      }
      _logger.warning('清理钥匙串条目失败（exitCode=${result.exitCode}）');
      return false;
    } catch (e) {
      _logger.warning('清理钥匙串条目异常: ${e.runtimeType}');
      return false;
    }
  }

  static String? _macFindNamed(String account) {
    try {
      final result = Process.runSync(
        'security',
        <String>[
          'find-generic-password',
          '-s',
          keychainService,
          '-a',
          account,
          '-w',
        ],
      );
      if (result.exitCode == 0) {
        return _stripTrailingNewlines(result.stdout.toString());
      }
      return null;
    } catch (e) {
      _logger.warning('读取钥匙串失败（$account）: $e');
      return null;
    }
  }

  static bool _macSaveNamed(String account, String value) {
    try {
      final helper = findKeychainHelper();
      if (helper != null) {
        // 通过临时 0600 文件重定向到 stdin，避免凭据出现在 argv / shell 历史中。
        final tmpPath = p.join(
          Directory.systemTemp.path,
          '.gm-secret-$pid-${DateTime.now().microsecondsSinceEpoch}',
        );
        final tmpFile = File(tmpPath);
        try {
          _writeBytesRestricted(tmpPath, Uint8List.fromList(utf8.encode(value)));
          final result = Process.runSync(
            '/bin/sh',
            <String>[
              '-c',
              r'exec "$1" write "$2" "$3" < "$4"',
              '_',
              helper,
              keychainService,
              account,
              tmpPath,
            ],
          );
          return result.exitCode == 0;
        } finally {
          try {
            if (tmpFile.existsSync()) {
              tmpFile.deleteSync();
            }
          } catch (_) {}
        }
      }

      // 仅兼容尚未安装 helper 的旧开发环境；发行包包含 helper。
      final result = Process.runSync(
        'security',
        <String>[
          'add-generic-password',
          '-U',
          '-s',
          keychainService,
          '-a',
          account,
          '-w',
          value,
        ],
      );
      return result.exitCode == 0;
    } catch (e) {
      _logger.warning('写入钥匙串失败（$account）: $e');
      return false;
    }
  }

  static bool _macClearNamed(String account) {
    try {
      final helper = findKeychainHelper();
      if (helper != null) {
        final result = Process.runSync(
          helper,
          <String>['delete', keychainService, account],
        );
        if (result.exitCode == 0 || result.exitCode == 44) {
          return true;
        }
        _logger.warning('清理命名钥匙串条目失败（$account, exitCode=${result.exitCode}）');
        return false;
      }
      final result = Process.runSync(
        'security',
        <String>[
          'delete-generic-password',
          '-s',
          keychainService,
          '-a',
          account,
        ],
      );
      if (result.exitCode == 0 || result.exitCode == 44) {
        return true;
      }
      _logger.warning('清理命名钥匙串条目失败（$account, exitCode=${result.exitCode}）');
      return false;
    } catch (e) {
      _logger.warning('清理命名钥匙串条目异常（$account）: ${e.runtimeType}');
      return false;
    }
  }

  static String _stripTrailingNewlines(String text) {
    var end = text.length;
    while (end > 0 && (text[end - 1] == '\n' || text[end - 1] == '\r')) {
      end--;
    }
    return text.substring(0, end);
  }

  // ------------------------------------------------------------- Windows DPAPI

  /// 调用 Windows `CryptProtectData` 加密字节数据（仅 Windows 可用）。
  static Uint8List? winDpapiProtect(Uint8List plain) {
    if (!Platform.isWindows) {
      return null;
    }
    Pointer<Uint8> inBuf = nullptr;
    Pointer<_DataBlob> blobIn = nullptr;
    Pointer<_DataBlob> blobOut = nullptr;
    _LocalFreeDart? localFree;

    try {
      final crypt32 = DynamicLibrary.open('crypt32.dll');
      final kernel32 = DynamicLibrary.open('kernel32.dll');

      final cryptProtectData = crypt32
          .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
            'CryptProtectData',
          );
      localFree = kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>(
        'LocalFree',
      );

      if (plain.isNotEmpty) {
        inBuf = calloc<Uint8>(plain.length);
        inBuf.asTypedList(plain.length).setAll(0, plain);
      }

      blobIn = calloc<_DataBlob>();
      blobIn.ref.cbData = plain.length;
      blobIn.ref.pbData = inBuf;

      blobOut = calloc<_DataBlob>();

      final ok = cryptProtectData(
        blobIn,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        blobOut,
      );
      if (ok == 0) {
        return null;
      }

      final outLen = blobOut.ref.cbData;
      final outPtr = blobOut.ref.pbData;
      if (outPtr == nullptr) {
        return Uint8List(0);
      }
      return Uint8List.fromList(outPtr.asTypedList(outLen));
    } catch (e) {
      _logger.warning('DPAPI 加密失败: $e');
      return null;
    } finally {
      if (blobOut != nullptr) {
        final outPtr = blobOut.ref.pbData;
        if (outPtr != nullptr && localFree != null) {
          localFree(outPtr.cast<Void>());
        }
        calloc.free(blobOut);
      }
      if (blobIn != nullptr) {
        calloc.free(blobIn);
      }
      if (inBuf != nullptr) {
        calloc.free(inBuf);
      }
    }
  }

  /// 调用 Windows `CryptUnprotectData` 解密字节数据（仅 Windows 可用）。
  static Uint8List? winDpapiUnprotect(Uint8List cipher) {
    if (!Platform.isWindows) {
      return null;
    }
    Pointer<Uint8> inBuf = nullptr;
    Pointer<_DataBlob> blobIn = nullptr;
    Pointer<_DataBlob> blobOut = nullptr;
    _LocalFreeDart? localFree;

    try {
      final crypt32 = DynamicLibrary.open('crypt32.dll');
      final kernel32 = DynamicLibrary.open('kernel32.dll');

      final cryptUnprotectData = crypt32
          .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
            'CryptUnprotectData',
          );
      localFree = kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>(
        'LocalFree',
      );

      if (cipher.isNotEmpty) {
        inBuf = calloc<Uint8>(cipher.length);
        inBuf.asTypedList(cipher.length).setAll(0, cipher);
      }

      blobIn = calloc<_DataBlob>();
      blobIn.ref.cbData = cipher.length;
      blobIn.ref.pbData = inBuf;

      blobOut = calloc<_DataBlob>();

      final ok = cryptUnprotectData(
        blobIn,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        blobOut,
      );
      if (ok == 0) {
        return null;
      }

      final outLen = blobOut.ref.cbData;
      final outPtr = blobOut.ref.pbData;
      if (outPtr == nullptr) {
        return Uint8List(0);
      }
      return Uint8List.fromList(outPtr.asTypedList(outLen));
    } catch (e) {
      _logger.warning('DPAPI 解密失败: $e');
      return null;
    } finally {
      if (blobOut != nullptr) {
        final outPtr = blobOut.ref.pbData;
        if (outPtr != nullptr && localFree != null) {
          localFree(outPtr.cast<Void>());
        }
        calloc.free(blobOut);
      }
      if (blobIn != nullptr) {
        calloc.free(blobIn);
      }
      if (inBuf != nullptr) {
        calloc.free(inBuf);
      }
    }
  }

  // -------------------------------------------------- 兜底：0600 文件 + base64

  static String? _fallbackRead() {
    final path = _dataFile(_credFileName);
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final raw = file.readAsStringSync(encoding: ascii).trim();
      if (raw.isEmpty) return null;
      return utf8.decode(base64.decode(raw));
    } catch (e) {
      _logger.warning('读取兜底凭据文件失败: $e');
      return null;
    }
  }

  static bool _fallbackWrite(String password) {
    final path = _dataFile(_credFileName);
    try {
      final encoded = ascii.encode(base64.encode(utf8.encode(password)));
      _writeBytesRestricted(path, Uint8List.fromList(encoded));
      return true;
    } catch (e) {
      _logger.warning('写入兜底凭据文件失败: $e');
      return false;
    }
  }

  static bool _fallbackClear() {
    final path = _dataFile(_credFileName);
    try {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
      return true;
    } catch (e) {
      _logger.warning('清理兜底凭据文件失败: ${e.runtimeType}');
      return false;
    }
  }

  static String? _fallbackReadNamed(String name) {
    final path = _secretFile(name);
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final raw = file.readAsStringSync(encoding: ascii).trim();
      if (raw.isEmpty) return null;
      return utf8.decode(base64.decode(raw));
    } catch (e) {
      _logger.warning('读取兜底凭据文件失败（$name）: $e');
      return null;
    }
  }

  static bool _fallbackWriteNamed(String name, String value) {
    final path = _secretFile(name);
    try {
      final encoded = ascii.encode(base64.encode(utf8.encode(value)));
      _writeBytesRestricted(path, Uint8List.fromList(encoded));
      return true;
    } catch (e) {
      _logger.warning('写入兜底凭据文件失败（$name）: $e');
      return false;
    }
  }

  static bool _fallbackClearNamed(String name) {
    final path = _secretFile(name);
    try {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
      return true;
    } catch (e) {
      _logger.warning('清理兜底凭据文件失败（$name）: ${e.runtimeType}');
      return false;
    }
  }

  // ------------------------------------------------------------------ 对外接口

  /// 读取已保存的教务密码；无密码时返回 `null`。
  static String? loadPassword({bool useCache = true}) {
    if (useCache && _loaded) {
      return _cached;
    }

    String? value;
    if (Platform.isAndroid) {
      value = AndroidPlatformService.instance.readSecureSync(keychainAccount);
    } else if (Platform.isMacOS) {
      value = _macFind();
    } else if (Platform.isWindows) {
      final path = _dataFile(_credFileName);
      final file = File(path);
      if (file.existsSync()) {
        try {
          final blob = file.readAsBytesSync();
          if (blob.isNotEmpty) {
            final plain = winDpapiUnprotect(blob);
            if (plain != null) {
              value = utf8.decode(plain);
            }
          }
        } catch (e) {
          _logger.warning('读取 DPAPI 凭据失败: $e');
        }
      }
    } else {
      value = _fallbackRead();
    }

    _cached = (value != null && value.isNotEmpty) ? value : null;
    _loaded = true;
    return _cached;
  }

  /// 保存教务密码（空字符串等价于清除）。返回是否成功。
  static bool savePassword(String password) {
    if (password.isEmpty) {
      clearPassword();
      return true;
    }

    var ok = false;
    if (Platform.isAndroid) {
      ok = AndroidPlatformService.instance.writeSecureSync(
        keychainAccount,
        password,
      );
      if (!ok) {
        _logger.error('Android Keystore 不可用，已拒绝写入不安全兜底文件');
        return false;
      }
    } else if (Platform.isMacOS) {
      ok = _macSave(password);
    } else if (Platform.isWindows) {
      final blob = winDpapiProtect(Uint8List.fromList(utf8.encode(password)));
      if (blob != null) {
        try {
          final path = _dataFile(_credFileName);
          _writeBytesRestricted(path, blob);
          ok = true;
        } catch (e) {
          _logger.warning('写入 DPAPI 凭据失败: $e');
        }
      }
    } else {
      ok = _fallbackWrite(password);
    }

    if (!ok) {
      _logger.warning('凭据安全存储不可用，降级写入 0600 兜底文件');
      ok = _fallbackWrite(password);
    }

    if (ok) {
      _cached = password;
      _loaded = true;
    }
    return ok;
  }

  /// 清除已保存的教务密码；优先失效内存缓存，返回持久化存储是否完全清理成功。
  static bool clearPassword() {
    _cached = null;
    _loaded = true;
    var ok = true;
    if (Platform.isAndroid) {
      ok = AndroidPlatformService.instance.deleteSecureSync(keychainAccount) && ok;
    } else if (Platform.isMacOS) {
      ok = _macClear() && ok;
    } else if (Platform.isWindows) {
      final path = _dataFile(_credFileName);
      try {
        final file = File(path);
        if (file.existsSync()) {
          file.deleteSync();
        }
      } catch (e) {
        ok = false;
        _logger.warning('清理 DPAPI 凭据失败: ${e.runtimeType}');
      }
    }
    ok = _fallbackClear() && ok;
    return ok;
  }

  /// 异步清除已保存的教务密码（确保 Android Keystore 等异步清理结果可被上层核验）。
  static Future<bool> clearPasswordAsync() async {
    _cached = null;
    _loaded = true;
    var ok = true;
    if (Platform.isAndroid) {
      ok = await AndroidPlatformService.instance.deleteSecure(keychainAccount) && ok;
      ok = _fallbackClear() && ok;
      return ok;
    }
    return clearPassword();
  }

  /// 是否已保存教务密码（供设置接口告知前端，不回传明文）。
  static bool hasPassword() {
    final pw = loadPassword();
    return pw != null && pw.isNotEmpty;
  }

  // ------------------------------------------------- 命名密钥（多条目扩展）

  /// 读取命名密钥；不存在或名称非法时返回 `null`。绝不抛异常。
  static String? loadSecret(String name, {bool useCache = true}) {
    final String key;
    try {
      key = _checkSecretName(name);
    } catch (e) {
      _logger.warning(e.toString());
      return null;
    }

    if (useCache && _secretLoaded.contains(key)) {
      return _secretCache[key];
    }

    String? value;
    if (Platform.isAndroid) {
      value = AndroidPlatformService.instance.readSecureSync('secret_$key');
    } else if (Platform.isMacOS) {
      value = _macFindNamed(key);
    } else if (Platform.isWindows) {
      final path = _secretFile(key);
      final file = File(path);
      if (file.existsSync()) {
        try {
          final blob = file.readAsBytesSync();
          if (blob.isNotEmpty) {
            final plain = winDpapiUnprotect(blob);
            if (plain != null) {
              value = utf8.decode(plain);
            }
          }
        } catch (e) {
          _logger.warning('读取 DPAPI 凭据失败（$key）: $e');
        }
      }
    } else {
      value = _fallbackReadNamed(key);
    }

    final normalized = (value != null && value.isNotEmpty) ? value : null;
    _secretCache[key] = normalized;
    _secretLoaded.add(key);
    return normalized;
  }

  /// 保存命名密钥；空值等价于清除。返回是否成功。
  static bool saveSecret(
    String name,
    String value, {
    bool allowFallback = true,
  }) {
    final String key;
    try {
      key = _checkSecretName(name);
    } catch (e) {
      _logger.warning(e.toString());
      return false;
    }

    if (value.isEmpty) {
      clearSecret(key);
      return true;
    }

    var ok = false;
    if (Platform.isAndroid) {
      ok = AndroidPlatformService.instance.writeSecureSync(
        'secret_$key',
        value,
      );
      if (!ok) {
        _logger.error('Android Keystore 不可用（$key），已拒绝写入不安全兜底文件');
        return false;
      }
    } else if (Platform.isMacOS) {
      ok = _macSaveNamed(key, value);
    } else if (Platform.isWindows) {
      final blob = winDpapiProtect(Uint8List.fromList(utf8.encode(value)));
      if (blob != null) {
        try {
          final path = _secretFile(key);
          _writeBytesRestricted(path, blob);
          ok = true;
        } catch (e) {
          _logger.warning('写入 DPAPI 凭据失败（$key）: $e');
        }
      }
    } else if (allowFallback) {
      ok = _fallbackWriteNamed(key, value);
    }

    if (!ok && (Platform.isMacOS || !allowFallback)) {
      // macOS 钥匙串不可用时不能把 PAT 降级为 Base64 文件；那不是加密。
      _logger.error('凭据安全存储不可用（$key），已拒绝写入不安全兜底文件');
      return false;
    }
    if (!ok) {
      _logger.warning('凭据安全存储不可用（$key），降级写入受限兜底文件');
      ok = _fallbackWriteNamed(key, value);
    }

    if (ok) {
      _secretCache[key] = value;
      _secretLoaded.add(key);
    }
    return ok;
  }

  /// 清除命名密钥；返回持久化存储是否清理成功。
  static bool clearSecret(String name) {
    final String key;
    try {
      key = _checkSecretName(name);
    } catch (e) {
      _logger.warning(e.toString());
      return false;
    }

    _secretCache[key] = null;
    _secretLoaded.add(key);

    var ok = true;
    if (Platform.isAndroid) {
      ok = AndroidPlatformService.instance.deleteSecureSync('secret_$key') && ok;
    } else if (Platform.isMacOS) {
      ok = _macClearNamed(key) && ok;
    } else if (Platform.isWindows) {
      final path = _secretFile(key);
      try {
        final file = File(path);
        if (file.existsSync()) {
          file.deleteSync();
        }
      } catch (e) {
        ok = false;
        _logger.warning('清理 DPAPI 凭据失败（$key）: ${e.runtimeType}');
      }
    }
    ok = _fallbackClearNamed(key) && ok;
    return ok;
  }

  /// 是否已保存指定命名密钥。
  static bool hasSecret(String name) {
    final val = loadSecret(name);
    return val != null && val.isNotEmpty;
  }
}
