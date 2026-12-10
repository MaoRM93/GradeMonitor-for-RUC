/// 本地数据缓存（成绩、排名、统计、最近变更）及数据目录管理。
///
/// 1:1 移植自 `backend/storage/cache.py`，保留老用户数据目录并兼容读取旧缓存。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:path/path.dart' as p;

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

  /// 课程对象正则：课程对象字段均为标量（无嵌套 Map/List），逐块匹配可从
  /// 外层损坏的 JSON 中抢救出每个完整的 `{...}` 课程对象。
  static final RegExp _courseBlockRe = RegExp(r'\{[^{}]*\}');

  /// 重置已缓存的数据目录路径（测试或环境变量变更后调用）。
  static void resetDataDirCache() {
    _cachedDataDir = null;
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

  // ---------- 常用缓存文件路径 ----------

  static String get localGradesFile => getDataFilePath('local_grades.json');
  static String get localRanksFile => getDataFilePath('local_ranks.json');
  static String get statsFile => getDataFilePath('stats.json');
  static String get recentChangeFile => getDataFilePath('recent_change.json');

  // ---------- 原子写 JSON ----------

  static const JsonEncoder _prettyEncoder = JsonEncoder.withIndent('  ');

  /// 原子写 JSON：先写同目录临时文件、flush，再替换目标文件。
  ///
  /// 临时文件与目标位于同一目录（同一文件系统），避免写入中断留下截断文件。
  static void atomicWriteJson(String filepath, Object? data) {
    _atomicWriteText(filepath, _prettyEncoder.convert(data));
  }

  static void _atomicWriteText(
    String filepath,
    String text, {
    bool allowDeleteFallback = true,
  }) {
    final dirPath = p.dirname(filepath);
    final dir = Directory(dirPath.isEmpty ? '.' : dirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmpPath = p.join(dir.path, '.tmp-$pid-$stamp.json');
    final tmpFile = File(tmpPath);

    try {
      final encoded = text;
      final raf = tmpFile.openSync(mode: FileMode.writeOnly);
      try {
        raf.writeFromSync(utf8.encode(encoded));
        raf.flushSync();
      } finally {
        raf.closeSync();
      }

      // 在 POSIX/Windows 上 Dart 的 renameSync 均会原子替换已存在的目标文件；
      // 若 Windows 上因文件句柄竞争失败则退回删除后再 rename。
      try {
        tmpFile.renameSync(filepath);
      } on FileSystemException {
        if (!allowDeleteFallback) rethrow;
        final target = File(filepath);
        if (target.existsSync()) {
          target.deleteSync();
        }
        tmpFile.renameSync(filepath);
      }
    } catch (_) {
      try {
        if (tmpFile.existsSync()) {
          tmpFile.deleteSync();
        }
      } catch (_) {}
      rethrow;
    }
  }

  /// Android requires a durable Keystore write before synchronous cache access.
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
    }
    // Migrate existing files on startup, even when their pages are not opened.
    if (hasLocalGrades()) loadLocalGradesOrNull();
    if (hasLocalRank()) loadLocalRank();
  }

  static bool _hasEncryptedAcademicCache() {
    for (final path in [localGradesFile, localRanksFile]) {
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
    if (!Platform.isMacOS && !Platform.isWindows) {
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

  /// 严格加载缓存的成绩数据（对应 Python `load_local_grades()` 语义）。
  ///
  /// - 返回 `Map<String, dynamic>`：成功加载（文件不存在时返回空 Map）
  /// - 返回 `null`：文件存在但彻底无法解析 —— 调用方应跳过本轮对比，避免误报全量新增
  static Map<String, dynamic>? loadLocalGradesOrNull() {
    final file = File(localGradesFile);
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
      if (result != null) _migrateAcademicCache(file.path, raw, result);
      return result;
    } catch (_) {
      _logger.warning('成绩缓存无法读取，本轮跳过增量对比');
      return null;
    }
  }

  /// 加载缓存的成绩数据（文件不存在或无法解析时返回空 Map）。
  static Map<String, dynamic> loadLocalGrades() {
    return loadLocalGradesOrNull() ?? <String, dynamic>{};
  }

  /// 保存成绩数据到本地缓存（原子写，避免中断导致 JSON 损坏）。
  static void saveLocalGrades(Map<String, dynamic> grades) {
    final path = localGradesFile;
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
      if (parts.length == 3 && parts.every((part) => digitsOnly.hasMatch(part))) {
        codes.add(code);
      }
    }
    final sorted = codes.toList()..sort((a, b) => b.compareTo(a));
    return sorted;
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
  ) diffGrades(
    Map<String, dynamic> oldGrades,
    Map<String, dynamic> newGrades,
  ) {
    final newCourses = <Map<String, dynamic>>[];
    final changedCourses = <Map<String, dynamic>>[];

    for (final entry in newGrades.entries) {
      final kth = entry.key;
      final rawCourse = entry.value;
      if (rawCourse is! Map) continue;
      final course = Map<String, dynamic>.from(rawCourse);

      if (!oldGrades.containsKey(kth)) {
        newCourses.add(course);
        _logger.info(
          '[Diff] 新增课程: ${course['kcname'] ?? '未知'} (kth=$kth)',
        );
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

  /// 加载缓存的排名数据；不存在或读取失败时返回 `null`。
  static Map<String, dynamic>? loadLocalRank() {
    final file = File(localRanksFile);
    if (!file.existsSync()) {
      return null;
    }
    try {
      final raw = file.readAsStringSync(encoding: utf8);
      final data = jsonDecode(_decodeAcademicCache(file.path, raw));
      if (data is! Map) return null;
      final rank = Map<String, dynamic>.from(data);
      _migrateAcademicCache(file.path, raw, rank);
      return rank;
    } catch (_) {
      _logger.warning('排名缓存无法读取');
      return null;
    }
  }

  /// 兼容 `cache.py` 命名：加载缓存的排名数据，缺失时返回空 Map。
  static Map<String, dynamic> loadLocalRanks() {
    return loadLocalRank() ?? <String, dynamic>{};
  }

  /// 保存排名数据到本地缓存（原子写）。
  static void saveLocalRank(Map<String, dynamic> rank) {
    _storeAcademicCache(localRanksFile, rank);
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

  // ---------- 最近变更缓存 ----------

  /// 保存最近一次检测到的变更摘要。
  static void saveRecentChange({
    required String title,
    required String message,
    Map<String, dynamic>? extra,
  }) {
    final payload = <String, dynamic>{
      ...?extra,
      'title': title,
      'message': message,
      'timestamp': DateTime.now().toIso8601String(),
    };
    atomicWriteJson(recentChangeFile, payload);
  }

  /// 加载最近一次变更摘要；不存在或损坏时返回 `null`。
  static Map<String, dynamic>? loadRecentChange() {
    final file = File(recentChangeFile);
    if (!file.existsSync()) {
      return null;
    }
    try {
      final data = jsonDecode(file.readAsStringSync(encoding: utf8));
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
  static void clearRecentChange() {
    final file = File(recentChangeFile);
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (e) {
      _logger.warning('清除最近变更缓存失败: $e');
    }
  }

  // ---------- 统计缓存（查询次数持久化）----------

  /// 加载累计查询次数。
  static int loadTotalQueryCount() {
    final file = File(statsFile);
    if (!file.existsSync()) {
      return 0;
    }
    try {
      final data = jsonDecode(file.readAsStringSync(encoding: utf8));
      if (data is Map) {
        final raw = data['total_queries'];
        if (raw is int) return raw;
        if (raw is num) return raw.toInt();
        if (raw is String) return int.tryParse(raw) ?? 0;
      }
      return 0;
    } catch (_) {
      return 0;
    }
  }

  /// 查询次数 +1 并持久化，返回新值。
  static int incrementQueryCount() {
    final next = loadTotalQueryCount() + 1;
    atomicWriteJson(statsFile, <String, dynamic>{'total_queries': next});
    return next;
  }

  /// 重置查询计数。
  static void resetQueryCount() {
    atomicWriteJson(statsFile, <String, dynamic>{'total_queries': 0});
  }

  /// 清除所有本地缓存数据（成绩、排名、最近变更、统计）。
  static void clearAllCache() {
    clearGradesCache();
    clearRankCache();
    clearRecentChange();
    final stats = File(statsFile);
    try {
      if (stats.existsSync()) {
        stats.deleteSync();
      }
    } catch (e) {
      _logger.warning('清除统计缓存失败: $e');
    }
  }
}
