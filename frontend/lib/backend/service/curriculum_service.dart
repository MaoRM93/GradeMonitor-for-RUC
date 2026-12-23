import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';
import 'package:grademonitor/core/service/platform_info.dart';
import 'package:grademonitor/core/service/update_service.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../storage/cache_storage.dart';
import '../storage/flags_storage.dart';
import '../storage/settings_storage.dart';

/// 培养方案业务异常，携带与原后端一致的 HTTP 状态码和文案。
class CurriculumException implements Exception {
  final int statusCode;
  final String detail;

  const CurriculumException(this.statusCode, this.detail);

  @override
  String toString() => 'CurriculumException($statusCode): $detail';
}

class _OpenTokenEntry {
  final String grade;
  final DateTime expiresAt;
  final Uint8List pdfBytes;

  const _OpenTokenEntry({
    required this.grade,
    required this.expiresAt,
    required this.pdfBytes,
  });
}

/// 按已登录账号年级解密并在本机浏览器展示培养方案。浏览器可在短期令牌有效期内重复读取。
///
/// 年级来源有两套：
/// - 账号匹配（[gradeForCurrentUser]）：用户名前 4 位即年级，403 语义保持不变；
/// - 显式指定（[openCurriculum] 传 `grade`）：只要该年级的培养方案文件确实存在
///   （[availableGrades]）就放行，供开发者开关 1.1 解锁全部年级入口。
class CurriculumService {
  CurriculumService._();

  static final AppLogger _logger = AppLogger('curriculum_service');
  static final List<int> _keyBytes = utf8.encode(
    'SnShSAul5176K4h4hufxCrmSs7zUfvbo',
  );
  static const List<int> _magicHeader = <int>[
    0x47,
    0x4D,
    0x43,
    0x50,
    0x31,
  ]; // GMCP1
  static const Set<String> _supportedAccountGrades = <String>{
    '2024',
    '2025',
    '2026',
  };
  static const String remoteCurriculaTag = 'curricula-v1';
  static const Duration _remoteConnectTimeout = Duration(seconds: 15);
  static const Duration _remoteReceiveTimeout = Duration(seconds: 120);
  static const Duration _tokenTtl = Duration(seconds: 300);

  @visibleForTesting
  static List<String> Function(String grade)? remoteUrlsOverride;

  @visibleForTesting
  static Future<Uint8List?> Function(String url)? remoteFetcherOverride;

  @visibleForTesting
  static bool? forceRemoteFallbackForTesting;

  static final Map<String, _OpenTokenEntry> _openTokens =
      <String, _OpenTokenEntry>{};
  static HttpServer? _tempServer;
  static Timer? _cleanupTimer;
  static Future<HttpServer>? _bindingServer;

  /// 解析当前登录账号对应的年级（用户名前 4 位）。
  static String gradeForCurrentUser() {
    final settings = SettingsStorage.loadSettings();
    final raw = (settings['username'] ?? '').toString().trim();
    final grade = raw.length >= 4 ? raw.substring(0, 4) : raw;
    if (!_supportedAccountGrades.contains(grade)) {
      throw const CurriculumException(403, '当前登录账号未匹配可用培养方案');
    }
    return grade;
  }

  /// 实际可用的年级列表（升序）。
  ///
  /// - 桌面端或显式传入 [curriculaDir] 时，以磁盘上的 `assets/curricula/*.pdf.enc` 为事实来源；
  /// - Android 端采用按需云端下载 + 本地缓存，不再把全年级大体积 PDF 打进 APK，
  ///   返回已支持年级与本地已缓存/内置年级的并集。
  static List<String> availableGrades({String? curriculaDir}) {
    if ((isMobilePlatform || forceRemoteFallbackForTesting == true) &&
        (curriculaDir == null || curriculaDir.trim().isEmpty)) {
      final grades = <String>{
        ..._supportedAccountGrades,
        if (Platform.isAndroid)
          ...AndroidPlatformService.instance.bundledCurriculumGrades.map(
            (g) => g.replaceFirst(RegExp(r'-top$'), ''),
          ),
        ..._cachedGrades(),
      };
      final sorted = grades.toList()..sort();
      return sorted;
    }
    final dir = _resolveCurriculaDir(curriculaDir: curriculaDir);
    try {
      if (!dir.existsSync()) return const <String>[];
      final grades = <String>{};
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith('.pdf.enc') && name.length > 8) {
          grades.add(
            name
                .substring(0, name.length - 8)
                .replaceFirst(RegExp(r'-top$'), ''),
          );
        }
      }
      final sorted = grades.toList()..sort();
      return sorted;
    } catch (_) {
      return const <String>[];
    }
  }

  /// 按需云端下载的候选地址列表（CNB 国内源优先，GitHub Releases 兜底）。
  @visibleForTesting
  static List<String> remoteDownloadUrls(String grade) {
    final override = remoteUrlsOverride;
    if (override != null) return override(grade);
    final fileName = '$grade.pdf.enc';
    return <String>[
      UpdateService.buildCnbMirrorDownloadUrl(remoteCurriculaTag, fileName),
      '${UpdateService.repoUrl}/releases/download/$remoteCurriculaTag/$fileName',
    ];
  }

  /// 本地按需缓存目录（位于应用私有数据目录下，仅存密文 `.pdf.enc`）。
  static Directory _cacheDir() =>
      Directory(p.join(CacheStorage.getDataDir(), 'curricula_cache'));

  static File _cacheFileFor(String grade) =>
      File(p.join(_cacheDir().path, '$grade.pdf.enc'));

  /// 指定年级的加密培养方案是否已在本地就绪（内置或已缓存，无需再联网下载）。
  static bool isGradeCachedLocally(String grade) {
    final clean = grade.trim();
    if (clean.isEmpty) return false;
    try {
      final cacheFile = _cacheFileFor(clean);
      if (cacheFile.existsSync() && cacheFile.lengthSync() > 0) return true;
    } catch (_) {}
    if (Platform.isAndroid &&
        AndroidPlatformService.instance.bundledCurriculumGrades.contains(
          clean,
        )) {
      return true;
    }
    if (!isMobilePlatform) {
      final dir = _resolveCurriculaDir();
      final file = File(p.join(dir.path, '$clean.pdf.enc'));
      if (file.existsSync() && file.lengthSync() > 0) return true;
    }
    return false;
  }

  static Set<String> _cachedGrades() {
    try {
      final dir = _cacheDir();
      if (!dir.existsSync()) return const <String>{};
      final grades = <String>{};
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith('.pdf.enc') && name.length > 8) {
          grades.add(
            name
                .substring(0, name.length - 8)
                .replaceFirst(RegExp(r'-top$'), ''),
          );
        }
      }
      return grades;
    } catch (_) {
      return const <String>{};
    }
  }

  /// 在内存中解密指定年级的 `.pdf.enc` 文件（绝不落盘明文 PDF）。
  ///
  /// 读取优先级：
  /// 1) 显式 [curriculaDir] 或桌面端打包目录 `assets/curricula/<grade>.pdf.enc`；
  /// 2) 本地按需缓存目录 `curricula_cache/<grade>.pdf.enc`（若损坏则自动清理）；
  /// 3) Android 兼容路径：APK 内置资产（旧包兜底）；
  /// 4) Android 按需云端下载（CNB 国内源优先 → GitHub 兜底），经 AES-GCM 验真后原子写入缓存。
  static Future<Uint8List> decrypt(String grade, {String? curriculaDir}) async {
    final cleanGrade = grade.trim();
    final hasExplicitDir =
        curriculaDir != null && curriculaDir.trim().isNotEmpty;
    final allowRemote =
        !hasExplicitDir &&
        (isMobilePlatform || forceRemoteFallbackForTesting == true);

    if (!allowRemote || hasExplicitDir) {
      final dir = _resolveCurriculaDir(curriculaDir: curriculaDir);
      final file = File(p.join(dir.path, '$cleanGrade.pdf.enc'));
      if (file.existsSync()) {
        final raw = await file.readAsBytes();
        return _decryptRaw(raw, cleanGrade);
      }
    }

    if (!hasExplicitDir) {
      // 本地按需缓存（仅保存密文，明文永不落盘）
      final cacheFile = _cacheFileFor(cleanGrade);
      if (cacheFile.existsSync()) {
        try {
          final cachedRaw = await cacheFile.readAsBytes();
          if (cachedRaw.isNotEmpty) {
            return await _decryptRaw(cachedRaw, cleanGrade);
          }
        } catch (e) {
          _logger.warning('本地培养方案缓存损坏，清理后重新获取 (grade=$cleanGrade): $e');
          try {
            cacheFile.deleteSync();
          } catch (_) {}
        }
      }

      // 兼容旧版或仍内置资产的 Android 包
      if (Platform.isAndroid) {
        final bundled = await AndroidPlatformService.instance
            .readBundledCurriculum(cleanGrade);
        if (bundled != null && bundled.isNotEmpty) {
          return _decryptRaw(bundled, cleanGrade);
        }
      }

      // 按需云端拉取密文并验真缓存
      if (allowRemote) {
        return _downloadVerifyAndCache(cleanGrade);
      }
    }

    throw const CurriculumException(404, '该年级培养方案尚未部署');
  }

  static Future<Uint8List> _decryptRaw(Uint8List raw, String grade) async {
    if (raw.isEmpty) {
      throw const CurriculumException(404, '该年级培养方案尚未部署');
    }
    try {
      if (raw.length < 5 + 12 + 16 || !_hasMagicHeader(raw)) {
        throw const FormatException('格式不受支持');
      }

      final nonce = raw.sublist(5, 17);
      final ctAndTag = raw.sublist(17);
      final cipherText = ctAndTag.sublist(0, ctAndTag.length - 16);
      final macBytes = ctAndTag.sublist(ctAndTag.length - 16);

      final algorithm = AesGcm.with256bits();
      final secretKey = SecretKey(_keyBytes);
      final secretBox = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));
      final plainBytes = await algorithm.decrypt(
        secretBox,
        secretKey: secretKey,
        aad: utf8.encode(grade),
      );
      return Uint8List.fromList(plainBytes);
    } on CurriculumException {
      rethrow;
    } catch (e) {
      _logger.warning('培养方案解密失败 (grade=$grade): $e');
      throw const CurriculumException(500, '培养方案解密失败');
    }
  }

  static Future<Uint8List> _downloadVerifyAndCache(String grade) async {
    final urls = remoteDownloadUrls(grade);
    for (final url in urls) {
      final raw = await _fetchRemoteBytes(url);
      if (raw == null || raw.isEmpty) continue;
      try {
        // 先在内存中执行 AES-GCM + AAD 验真解密，拒绝任何篡改或错误页落盘
        final plain = await _decryptRaw(raw, grade);
        await _writeCacheAtomically(grade, raw);
        _logger.info('已按需下载并缓存 $grade 级培养方案（${raw.length} 字节）');
        return plain;
      } catch (e) {
        _logger.warning('远端培养方案校验失败 ($url): $e');
      }
    }
    throw const CurriculumException(502, '培养方案下载失败，请检查网络连接后重试');
  }

  static Future<Uint8List?> _fetchRemoteBytes(String url) async {
    final override = remoteFetcherOverride;
    if (override != null) {
      return override(url);
    }
    final dio = Dio(
      BaseOptions(
        connectTimeout: _remoteConnectTimeout,
        receiveTimeout: _remoteReceiveTimeout,
        sendTimeout: _remoteConnectTimeout,
        headers: const <String, String>{'User-Agent': 'GradeMonitor-Client'},
        validateStatus: (_) => true,
      ),
    );
    (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
      final client = HttpClient();
      client.findProxy = (uri) => HttpClient.findProxyFromEnvironment(
        uri,
        environment: Platform.environment,
      );
      return client;
    };
    try {
      final resp = await dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final status = resp.statusCode ?? 0;
      if (status < 200 || status >= 300 || resp.data == null) {
        _logger.warning('培养方案远端拉取返回 HTTP $status ($url)');
        return null;
      }
      return Uint8List.fromList(resp.data!);
    } catch (e) {
      _logger.warning('培养方案远端拉取异常 ($url): $e');
      return null;
    } finally {
      dio.close();
    }
  }

  static Future<void> _writeCacheAtomically(
    String grade,
    Uint8List encryptedBytes,
  ) async {
    try {
      final dir = _cacheDir();
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final target = _cacheFileFor(grade);
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(encryptedBytes, flush: true);
      if (target.existsSync()) {
        target.deleteSync();
      }
      tmp.renameSync(target.path);
    } catch (e) {
      _logger.warning('写入培养方案本地缓存失败（不影响本次查看）: $e');
    }
  }

  /// 打开培养方案：通过临时本地 HTTP 服务交给默认浏览器显示。
  ///
  /// - `grade == null`：按当前登录账号的年级；
  /// - `grade` 显式给出：仅当该年级的培养方案确实存在时放行，否则抛 403。
  static Future<String> openCurriculum({
    String? grade,
    bool top = false,
    String? curriculaDir,
  }) async {
    final String target;
    if (grade == null) {
      target = gradeForCurrentUser();
    } else {
      target = grade.trim();
      if (!availableGrades(curriculaDir: curriculaDir).contains(target)) {
        throw const CurriculumException(403, '该年级培养方案尚未部署');
      }
    }

    final asset = top ? '$target-top' : target;
    final pdfBytes = await decrypt(asset, curriculaDir: curriculaDir);
    if (Platform.isAndroid &&
        (curriculaDir == null || curriculaDir.trim().isEmpty)) {
      final opened = await AndroidPlatformService.instance.openPdfBytes(
        fileName: 'curriculum_$asset.pdf',
        bytes: pdfBytes,
      );
      if (opened) {
        return target;
      }
    }
    if (Platform.isIOS &&
        (curriculaDir == null || curriculaDir.trim().isEmpty)) {
      final opened = await IosPlatformService.instance.openPdfBytes(
        fileName: 'curriculum_$asset.pdf',
        bytes: pdfBytes,
      );
      if (opened) {
        return target;
      }
      throw const CurriculumException(500, '无法打开培养方案预览');
    }

    final token = _generateUrlSafeToken(32);
    final server = await _ensureTempServer();

    _openTokens[token] = _OpenTokenEntry(
      grade: target,
      expiresAt: DateTime.now().add(_tokenTtl),
      pdfBytes: pdfBytes,
    );
    _scheduleCleanupTimer();

    final url = Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      pathSegments: ['api', 'curriculum', 'view', target],
      queryParameters: {'access': token},
    );
    var opened = false;
    try {
      opened = isDesktopPlatform
          ? await launchUrl(url, mode: LaunchMode.externalApplication)
          : await openExternalUrl(url.toString());
    } catch (e) {
      _logger.warning('启动培养方案查看器失败: ${e.runtimeType}');
    }
    if (!opened) {
      _openTokens.remove(token);
      _scheduleCleanupTimer();
      throw const CurriculumException(500, '无法启动默认浏览器');
    }
    return target;
  }

  /// 关闭临时 PDF 服务并清理所有短期访问令牌。
  static Future<void> closeTempServer() async {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _openTokens.clear();

    final server = _tempServer;
    _tempServer = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (e) {
        _logger.debug('关闭培养方案临时服务失败（可忽略）: $e');
      }
    }
  }

  // --------------------------------------------------------------- 内部实现

  static Future<HttpServer> _ensureTempServer() async {
    final existing = _tempServer;
    if (existing != null) return existing;

    final binding = _bindingServer;
    if (binding != null) return binding;

    final pending = _bindTempServer();
    _bindingServer = pending;
    try {
      return await pending;
    } finally {
      _bindingServer = null;
    }
  }

  static Future<HttpServer> _bindTempServer() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _tempServer = server;
      unawaited(_serveLoop(server));
      return server;
    } on SocketException {
      throw const CurriculumException(500, '无法启动本地培养方案查看服务');
    }
  }

  static Future<void> _serveLoop(HttpServer server) async {
    try {
      await for (final request in server) {
        unawaited(_handleRequest(request));
      }
    } catch (e) {
      _logger.debug('培养方案临时服务循环结束: $e');
    }
  }

  static Future<void> _handleRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      const prefix = '/api/curriculum/view/';
      if (!path.startsWith(prefix)) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final grade = Uri.decodeComponent(path.substring(prefix.length)).trim();
      final access = request.uri.queryParameters['access'] ?? '';

      final entry = _openTokens[access];
      if (entry == null ||
          entry.grade != grade ||
          DateTime.now().isAfter(entry.expiresAt)) {
        request.response.statusCode = HttpStatus.forbidden;
        request.response.headers.contentType = ContentType.text;
        request.response.write('访问链接已失效');
        await request.response.close();
        return;
      }

      // 开发者开关 1.1 开启时不再要求"账号年级 == 目标年级"；
      // 关闭时行为与原来完全一致。
      if (!FlagsStorage.flagEnabled('Enable_PYFA_EvyGrde')) {
        try {
          if (grade != gradeForCurrentUser()) {
            request.response.statusCode = HttpStatus.forbidden;
            request.response.headers.contentType = ContentType.text;
            request.response.write('账号年级不匹配');
            await request.response.close();
            return;
          }
        } on CurriculumException catch (e) {
          request.response.statusCode = e.statusCode;
          request.response.headers.contentType = ContentType.text;
          request.response.write(e.detail);
          await request.response.close();
          return;
        }
      }

      final response = request.response;
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set('Allow', 'GET, HEAD');
        await response.close();
        return;
      }

      final pdfBytes = entry.pdfBytes;
      response.headers.contentType = ContentType('application', 'pdf');
      response.headers.set('Content-Disposition', 'inline');
      response.headers.set('Cache-Control', 'no-store');
      response.contentLength = pdfBytes.length;
      if (request.method == 'GET') response.add(pdfBytes);
      await response.close();
    } on CurriculumException catch (e) {
      try {
        request.response.statusCode = e.statusCode;
        request.response.headers.contentType = ContentType.text;
        request.response.write(e.detail);
        await request.response.close();
      } catch (_) {}
    } catch (e) {
      _logger.warning('培养方案临时响应失败: $e');
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
  }

  static void _scheduleCleanupTimer() {
    _cleanupTimer?.cancel();
    final now = DateTime.now();
    _openTokens.removeWhere((_, entry) => !entry.expiresAt.isAfter(now));
    if (_openTokens.isEmpty) {
      unawaited(closeTempServer());
      return;
    }

    final nextExpiry = _openTokens.values
        .map((entry) => entry.expiresAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    _cleanupTimer = Timer(nextExpiry.difference(now), _scheduleCleanupTimer);
  }

  static String _generateUrlSafeToken(int byteLength) {
    final rng = Random.secure();
    final bytes = Uint8List.fromList(
      List<int>.generate(byteLength, (_) => rng.nextInt(256)),
    );
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static bool _hasMagicHeader(Uint8List raw) {
    for (var i = 0; i < _magicHeader.length; i++) {
      if (raw[i] != _magicHeader[i]) return false;
    }
    return true;
  }

  /// 兼容开发态与打包态解析 `assets/curricula` 目录。
  ///
  /// 优先返回包含 `.pdf.enc` 文件的目录（避免误命中仅含 JSON 的 `frontend/assets/curricula`）。
  static Directory _resolveCurriculaDir({String? curriculaDir}) {
    if (curriculaDir != null && curriculaDir.trim().isNotEmpty) {
      return Directory(curriculaDir.trim());
    }

    final candidates = <String>[];
    final seen = <String>{};

    void addCandidate(String path) {
      final normalized = p.normalize(path);
      if (seen.add(normalized)) {
        candidates.add(normalized);
      }
    }

    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      // 打包态：macOS .app/Contents/Resources/assets/curricula
      addCandidate(
        p.join(exeDir.path, '..', 'Resources', 'assets', 'curricula'),
      );
      // 打包态：Windows/Linux exe 同级 assets/curricula
      addCandidate(p.join(exeDir.path, 'assets', 'curricula'));
      // 向上查找项目根 assets/curricula（兼容 flutter run / 单元测试）
      var dir = exeDir;
      for (var i = 0; i < 8; i++) {
        addCandidate(p.join(dir.path, 'assets', 'curricula'));
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    } catch (_) {}

    // 兼容从工作目录（项目根或 frontend/）向上查找
    try {
      var cwd = Directory.current;
      for (var i = 0; i < 4; i++) {
        addCandidate(p.join(cwd.path, 'assets', 'curricula'));
        final parent = cwd.parent;
        if (parent.path == cwd.path) break;
        cwd = parent;
      }
    } catch (_) {}

    Directory? firstExisting;
    for (final candidate in candidates) {
      final dir = Directory(candidate);
      if (!dir.existsSync()) continue;
      firstExisting ??= dir;
      if (_containsEncryptedCurricula(dir)) {
        return dir;
      }
    }

    return firstExisting ?? Directory(p.join('assets', 'curricula'));
  }

  static bool _containsEncryptedCurricula(Directory dir) {
    try {
      for (final entity in dir.listSync()) {
        if (entity is File && p.basename(entity.path).endsWith('.pdf.enc')) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }
}
