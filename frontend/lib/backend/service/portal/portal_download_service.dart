import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import '../../auth/cas_login.dart';
import '../../auth/session_store.dart';
import '../../utils/http_session.dart';
import 'portal_models.dart';

class PortalDownloadResponse {
  const PortalDownloadResponse({
    required this.statusCode,
    this.contentType = '',
    this.location = '',
    this.bytes = const <int>[],
  });

  final int statusCode;
  final String contentType;
  final String location;
  final List<int> bytes;
}

class PortalDownloadResult {
  const PortalDownloadResult({
    required this.ok,
    this.file,
    this.cancelled = false,
    this.errorCode = '',
    this.message = '',
  });

  final bool ok;
  final File? file;
  final bool cancelled;
  final String errorCode;
  final String message;
}

typedef PortalDownloadFetcher = Future<PortalDownloadResponse> Function(Uri uri);

/// 会话内受控认证下载服务：
/// - 逐跳校验初始地址与所有重定向（仅放行 allowInApp）
/// - 限制最大文件体积，拒绝 HTML 登录页
/// - 清理文件名防止路径穿越
/// - 支持取消并在取消或失败时清理临时文件
class PortalDownloadService {
  PortalDownloadService._();

  static const int maxRedirects = 5;
  static const int maxBytes = 50 * 1024 * 1024; // 50 MB

  static String sanitizeFileName(Uri uri) {
    var raw = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : 'download';
    try {
      raw = Uri.decodeComponent(raw);
    } catch (_) {}
    raw = raw.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_').trim();
    raw = raw.replaceAll('..', '_');
    if (raw.isEmpty || raw == '.' || raw == '_') {
      raw = 'portal_download_${DateTime.now().millisecondsSinceEpoch}';
    }
    if (raw.length > 120) {
      raw = raw.substring(raw.length - 120);
    }
    return raw;
  }

  static Future<PortalDownloadResult> download({
    required String url,
    required Directory outputDir,
    bool Function()? isCancelled,
    PortalDownloadFetcher? fetcher,
  }) async {
    if (PortalUrlPolicy.evaluate(url) != PortalNavigationDecision.allowInApp) {
      return const PortalDownloadResult(
        ok: false,
        errorCode: 'untrusted_url',
        message: '不允许下载非受信来源的文件',
      );
    }

    var currentUri = Uri.parse(url);
    final session = fetcher == null ? CasLogin.newSession() : null;
    if (session != null) {
      SessionStore.loadSession(session);
    }

    File? tempFile;
    try {
      for (var hop = 0; hop <= maxRedirects; hop++) {
        if (isCancelled?.call() == true) {
          return const PortalDownloadResult(
            ok: false,
            cancelled: true,
            errorCode: 'cancelled',
            message: '下载已取消',
          );
        }

        final resp = fetcher != null
            ? await fetcher(currentUri)
            : await fetchWithSession(session!, currentUri);

        if (isCancelled?.call() == true) {
          return const PortalDownloadResult(
            ok: false,
            cancelled: true,
            errorCode: 'cancelled',
            message: '下载已取消',
          );
        }

        if (resp.statusCode >= 300 && resp.statusCode < 400 && resp.location.isNotEmpty) {
          final nextUri = currentUri.resolve(resp.location);
          if (PortalUrlPolicy.evaluate(nextUri.toString()) !=
              PortalNavigationDecision.allowInApp) {
            return const PortalDownloadResult(
              ok: false,
              errorCode: 'untrusted_redirect',
              message: '下载重定向到非受信地址，已阻止',
            );
          }
          currentUri = nextUri;
          continue;
        }

        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          return PortalDownloadResult(
            ok: false,
            errorCode: 'http_${resp.statusCode}',
            message: '下载失败（状态码 ${resp.statusCode}）',
          );
        }

        final ct = resp.contentType.toLowerCase();
        if (ct.contains('text/html')) {
          return const PortalDownloadResult(
            ok: false,
            errorCode: 'session_expired',
            message: '登录会话已失效，请重新登录后下载',
          );
        }

        if (resp.bytes.length > maxBytes) {
          return const PortalDownloadResult(
            ok: false,
            errorCode: 'file_too_large',
            message: '文件超过允许的最大下载体积',
          );
        }

        outputDir.createSync(recursive: true);
        final safeName = sanitizeFileName(currentUri);
        final targetPath = p.join(outputDir.path, safeName);
        tempFile = File('$targetPath.part');
        tempFile.writeAsBytesSync(resp.bytes, flush: true);

        if (isCancelled?.call() == true) {
          if (tempFile.existsSync()) tempFile.deleteSync();
          return const PortalDownloadResult(
            ok: false,
            cancelled: true,
            errorCode: 'cancelled',
            message: '下载已取消',
          );
        }

        final finalFile = tempFile.renameSync(targetPath);
        tempFile = null;
        return PortalDownloadResult(ok: true, file: finalFile);
      }

      return const PortalDownloadResult(
        ok: false,
        errorCode: 'too_many_redirects',
        message: '下载重定向次数过多',
      );
    } catch (e) {
      return PortalDownloadResult(
        ok: false,
        errorCode: 'download_error',
        message: '下载失败：${e.runtimeType}',
      );
    } finally {
      session?.close();
      if (tempFile != null && tempFile.existsSync()) {
        try {
          tempFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  @visibleForTesting
  static Future<PortalDownloadResponse> fetchWithSession(
    HttpSession session,
    Uri uri,
  ) async {
    final resp = await session.get(
      uri.toString(),
      allowRedirects: false,
      timeout: const Duration(seconds: 30),
    );
    return PortalDownloadResponse(
      statusCode: resp.statusCode,
      contentType: resp.header('content-type') ?? '',
      location: resp.header('location') ?? '',
      bytes: resp.bodyBytes,
    );
  }
}
