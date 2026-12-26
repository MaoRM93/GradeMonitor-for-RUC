/// 本地数据缓存（成绩、排名、统计、最近变更）及数据目录管理。
///
/// 1:1 移植自 `backend/storage/cache.py`，保留老用户数据目录并兼容读取旧缓存。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';
import 'package:grademonitor/core/utils/semester_order.dart';
import 'package:path/path.dart' as p;

import '../utils/grade_record.dart';
import 'credentials_storage.dart';

final AppLogger _logger = AppLogger('backend.storage.cache');

/// 本地数据缓存及数据目录管理。
class CacheStorage {
  CacheStorage._();

  static const String appName = 'GradeMonitor';

  /// 测试专用数据目录覆盖；设置后绕过平台目录探测。
  static String? testDataDirOverride;
  static SecretKeyData? testAcademicCacheKey;

  static const _academicKeyName = 'academic-cache-key-v1';
  static const _encryptedPrefix = 'GM-CACHE-1:';
  static final _cipher = DartAesGcm.with256bits();
  static SecretKeyData? _academicKey;
  static final _secureRandom = Random.secure();

  static String? _cachedDataDir;
  static String? _activeAccount;

  /// 当前激活账号（用于成绩/排名/最近变更/统计缓存隔离）。
  static String? get activeAccount => _activeAccount;

  /// 是否存在非空激活账号。
  static bool get hasActiveAccount => (_activeAccount ?? '').trim().isNotEmpty;

  /// 设置当前激活账号（传 `null` 或空白表示未登录）。
  static void setActiveAccount(String? account) {
    final normalized = (account ?? '').trim();
    _activeAccount = normalized.isEmpty ? null : normalized;
  }

  /// 统一账号哈希规则（与课表模块共用：空白归为 `anonymous`，其余取 SHA-256 前 24 位 hex，不暴露明文学号）。
  static String accountHash(String account) {
    final normalized = account.trim();
    if (normalized.isEmpty) return 'anonymous';
    return sha256.convert(utf8.encode(normalized)).toString().substring(0, 24);
  }

  /// 账号级缓存根目录（`<dataDir>/accounts`）。
  static String get accountsDir => p.join(getDataDir(), 'accounts');

  /// 指定账号（默认当前激活账号）的独立缓存目录；未指定且未登录时落到 `accounts/anonymous`。
  static String accountDir([String? account]) {
    final target = (account ?? _activeAccount ?? '').trim();
    final dirPath = p.join(accountsDir, accountHash(target));
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dirPath;
  }

  /// 获取账号级缓存文件的完整路径（自动确保目录存在）。
  static String getAccountFilePath(String filename, {String? account}) {
    return p.join(accountDir(account), filename);
  }

  /// 课程对象正则：课程对象字段均为标量（无嵌套 Map/List），逐块匹配可从
  /// 外层损坏的 JSON 中抢救出每个完整的 `{...}` 课程对象。
  static final RegExp _courseBlockRe = RegExp(r'\{[^{}]*\}');

  /// 重置已缓存的数据目录路径（测试或环境变量变更后调用）。
  static void resetDataDirCache() {
    _cachedDataDir = null;
  }

  /// 重置内存中的成绩缓存密钥，模拟进程重启后仅从系统安全存储恢复。
  @visibleForTesting
  static void resetAcademicKeyForTest() {
    _academicKey = null;
  }

  /// 获取用户主目录。
  static String _homeDir() {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (home != null && home.isNotEmpty) {
      return home;
    }
    return '';
  }

  /// 展开路径前导的 `~`。
  static String _expandUser(String rawPath) {
    if (rawPath == '~') {
      final home = _homeDir();
      return home.isNotEmpty ? home : rawPath;
    }
    if (rawPath.startsWith('~/') || rawPath.startsWith(r'~\')) {
      final home = _homeDir();
      if (home.isNotEmpty) {
        return p.join(home, rawPath.substring(2));
      }
    }
    return rawPath;
  }

  /// 返回 Windows 下可用的 Roaming 根目录。
  ///
  /// APPDATA 缺失时退到 LOCALAPPDATA，再退到 `~/AppData/Roaming`，最后退到当前目录。
  static String _windowsAppDataBase() {
    for (final key in const <String>['APPDATA', 'LOCALAPPDATA']) {
      final value = Platform.environment[key] ?? '';
      if (value.isNotEmpty && p.isAbsolute(value)) {
        return value;
      }
    }
    final home = _homeDir();
    if (home.isNotEmpty) {
      return p.join(home, 'AppData', 'Roaming');
    }
    return Directory.current.path;
  }

  /// 计算平台默认应用数据目录。
  static String _defaultAppDataDir() {
    final envDir = Platform.environment['GRADEMONITOR_DATA_DIR'] ?? '';
    if (envDir.isNotEmpty) {
      return p.canonicalize(_expandUser(envDir));
    }
    if (Platform.isAndroid) {
      final androidDir = AndroidPlatformService.instance.appDataDir;
      if (androidDir != null && androidDir.isNotEmpty) {
        return p.join(androidDir, appName);
      }
    }
    if (IosPlatformService.instance.isSupported) {
      final iosDir = IosPlatformService.instance.appDataDir;
      if (iosDir != null && iosDir.isNotEmpty) {
        return iosDir;
      }
      return p.join(Directory.systemTemp.path, appName);
    }
    if (Platform.isMacOS) {
      final home = _homeDir();
      return p.join(home, 'Library', 'Application Support', appName);
    }
    if (Platform.isWindows) {
      return p.join(_windowsAppDataBase(), appName);
    }
    final home = _homeDir();
    if (home.isNotEmpty) {
      return p.join(home, '.grademonitor');
    }
    return p.join(Directory.current.path, '.grademonitor');
  }

  /// 验证目录是否可创建且可写入。
  static bool _isWritableDir(String dirPath) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final testFile = File(p.join(dirPath, '.write_test'));
    testFile.writeAsStringSync('ok', flush: true);
    if (testFile.existsSync()) {
      testFile.deleteSync();
    }
    return true;
  }

  /// 选择可写入的数据目录。
  /// 优先级：平台标准应用数据目录 → `~/.grademonitor` → 系统临时目录。
  static String _resolveDataDir() {
    final primary = _defaultAppDataDir();

    // 1. 平台标准应用数据目录（跨重启持久）
    try {
      _isWritableDir(primary);
      _logger.info('数据目录: $primary');
      return primary;
    } catch (e) {
      _logger.warning('主数据目录不可用 ($e), 尝试备选...');
    }

    // 2. 用户主目录下的隐藏文件夹（持久，不易被清理）
    try {
      final home = _homeDir();
      final homeFallback = home.isNotEmpty
          ? p.join(home, '.grademonitor')
          : p.join(Directory.current.path, '.grademonitor');
      _isWritableDir(homeFallback);
      _logger.warning('数据目录（home fallback）: $homeFallback');
      return homeFallback;
    } catch (e) {
      _logger.error('备选 home 目录也不可用 ($e), 回退到临时目录（重启后数据将丢失！）');
    }

    // 3. 最终回退（系统临时目录，重启后清空）
    final fallback = p.join(Directory.systemTemp.path, appName);
    final fallbackDir = Directory(fallback);
    if (!fallbackDir.existsSync()) {
      fallbackDir.createSync(recursive: true);
    }
    _logger.error('数据目录（临时目录 fallback - 非持久！）: $fallback');
    return fallback;
  }

  /// 确保数据目录存在。
  static void ensureDataDir() {
    final dirPath = _currentDataDir();
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
  }

  static String _currentDataDir() {
    final override = testDataDirOverride;
    if (override != null && override.isNotEmpty) {
      return override;
    }
    return _cachedDataDir ??= _resolveDataDir();
  }

  /// 获取数据存储目录路径（自动确保目录存在）。
  static String getDataDir() {
    final dirPath = _currentDataDir();
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dirPath;
  }

  /// 获取数据文件的完整路径（自动确保目录存在）。
  static String getDataFilePath(String filename) {
    return p.join(getDataDir(), filename);
  }

  // ---------- 账号隔离缓存文件路径 ----------

  static String get localGradesFile => getAccountFilePath('local_grades.json');
  static String get localRanksFile => getAccountFilePath('local_ranks.json');
  static String get rankSemestersFile =>
      getAccountFilePath('rank_semesters.json');
  static String get statsFile => getAccountFilePath('stats.json');
  static String get recentChangeFile =>
      getAccountFilePath('recent_change.json');

  static String localGradesFileFor(String account) =>
      getAccountFilePath('local_grades.json', account: account);
  static String localRanksFileFor(String account) =>
      getAccountFilePath('local_ranks.json', account: account);
  static String rankSemestersFileFor(String account) =>
      getAccountFilePath('rank_semesters.json', account: account);
  static String statsFileFor(String account) =>
      getAccountFilePath('stats.json', account: account);
  static String recentChangeFileFor(String account) =>
      getAccountFilePath('recent_change.json', account: account);

  static bool _canAccessAccountCache([String? explicitAccount]) {
    if (explicitAccount != null && explicitAccount.trim().isNotEmpty) {
      return true;
    }
    return hasActiveAccount || testDataDirOverride != null;
  }

  // ---------- 原子写、路径锁与异常恢复 ----------

  static const JsonEncoder _prettyEncoder = JsonEncoder.withIndent('  ');
  static int _tmpSeq = 0;

  static T _withPathLock<T>(String filepath, T Function() action) {
    RandomAccessFile? lock;
    try {
      final canonical = p.canonicalize(filepath);
      final lockKey = sha256
          .convert(utf8.encode(canonical))
          .toString()
          .substring(0, 16);
      final lockRoot = IosPlatformService.instance.isSupported
          ? (IosPlatformService.instance.tempDir ?? Directory.systemTemp.path)
          : Directory.systemTemp.path;
      final lockFile = File(p.join(lockRoot, 'gm_io_$lockKey.lock'));
      lock = lockFile.openSync(mode: FileMode.append);
      lock.lockSync(FileLock.blockingExclusive);
    } catch (e) {
      _logger.warning(
        '获取文件锁失败，降级继续执行 (${p.basename(filepath)}): ${e.runtimeType}',
      );
      lock = null;
    }
    try {
      return action();
    } finally {
      if (lock != null) {
        try {
          lock.unlockSync();
        } catch (e) {
          _logger.warning(
            '释放文件锁失败 (${p.basename(filepath)}): ${e.runtimeType}',
          );
        }
        try {
          lock.closeSync();
        } catch (e) {
          _logger.warning(
            '关闭文件锁句柄失败 (${p.basename(filepath)}): ${e.runtimeType}',
          );
        }
      }
    }
  }

  static List<File> _listBackupsFor(String filepath) {
    final target = File(filepath);
    final dir = target.parent;
    if (!dir.existsSync()) return const <File>[];
    final prefix = '${p.basename(filepath)}.bak.';
    final backups = <File>[];
    try {
      for (final entity in dir.listSync()) {
        if (entity is File && p.basename(entity.path).startsWith(prefix)) {
          backups.add(entity);
        }
      }
    } catch (e) {
      _logger.warning('枚举备份文件失败 (${p.basename(filepath)}): ${e.runtimeType}');
      return const <File>[];
    }
    backups.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    return backups;
  }

  static void _cleanupBackupsFor(String filepath) {
    for (final bak in _listBackupsFor(filepath)) {
      try {
        if (bak.existsSync()) {
          bak.deleteSync();
        }
      } catch (e) {
        _logger.warning('清理历史备份失败 (${p.basename(bak.path)}): ${e.runtimeType}');
      }
    }
  }

  /// 原子写 JSON：先写同目录临时文件、flush，再替换目标文件。
  ///
  /// 临时文件与目标位于同一目录（同一文件系统），避免写入中断留下截断文件。
  static void atomicWriteJson(String filepath, Object? data) {
    atomicWriteText(filepath, _prettyEncoder.convert(data));
  }

  /// 原子写文本：加同路径锁、唯一临时文件、flush，替换失败时先备份原文件并在异常时回滚。
  static void atomicWriteText(
    String filepath,
    String text, {
    bool allowDeleteFallback = true,
  }) {
    _atomicWriteText(filepath, text, allowDeleteFallback: allowDeleteFallback);
  }

  static void _atomicWriteText(
    String filepath,
    String text, {
    bool allowDeleteFallback = true,
  }) {
    _withPathLock(filepath, () {
      final dirPath = p.dirname(filepath);
      final dir = Directory(dirPath.isEmpty ? '.' : dirPath);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      final stamp = DateTime.now().microsecondsSinceEpoch;
      final seq = ++_tmpSeq;
      final randTag = _secureRandom.nextInt(1 << 20);
      final tmpPath = p.join(dir.path, '.tmp-$pid-$stamp-$seq-$randTag.json');
      final tmpFile = File(tmpPath);

      try {
        final raf = tmpFile.openSync(mode: FileMode.writeOnly);
        try {
          raf.writeFromSync(utf8.encode(text));
          raf.flushSync();
        } finally {
          raf.closeSync();
        }

        try {
          tmpFile.renameSync(filepath);
        } on FileSystemException {
          if (!allowDeleteFallback) rethrow;
          final target = File(filepath);
          if (!target.existsSync()) {
            tmpFile.renameSync(filepath);
          } else {
            final backup = File('$filepath.bak.$pid.$stamp.$seq');
            target.renameSync(backup.path);
            try {
              tmpFile.renameSync(filepath);
            } catch (e) {
              try {
                if (!target.existsSync() && backup.existsSync()) {
                  backup.renameSync(filepath);
                }
              } catch (restoreErr) {
                _logger.error(
                  '原子替换失败且恢复备份失败 (${p.basename(filepath)}): ${restoreErr.runtimeType}',
                );
              }
              rethrow;
            }
            try {
              if (backup.existsSync()) {
                backup.deleteSync();
              }
            } catch (delErr) {
              _logger.warning(
                '删除临时备份失败 (${p.basename(backup.path)}): ${delErr.runtimeType}',
              );
            }
          }
        }
        // 新正式文件已确认就位，清理此前遗留的历史备份。
        _cleanupBackupsFor(filepath);
      } catch (_) {
        try {
          if (tmpFile.existsSync()) {
            tmpFile.deleteSync();
          }
        } catch (cleanupErr) {
          _logger.warning(
            '清理失败临时文件异常 (${p.basename(tmpPath)}): ${cleanupErr.runtimeType}',
          );
        }
        rethrow;
      }
    });
  }

  /// 带备份恢复的文本读取：
  /// - 正式文件存在且通过 [validator]：返回内容并清理冗余备份；
  /// - 正式文件缺失或损坏：按新到旧校验 `.bak.*` 备份，找到首个有效备份后恢复到正式路径并返回。
  /// 绝不删除唯一有效副本。
  static String? readTextWithRecovery(
    String filepath, {
    bool Function(String raw)? validator,
  }) {
    return _withPathLock(filepath, () {
      final target = File(filepath);
      var primaryExists = target.existsSync();
      if (primaryExists) {
        try {
          final raw = target.readAsStringSync(encoding: utf8);
          if (validator == null || validator(raw)) {
            _cleanupBackupsFor(filepath);
            return raw;
          }
          _logger.warning('文件校验未通过，尝试从备份恢复: ${p.basename(filepath)}');
        } catch (e) {
          _logger.warning(
            '读取文件失败，尝试从备份恢复 (${p.basename(filepath)}): ${e.runtimeType}',
          );
        }
      }

      final backups = _listBackupsFor(filepath);
      for (final bak in backups) {
        try {
          final bakRaw = bak.readAsStringSync(encoding: utf8);
          if (validator != null && !validator(bakRaw)) {
            _logger.warning('备份文件校验失败，保留以防误删唯一副本: ${p.basename(bak.path)}');
            continue;
          }

          // 将有效备份恢复为正式文件：若损坏的正式文件仍存在，先写新临时文件再原子覆盖。
          if (!primaryExists) {
            bak.renameSync(filepath);
          } else {
            final stamp = DateTime.now().microsecondsSinceEpoch;
            final seq = ++_tmpSeq;
            final restoreTmp = File(
              p.join(target.parent.path, '.tmp-restore-$pid-$stamp-$seq.json'),
            );
            final raf = restoreTmp.openSync(mode: FileMode.writeOnly);
            try {
              raf.writeFromSync(utf8.encode(bakRaw));
              raf.flushSync();
            } finally {
              raf.closeSync();
            }
            try {
              restoreTmp.renameSync(filepath);
            } on FileSystemException {
              final corruptBackup = File('$filepath.corrupt.$stamp.$seq');
              if (target.existsSync()) {
                target.renameSync(corruptBackup.path);
              }
              restoreTmp.renameSync(filepath);
              try {
                if (corruptBackup.existsSync()) corruptBackup.deleteSync();
              } catch (delErr) {
                _logger.warning(
                  '清理已替换的损坏文件失败 (${p.basename(corruptBackup.path)}): ${delErr.runtimeType}',
                );
              }
            }
          }
          _logger.warning('已从备份成功恢复文件: ${p.basename(filepath)}');
          // 正式文件已恢复并确认有效，清理其它历史备份。
          for (final other in backups) {
            if (other.path == bak.path && !other.existsSync()) continue;
            try {
              if (other.existsSync()) other.deleteSync();
            } catch (e) {
              _logger.warning(
                '清理冗余备份失败 (${p.basename(other.path)}): ${e.runtimeType}',
              );
            }
          }
          return bakRaw;
        } catch (e) {
          _logger.error('从备份恢复失败 (${p.basename(bak.path)}): ${e.runtimeType}');
          primaryExists = target.existsSync();
        }
      }
      return null;
    });
  }

  /// 清理过期临时文件（`.tmp-*`），仅删除超过 [maxAge] 的残留文件，不触碰正式文件与备份。
  static int cleanupStaleTempFiles(
    String rootPath, {
    Duration maxAge = const Duration(hours: 1),
  }) {
    var removed = 0;
    final cutoff = DateTime.now().subtract(maxAge);
    void scanDir(Directory dir) {
      if (!dir.existsSync()) return;
      try {
        for (final entity in dir.listSync()) {
          if (entity is Directory) {
            final name = p.basename(entity.path);
            if (name == 'accounts' ||
                name == 'timetable' ||
                entity.parent.path == accountsDir) {
              scanDir(entity);
            }
          } else if (entity is File) {
            final name = p.basename(entity.path);
            if (!name.startsWith('.tmp-')) continue;
            try {
              final stat = entity.statSync();
              if (stat.modified.isBefore(cutoff)) {
                entity.deleteSync();
                removed++;
              }
            } catch (e) {
              _logger.warning('清理过期临时文件失败 ($name): ${e.runtimeType}');
            }
          }
        }
      } catch (e) {
        _logger.warning(
          '扫描临时文件目录失败 (${p.basename(dir.path)}): ${e.runtimeType}',
        );
      }
    }

    scanDir(Directory(rootPath));
    return removed;
  }

  /// Android/iOS 需要先就绪系统安全存储中的缓存密钥，再允许同步缓存访问。
  static Future<void> initializeAcademicCache() async {
    if (Platform.isAndroid) {
      try {
        final encoded = await AndroidPlatformService.instance
            .getOrCreateAcademicCacheKey(
              allowCreate: !_hasEncryptedAcademicCache(),
            );
        if (encoded != null) _academicKey = _decodeAcademicKey(encoded);
      } catch (_) {
        _logger.warning('成绩与排名缓存密钥暂不可用');
      }
    } else if (IosPlatformService.instance.isSupported) {
      try {
        final encoded = await IosPlatformService.instance
            .getOrCreateAcademicCacheKey(
              allowCreate: !_hasEncryptedAcademicCache(),
            );
        if (encoded != null) _academicKey = _decodeAcademicKey(encoded);
      } catch (_) {
        _logger.warning('成绩与排名缓存密钥暂不可用');
      }
    }
    cleanupStaleTempFiles(getDataDir());
    // Migrate existing files on startup only when an active account is loaded.
    if (hasActiveAccount) {
      if (hasLocalGrades()) loadLocalGradesOrNull();
      if (hasLocalRank()) loadLocalRank();
    }
  }

  static bool _hasEncryptedAcademicCache() {
    final candidates = <String>[
      localGradesFile,
      localRanksFile,
      getDataFilePath('local_grades.json'),
      getDataFilePath('local_ranks.json'),
    ];
    final acctRoot = Directory(accountsDir);
    if (acctRoot.existsSync()) {
      try {
        for (final entity in acctRoot.listSync()) {
          if (entity is Directory) {
            candidates.add(p.join(entity.path, 'local_grades.json'));
            candidates.add(p.join(entity.path, 'local_ranks.json'));
          }
        }
      } catch (e) {
        _logger.warning('检查加密缓存目录失败: ${e.runtimeType}');
      }
    }
    for (final path in candidates) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final reader = file.openSync();
      try {
        if (ascii.decode(reader.readSync(3), allowInvalid: true) == 'GM-') {
          return true;
        }
      } finally {
        reader.closeSync();
      }
    }
    return false;
  }

  static SecretKeyData _decodeAcademicKey(String encoded) {
    final bytes = base64Decode(encoded);
    if (bytes.length != 32) throw StateError('成绩与排名缓存密钥无效');
    return SecretKeyData(bytes);
  }

  static SecretKeyData _getAcademicKey({required bool allowCreate}) {
    final testKey = testAcademicCacheKey;
    if (testDataDirOverride != null && testKey != null) return testKey;
    final cached = _academicKey;
    if (cached != null) return cached;
    if (!Platform.isMacOS && !Platform.isWindows && !IosPlatformService.instance.isSupported) {
      throw StateError('成绩与排名缓存的系统密钥不可用');
    }
    var encoded = CredentialsStorage.loadSecret(
      _academicKeyName,
      useCache: false,
    );
    if (encoded == null && allowCreate && !_hasEncryptedAcademicCache()) {
      final candidate = base64Encode(
        List<int>.generate(32, (_) => _secureRandom.nextInt(256)),
      );
      if (CredentialsStorage.saveSecret(
        _academicKeyName,
        candidate,
        allowFallback: false,
      )) {
        encoded = CredentialsStorage.loadSecret(
          _academicKeyName,
          useCache: false,
        );
      }
    }
    if (encoded == null) throw StateError('成绩与排名缓存的系统密钥不可用');
    return _academicKey = _decodeAcademicKey(encoded);
  }

  static List<int> _cacheAad(String path) =>
      utf8.encode('$_encryptedPrefix${p.basename(path)}');

  static String _decodeAcademicCache(String path, String raw) {
    if (!raw.startsWith('GM-')) return raw;
    if (!raw.startsWith(_encryptedPrefix)) {
      throw StateError('不支持的成绩与排名缓存版本');
    }
    final box = SecretBox.fromConcatenation(
      base64Decode(raw.substring(_encryptedPrefix.length)),
      nonceLength: _cipher.nonceLength,
      macLength: 16,
    );
    final cleartext = _cipher.decryptSync(
      box,
      secretKeyData: _getAcademicKey(allowCreate: false),
      aad: _cacheAad(path),
    );
    return utf8.decode(cleartext);
  }

  static void _storeAcademicCache(
    String path,
    Map<String, dynamic> data, {
    String? expectedLegacy,
  }) {
    final lock = File(
      getDataFilePath('.academic-cache.lock'),
    ).openSync(mode: FileMode.append);
    try {
      lock.lockSync(FileLock.blockingExclusive);
      if (expectedLegacy != null) {
        final file = File(path);
        if (!file.existsSync() || file.readAsStringSync() != expectedLegacy) {
          return;
        }
      }
      final box = _cipher.encryptSync(
        utf8.encode(jsonEncode(data)),
        secretKeyData: _getAcademicKey(allowCreate: true),
        nonce: _cipher.newNonce(),
        aad: _cacheAad(path),
      );
      _atomicWriteText(
        path,
        '$_encryptedPrefix${base64Encode(box.concatenation())}',
        allowDeleteFallback: false,
      );
    } finally {
      lock.closeSync();
    }
  }

  static void _migrateAcademicCache(
    String path,
    String raw,
    Map<String, dynamic> data,
  ) {
    if (raw.startsWith('GM-')) return;
    try {
      _storeAcademicCache(path, data, expectedLegacy: raw);
    } catch (_) {
      _logger.warning('缓存加密迁移暂未完成，保留原缓存');
    }
  }

  // ---------- 成绩缓存 ----------

  /// 从损坏的 JSON 文本中逐个提取课程对象（按 `kth` 字段）。
  static Map<String, dynamic>? _extractCourses(String raw) {
    final courses = <String, dynamic>{};
    for (final match in _courseBlockRe.allMatches(raw)) {
      final block = match.group(0);
      if (block == null) continue;
      try {
        final obj = jsonDecode(block);
        if (obj is Map) {
          final kth = obj['kth'];
          if (kth is String && kth.isNotEmpty) {
            courses[kth] = Map<String, dynamic>.from(obj);
          }
        }
      } on FormatException {
        continue;
      }
    }
    return courses.isNotEmpty ? courses : null;
  }

  static bool _isValidAcademicRaw(String path, String raw) {
    try {
      final cleartext = _decodeAcademicCache(path, raw);
      return jsonDecode(cleartext) is Map;
    } catch (_) {
      return false;
    }
  }

  // 160/161 曾把仅含学期的行存为 legacy 键。只清理这些占位行，
  // 保留原有课程键，避免在升级时将历史成绩误报为新增。
  static void _prepareGradeCache(
    String path,
    String raw,
    Map<String, dynamic> grades,
  ) {
    final before = grades.length;
    grades.removeWhere((key, row) =>
        key.startsWith('legacy:') && row is Map && isGradePlaceholder(row));
    if (grades.length == before) {
      _migrateAcademicCache(path, raw, grades);
      return;
    }
    try {
      // 锁内比对原文件，避免覆盖其他查询刚写入的新成绩。
      _storeAcademicCache(path, grades, expectedLegacy: raw);
    } catch (_) {
      _logger.warning('成绩占位记录已从内存移除，磁盘清理将在下次加载时重试');
    }
  }

  /// 严格加载缓存的成绩数据（对应 Python `load_local_grades()` 语义）。
  ///
  /// - 返回 `Map<String, dynamic>`：成功加载（文件不存在或未登录时返回空 Map）
  /// - 返回 `null`：文件存在但彻底无法解析 —— 调用方应跳过本轮对比，避免误报全量新增
  static Map<String, dynamic>? loadLocalGradesOrNull({String? account}) {
    if (!_canAccessAccountCache(account)) {
      return <String, dynamic>{};
    }
    final path = account != null
        ? localGradesFileFor(account)
        : localGradesFile;
    final recovered = readTextWithRecovery(
      path,
      validator: (raw) => _isValidAcademicRaw(path, raw),
    );

    if (recovered != null) {
      try {
        final cleartext = _decodeAcademicCache(path, recovered);
        final data = jsonDecode(cleartext);
        if (data is Map) {
          final result = Map<String, dynamic>.from(data);
          _prepareGradeCache(path, recovered, result);
          return result;
        }
      } catch (e) {
        _logger.warning('解析恢复后的成绩缓存失败: ${e.runtimeType}');
        return null;
      }
    }

    final file = File(path);
    if (!file.existsSync()) {
      _logger.info('成绩缓存文件不存在: ${file.path}');
      return <String, dynamic>{};
    }

    try {
      final raw = file.readAsStringSync(encoding: utf8);
      final cleartext = _decodeAcademicCache(file.path, raw);
      Map<String, dynamic>? result;
      try {
        final data = jsonDecode(cleartext);
        result = data is Map ? Map<String, dynamic>.from(data) : null;
      } on FormatException {
        // Only the old plaintext format supports partial recovery.
        result = raw.startsWith('GM-') ? null : _extractCourses(raw);
      }
      if (result != null) _prepareGradeCache(file.path, raw, result);
      return result;
    } catch (_) {
      _logger.warning('成绩缓存无法读取，本轮跳过增量对比');
      return null;
    }
  }

  /// 加载缓存的成绩数据（文件不存在或无法解析时返回空 Map）。
  static Map<String, dynamic> loadLocalGrades({String? account}) {
    return loadLocalGradesOrNull(account: account) ?? <String, dynamic>{};
  }

  /// 保存成绩数据到本地缓存（原子写，避免中断导致 JSON 损坏）。
  static void saveLocalGrades(Map<String, dynamic> grades, {String? account}) {
    if (!_canAccessAccountCache(account)) {
      _logger.warning('未登录状态下拒绝写入成绩缓存');
      return;
    }
    final path = account != null
        ? localGradesFileFor(account)
        : localGradesFile;
    _storeAcademicCache(path, grades);
    _logger.debug('写入成绩缓存: $path  (${grades.length} 门)');
  }

  /// 成绩缓存文件是否存在。
  static bool hasLocalGrades() {
    return File(localGradesFile).existsSync();
  }

  /// 清除本地成绩缓存文件。
  static void clearGradesCache() {
    final file = File(localGradesFile);
    try {
      if (file.existsSync()) {
        file.deleteSync();
        _logger.info('已清除成绩缓存: ${file.path}');
      }
    } catch (e) {
      _logger.warning('清除成绩缓存失败: $e');
    }
  }

  /// 从本地成绩缓存推导学期代码列表（新学期在前、去重）。
  static List<String> deriveSemestersFromLocalGrades() {
    final grades = loadLocalGrades();
    final codes = <String>{};
    final digitsOnly = RegExp(r'^\d+$');
    for (final row in grades.values) {
      if (row is! Map) continue;
      final code = (row['cjlrxq']?.toString() ?? '').trim();
      final parts = code.split('-');
      if (parts.length == 3 &&
          parts.every((part) => digitsOnly.hasMatch(part))) {
        codes.add(code);
      }
    }
    return SemesterOrder.sortDesc(codes);
  }

  /// 生成键排序后的规范化 JSON 字符串，用于比较嵌套 List/Map。
  static Object? _canonicalize(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return <String, Object?>{
        for (final k in keys) k: _canonicalize(value[k]),
      };
    }
    if (value is List) {
      return value.map(_canonicalize).toList();
    }
    return value;
  }

  /// 归一化字段值，消除等价值的类型抖动（null、int/double、空白等）。
  static Object? _normalizeValue(Object? val) {
    if (val == null) return null;
    if (val is bool) return val;
    if (val is double && val.isFinite && val == val.truncateToDouble()) {
      return val.toInt();
    }
    if (val is String) return val.trim();
    if (val is List || val is Map) {
      return jsonEncode(_canonicalize(val));
    }
    return val;
  }

  /// 对比新旧成绩，返回 `(newCourses, changedCourses)`。
  ///
  /// 按课程号 (`kth`) 严格对比，绝不做索引/顺序对比。
  static (
    List<Map<String, dynamic>> newCourses,
    List<Map<String, dynamic>> changedCourses,
  )
  diffGrades(Map<String, dynamic> oldGrades, Map<String, dynamic> newGrades) {
    final newCourses = <Map<String, dynamic>>[];
    final changedCourses = <Map<String, dynamic>>[];

    for (final entry in newGrades.entries) {
      final kth = entry.key;
      final rawCourse = entry.value;
      if (rawCourse is! Map) continue;
      final course = Map<String, dynamic>.from(rawCourse);

      if (!oldGrades.containsKey(kth)) {
        newCourses.add(course);
        _logger.info('[Diff] 新增课程: ${course['kcname'] ?? '未知'} (kth=$kth)');
        continue;
      }

      final rawOld = oldGrades[kth];
      final old = rawOld is Map
          ? Map<String, dynamic>.from(rawOld)
          : <String, dynamic>{};

      final allFields = <String>{...old.keys, ...course.keys};
      final changedFields = <String>[];
      for (final field in allFields) {
        if (_normalizeValue(old[field]) != _normalizeValue(course[field])) {
          changedFields.add(field);
        }
      }

      if (changedFields.isNotEmpty) {
        changedFields.sort();
        changedCourses.add(course);
        final courseName = course['kcname'] ?? '未知';
        _logger.info(
          '[Diff] $courseName (kth=$kth) 变动字段: ${changedFields.join(', ')}',
        );
      }
    }

    return (newCourses, changedCourses);
  }

  // ---------- 排名缓存 ----------

  /// 加载缓存的排名数据；不存在、未登录或读取失败时返回 `null`。
  static Map<String, dynamic>? loadLocalRank({String? account}) {
    if (!_canAccessAccountCache(account)) {
      return null;
    }
    final path = account != null ? localRanksFileFor(account) : localRanksFile;
    final raw = readTextWithRecovery(
      path,
      validator: (text) => _isValidAcademicRaw(path, text),
    );
    if (raw == null) {
      if (File(path).existsSync()) {
        _logger.warning('排名缓存无法读取');
      }
      return null;
    }
    try {
      final data = jsonDecode(_decodeAcademicCache(path, raw));
      if (data is! Map) return null;
      final rank = Map<String, dynamic>.from(data);
      _migrateAcademicCache(path, raw, rank);
      return rank;
    } catch (_) {
      _logger.warning('排名缓存无法读取');
      return null;
    }
  }

  /// 兼容 `cache.py` 命名：加载缓存的排名数据，缺失时返回空 Map。
  static Map<String, dynamic> loadLocalRanks({String? account}) {
    return loadLocalRank(account: account) ?? <String, dynamic>{};
  }

  /// 保存排名数据到本地缓存（原子写）。
  static void saveLocalRank(Map<String, dynamic> rank, {String? account}) {
    if (!_canAccessAccountCache(account)) {
      _logger.warning('未登录状态下拒绝写入排名缓存');
      return;
    }
    final path = account != null ? localRanksFileFor(account) : localRanksFile;
    _storeAcademicCache(path, rank);
    _logger.debug('Saved ranks to cache');
  }

  /// 兼容 `cache.py` 命名：保存排名数据到本地缓存。
  static void saveLocalRanks(Map<String, dynamic> ranks) {
    saveLocalRank(ranks);
  }

  /// 排名缓存文件是否存在。
  static bool hasLocalRank() {
    return File(localRanksFile).existsSync();
  }

  /// 清除本地排名缓存文件。
  static void clearRankCache() {
    final file = File(localRanksFile);
    try {
      if (file.existsSync()) {
        file.deleteSync();
        _logger.info('已清除排名缓存: ${file.path}');
      }
    } catch (e) {
      _logger.warning('清除排名缓存失败: $e');
    }
  }

  // ---------- 官方排名学期列表缓存（账号级，默认 24 小时有效） ----------

  static const Duration rankSemestersCacheTtl = Duration(hours: 24);

  /// 加载指定账号（默认当前账号）缓存的官方排名学期列表。
  static ({List<String> semesters, DateTime fetchedAt, bool isFresh})?
  loadRankSemesters({String? account, DateTime? now}) {
    if (!_canAccessAccountCache(account)) {
      return null;
    }
    final path = account != null
        ? rankSemestersFileFor(account)
        : rankSemestersFile;
    final raw = readTextWithRecovery(
      path,
      validator: (text) => _isValidAcademicRaw(path, text),
    );
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(_decodeAcademicCache(path, raw));
      if (decoded is! Map) return null;
      final rawList = decoded['semesters'];
      if (rawList is! List) return null;
      final semesters = <String>{
        for (final item in rawList)
          if (item != null && item.toString().trim().isNotEmpty)
            item.toString().trim(),
      }.toList();
      if (semesters.isEmpty) return null;
      final fetchedAt = DateTime.tryParse(
        decoded['fetched_at']?.toString() ?? '',
      )?.toUtc();
      if (fetchedAt == null) return null;
      final current = (now ?? DateTime.now()).toUtc();
      final age = current.difference(fetchedAt);
      final isFresh = !age.isNegative && age < rankSemestersCacheTtl;
      return (semesters: semesters, fetchedAt: fetchedAt, isFresh: isFresh);
    } catch (_) {
      return null;
    }
  }

  /// 保存官方排名学期列表到账号级缓存。
  static void saveRankSemesters(
    List<String> semesters, {
    String? account,
    DateTime? fetchedAt,
  }) {
    if (!_canAccessAccountCache(account)) {
      _logger.warning('未登录状态下拒绝写入排名学期缓存');
      return;
    }
    final cleaned = <String>{
      for (final s in semesters)
        if (s.trim().isNotEmpty) s.trim(),
    }.toList();
    if (cleaned.isEmpty) return;
    final path = account != null
        ? rankSemestersFileFor(account)
        : rankSemestersFile;
    _storeAcademicCache(path, <String, dynamic>{
      'semesters': cleaned,
      'fetched_at': (fetchedAt ?? DateTime.now()).toUtc().toIso8601String(),
    });
  }

  /// 清除指定账号的官方排名学期缓存。
  static void clearRankSemestersCache({String? account}) {
    if (!_canAccessAccountCache(account)) return;
    final path = account != null
        ? rankSemestersFileFor(account)
        : rankSemestersFile;
    _deleteFileAndBackups('rank_semesters.json', path, <String>[], <String>[]);
  }

  // ---------- 最近变更缓存 ----------

  static bool _isJsonMap(String raw) {
    try {
      return jsonDecode(raw) is Map;
    } catch (_) {
      return false;
    }
  }

  /// 保存最近一次检测到的变更摘要。
  static void saveRecentChange({
    required String title,
    required String message,
    Map<String, dynamic>? extra,
    String? account,
  }) {
    if (!_canAccessAccountCache(account)) {
      _logger.warning('未登录状态下拒绝写入最近变更缓存');
      return;
    }
    final path = account != null
        ? recentChangeFileFor(account)
        : recentChangeFile;
    final payload = <String, dynamic>{
      ...?extra,
      'title': title,
      'message': message,
      'timestamp': DateTime.now().toIso8601String(),
    };
    atomicWriteJson(path, payload);
  }

  /// 加载最近一次变更摘要；不存在、未登录或损坏时返回 `null`。
  static Map<String, dynamic>? loadRecentChange({String? account}) {
    if (!_canAccessAccountCache(account)) {
      return null;
    }
    final path = account != null
        ? recentChangeFileFor(account)
        : recentChangeFile;
    final raw = readTextWithRecovery(path, validator: _isJsonMap);
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw);
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      return null;
    } catch (e) {
      _logger.warning('Failed to load recent change: $e');
      return null;
    }
  }

  /// 清除最近一次变更摘要。
  static void clearRecentChange({String? account}) {
    final path = account != null
        ? recentChangeFileFor(account)
        : recentChangeFile;
    final file = File(path);
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
      _cleanupBackupsFor(path);
    } catch (e) {
      _logger.warning('清除最近变更缓存失败: $e');
    }
  }

  // ---------- 统计缓存（查询次数持久化）----------

  /// 加载累计查询次数。
  static int loadTotalQueryCount({String? account}) {
    if (!_canAccessAccountCache(account)) {
      return 0;
    }
    final path = account != null ? statsFileFor(account) : statsFile;
    final raw = readTextWithRecovery(path, validator: _isJsonMap);
    if (raw == null) {
      return 0;
    }
    try {
      final data = jsonDecode(raw);
      if (data is Map) {
        final rawCount = data['total_queries'];
        if (rawCount is int) return rawCount;
        if (rawCount is num) return rawCount.toInt();
        if (rawCount is String) return int.tryParse(rawCount) ?? 0;
      }
      return 0;
    } catch (e) {
      _logger.warning('读取查询统计失败: ${e.runtimeType}');
      return 0;
    }
  }

  /// 查询次数 +1 并持久化，返回新值。
  static int incrementQueryCount({String? account}) {
    if (!_canAccessAccountCache(account)) {
      return 0;
    }
    final path = account != null ? statsFileFor(account) : statsFile;
    final next = loadTotalQueryCount(account: account) + 1;
    atomicWriteJson(path, <String, dynamic>{'total_queries': next});
    return next;
  }

  /// 重置查询计数。
  static void resetQueryCount({String? account}) {
    if (!_canAccessAccountCache(account)) {
      return;
    }
    final path = account != null ? statsFileFor(account) : statsFile;
    atomicWriteJson(path, <String, dynamic>{'total_queries': 0});
  }

  /// 清除指定账号（默认当前账号）的本地缓存数据，返回各文件清理结果。
  static CacheCleanupResult clearAllCache({String? account}) {
    final deleted = <String>[];
    final failed = <String>[];
    final target = account ?? _activeAccount ?? '';
    for (final entry in <(String, String)>[
      ('local_grades.json', localGradesFileFor(target)),
      ('local_ranks.json', localRanksFileFor(target)),
      ('rank_semesters.json', rankSemestersFileFor(target)),
      ('recent_change.json', recentChangeFileFor(target)),
      ('stats.json', statsFileFor(target)),
    ]) {
      _deleteFileAndBackups(entry.$1, entry.$2, deleted, failed);
    }
    return CacheCleanupResult(deleted: deleted, failed: failed);
  }

  /// 清除所有账号目录以及旧版本根目录遗留的缓存文件（用于清空全部数据）。
  static CacheCleanupResult clearAllAccountsAndLegacyCache() {
    final deleted = <String>[];
    final failed = <String>[];

    // 1. 清理根目录遗留缓存（防止旧版未隔离文件残留）。
    for (final fname in const <String>[
      'local_grades.json',
      'local_ranks.json',
      'rank_semesters.json',
      'recent_change.json',
      'stats.json',
    ]) {
      _deleteFileAndBackups(fname, getDataFilePath(fname), deleted, failed);
    }

    // 2. 清理所有账号独立缓存目录（accounts/*）。
    final root = Directory(accountsDir);
    if (root.existsSync()) {
      try {
        for (final entity in root.listSync()) {
          if (entity is Directory) {
            final hashName = p.basename(entity.path);
            for (final sub in entity.listSync()) {
              if (sub is File) {
                final label = 'accounts/$hashName/${p.basename(sub.path)}';
                try {
                  sub.deleteSync();
                  deleted.add(label);
                } catch (e) {
                  failed.add(label);
                  _logger.warning('清除账号缓存失败 ($label): ${e.runtimeType}');
                }
              }
            }
            try {
              if (entity.listSync().isEmpty) {
                entity.deleteSync();
              }
            } catch (e) {
              failed.add('accounts/$hashName');
              _logger.warning('删除空账号目录失败 ($hashName): ${e.runtimeType}');
            }
          } else if (entity is File) {
            final label = 'accounts/${p.basename(entity.path)}';
            try {
              entity.deleteSync();
              deleted.add(label);
            } catch (e) {
              failed.add(label);
              _logger.warning('清除账号缓存文件失败 ($label): ${e.runtimeType}');
            }
          }
        }
      } catch (e) {
        failed.add('accounts');
        _logger.warning('遍历账号缓存目录失败: ${e.runtimeType}');
      }
    }
    return CacheCleanupResult(deleted: deleted, failed: failed);
  }

  static void _deleteFileAndBackups(
    String label,
    String filepath,
    List<String> deleted,
    List<String> failed,
  ) {
    final file = File(filepath);
    try {
      if (file.existsSync()) {
        file.deleteSync();
        deleted.add(label);
      }
    } catch (e) {
      failed.add(label);
      _logger.warning('清除缓存文件 $label 失败: ${e.runtimeType}');
    }
    for (final bak in _listBackupsFor(filepath)) {
      try {
        if (bak.existsSync()) {
          bak.deleteSync();
          deleted.add(p.basename(bak.path));
        }
      } catch (e) {
        failed.add(p.basename(bak.path));
        _logger.warning('清除备份文件 ${p.basename(bak.path)} 失败: ${e.runtimeType}');
      }
    }
  }
}

/// 缓存清理结果。
class CacheCleanupResult {
  final List<String> deleted;
  final List<String> failed;

  bool get success => failed.isEmpty;

  const CacheCleanupResult({
    this.deleted = const <String>[],
    this.failed = const <String>[],
  });
}
