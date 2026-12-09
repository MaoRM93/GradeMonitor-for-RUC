import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:grademonitor/core/service/platform_info.dart';
import 'package:path/path.dart' as p;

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
  final String? curriculaDir;

  const _OpenTokenEntry({
    required this.grade,
    required this.expiresAt,
    this.curriculaDir,
  });
}

/// 按已登录账号年级解密并在本机浏览器展示培养方案。
///
/// 年级来源有两套：
/// - 账号匹配（[gradeForCurrentUser]）：用户名前 4 位即年级，403 语义保持不变；
/// - 显式指定（[openCurriculum] 传 `grade`）：只要该年级的培养方案文件确实存在
///   （[availableGrades]）就放行，供开发者开关 1.1 解锁全部年级入口。
class CurriculumService {
  CurriculumService._();

  static final AppLogger _logger = AppLogger('curriculum_service');
  static final List<int> _keyBytes =
      utf8.encode('SnShSAul5176K4h4hufxCrmSs7zUfvbo');
  static const List<int> _magicHeader = <int>[0x47, 0x4D, 0x43, 0x50, 0x31]; // GMCP1
  static const Set<String> _supportedAccountGrades = <String>{
    '2024',
    '2025',
    '2026',
  };
  static const Duration _tokenTtl = Duration(seconds: 300);
  static const Duration _postServeCloseDelay = Duration(seconds: 5);

  static final Map<String, _OpenTokenEntry> _openTokens =
      <String, _OpenTokenEntry>{};
  static HttpServer? _tempServer;
  static Timer? _cleanupTimer;
  static Timer? _postServeCloseTimer;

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

  /// 实际已部署的年级列表（升序）。
  ///
  /// 以磁盘上的 `assets/curricula/*.pdf.enc` 为唯一事实来源。
  static List<String> availableGrades({String? curriculaDir}) {
    if (Platform.isAndroid &&
        (curriculaDir == null || curriculaDir.trim().isEmpty)) {
      final bundled = AndroidPlatformService.instance.bundledCurriculumGrades;
      if (bundled.isNotEmpty) {
        return List<String>.from(bundled);
      }
    }
    final dir = _resolveCurriculaDir(curriculaDir: curriculaDir);
    try {
      if (!dir.existsSync()) return const <String>[];
      final grades = <String>{};
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.endsWith('.pdf.enc') && name.length > 8) {
          grades.add(name.substring(0, name.length - 8));
        }
      }
      final sorted = grades.toList()..sort();
      return sorted;
    } catch (_) {
      return const <String>[];
    }
  }

  /// 在内存中解密指定年级的 `.pdf.enc` 文件（绝不落盘明文 PDF）。
  static Future<Uint8List> decrypt(String grade, {String? curriculaDir}) async {
    Uint8List? raw;
    final dir = _resolveCurriculaDir(curriculaDir: curriculaDir);
    final file = File(p.join(dir.path, '$grade.pdf.enc'));

    if (file.existsSync()) {
      raw = await file.readAsBytes();
    } else if (Platform.isAndroid &&
        (curriculaDir == null || curriculaDir.trim().isEmpty)) {
      raw = await AndroidPlatformService.instance.readBundledCurriculum(grade);
    }

    if (raw == null || raw.isEmpty) {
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
      final secretBox = SecretBox(
        cipherText,
        nonce: nonce,
        mac: Mac(macBytes),
      );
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

  /// 打开培养方案：启动本地临时一次性 HTTP 服务并用系统浏览器打开。
  ///
  /// - `grade == null`：按当前登录账号的年级；
  /// - `grade` 显式给出：仅当该年级的培养方案确实存在时放行，否则抛 403。
  static Future<String> openCurriculum({
    String? grade,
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

    if (Platform.isAndroid &&
        (curriculaDir == null || curriculaDir.trim().isEmpty)) {
      final pdfBytes = await decrypt(target);
      final opened = await AndroidPlatformService.instance.openPdfBytes(
        fileName: 'curriculum_$target.pdf',
        bytes: pdfBytes,
      );
      if (opened) {
        return target;
      }
    }

    final token = _generateUrlSafeToken(32);
    final server = await _ensureTempServer();

    _postServeCloseTimer?.cancel();
    _postServeCloseTimer = null;

    _openTokens[token] = _OpenTokenEntry(
      grade: target,
      expiresAt: DateTime.now().add(_tokenTtl),
      curriculaDir: curriculaDir,
    );
    _scheduleCleanupTimer();

    final url =
        'http://127.0.0.1:${server.port}/api/curriculum/view/$target?access=$token';
    await _launchBrowser(url);
    return target;
  }

  /// 关闭临时 PDF 服务并清理所有一次性令牌。
  static Future<void> closeTempServer() async {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    _postServeCloseTimer?.cancel();
    _postServeCloseTimer = null;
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

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _tempServer = server;
    unawaited(_serveLoop(server));
    return server;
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

      final entry = _openTokens.remove(access);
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

      final pdfBytes = await decrypt(grade, curriculaDir: entry.curriculaDir);
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.set(HttpHeaders.contentTypeHeader, 'application/pdf');
      request.response.headers.set('Content-Disposition', 'inline');
      request.response.headers.set('Cache-Control', 'no-store');
      request.response.contentLength = pdfBytes.length;
      request.response.add(pdfBytes);
      await request.response.flush();
      await request.response.close();

      // 一次性响应完成后延迟关闭临时 server，避免截断浏览器读取
      if (_openTokens.isEmpty) {
        _postServeCloseTimer?.cancel();
        _postServeCloseTimer = Timer(_postServeCloseDelay, () {
          if (_openTokens.isEmpty) {
            unawaited(closeTempServer());
          }
        });
      }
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
    _cleanupTimer = Timer(_tokenTtl, () {
      final now = DateTime.now();
      _openTokens.removeWhere((_, entry) => now.isAfter(entry.expiresAt));
      if (_openTokens.isEmpty) {
        unawaited(closeTempServer());
      } else {
        _scheduleCleanupTimer();
      }
    });
  }

  static Future<void> _launchBrowser(String url) async {
    final ok = await openExternalUrl(url);
    if (!ok) {
      _logger.warning('拉起系统浏览器失败: $url');
    }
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
      addCandidate(p.join(exeDir.path, '..', 'Resources', 'assets', 'curricula'));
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
