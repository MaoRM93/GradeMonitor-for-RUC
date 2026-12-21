/// 微人大（`v.ruc.edu.cn`）独立认证与职业规划平台 OAuth 授权。
///
/// 与 CAS / 教务认证完全隔离：独立 [HttpSession]、独立验证码、独立 Cookie，
/// 不与数智人大共享任何会话上下文。
///
/// 实测流程（Chrome 干净隔离环境已验证）：
/// `career/oauth/authorization` → `v.ruc.edu.cn/oauth2/authorize`
/// → `v.ruc.edu.cn/auth/login`（当前会话无效时）→ 回调 `career/oauth/callback`
/// → `career/stu/`，落地页 fragment 中带 `token`。
library;

import 'dart:async';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;

import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.auth.v_login');

/// 微人大认证上下文：一次“打开登录页 + 取验证码”的结果。
///
/// 同一个 [session] 贯穿准备与提交两个阶段，因此验证码、CSRF 与登录页
/// 始终属于同一份认证会话，刷新其中一个不会影响另一平台。
class VAuthContext {
  const VAuthContext({
    required this.session,
    required this.authorizeUri,
    required this.csrfToken,
    required this.captchaId,
    required this.captchaRequired,
    this.captchaImage,
  });

  final HttpSession session;
  final Uri authorizeUri;
  final String csrfToken;

  /// 服务端下发的验证码标识；不需要验证码时为空串。
  final String captchaId;
  final bool captchaRequired;

  /// `data:image/png;base64,...` 形式，仅存在于内存。
  final String? captchaImage;

  VAuthContext copyWith({
    String? captchaId,
    bool? captchaRequired,
    String? captchaImage,
  }) {
    return VAuthContext(
      session: session,
      authorizeUri: authorizeUri,
      csrfToken: csrfToken,
      captchaId: captchaId ?? this.captchaId,
      captchaRequired: captchaRequired ?? this.captchaRequired,
      captchaImage: captchaImage ?? this.captchaImage,
    );
  }

  AuthCaptchaResult toCaptchaResult() => AuthCaptchaResult(
    platform: AuthPlatform.v,
    captchaId: captchaId,
    imageDataUrl: captchaImage ?? '',
    required: captchaRequired,
  );
}

/// 微人大登录成功后的产物：v.ruc 会话 Cookie + 职业平台授权令牌。
class VLoginOutcome {
  const VLoginOutcome({required this.cookies, this.careerToken});

  /// `v.ruc.edu.cn` 域下的 Cookie 快照。
  final Map<String, String> cookies;

  /// 职业规划平台授权令牌；仅在完整授权成功时非空。
  final String? careerToken;
}

class VLogin {
  VLogin._();

  static const String vOrigin = 'https://v.ruc.edu.cn';
  static const String careerOrigin = 'https://career.ruc.edu.cn';
  static const String vHost = 'v.ruc.edu.cn';
  static const String careerHost = 'career.ruc.edu.cn';

  static const String captchaPath = '/auth/captcha';
  static const String loginPath = '/auth/login';
  static const String authorizePath = '/oauth2/authorize';
  static const String loggedPath = '/api/v2/auth/logged';
  static const String careerEntryPath = '/oauth/authorization';
  static const String careerCallbackPath = '/oauth/callback';

  static const String _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 创建一个全新的微人大会话，绝不复用数智人大会话。
  static HttpSession newSession() {
    return HttpSession(
      defaultHeaders: const <String, String>{
        'User-Agent': _userAgent,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9',
      },
      trustEnv: false,
    );
  }

  /// 打开职业平台授权入口，逐跳跟随到微人大登录页并取验证码。
  static Future<VAuthContext> prepare(HttpSession session) async {
    try {
      final entry = await session.get(
        '$careerOrigin$careerEntryPath',
        allowRedirects: false,
        timeout: const Duration(seconds: 20),
      );
      final authorize = _redirect(entry);
      if (authorize.origin != vOrigin || authorize.path != authorizePath) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final response = await _followIdentity(session, authorize);
      if (Uri.parse(response.url).origin != vOrigin) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final document = html_parser.parse(response.text);
      final framePath = document
          .querySelector('iframe[src*="/auth/login"]')
          ?.attributes['src'];
      final frameUrl = framePath == null
          ? Uri.parse('$vOrigin$loginPath').replace(
              queryParameters: <String, String>{
                'proxy': 'true',
                'redirect_uri': authorize.toString(),
              },
            )
          : Uri.parse(response.url).resolve(framePath);
      if (frameUrl.origin != vOrigin || frameUrl.path != loginPath) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final loginPage = await _followIdentity(session, frameUrl);
      final csrf = html_parser
          .parse(loginPage.text)
          .querySelector('#csrftoken')
          ?.attributes['value'];
      if (csrf == null || csrf.isEmpty) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final captcha = await fetchCaptcha(
        session,
        authorizeUri: authorize,
        csrfToken: csrf,
      );
      return captcha;
    } on UnifiedAuthError {
      rethrow;
    } on TimeoutException {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.v,
      );
    } on IOException {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.v,
      );
    } catch (e) {
      _logger.error('微登录页准备失败: ${e.runtimeType}');
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.serverUnavailable,
        platform: AuthPlatform.v,
      );
    }
  }

  /// 只刷新微人大验证码，保持 CSRF 与授权地址不变。
  static Future<VAuthContext> fetchCaptcha(
    HttpSession session, {
    required Uri authorizeUri,
    required String csrfToken,
  }) async {
    try {
      final result = await session.get(
        '$vOrigin$captchaPath',
        timeout: const Duration(seconds: 15),
      );
      if (result.statusCode >= 500) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final body = result.json;
      if (body is! Map) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      // 官方接口用 `check == 'no'` 表示当前不需要验证码。
      if (body['check'] == 'no') {
        return VAuthContext(
          session: session,
          authorizeUri: authorizeUri,
          csrfToken: csrfToken,
          captchaId: '',
          captchaRequired: false,
        );
      }
      final raw = body['b64s']?.toString() ?? '';
      final id = body['id']?.toString() ?? '';
      if (id.isEmpty || raw.isEmpty) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final dataUrl = raw.startsWith('data:')
          ? raw
          : 'data:image/png;base64,$raw';
      return VAuthContext(
        session: session,
        authorizeUri: authorizeUri,
        csrfToken: csrfToken,
        captchaId: id,
        captchaRequired: true,
        captchaImage: dataUrl,
      );
    } on UnifiedAuthError {
      rethrow;
    } on TimeoutException {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.v,
      );
    } on IOException {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.v,
      );
    } catch (e) {
      _logger.error('微验证码获取失败: ${e.runtimeType}');
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.serverUnavailable,
        platform: AuthPlatform.v,
      );
    }
  }

  /// 提交微人大登录并完成职业平台授权。
  static Future<VLoginOutcome> authenticate(
    VAuthContext context, {
    required String account,
    required String password,
    String captcha = '',
  }) async {
    if (context.captchaRequired && captcha.trim().isEmpty) {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.vCaptcha,
        platform: AuthPlatform.v,
        message: '请输入微验证码',
      );
    }
    final session = context.session;
    HttpSessionResponse response;
    try {
      response = await session.post(
        '$vOrigin$loginPath',
        allowRedirects: false,
        timeout: const Duration(seconds: 20),
        headers: const <String, String>{
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/json',
          'X-Requested-With': 'XMLHttpRequest',
        },
        jsonBody: <String, dynamic>{
          'username': 'ruc:$account',
          'password': password,
          'code': captcha.trim(),
          'remember_me': 'true',
          'redirect_uri': Uri.encodeComponent(context.authorizeUri.toString()),
          'twofactor_password': '',
          'twofactor_recovery': '',
          'token': context.csrfToken,
          'captcha_id': context.captchaId,
        },
      );
    } on TimeoutException {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.v,
      );
    } on IOException {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.v,
      );
    }

    if (response.statusCode >= 500) {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.serverUnavailable,
        platform: AuthPlatform.v,
      );
    }
    if (response.statusCode != 200) {
      throw _classifyFailure(response);
    }

    // 失败时服务端可能直接返回 HTML 错误页而不是 JSON，解析失败必须回到
    // 分类逻辑，否则「验证码错误」会变成 FormatException 而无法重试。
    Object? body;
    try {
      body = response.json;
    } on FormatException {
      throw _classifyFailure(response);
    }
    final redirectRaw = body is Map ? body['redirect_uri'] : null;
    if (redirectRaw is! String || redirectRaw.isEmpty) {
      throw _classifyFailure(response);
    }
    // 登录表单只提交一次。授权地址可能被整体编码，或在填写验证码期间过期。
    // 失败时仅用当前会话重新申请一次授权，不重放密码或旧授权码。
    for (var attempt = 0; attempt < 2; attempt++) {
      var stage = '登录跳转';
      var status = response.statusCode;
      try {
        Future<Uri> next(Uri uri, String step) async {
          stage = step;
          status = 0;
          final r = await session.get(uri.toString(), allowRedirects: false);
          status = r.statusCode;
          if (status < 300 || status >= 400) throw const FormatException();
          return _redirect(r);
        }

        final raw = redirectRaw.trim();
        final authorize = attempt == 0
            ? Uri.parse(response.url).resolve(
                raw.toLowerCase().startsWith('https%3a%2f%2f') ||
                        raw.toLowerCase().startsWith('%2f')
                    ? Uri.decodeComponent(raw)
                    : raw,
              )
            : await next(Uri.parse('$careerOrigin$careerEntryPath'), '职业授权入口');
        if (authorize.origin != vOrigin || authorize.path != authorizePath) {
          throw const FormatException();
        }
        final callback = await next(authorize, '微人大授权');
        if (callback.origin != careerOrigin ||
            callback.path != careerCallbackPath ||
            callback.queryParameters.containsKey('error') ||
            (callback.queryParameters['code'] ?? '').isEmpty) {
          throw const FormatException();
        }
        final landing = await next(callback, '职业平台回调');
        if (landing.origin != careerOrigin) throw const FormatException();
        final token = extractTokenFromFragment(landing.fragment);
        if (token == null || token.isEmpty) throw const FormatException();
        stage = '微人大会话';
        final cookies = session.getCookieDict(domain: vHost);
        if (cookies.isEmpty) throw const FormatException();
        return VLoginOutcome(
          cookies: Map<String, String>.from(cookies),
          careerToken: token,
        );
      } catch (error) {
        _logger.warning('职业授权第${attempt + 1}次失败，阶段=$stage，HTTP=$status，类型=${error.runtimeType}');
      }
    }
    throw const UnifiedAuthError(
      UnifiedAuthErrorKind.oauthCallback,
      platform: AuthPlatform.v,
      message: '职业平台授权未完成，请稍后在校园网下重新登录微人大',
    );
  }

  /// 自动验证码登录：准备授权上下文 → 识别验证码 → 提交，整链自动完成。
  ///
  /// 每轮都重新 [prepare]：验证码、CSRF 与授权地址必须成对使用，换图时
  /// 旧的一组已作废。[recognise] 返回空串表示这一张读不出来，直接换下一张，
  /// 不计为密码错误；密码错误、账号锁定等照常抛出分类后的 [UnifiedAuthError]。
  static Future<VLoginOutcome> loginWithSolver(
    HttpSession session, {
    required String account,
    required String password,
    required String Function(String imageDataUrl) recognise,
    int attempts = 3,
  }) async {
    if (attempts < 1) {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.vCaptcha,
        platform: AuthPlatform.v,
      );
    }
    Object? lastError;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      VAuthContext context;
      try {
        context = await prepare(session);
      } catch (error) {
        lastError = error;
        _logger.warning('第 $attempt 次微登录准备失败: ${error.runtimeType}');
        continue;
      }
      var code = '';
      if (context.captchaRequired) {
        try {
          code = recognise(context.captchaImage ?? '').trim();
        } catch (error) {
          _logger.warning('第 $attempt 次微验证码识别异常: ${error.runtimeType}');
          code = '';
        }
        if (code.isEmpty) {
          _logger.info('第 $attempt 次微验证码识别不可用，换一张');
          continue;
        }
      }
      try {
        final outcome = await authenticate(
          context,
          account: account,
          password: password,
          captcha: code,
        );
        _logger.info('微人大自动登录成功（第 $attempt 次）');
        return outcome;
      } on UnifiedAuthError catch (error) {
        lastError = error;
        if (error.kind == UnifiedAuthErrorKind.vCaptcha &&
            attempt < attempts) {
          _logger.info('第 $attempt 次微验证码被拒（识别结果 $code），换一张重试');
          continue;
        }
        rethrow;
      }
    }
    if (lastError is UnifiedAuthError) throw lastError;
    throw const UnifiedAuthError(
      UnifiedAuthErrorKind.vCaptcha,
      platform: AuthPlatform.v,
      message: '自动识别验证码失败，请手动登录微人大',
    );
  }

  /// 职业业务必须先访问微人大。个人页可达后，再用 OAuth 确认身份。
  static Future<PlatformAuthState> probeForCareer(HttpSession session) async {
    try {
      final response = await session.get(
        '$vOrigin/me',
        headers: const {'Cache-Control': 'no-cache'},
        allowRedirects: false,
        timeout: const Duration(seconds: 6),
      );
      if (response.statusCode == 401 || response.statusCode == 403) {
        return PlatformAuthState.sessionExpired;
      }
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final target = _redirect(response);
        return target.origin == vOrigin && target.path == loginPath
            ? PlatformAuthState.sessionExpired
            : PlatformAuthState.serverUnavailable;
      }
      if (response.statusCode != 200 || response.text.trim().isEmpty) {
        return PlatformAuthState.serverUnavailable;
      }
      return await probe(session);
    } on TimeoutException {
      return PlatformAuthState.networkUnavailable;
    } on IOException {
      return PlatformAuthState.networkUnavailable;
    } catch (_) {
      return PlatformAuthState.serverUnavailable;
    }
  }

  /// 用已保存的 Cookie 检查微人大会话是否仍然有效。
  ///
  /// 只有明确的未登录语义才判定为失效；5xx 与网络异常一律视为“暂不可用”，
  /// 不允许把网络波动当成账号失效。
  static Future<PlatformAuthState> probe(HttpSession session) async {
    try {
      // /api/v2/auth/logged 仅用于职业平台令牌。微人大通过 OAuth
      // 授权跳转确认会话，在回调前停止，不兑换令牌或修改职业授权。
      Future<HttpSessionResponse> read(String url) => session.get(
        url,
        allowRedirects: false,
        timeout: const Duration(seconds: 12),
      );
      final entry = await read('$careerOrigin$careerEntryPath');
      if (entry.statusCode < 300 || entry.statusCode >= 400) {
        return PlatformAuthState.serverUnavailable;
      }
      final authorize = _redirect(entry);
      if (authorize.origin != vOrigin || authorize.path != authorizePath) {
        return PlatformAuthState.serverUnavailable;
      }
      final response = await read(authorize.toString());
      if (response.statusCode == 200) {
        final frame = html_parser.parse(response.text)
            .querySelector('iframe[src*="/auth/login"]')?.attributes['src'];
        if (frame != null) {
          final login = authorize.resolve(frame);
          if (login.origin == vOrigin && login.path == loginPath) {
            return PlatformAuthState.sessionExpired;
          }
        }
      }
      if (response.statusCode < 300 || response.statusCode >= 400) {
        return PlatformAuthState.serverUnavailable;
      }
      final target = _redirect(response);
      if (target.origin == vOrigin && target.path == loginPath) {
        return PlatformAuthState.sessionExpired;
      }
      if (target.origin == careerOrigin &&
          target.path == careerCallbackPath &&
          !target.queryParameters.containsKey('error') &&
          (target.queryParameters['code'] ?? '').isNotEmpty) {
        return PlatformAuthState.authenticated;
      }
      return PlatformAuthState.serverUnavailable;
    } on TimeoutException {
      return PlatformAuthState.networkUnavailable;
    } on IOException {
      return PlatformAuthState.networkUnavailable;
    } catch (_) {
      return PlatformAuthState.serverUnavailable;
    }
  }

  static Future<HttpSessionResponse> _followIdentity(
    HttpSession session,
    Uri url,
  ) async {
    var current = url;
    for (var hop = 0; hop < 8; hop++) {
      if (current.origin != vOrigin) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.serverUnavailable,
          platform: AuthPlatform.v,
        );
      }
      final response = await session.get(
        current.toString(),
        allowRedirects: false,
        timeout: const Duration(seconds: 20),
      );
      if (response.statusCode < 300 || response.statusCode >= 400) {
        return response;
      }
      current = _redirect(response);
    }
    throw const UnifiedAuthError(
      UnifiedAuthErrorKind.serverUnavailable,
      platform: AuthPlatform.v,
    );
  }

  /// 从 OAuth 回调落地页 fragment 中提取 `token`（兼容 `#/path?token=...` 与 `#token=...`）。
  static String? extractTokenFromFragment(String fragment) {
    final raw = fragment.trim();
    if (raw.isEmpty) return null;
    try {
      final parsed = Uri.tryParse(raw);
      if (parsed != null && parsed.query.isNotEmpty) {
        final token = Uri.splitQueryString(parsed.query)['token'];
        if (token != null && token.isNotEmpty) return token;
      }
      if (raw.contains('=')) {
        final candidate = raw.startsWith('?') ? raw.substring(1) : raw;
        final token = Uri.splitQueryString(candidate)['token'];
        if (token != null && token.isNotEmpty) return token;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  static Uri _redirect(HttpSessionResponse response) {
    final location = response.header('location');
    if (location == null || location.isEmpty) {
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.serverUnavailable,
        platform: AuthPlatform.v,
      );
    }
    return Uri.parse(response.url).resolve(location);
  }

  static UnifiedAuthError _classifyFailure(HttpSessionResponse response) {
    final text = response.text;
    final lower = text.toLowerCase();
    if (text.contains('验证码') || lower.contains('captcha')) {
      return const UnifiedAuthError(
        UnifiedAuthErrorKind.vCaptcha,
        platform: AuthPlatform.v,
      );
    }
    if (text.contains('密码') ||
        text.contains('用户名') ||
        lower.contains('password')) {
      return const UnifiedAuthError(
        UnifiedAuthErrorKind.vPassword,
        platform: AuthPlatform.v,
      );
    }
    if (text.contains('锁定') || text.contains('限制')) {
      return const UnifiedAuthError(
        UnifiedAuthErrorKind.accountLocked,
        platform: AuthPlatform.v,
      );
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      return const UnifiedAuthError(
        UnifiedAuthErrorKind.vPassword,
        platform: AuthPlatform.v,
      );
    }
    return const UnifiedAuthError(
      UnifiedAuthErrorKind.unknown,
      platform: AuthPlatform.v,
    );
  }
}
