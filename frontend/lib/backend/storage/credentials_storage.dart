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
import 'package:grademonitor/core/service/ios_platform_service.dart';
import 'package:path/path.dart' as p;

final AppLogger _logger = AppLogger('backend.storage.credentials');

/// Win32 `DATA_BLOB` (`CRYPT_INTEGER_BLOB`) 结构体。
final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative =
    Int32 Function(
      Pointer<_DataBlob> pDataIn,
      Pointer<Void> szDataDescr,
      Pointer<_DataBlob> pOptionalEntropy,
      Pointer<Void> pvReserved,
      Pointer<Void> pPromptStruct,
      Uint32 dwFlags,
      Pointer<_DataBlob> pDataOut,
    );
typedef _CryptProtectDataDart =
    int Function(
      Pointer<_DataBlob> pDataIn,
      Pointer<Void> szDataDescr,
      Pointer<_DataBlob> pOptionalEntropy,
      Pointer<Void> pvReserved,
      Pointer<Void> pPromptStruct,
      int dwFlags,
      Pointer<_DataBlob> pDataOut,
    );

typedef _CryptUnprotectDataNative =
    Int32 Function(
      Pointer<_DataBlob> pDataIn,
      Pointer<Void> ppszDataDescr,
      Pointer<_DataBlob> pOptionalEntropy,
      Pointer<Void> pvReserved,
      Pointer<Void> pPromptStruct,
      Uint32 dwFlags,
      Pointer<_DataBlob> pDataOut,
    );
typedef _CryptUnprotectDataDart =
    int Function(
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

/// 凭据清除原因（用于诊断日志，不包含敏感信息）。
enum CredentialClearReason {
  userLogout,
  accountSwitch,
  userRequested,
  dataCleanup,
  migration,
  rememberDisabled,
  storageFailure,
  unknown,
}

/// 凭据或会话读取状态（区分不存在与存储异常）。
enum CredentialReadState {
  present,
  missing,
  unavailable,
  tempUnavailable,
  accessDenied,
  readFailed,
  corrupted,
}

/// 可注入的凭据安全存储后端（用于测试隔离，禁止回退到正式系统存储）。
abstract class CredentialsStorageBackend {
  String? loadPassword();
  bool savePassword(String password);
  bool clearPassword();
  String? loadSecret(String name);
  bool saveSecret(String name, String value);
  bool clearSecret(String name);
}

/// 纯内存凭据存储后端（供自动化测试与隔离模拟使用）。
class InMemoryCredentialsBackend implements CredentialsStorageBackend {
  String? password;
  final Map<String, String> secrets = <String, String>{};
  int loadPasswordCalls = 0;
  int savePasswordCalls = 0;
  int clearPasswordCalls = 0;
  int loadSecretCalls = 0;
  int saveSecretCalls = 0;
  int clearSecretCalls = 0;

  @override
  String? loadPassword() {
    loadPasswordCalls++;
    return password;
  }

  @override
  bool savePassword(String password) {
    savePasswordCalls++;
    this.password = password;
    return true;
  }

  @override
  bool clearPassword() {
    clearPasswordCalls++;
    password = null;
    return true;
  }

  @override
  String? loadSecret(String name) {
    loadSecretCalls++;
    return secrets[name];
  }

  @override
  bool saveSecret(String name, String value) {
    saveSecretCalls++;
    secrets[name] = value;
    return true;
  }

  @override
  bool clearSecret(String name) {
    clearSecretCalls++;
    secrets.remove(name);
    return true;
  }

  void clearAll() {
    password = null;
    secrets.clear();
  }
}

/// 凭据安全存储（macOS 钥匙串 / Windows DPAPI / 0600 Base64 兜底）。
class CredentialsStorage {
  CredentialsStorage._();

  /// 测试专用安全存储后端覆盖；设置后完全绕过平台钥匙串 / DPAPI / Keystore。
  static CredentialsStorageBackend? testBackendOverride;

  /// 当为 true 或 [CacheStorage.testDataDirOverride] 非空时，若未配置
  /// [testBackendOverride] 则拒绝访问任何正式系统安全存储。
  ///
  /// 在 `flutter test` 环境下默认自动为 true，防止新建测试遗漏隔离配置而污染正式钥匙串。
  static bool blockRealStorage = _isFlutterTestEnv;

  static bool get _isFlutterTestEnv =>
      Platform.environment['FLUTTER_TEST'] == 'true';

  static bool get _shouldBlockRealStorage =>
      blockRealStorage || CacheStorage.testDataDirOverride != null;

  static void _guardTestStorage(String op) {
    if (testBackendOverride == null && _shouldBlockRealStorage) {
      _logger.warning('测试环境未配置凭据安全存储隔离，已拒绝执行 $op');
      throw StateError('测试环境未配置凭据安全存储隔离，已拒绝访问正式系统安全存储 ($op)');
    }
  }

  /// 最近一次教务密码读取状态与状态变更元数据（不含任何敏感值）。
  static CredentialReadState lastPasswordReadState =
      CredentialReadState.missing;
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
      lastPasswordReadState = readState;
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

  /// 重置测试隔离覆盖与状态元数据。
  static void resetTestOverrides() {
    testBackendOverride = null;
    blockRealStorage = _isFlutterTestEnv;
    lastPasswordReadState = CredentialReadState.missing;
    lastStateChangeUtc = null;
    lastStateError = null;
    lastChangeSource = null;
    lastClearReason = null;
    resetMemoryCache();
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
      final result = Process.runSync('security', const <String>[
        'find-generic-password',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
        '-w',
      ]);
      if (result.exitCode == 0) {
        final text = _stripTrailingNewlines(result.stdout.toString());
        _recordState(
          readState: text.isNotEmpty
              ? CredentialReadState.present
              : CredentialReadState.missing,
        );
        return text;
      }
      if (result.exitCode == 44) {
        _recordState(readState: CredentialReadState.missing);
      } else {
        final errState = result.exitCode == 128
            ? CredentialReadState.accessDenied
            : CredentialReadState.tempUnavailable;
        _recordState(
          readState: errState,
          error: 'keychain_exit_${result.exitCode}',
        );
        _logger.warning('读取钥匙串失败（exitCode=${result.exitCode}）');
      }
      return null;
    } catch (e) {
      _recordState(
        readState: CredentialReadState.readFailed,
        error: e.runtimeType.toString(),
      );
      _logger.warning('读取钥匙串异常: ${e.runtimeType}');
      return null;
    }
  }

  static bool _macSave(String password) {
    try {
      // -U：已存在则更新，避免重复条目
      final result = Process.runSync('security', <String>[
        'add-generic-password',
        '-U',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
        '-w',
        password,
      ]);
      return result.exitCode == 0;
    } catch (e) {
      _logger.warning('写入钥匙串失败: $e');
      return false;
    }
  }

  static bool _macClear() {
    try {
      final result = Process.runSync('security', const <String>[
        'delete-generic-password',
        '-s',
        keychainService,
        '-a',
        keychainAccount,
      ]);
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
      final result = Process.runSync('security', <String>[
        'find-generic-password',
        '-s',
        keychainService,
        '-a',
        account,
        '-w',
      ]);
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
          _writeBytesRestricted(
            tmpPath,
            Uint8List.fromList(utf8.encode(value)),
          );
          final result = Process.runSync('/bin/sh', <String>[
            '-c',
            r'exec "$1" write "$2" "$3" < "$4"',
            '_',
            helper,
            keychainService,
            account,
            tmpPath,
          ]);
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
      final result = Process.runSync('security', <String>[
        'add-generic-password',
        '-U',
        '-s',
        keychainService,
        '-a',
        account,
        '-w',
        value,
      ]);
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
        final result = Process.runSync(helper, <String>[
          'delete',
          keychainService,
          account,
        ]);
        if (result.exitCode == 0 || result.exitCode == 44) {
          return true;
        }
        _logger.warning('清理命名钥匙串条目失败（$account, exitCode=${result.exitCode}）');
        return false;
      }
      final result = Process.runSync('security', <String>[
        'delete-generic-password',
        '-s',
        keychainService,
        '-a',
        account,
      ]);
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

  // -------------------------------------------------- 旧版不安全兜底文件的清理
  //
  // 历史版本在系统安全存储失败时，会把 Base64 编码的密码写进 0600 文件
  // （credentials.bin / credentials_<name>.bin）。Base64 不是加密，这等于明文
  // 落盘。新版本**不再写入**任何兜底文件，并在启动/读取时主动删除残留副本。

  /// 是否运行在提供系统安全存储的平台上（macOS 钥匙串 / Windows DPAPI /
  /// Android Keystore）。其它平台一律视为“安全存储不可用”。
  static bool get secureStorageSupported =>
      Platform.isAndroid ||
      IosPlatformService.instance.isSupported ||
      Platform.isMacOS ||
      Platform.isWindows;

  /// 删除旧版本遗留的不安全兜底凭据文件（Base64 + 0600）。
  ///
  /// 返回是否清理干净。可重复调用。
  static bool purgeLegacyFallbackFiles() {
    var ok = true;
    for (final name in <String?>[
      null,
      ..._secretLoaded,
      ..._knownSecretNames,
    ]) {
      final path = name == null ? _dataFile(_credFileName) : _secretFile(name);
      try {
        final file = File(path);
        if (file.existsSync()) {
          file.deleteSync();
          _logger.warning('已删除旧版本不安全兜底凭据文件: $name');
        }
      } catch (e) {
        ok = false;
        _logger.warning('删除旧版兜底凭据文件失败（$name）: ${e.runtimeType}');
      }
    }
    return ok;
  }

  /// 删除单个旧版兜底文件；[name] 为 null 时删除教务密码的兜底文件。
  ///
  /// 与 [purgeLegacyFallbackFiles] 不同，这里的失败只记日志、不抛异常，
  /// 因为调用方（clearPassword / clearSecret）已经在做尽力清理。
  static bool _deleteLegacyFallbackFile(String? name) {
    final path = name == null ? _dataFile(_credFileName) : _secretFile(name);
    try {
      final file = File(path);
      if (file.existsSync()) {
        file.deleteSync();
      }
      return true;
    } catch (e) {
      _logger.warning('清理旧版兜底凭据文件失败（$name）: ${e.runtimeType}');
      return false;
    }
  }

  /// 已知的命名密钥（用于清理兜底文件；未知名字的兜底文件由调用方显式清理）。
  static const Set<String> _knownSecretNames = <String>{
    'career-oauth-credentials',
    'career-oauth-session',
    'v-password',
  };

  // ------------------------------------------------------------------ 对外接口

  /// 读取已保存的教务密码；无密码时返回 `null`。
  static String? loadPassword({bool useCache = true}) {
    final override = testBackendOverride;
    if (override != null) {
      final val = override.loadPassword();
      final normalized = (val != null && val.isNotEmpty) ? val : null;
      _cached = normalized;
      _loaded = true;
      _recordState(
        readState: normalized != null
            ? CredentialReadState.present
            : CredentialReadState.missing,
      );
      return normalized;
    }
    _guardTestStorage('loadPassword');

    if (useCache && _loaded) {
      return _cached;
    }
    if (IosPlatformService.instance.isSupported) {
      final result = IosPlatformService.instance.readSecure(keychainAccount);
      switch (result.state) {
        case SecureReadState.present:
          _cached = result.value;
          _loaded = true;
          _recordState(readState: CredentialReadState.present);
          return _cached;
        case SecureReadState.missing:
          _cached = null;
          _loaded = true;
          _recordState(readState: CredentialReadState.missing);
          return null;
        case SecureReadState.tempUnavailable:
          _recordState(
            readState: CredentialReadState.tempUnavailable,
            error: 'ios_keychain_unavailable',
          );
          return null;
        case SecureReadState.accessDenied:
          _recordState(
            readState: CredentialReadState.accessDenied,
            error: 'ios_keychain_denied',
          );
          return null;
        case SecureReadState.unsupported:
          _recordState(readState: CredentialReadState.unavailable);
          return null;
        case SecureReadState.readFailed:
          _recordState(
            readState: CredentialReadState.readFailed,
            error: 'ios_keychain_read_failed',
          );
          return null;
      }
    }

    String? value;
    if (Platform.isAndroid) {
      value = AndroidPlatformService.instance.readSecureSync(keychainAccount);
      _recordState(
        readState: (value != null && value.isNotEmpty)
            ? CredentialReadState.present
            : CredentialReadState.missing,
      );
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
            } else {
              _recordState(
                readState: CredentialReadState.readFailed,
                error: 'dpapi_unprotect_null',
              );
            }
          }
        } catch (e) {
          _recordState(
            readState: CredentialReadState.readFailed,
            error: e.runtimeType.toString(),
          );
          _logger.warning('读取 DPAPI 凭据失败: ${e.runtimeType}');
        }
      }
      if (value != null && value.isNotEmpty) {
        _recordState(readState: CredentialReadState.present);
      } else if (lastPasswordReadState == CredentialReadState.present) {
        _recordState(readState: CredentialReadState.missing);
      }
    } else {
      // 无系统安全存储的平台不读任何兜底文件：Base64 不是加密。
      _recordState(readState: CredentialReadState.unavailable);
      value = null;
    }

    _cached = (value != null && value.isNotEmpty) ? value : null;
    _loaded = true;
    return _cached;
  }

  /// 保存教务密码（空字符串等价于清除）。返回是否成功。
  static bool savePassword(String password, {String source = ''}) {
    if (password.isEmpty) {
      clearPassword(
        reason: CredentialClearReason.userRequested,
        source: source.isEmpty ? 'savePassword(empty)' : source,
      );
      return true;
    }

    final override = testBackendOverride;
    if (override != null) {
      final ok = override.savePassword(password);
      if (ok) {
        _cached = password;
        _loaded = true;
        _recordState(
          readState: CredentialReadState.present,
          source: source.isEmpty ? 'test_backend' : source,
        );
      }
      return ok;
    }
    _guardTestStorage('savePassword');

    var ok = false;
    if (IosPlatformService.instance.isSupported) {
      ok = IosPlatformService.instance.writeSecureSync(
        IosPlatformService.keyJwPassword,
        password,
      );
      if (!ok) {
        _recordState(
          readState: CredentialReadState.unavailable,
          source: source,
          error: 'ios_keychain_write_failed',
        );
        _logger.error('iOS Keychain 不可用或尚未解锁，已拒绝保存登录凭据');
        return false;
      }
      _cached = password;
      _loaded = true;
      _recordState(
        readState: CredentialReadState.present,
        source: source.isEmpty ? 'savePassword' : source,
      );
      _logger.info(
        '凭据已加入写入队列（iOS Keychain），来源=${source.isEmpty ? "unknown" : source}',
      );
      return true;
    }
    if (Platform.isAndroid) {
      ok = AndroidPlatformService.instance.writeSecureSync(
        keychainAccount,
        password,
      );
      if (!ok) {
        _recordState(
          readState: CredentialReadState.unavailable,
          source: source,
          error: 'android_keystore_write_failed',
        );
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
          _logger.warning('写入 DPAPI 凭据失败: ${e.runtimeType}');
        }
      }
    } else {
      _recordState(
        readState: CredentialReadState.unavailable,
        source: source,
        error: 'unsupported_platform',
      );
      _logger.error('当前平台没有可用的系统安全存储，已拒绝保存登录凭据');
      return false;
    }

    if (!ok) {
      // 绝不静默降级为 Base64 文件；由上层提示用户改用仅查看模式。
      _recordState(
        readState: CredentialReadState.unavailable,
        source: source,
        error: 'secure_storage_write_failed',
      );
      _logger.error('系统安全存储不可用，已拒绝保存登录凭据');
      return false;
    }

    _cached = password;
    _loaded = true;
    _recordState(
      readState: CredentialReadState.present,
      source: source.isEmpty ? 'savePassword' : source,
    );
    _logger.info('凭据保存成功，来源=${source.isEmpty ? "unknown" : source}');
    return true;
  }

  /// 清除已保存的教务密码；优先失效内存缓存，返回持久化存储是否完全清理成功。
  static bool clearPassword({
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) {
    final override = testBackendOverride;
    if (override != null) {
      _cached = null;
      _loaded = true;
      final ok = override.clearPassword();
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'test_backend' : source,
        reason: reason,
      );
      return ok;
    }
    _guardTestStorage('clearPassword');

    _cached = null;
    _loaded = true;
    var ok = true;
    if (IosPlatformService.instance.isSupported) {
      ok = IosPlatformService.instance.deleteSecureSync(keychainAccount) && ok;
    } else if (Platform.isAndroid) {
      ok =
          AndroidPlatformService.instance.deleteSecureSync(keychainAccount) &&
          ok;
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
    ok = _deleteLegacyFallbackFile(null) && ok;
    _recordState(
      readState: CredentialReadState.missing,
      source: source.isEmpty ? 'clearPassword' : source,
      reason: reason,
      error: ok ? null : 'clear_password_failed',
    );
    _logger.info(
      '凭据清除${ok ? "成功" : "失败"}，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
    );
    return ok;
  }

  /// 异步清除已保存的教务密码（确保 Android Keystore 等异步清理结果可被上层核验）。
  static Future<bool> clearPasswordAsync({
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) async {
    final override = testBackendOverride;
    if (override != null) {
      _cached = null;
      _loaded = true;
      final ok = override.clearPassword();
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'test_backend' : source,
        reason: reason,
      );
      return ok;
    }
    _guardTestStorage('clearPasswordAsync');

    _cached = null;
    _loaded = true;
    var ok = true;
    if (IosPlatformService.instance.isSupported) {
      final deleted = await IosPlatformService.instance.deleteSecure(
        IosPlatformService.keyJwPassword,
      );
      ok = deleted && ok;
      ok = _deleteLegacyFallbackFile(null) && ok;
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'clearPasswordAsync' : source,
        reason: reason,
        error: ok ? null : 'ios_delete_failed',
      );
      _logger.info(
        '凭据清除${ok ? "成功" : "失败"}，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
      );
      return ok;
    }
    if (Platform.isAndroid) {
      ok =
          await AndroidPlatformService.instance.deleteSecure(keychainAccount) &&
          ok;
      ok = _deleteLegacyFallbackFile(null) && ok;
      _recordState(
        readState: CredentialReadState.missing,
        source: source.isEmpty ? 'clearPasswordAsync' : source,
        reason: reason,
        error: ok ? null : 'android_delete_failed',
      );
      _logger.info(
        '凭据清除${ok ? "成功" : "失败"}，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
      );
      return ok;
    }
    return clearPassword(reason: reason, source: source);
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

    final override = testBackendOverride;
    if (override != null) {
      final val = override.loadSecret(key);
      final normalized = (val != null && val.isNotEmpty) ? val : null;
      _secretCache[key] = normalized;
      _secretLoaded.add(key);
      return normalized;
    }
    _guardTestStorage('loadSecret($key)');

    if (useCache && _secretLoaded.contains(key)) {
      return _secretCache[key];
    }
    if (IosPlatformService.instance.isSupported) {
      final result = IosPlatformService.instance.readSecure(
        IosPlatformService.secretKey(key),
      );
      switch (result.state) {
        case SecureReadState.present:
          _secretCache[key] = result.value;
          _secretLoaded.add(key);
          return result.value;
        case SecureReadState.missing:
          _secretCache[key] = null;
          _secretLoaded.add(key);
          return null;
        case SecureReadState.tempUnavailable:
        case SecureReadState.accessDenied:
        case SecureReadState.readFailed:
          // 暂不可读时保留既有缓存，不把“未知”缓存成“不存在”。
          _logger.warning(
            'iOS Keychain 暂不可读（$key，${result.errorCode ?? result.state.name}）',
          );
          return _secretCache[key];
        case SecureReadState.unsupported:
          return null;
      }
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
      value = null;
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
    String source = '',
  }) {
    final String key;
    try {
      key = _checkSecretName(name);
    } catch (e) {
      _logger.warning(e.toString());
      return false;
    }

    if (value.isEmpty) {
      clearSecret(
        key,
        reason: CredentialClearReason.userRequested,
        source: source.isEmpty ? 'saveSecret(empty)' : source,
      );
      return true;
    }

    final override = testBackendOverride;
    if (override != null) {
      final ok = override.saveSecret(key, value);
      if (ok) {
        _secretCache[key] = value;
        _secretLoaded.add(key);
      }
      return ok;
    }
    _guardTestStorage('saveSecret($key)');

    var ok = false;
    if (IosPlatformService.instance.isSupported) {
      ok = IosPlatformService.instance.writeSecureSync(
        IosPlatformService.secretKey(key),
        value,
      );
      if (!ok) {
        _logger.error('iOS Keychain 不可用（$key），已拒绝写入');
        return false;
      }
      _secretCache[key] = value;
      _secretLoaded.add(key);
      return true;
    }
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
    }

    // allowFallback 参数保留是为了兼容旧调用点，但已彻底停用：
    // 安全存储失败时绝不把密钥降级写进 Base64 文件。
    if (!ok) {
      _logger.error('系统安全存储不可用（$key），已拒绝写入不安全兜底文件');
      return false;
    }

    if (ok) {
      _secretCache[key] = value;
      _secretLoaded.add(key);
    }
    return ok;
  }

  /// 清除命名密钥；返回持久化存储是否清理成功。
  static bool clearSecret(
    String name, {
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) {
    final String key;
    try {
      key = _checkSecretName(name);
    } catch (e) {
      _logger.warning(e.toString());
      return false;
    }

    final override = testBackendOverride;
    if (override != null) {
      _secretCache[key] = null;
      _secretLoaded.add(key);
      return override.clearSecret(key);
    }
    _guardTestStorage('clearSecret($key)');

    _secretCache[key] = null;
    _secretLoaded.add(key);

    var ok = true;
    if (IosPlatformService.instance.isSupported) {
      ok =
          IosPlatformService.instance.deleteSecureSync(
            IosPlatformService.secretKey(key),
          ) &&
          ok;
    } else if (Platform.isAndroid) {
      ok =
          AndroidPlatformService.instance.deleteSecureSync('secret_$key') && ok;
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
    ok = _deleteLegacyFallbackFile(key) && ok;
    _logger.info(
      '命名密钥清除${ok ? "成功" : "失败"}，键=$key，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
    );
    return ok;
  }

  /// 异步清除命名密钥：等待 iOS Keychain 删除真正完成后再反馈结果。
  static Future<bool> clearSecretAsync(
    String name, {
    CredentialClearReason reason = CredentialClearReason.unknown,
    String source = '',
  }) async {
    final String key;
    try {
      key = _checkSecretName(name);
    } catch (e) {
      _logger.warning(e.toString());
      return false;
    }
    final override = testBackendOverride;
    if (override != null) {
      _secretCache[key] = null;
      _secretLoaded.add(key);
      return override.clearSecret(key);
    }
    _guardTestStorage('clearSecretAsync($key)');
    _secretCache[key] = null;
    _secretLoaded.add(key);
    if (IosPlatformService.instance.isSupported) {
      final deleted = await IosPlatformService.instance.deleteSecure(
        IosPlatformService.secretKey(key),
      );
      final fallback = _deleteLegacyFallbackFile(key);
      final ok = deleted && fallback;
      _logger.info(
        '命名密钥清除${ok ? "成功" : "失败"}，键=$key，原因=${reason.name}，来源=${source.isEmpty ? "unknown" : source}',
      );
      return ok;
    }
    return clearSecret(key, reason: reason, source: source);
  }

  /// 是否已保存指定命名密钥。
  static bool hasSecret(String name) {
    final val = loadSecret(name);
    return val != null && val.isNotEmpty;
  }
}
