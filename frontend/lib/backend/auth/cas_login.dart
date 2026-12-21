/// CAS 统一身份认证登录（登录方式 3：`cas.ruc.edu.cn`）。
///
/// 1:1 移植自 `backend/auth/cas_login.py`：
/// - 入口链：`GET jw /secService/oauthlogin` → 302 `cas/oauth2.0/authorize`
///   → 302 `cas/cas/login?service=...callbackAuthorize`。
/// - 强制验证码（`/cas/captcha.jpg`）；必须先取登录页再取验证码。
/// - 明文 `password` 直接提交，无需 RSA 加密。
/// - 使用 `package:html/parser.dart` 提取表单隐藏字段（`execution` 等）。
/// - `rememberMe=true` 下发 `CASTGC`（7 天），可用 [silentRenew] 免验证码静默续期。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:grademonitor/backend/auth/jw_login.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:html/parser.dart' as html_parser;

final AppLogger _logger = AppLogger('backend.auth.cas_login');

/// CAS 统一身份认证登录与 CASTGC 静默续期。
class CasLogin {
  CasLogin._();

  static const String casBase = 'https://cas.ruc.edu.cn';
  static const String casLoginPage = '$casBase/cas/login';
  static const String casCaptcha = '$casBase/cas/captcha.jpg';
  static const String jwBase = 'https://jw.ruc.edu.cn';
  static const String oauthloginEntry = '$jwBase/secService/oauthlogin';

  static const String casHost = 'cas.ruc.edu.cn';

  static const String _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const List<String> _requiredJwCookies = <String>[
    'SESSION',
    'token',
    'authcode',
  ];

  /// 创建 CAS 登录用的 [HttpSession]。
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

  /// 走一遍入口链，拿到带 `service` 参数的 CAS 登录页地址。
  static Future<String> _casLoginUrl(HttpSession session) async {
    final resp = await session.get(
      oauthloginEntry,
      timeout: const Duration(seconds: 20),
    );
    final url = resp.url;
    if (url.contains('/cas/login')) {
      return url;
    }
    // 未自动跳到登录页时，手动补一跳
    final resp2 = await session.get(
      '$casBase/cas/oauth2.0/authorize',
      timeout: const Duration(seconds: 20),
      allowRedirects: true,
    );
    return resp2.url.isNotEmpty ? resp2.url : casLoginPage;
  }

  /// CAS 是否强制验证码 —— 实测始终为 `true`，保留函数以便将来兼容。
  static bool captchaRequired() => true;

  /// 下载验证码图片并返回 `(图片字节, CAS 登录页 URL)`。
  ///
  /// 必须**先取登录页再取验证码**：每次 GET 登录页都会刷新 `execution`，
  /// 旧验证码随之失效。
  static Future<(Uint8List, String)> fetchCaptcha(HttpSession session) async {
    final loginUrl = await _casLoginUrl(session);
    final resp = await session.get(
      casCaptcha,
      timeout: const Duration(seconds: 20),
      headers: <String, String>{'Referer': loginUrl},
    );
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      throw StateError('获取 CAS 验证码失败: HTTP ${resp.statusCode}');
    }
    return (resp.bodyBytes, loginUrl);
  }

  /// 提取表单里的隐藏字段（`execution` 等）。
  static Map<String, String> _hiddenFields(
    String html, {
    String formId = 'fm1',
  }) {
    final doc = html_parser.parse(html);
    final form = doc.querySelector('form#$formId') ?? doc.querySelector('form');
    if (form == null) {
      return <String, String>{};
    }
    final fields = <String, String>{};
    for (final inp in form.querySelectorAll('input')) {
      final name = inp.attributes['name'];
      if (name == null || name.isEmpty) continue;
      final type = (inp.attributes['type'] ?? '').toLowerCase();
      if (type == 'hidden') {
        fields[name] = inp.attributes['value'] ?? '';
      }
    }
    return fields;
  }

  static List<String> _applyJwCookies(HttpSession session) {
    return session.getCookieDict(domain: 'jw.ruc.edu.cn').keys.toList();
  }

  // -------------------------------------------------- 登录页 / 验证码 / 提交

  /// 打开 CAS 登录页并提取隐藏字段，返回 `(登录页 URL, execution)`。
  static Future<(String, String)> _openLoginPage(HttpSession session) async {
    String loginUrl;
    try {
      loginUrl = await _casLoginUrl(session);
    } catch (e) {
      if (_isNetworkException(e)) {
        throw LoginError(LoginError.kindNetwork, '无法访问 CAS 登录入口: $e');
      }
      rethrow;
    }

    HttpSessionResponse page;
    try {
      page = await session.get(loginUrl, timeout: const Duration(seconds: 20));
    } catch (e) {
      if (_isNetworkException(e)) {
        throw LoginError(LoginError.kindNetwork, '无法打开 CAS 登录页: $e');
      }
      rethrow;
    }

    final execution = _hiddenFields(page.text)['execution'] ?? '';
    if (execution.isEmpty) {
      throw LoginError(
        LoginError.kindMaintenance,
        'CAS 登录页未找到 execution 字段 (HTTP ${page.statusCode})',
      );
    }
    return (loginUrl, execution);
  }

  /// 取一张验证码。必须与 [_openLoginPage] 返回的登录页会话配对使用。
  static Future<Uint8List> _captchaBytes(
    HttpSession session,
    String loginUrl,
  ) async {
    final resp = await session.get(
      casCaptcha,
      timeout: const Duration(seconds: 20),
      headers: <String, String>{'Referer': loginUrl},
    );
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      throw StateError('获取 CAS 验证码失败: HTTP ${resp.statusCode}');
    }
    return resp.bodyBytes;
  }

  static Map<String, String> _loginForm({
    required String username,
    required String password,
    required String captcha,
    required String execution,
    required bool rememberMe,
  }) {
    return <String, String>{
      'username': username,
      'password': password,
      'authcode': captcha,
      'rememberMe': rememberMe ? 'true' : 'false',
      'execution': execution,
      '_eventId': 'submit',
      'loginType': '1',
      'submit': '登 录',
    };
  }

  /// 提交登录表单并跟随跳转链，成功后 jw Cookie 齐全。
  static Future<void> _submitForm(
    HttpSession session,
    String loginUrl,
    Map<String, String> form,
  ) async {
    HttpSessionResponse resp;
    try {
      resp = await session.post(
        loginUrl,
        formData: form,
        timeout: const Duration(seconds: 30),
        allowRedirects: false,
        headers: <String, String>{'Referer': loginUrl},
      );
    } catch (e) {
      if (_isNetworkException(e)) {
        throw LoginError(LoginError.kindNetwork, 'CAS 登录请求失败: $e');
      }
      rethrow;
    }

    // ---- 失败：CAS 用 200 + 页面错误文案 表达失败 ----
    if (resp.statusCode != 302) {
      final text = resp.text;
      if (text.contains('验证码') &&
          (text.contains('无效') || text.contains('错误'))) {
        throw LoginError(LoginError.kindCaptchaInvalid, 'CAS 验证码无效');
      }
      if (text.contains('密码错误') || text.contains('用户名或密码')) {
        throw LoginError(LoginError.kindBadCredentials, 'CAS 账号或密码错误');
      }
      if (text.contains('必须录入用户名')) {
        throw LoginError(LoginError.kindBadCredentials, 'CAS 未录入用户名');
      }
      if (text.contains('维护') || resp.statusCode >= 500) {
        throw LoginError(
          LoginError.kindMaintenance,
          'CAS 登录页异常 (HTTP ${resp.statusCode})',
        );
      }
      final preview = text.length > 200 ? text.substring(0, 200) : text;
      throw LoginError(
        LoginError.kindMaintenance,
        'CAS 登录未跳转 (HTTP ${resp.statusCode}): $preview',
      );
    }

    final rawLocation = resp.header('location') ?? '';
    if (!rawLocation.contains('ticket=')) {
      throw LoginError(
        LoginError.kindSsoFailed,
        'CAS 未下发 ticket: $rawLocation',
      );
    }
    final ticketUrl = Uri.parse(loginUrl).resolve(rawLocation).toString();

    _logger.info('CAS 已下发 ticket，开始换取教务系统会话');

    // ---- 跟随跳转链：callbackAuthorize → oauthlogin2 → index.html ----
    HttpSessionResponse finalResp;
    try {
      finalResp = await session.get(
        ticketUrl,
        timeout: const Duration(seconds: 30),
        allowRedirects: true,
      );
    } catch (e) {
      if (_isNetworkException(e)) {
        throw LoginError(LoginError.kindNetwork, 'CAS ticket 换取会话失败: $e');
      }
      rethrow;
    }

    var cookies = _applyJwCookies(session);
    var missing = _requiredJwCookies
        .where((n) => !cookies.contains(n))
        .toList();
    if (missing.isEmpty) {
      _logger.info('CAS 登录成功，jw cookies: $cookies');
      return;
    }

    // 有些情况下跳转链在 callbackAuthorize 处停止，需要再走一跳
    if (finalResp.url.contains('callbackAuthorize')) {
      try {
        await session.get(
          oauthloginEntry,
          timeout: const Duration(seconds: 30),
          allowRedirects: true,
        );
      } catch (_) {}
      cookies = _applyJwCookies(session);
      missing = _requiredJwCookies.where((n) => !cookies.contains(n)).toList();
      if (missing.isEmpty) {
        _logger.info('CAS 登录成功（补跳一次），jw cookies: $cookies');
        return;
      }
    }

    throw LoginError(
      LoginError.kindSsoFailed,
      'CAS 登录后教务系统未建立完整会话（缺少 $missing，已有 $cookies）',
    );
  }

  /// 自动验证码登录：一次流程内完成「取登录页 → 取验证码 → 识别 → 提交」。
  ///
  /// 每次重试都会重新取登录页与验证码（`execution` 与验证码必须成对），
  /// [recognise] 返回空串表示这一张读不出来，直接换下一张，不计为密码错误。
  /// 返回 `true` 表示 jw Cookie 已齐全；`false` 表示所有尝试都读不出验证码。
  /// 密码错误、账号锁定、维护等情况照常抛出分类后的 [LoginError]。
  static Future<bool> loginWithSolver(
    HttpSession session,
    String username,
    String password, {
    required String Function(Uint8List bytes) recognise,
    int attempts = 3,
    bool rememberMe = true,
  }) async {
    if (attempts < 1) return false;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      final (loginUrl, execution) = await _openLoginPage(session);

      String code;
      try {
        code = recognise(await _captchaBytes(session, loginUrl)).trim();
      } catch (e) {
        if (e is LoginError) rethrow;
        _logger.warning('第 $attempt 次验证码获取/识别失败: ${e.runtimeType}');
        code = '';
      }
      if (code.isEmpty) {
        _logger.info('第 $attempt 次验证码识别不可用，换一张');
        continue;
      }

      try {
        await _submitForm(
          session,
          loginUrl,
          _loginForm(
            username: username,
            password: password,
            captcha: code,
            execution: execution,
            rememberMe: rememberMe,
          ),
        );
        _logger.info('自动验证码登录成功（第 $attempt 次）');
        return true;
      } on LoginError catch (error) {
        if (error.kind == LoginError.kindCaptchaInvalid &&
            attempt < attempts) {
          _logger.info('第 $attempt 次验证码被拒（识别结果 $code），换一张重试');
          continue;
        }
        rethrow;
      }
    }
    return false;
  }

  /// 执行 CAS 统一认证登录。
  ///
  /// [session] 为 CAS 登录用的 [HttpSession]（同一实例后续会被复用）。
  /// [rememberMe] 决定 `CASTGC` 是 7 天还是会话级。
  /// 失败抛出分类后的 [LoginError]。
  static Future<void> login(
    HttpSession session,
    String username,
    String password,
    String captcha, {
    bool rememberMe = true,
  }) async {
    if (captcha.isEmpty) {
      throw LoginError(LoginError.kindCaptchaRequired, 'CAS 登录需要验证码');
    }
    final (loginUrl, execution) = await _openLoginPage(session);
    await _submitForm(
      session,
      loginUrl,
      _loginForm(
        username: username,
        password: password,
        captcha: captcha,
        execution: execution,
        rememberMe: rememberMe,
      ),
    );
  }

  // ---------------------------------------------------------------- 静默续期

  /// 会话里是否还有 `CASTGC`（决定能否免验证码续期）。
  static bool hasCastgc(HttpSession session) {
    final castgc = session.getCookieDict(domain: casHost)['CASTGC'];
    return castgc != null && castgc.isNotEmpty;
  }

  /// 用 `CASTGC` 静默换新 jw 会话（不需要验证码）。
  ///
  /// 原理：`CASTGC` 有效时，GET `cas/oauth2.0/authorize` 会被 CAS 直接
  /// 302 回 `callbackAuthorize?ticket=ST-...`，自动发新票。
  /// 返回 `true` 表示续期成功（jw cookies 齐全）。
  static Future<bool> silentRenew(HttpSession session) async {
    if (!hasCastgc(session)) {
      _logger.info('没有 CASTGC，无法静默续期');
      return false;
    }

    // 先清除旧的 jw 域 Cookie，避免：
    // 1) 携带失效 SESSION 访问 oauthlogin 干扰跳转；
    // 2) 续期失败时把残留旧 Cookie 当作“已齐全”而误判成功。
    session.clearCookies(domain: 'jw.ruc.edu.cn', exactDomain:true);

    Future<HttpSessionResponse> fetchStep(String url) async {
      try {
        return await session.get(
          url,
          timeout: const Duration(seconds: 25),
          allowRedirects: true,
        );
      } catch (e) {
        if (_isNetworkException(e)) {
          throw LoginError(LoginError.kindNetwork, '静默续期请求失败: $e');
        }
        rethrow;
      }
    }

    void ensureHealthyResponse(HttpSessionResponse resp) {
      final lowerUrl = resp.url.toLowerCase();
      if (lowerUrl.contains('wvpn.ruc.edu.cn')) {
        throw LoginError(LoginError.kindCampusNetwork, '当前不在校园网内，无法静默续期');
      }
      if (resp.statusCode == 429) {
        throw LoginError(LoginError.kindNetwork, 'CAS 静默续期请求过于频繁 (HTTP 429)');
      }
      final text = resp.text;
      if (resp.statusCode >= 500 ||
          text.contains('维护') ||
          text.contains('暂停使用')) {
        throw LoginError(
          LoginError.kindMaintenance,
          'CAS 或教务系统暂不可用 (HTTP ${resp.statusCode})',
        );
      }
    }

    var resp = await fetchStep(oauthloginEntry);
    ensureHealthyResponse(resp);

    var cookies = _applyJwCookies(session);
    var missing = _requiredJwCookies
        .where((n) => !cookies.contains(n))
        .toList();
    if (missing.isEmpty) {
      _logger.info('CAS 静默续期成功，jw cookies: $cookies');
      return true;
    }

    // CAS 明确返回登录页（未下发 ticket），说明 CASTGC 已在服务端失效
    if (resp.url.contains('/cas/login')) {
      _logger.info('静默续期被 CAS 重定向到登录页，CASTGC 已失效');
      return false;
    }

    // 与 CasLogin.login 一致：若跳转停在 callbackAuthorize 或中途未建完会话，再走一次 oauthlogin 入口
    if (resp.url.contains('callbackAuthorize') || missing.isNotEmpty) {
      resp = await fetchStep(oauthloginEntry);
      ensureHealthyResponse(resp);
      cookies = _applyJwCookies(session);
      missing = _requiredJwCookies.where((n) => !cookies.contains(n)).toList();
      if (missing.isEmpty) {
        _logger.info('CAS 静默续期成功（补跳 oauthlogin），jw cookies: $cookies');
        return true;
      }
      if (resp.url.contains('/cas/login')) {
        _logger.info('静默续期补跳被 CAS 重定向到登录页，CASTGC 已失效');
        return false;
      }
    }

    // 兜底再补一跳 oauthlogin2
    try {
      resp = await fetchStep('$jwBase/secService/oauthlogin2');
      ensureHealthyResponse(resp);
    } on LoginError {
      rethrow;
    } catch (_) {}

    cookies = _applyJwCookies(session);
    missing = _requiredJwCookies.where((n) => !cookies.contains(n)).toList();
    if (missing.isEmpty) {
      _logger.info('CAS 静默续期成功（补跳），jw cookies: $cookies');
      return true;
    }

    _logger.info('静默续期未成功（缺少 $missing）');
    if (resp.url.contains('/cas/login')) return false;
    throw LoginError(LoginError.kindNetwork, '教务会话暂未建立，请稍后重试');
  }

  /// `CASTGC` 的过期时间戳提示（无则返回 `null`）。
  ///
  /// CAS 的 `CASTGC` 值是加密串，无法本地解析；这里只用于判断"是否存在"。
  static double? castgcExpiryHint(HttpSession session) {
    if (!hasCastgc(session)) {
      return null;
    }
    return DateTime.now().millisecondsSinceEpoch / 1000.0;
  }

  /// 验证 CAS 登录后建立的教务系统会话是否仍然有效。
  static Future<bool> verifySession(
    HttpSession session, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    return JwLogin.verifySession(session, timeout: timeout);
  }

  static bool _isNetworkException(Object e) {
    return e is SocketException ||
        e is HttpException ||
        e is HandshakeException ||
        e is TlsException ||
        e is TimeoutException ||
        e is IOException;
  }
}
