/// Android 校园门户 WebView 会话桥接与清理服务。
///
/// 关键约束：
/// - 仅在 Android 平台真实调用原生 `PortalWebViewBridge`；其他平台安全 no-op。
/// - 按账号与登录代次串行处理写入与清理，阻止退出/换号后的迟到回调污染新账号。
/// - 严禁日志打印任何 Cookie 值、票据或账号明文。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/service/portal/portal_models.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.service.portal.webview');

class PortalCookieSyncResult {
  const PortalCookieSyncResult({
    required this.ok,
    required this.applied,
    required this.skipped,
    this.reason = '',
  });

  final bool ok;
  final int applied;
  final int skipped;
  final String reason;
}

class PortalWebViewService {
  PortalWebViewService._();

  static final PortalWebViewService instance = PortalWebViewService._();

  static const MethodChannel _channel = MethodChannel(
    'com.grademonitor.app/portal_webview',
  );

  int _generation = 0;
  String _activeAccount = '';
  bool _legacyRecoveryAttempted = false;
  Future<void> _serialQueue = Future<void>.value();

  /// 当前 WebView 会话代次（每次退出或换号递增）。
  int get generation => _generation;
  String get activeAccount => _activeAccount;

  /// 是否支持应用内校园门户 WebView。
  bool get isSupported => Platform.isAndroid || Platform.isIOS;

  Future<T> _enqueue<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    _serialQueue = _serialQueue.then((_) async {
      try {
        completer.complete(await task());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// 查询当前系统 WebView 包名与版本（仅 Android）。
  Future<Map<String, dynamic>> getWebViewVersion() async {
    if (!isSupported) {
      return <String, dynamic>{
        'packageName': 'unsupported',
        'versionName': 'unsupported',
      };
    }
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'getWebViewVersion',
      );
      return info ?? <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{'packageName': 'error', 'versionName': 'unknown'};
    }
  }

  /// 按当前账号安全同步可信 CAS Cookie 至 Android CookieManager。
  ///
  /// 若本地记录缺少完整 RFC 6265 属性（旧版本保存），会拒绝桥接并返回原因，
  /// 由页面正常走学校 CAS 登录，绝不强行拼接或放宽域限制。
  Future<PortalCookieSyncResult> syncCasCookiesIfSafe({
    required String account,
    required int expectedGeneration,
  }) {
    if (!isSupported) {
      return Future<PortalCookieSyncResult>.value(
        const PortalCookieSyncResult(
          ok: false,
          applied: 0,
          skipped: 0,
          reason: 'unsupported_platform',
        ),
      );
    }

    return _enqueue(() async {
      if (expectedGeneration != _generation) {
        return const PortalCookieSyncResult(
          ok: false,
          applied: 0,
          skipped: 0,
          reason: 'stale_generation',
        );
      }

      if (account.isNotEmpty &&
          _activeAccount.isNotEmpty &&
          _activeAccount != account) {
        return const PortalCookieSyncResult(
          ok: false,
          applied: 0,
          skipped: 0,
          reason: 'account_mismatch',
        );
      }

      final payload = SessionStore.load();
      final rawCookies = payload?['cookies'];
      if (rawCookies is! List || rawCookies.isEmpty) {
        return const PortalCookieSyncResult(
          ok: false,
          applied: 0,
          skipped: 0,
          reason: 'legacy_no_structured_cookies',
        );
      }

      final stored = <StoredCookie>[];
      for (final item in rawCookies) {
        if (item is Map) {
          stored.add(StoredCookie.fromJson(Map<String, dynamic>.from(item)));
        }
      }

      final plan = PortalCookieBridgePlan.build(stored);
      if (!plan.canBridge) {
        _logger.info('WebView Cookie 桥接已跳过，原因=${plan.reason}');
        return PortalCookieSyncResult(
          ok: false,
          applied: 0,
          skipped: plan.skippedCount,
          reason: plan.reason,
        );
      }

      if (plan.canBridge) {
        _legacyRecoveryAttempted = false;
      }
      if (Platform.isIOS) {
        try {
          final cookieManager = WebViewCookieManager();
          var applied = 0;
          for (final item in plan.cookies) {
            final name = (item['name'] ?? '').toString();
            final value = (item['value'] ?? '').toString();
            final domain = (item['domain'] ?? '').toString();
            final path = (item['path'] ?? '/').toString();
            if (name.isEmpty || domain.isEmpty) continue;
            await cookieManager.setCookie(
              WebViewCookie(
                name: name,
                value: value,
                domain: domain,
                path: path,
              ),
            );
            applied++;
          }
          if (expectedGeneration != _generation) {
            return const PortalCookieSyncResult(
              ok: false,
              applied: 0,
              skipped: 0,
              reason: 'generation_changed_during_sync',
            );
          }
          _activeAccount = account;
          return PortalCookieSyncResult(
            ok: applied > 0,
            applied: applied,
            skipped: plan.skippedCount,
            reason: applied > 0 ? '' : 'no_allowed_cas_cookies',
          );
        } catch (e) {
          _logger.warning('iOS WebView Cookie 桥接失败: ${e.runtimeType}');
          return const PortalCookieSyncResult(
            ok: false,
            applied: 0,
            skipped: 0,
            reason: 'bridge_exception',
          );
        }
      }
      try {
        final resp = await _channel.invokeMapMethod<String, dynamic>(
          'setScopedCookies',
          <String, dynamic>{'cookies': plan.cookies},
        );
        if (expectedGeneration != _generation) {
          return const PortalCookieSyncResult(
            ok: false,
            applied: 0,
            skipped: 0,
            reason: 'generation_changed_during_sync',
          );
        }
        _activeAccount = account;
        return PortalCookieSyncResult(
          ok: resp?['ok'] == true,
          applied: (resp?['applied'] as num?)?.toInt() ?? 0,
          skipped: (resp?['skipped'] as num?)?.toInt() ?? plan.skippedCount,
          reason: (resp?['reason'] ?? '').toString(),
        );
      } catch (e) {
        _logger.warning('WebView Cookie 桥接失败: ${e.runtimeType}');
        return const PortalCookieSyncResult(
          ok: false,
          applied: 0,
          skipped: 0,
          reason: 'bridge_exception',
        );
      }
    });
  }

  /// 旧版本升级后若 `SessionStore` 缺少完整 RFC 6265 Cookie 属性，
  /// 执行**最多一次**受控的正常 CAS 重新认证（走既有 [TeachingAuth.forceRelogin]），
  /// 以从学校服务端重新采集带完整属性的 `CASTGC` / 教务会话 Cookie，再执行安全桥接。
  ///
  /// 严禁循环重试、密码注入 WebView 或放宽 Cookie 属性校验。
  Future<PortalCookieSyncResult> recoverLegacySessionOnce({
    required String account,
    required int expectedGeneration,
  }) async {
    if (!isSupported || account.trim().isEmpty) {
      return const PortalCookieSyncResult(
        ok: false,
        applied: 0,
        skipped: 0,
        reason: 'unsupported_or_empty_account',
      );
    }
    if (expectedGeneration != _generation) {
      return const PortalCookieSyncResult(
        ok: false,
        applied: 0,
        skipped: 0,
        reason: 'stale_generation',
      );
    }
    if (_legacyRecoveryAttempted) {
      return const PortalCookieSyncResult(
        ok: false,
        applied: 0,
        skipped: 0,
        reason: 'recovery_already_attempted',
      );
    }
    _legacyRecoveryAttempted = true;
    try {
      await TeachingAuth.forceRelogin(account.trim());
    } catch (e) {
      _logger.warning('升级后补采完整 CAS Cookie 失败: ${e.runtimeType}');
      return const PortalCookieSyncResult(
        ok: false,
        applied: 0,
        skipped: 0,
        reason: 'legacy_relogin_failed',
      );
    }
    if (expectedGeneration != _generation) {
      return const PortalCookieSyncResult(
        ok: false,
        applied: 0,
        skipped: 0,
        reason: 'stale_generation',
      );
    }
    return syncCasCookiesIfSafe(
      account: account,
      expectedGeneration: expectedGeneration,
    );
  }

  /// 退出登录或切换账号时调用：
  /// 1. 立即递增代次，使所有旧页面/迟到回调失效；
  /// 2. 串行等待 Android CookieManager、WebStorage、缓存和历史全部清理完成。
  Future<bool> clearForAccountChange({String nextAccount = ''}) {
    _generation++;
    _legacyRecoveryAttempted = false;
    return _enqueue(() async {
      _activeAccount = '';
      if (!isSupported) {
        _activeAccount = nextAccount;
        return true;
      }
      var ok = false;
      try {
        if (Platform.isIOS) {
          ok = await WebViewCookieManager().clearCookies();
        } else {
          ok = await _channel.invokeMethod<bool>('clearAll') ?? false;
        }
      } catch (e) {
        _logger.warning('清理 WebView 数据失败: ${e.runtimeType}');
        ok = false;
      }
      if (ok) {
        _activeAccount = nextAccount;
      }
      return ok;
    });
  }

  /// 调用原生 Android 文件选择器 / 相机（供 `<input type="file">` 使用）。
  /// iOS WKWebView 原生支持文件选择与拍照，无需额外桥接。
  Future<List<String>> pickFiles({
    required List<String> acceptTypes,
    required bool allowMultiple,
    required bool isCaptureEnabled,
  }) async {
    if (!Platform.isAndroid) return const <String>[];
    try {
      final result = await _channel.invokeListMethod<String>(
        'pickFiles',
        <String, dynamic>{
          'acceptTypes': acceptTypes,
          'allowMultiple': allowMultiple,
          'isCaptureEnabled': isCaptureEnabled,
        },
      );
      return result ?? const <String>[];
    } catch (e) {
      _logger.warning('调用系统文件选择器失败: ${e.runtimeType}');
      return const <String>[];
    }
  }
}
