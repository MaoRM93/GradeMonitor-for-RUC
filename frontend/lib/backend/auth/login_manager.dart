/// RUC 统一认证（多入口分发、传统 v.ruc OAuth2、会话恢复与错误分类）。
///
/// 1:1 移植自 `backend/auth/login.py`。
///
/// 三种登录入口：
/// - `jw`   —— 教务系统直连，**后台默认**。通常不需要验证码，一步 POST 拿会话。
/// - `cas`  —— CAS 统一身份认证。强制验证码，但 `CASTGC` 可静默续期 7 天。
/// - `vruc` —— 传统 `v.ruc.edu.cn` OAuth2。官方即将废弃，优先级最低。
///
/// 三者最终都会得到同一套 `jw.ruc.edu.cn` Cookie（`SESSION` / `token` / `authcode`），
/// 因此下游成绩/排名/监控逻辑完全不需要区分登录方式。
library;

import 'dart:async';
import 'dart:io';

import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/jw_login.dart';
import 'package:grademonitor/backend/auth/oauth.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:html/parser.dart' as html_parser;

final AppLogger _logger = AppLogger('backend.auth.login');

// ---------- 登录失败分类常量（顶层导出，同时作为 LoginError 静态常量） ----------

/// 账号或密码错误（对应 Python `KIND_CREDENTIALS = "credentials"`）。
const String kindBadCredentials = 'credentials';

/// 账号或密码错误别名（与 Python `KIND_CREDENTIALS` 同值）。
const String kindCredentials = 'credentials';

/// 教务系统或认证服务正在维护 / 返回异常。
const String kindMaintenance = 'maintenance';

/// 网络层错误（DNS、连接失败、超时、TLS）。
const String kindNetwork = 'network';

/// 请求被重定向到校外网关（WebVPN / CAS），当前不在校园网内。
const String kindCampusNetwork = 'campus_network';

/// OAuth / SSO 走完但教务系统拒绝建立会话（code/ticket 无效或过期）。
const String kindSsoFailed = 'sso_failed';

/// 本次登录需要验证码。
const String kindCaptchaRequired = 'captcha_required';

/// 验证码不正确或已失效。
const String kindCaptchaInvalid = 'captcha_invalid';

/// 账号被临时锁定。
const String kindAccountLocked = 'account_locked';

/// 未知登录错误。
const String kindUnknown = 'unknown';

/// 带分类的登录失败异常。
class LoginError implements Exception {
  static const String kindBadCredentials = 'credentials';
  static const String kindCredentials = 'credentials';
  static const String kindMaintenance = 'maintenance';
  static const String kindNetwork = 'network';
  static const String kindCampusNetwork = 'campus_network';
  static const String kindSsoFailed = 'sso_failed';
  static const String kindCaptchaRequired = 'captcha_required';
  static const String kindCaptchaInvalid = 'captcha_invalid';
  static const String kindAccountLocked = 'account_locked';
  static const String kindUnknown = 'unknown';

  /// 各类失败给用户看的文案（唯一来源；与 Python `USER_MESSAGES` 保持一致）。
  static const Map<String, String> userMessages = <String, String>{
    kindCredentials: '您输入的账号或密码错误，请检查后重试',
    kindMaintenance: '教务系统正在维护中，请稍候',
    kindNetwork: '无法连接到服务器，请检查您的网络连接',
    kindCampusNetwork: '当前不在校园网内，请连接校园网后重试',
    kindSsoFailed: '登录凭证已失效，请重新登录',
    kindCaptchaRequired: '本次登录需要验证码，请填写验证码后重试',
    kindCaptchaInvalid: '验证码不正确，请重新输入',
    kindAccountLocked: '账号已被临时锁定，请稍后再试',
    kindUnknown: '登录失败，请稍后重试',
  };

  /// 失败分类常量。
  final String kind;

  /// 可直接展示给用户的中文文案。
  final String userMessage;

  /// 技术细节（供日志与排查用）。
  final String detail;

  LoginError(
    this.kind, [
    String detail = '',
    String userMessage = '',
  ])  : userMessage = userMessage.isNotEmpty
            ? userMessage
            : (userMessages[kind] ?? ''),
        detail = detail.isNotEmpty
            ? detail
            : (userMessage.isNotEmpty
                ? userMessage
                : (userMessages[kind] ?? ''));

  /// 兼容别名：返回 [detail]。
  String get message => detail;

  @override
  String toString() => 'LoginError($kind): $detail';
}

/// RUC 登录多入口管理、传统 v.ruc OAuth 登录与会话恢复。
class LoginManager {
  LoginManager._();

  static const String modeJw = 'jw';
  static const String modeCas = 'cas';
  static const String modeVruc = 'vruc';
  static const String defaultMode = modeJw;
  static const List<String> allModes = <String>[modeJw, modeCas, modeVruc];

  /// 固定需要验证码的登录入口。
  static const List<String> modesNeedCaptcha = <String>[modeCas];

  /// 判定「教务系统维护中」的页面特征词。
  static const List<String> _maintenanceHints = <String>[
    '维护',
    '暂停使用',
    'maintain',
    'upgrading',
  ];

  /// 校外访问时会出现的网关特征 —— 命中说明请求被转走了，不是维护。
  static const List<String> _offCampusHosts = <String>[
    'wvpn.ruc.edu.cn',
    'cas.ruc.edu.cn',
    '/account/login',
  ];

  /// 教务系统拒绝建立会话时的页面特征。
  static const List<String> _ssoFailureHints = <String>[
    '单点登录获取用户信息失败',
    '获取用户信息失败',
  ];

  /// 建立会话成功必须同时具备的 Cookie。
  static const List<String> _requiredJwCookies = <String>[
    'SESSION',
    'token',
    'authcode',
  ];

  // ---------------------------------------------------------------- 模式工具

  /// 该登录入口是否**固定**需要验证码。
  ///
  /// 注意：教务系统直连在触发风控时也可能要验证码，那种情况由
  /// [loginByMode] 抛出 [LoginError.kindCaptchaRequired] 让前端动态补输入框。
  static bool modeNeedsCaptcha(String mode) {
    return modesNeedCaptcha.contains(mode);
  }

  /// 规范化登录方式字符串，非法值回落到默认入口（`jw`）。
  static String normalizeMode(String? mode) {
    final value = (mode ?? '').trim().toLowerCase();
    if (allModes.contains(value)) {
      return value;
    }
    return defaultMode;
  }

  /// 返回可用的登录入口元数据列表（顺序即界面优先级：CAS 推荐 → 教务直连 → 传统登录）。
  static List<Map<String, dynamic>> loginModes() {
    return <Map<String, dynamic>>[
      <String, dynamic>{
        'id': modeCas,
        'name': 'CAS 统一身份验证',
        'description': '',
        'needs_captcha': true,
        'recommended': true,
      },
      <String, dynamic>{
        'id': modeJw,
        'name': '教务系统',
        'description': '',
        'needs_captcha': false,
        'recommended': false,
      },
      <String, dynamic>{
        'id': modeVruc,
        'name': '传统登录',
        'description': '',
        'needs_captcha': false,
        'recommended': false,
      },
    ];
  }

  // ---------------------------------------------------------------- 页面特征判定

  static bool _looksLikeMaintenance(String text) {
    if (text.isEmpty) return false;
    final lowered = text.toLowerCase();
    return _maintenanceHints.any((hint) => lowered.contains(hint.toLowerCase()));
  }

  static bool _looksLikeSsoFailure(String text) {
    if (text.isEmpty) return false;
    return _ssoFailureHints.any((hint) => text.contains(hint));
  }

  /// 请求是否被重定向到校外网关。
  ///
  /// 返回命中的网关标识（域名或路径）；没命中返回空串。
  static String _offCampusGateway(HttpSessionResponse resp) {
    final urls = <String>[
      resp.url,
      resp.header('location') ?? '',
    ];
    for (final url in urls) {
      final lowered = url.toLowerCase();
      for (final host in _offCampusHosts) {
        if (lowered.contains(host)) {
          return host;
        }
      }
    }
    return '';
  }

  static bool _isNetworkException(Object e) {
    return e is SocketException ||
        e is HttpException ||
        e is HandshakeException ||
        e is TlsException ||
        e is TimeoutException ||
        e is IOException;
  }

  // ---------------------------------------------------------------- 传统 v.ruc 登录

  /// 从传统认证页面提取 CSRF Token。
  ///
  /// 被转到校外网关时抛 [LoginError.kindCampusNetwork]；
  /// 页面确实异常或维护时抛 [LoginError.kindMaintenance]。
  static Future<String> getCsrfToken(HttpSession session) async {
    final resp = await session.get(OAuthHelper.authLoginUrl);

    // 先判断是不是被 WebVPN / CAS 劫走了 —— 这是「不在校园网」，不是「维护」
    final gateway = _offCampusGateway(resp);
    if (gateway.isNotEmpty) {
      _logger.warning('登录页被重定向到 $gateway，当前不在校园网内');
      throw LoginError(
        LoginError.kindCampusNetwork,
        'auth login page redirected to $gateway (off campus)',
      );
    }

    final doc = html_parser.parse(resp.text);
    final tokenInput = doc.querySelector('input#csrftoken');
    final tokenValue = tokenInput?.attributes['value'];
    if (tokenValue != null && tokenValue.isNotEmpty) {
      return tokenValue;
    }

    // 页面里没有 csrftoken、也没有被重定向：才可能是真的维护或页面改版
    if (_looksLikeMaintenance(resp.text)) {
      throw LoginError(
        LoginError.kindMaintenance,
        'authentication page shows maintenance notice.',
      );
    }
    _logger.error(
      '登录页结构异常（无 csrftoken），长度 ${resp.text.length}，最终 URL ${resp.url}',
    );
    throw LoginError(
      LoginError.kindMaintenance,
      'csrftoken not found in the authentication page.',
    );
  }

  /// 传统 v.ruc 完整认证闭环（校园网内，无需验证码）。
  static Future<HttpSessionResponse> loginAndBindJw(
    HttpSession session,
    String username,
    String password,
  ) async {
    try {
      return await _loginAndBindJw(session, username, password);
    } on LoginError {
      rethrow;
    } catch (e) {
      if (_isNetworkException(e)) {
        _logger.error('连接教务系统失败: $e');
        throw LoginError(LoginError.kindNetwork, 'request failed: $e');
      }
      rethrow;
    }
  }

  static Future<HttpSessionResponse> _loginAndBindJw(
    HttpSession session,
    String username,
    String password,
  ) async {
    final csrf = await getCsrfToken(session);
    final csrfPreview = csrf.length > 10 ? csrf.substring(0, 10) : csrf;
    _logger.info('CSRF Token: $csrfPreview...');

    // 验证码字段置空（服务端可能忽略）
    final data = <String, dynamic>{
      'username': 'ruc:$username',
      'password': password,
      'code': '',
      'remember_me': 'false',
      'redirect_uri': OAuthHelper.authorizeUrl,
      'token': csrf,
      'captcha_id': '',
      'twofactor_password': '',
      'twofactor_recovery': '',
    };

    final resp = await session.post(
      OAuthHelper.loginUrl,
      jsonBody: data,
      allowRedirects: false,
    );

    if (resp.statusCode != 302) {
      _logger.error('Unexpected status code: ${resp.statusCode}');
      final bodyPreview =
          resp.text.length > 500 ? resp.text.substring(0, 500) : resp.text;
      _logger.error('Server response body: $bodyPreview');

      // 登录 POST 也可能被网关拦下（会话过期后 proxy 模式会跳登录页）
      final gateway = _offCampusGateway(resp);
      if (gateway.isNotEmpty) {
        throw LoginError(
          LoginError.kindCampusNetwork,
          'login POST redirected to $gateway (off campus)',
        );
      }

      // 5xx 或页面里出现维护字样 → 服务端异常/维护
      if (resp.statusCode >= 500 || _looksLikeMaintenance(resp.text)) {
        throw LoginError(
          LoginError.kindMaintenance,
          'login service unavailable (HTTP ${resp.statusCode})',
        );
      }

      // 其余 4xx 视为凭据被拒（RUC 返回 400 verification failed）
      String errorMsg = 'Please check the logs for response body.';
      try {
        final doc = html_parser.parse(resp.text);
        final errEl = doc.querySelector('.error-msg');
        final parsed = errEl?.text.trim();
        if (parsed != null && parsed.isNotEmpty) {
          errorMsg = parsed;
        }
      } catch (_) {}
      throw LoginError(
        LoginError.kindBadCredentials,
        'Login authentication failed (HTTP ${resp.statusCode}). '
        'Reason: $errorMsg',
      );
    }

    var oauthAuthorizeUrl = resp.header('location') ?? '';
    if (oauthAuthorizeUrl.startsWith('/')) {
      oauthAuthorizeUrl = 'https://v.ruc.edu.cn$oauthAuthorizeUrl';
    }
    if (oauthAuthorizeUrl.isEmpty) {
      throw LoginError(
        LoginError.kindMaintenance,
        'OAuth2 authorization URL missing in redirect Location header',
      );
    }

    _logger.info(
      'Authentication successful. Redirecting to OAuth2: $oauthAuthorizeUrl',
    );

    final respOauth = await session.get(
      oauthAuthorizeUrl,
      allowRedirects: false,
    );
    if (respOauth.statusCode != 302) {
      // 凭据已经通过，这一步失败属于教务系统侧异常
      throw LoginError(
        LoginError.kindMaintenance,
        'OAuth2 authorization failed (HTTP ${respOauth.statusCode})',
      );
    }

    var jwCallbackUrl = respOauth.header('location') ?? '';
    if (jwCallbackUrl.startsWith('/')) {
      jwCallbackUrl = 'https://jw.ruc.edu.cn$jwCallbackUrl';
    }
    if (jwCallbackUrl.isEmpty) {
      throw LoginError(
        LoginError.kindMaintenance,
        'JW callback URL missing in OAuth2 redirect Location header',
      );
    }

    final callbackBase = jwCallbackUrl.split('?').first;
    _logger.info('OAuth2 Code obtained. Establishing Session: $callbackBase...');

    final finalResp = await session.get(jwCallbackUrl, allowRedirects: true);

    final jwCookies = session.getCookieDict(domain: 'jw.ruc.edu.cn');

    // 必须三个 cookie 齐全才算成功：code 无效时 jw 只种 SESSION
    final missing = _requiredJwCookies
        .where((name) => !jwCookies.containsKey(name))
        .toList();
    if (missing.isEmpty) {
      _logger.info(
        'Session successfully established for jw.ruc.edu.cn '
        '(cookies: ${jwCookies.keys.toList()})',
      );
      return finalResp;
    }

    _logger.error(
      '教务系统未建立完整会话，缺少 cookie: $missing '
      '(已有: ${jwCookies.keys.toList()})',
    );

    // 回调页明确报 SSO 失败 → code 无效/过期
    if (_looksLikeSsoFailure(finalResp.text)) {
      throw LoginError(
        LoginError.kindSsoFailed,
        "jw callback page reported '单点登录获取用户信息失败' "
        '(missing cookies: $missing)',
      );
    }

    // 凭据已通过但教务系统没发完整会话 —— 典型就是维护窗口
    if (_looksLikeMaintenance(finalResp.text)) {
      _logger.warning('教务系统返回维护提示页，本次登录无法建立会话');
      throw LoginError(
        LoginError.kindMaintenance,
        '教务系统返回维护提示页，未能建立会话。',
      );
    }

    throw LoginError(
      LoginError.kindMaintenance,
      'Process completed, but no valid Cookie found for jw.ruc.edu.cn. '
      '(missing: $missing)',
    );
  }

  // ---------------------------------------------------------------- 多入口分发与会话管理

  /// 按登录入口分发认证，并把结果会话持久化。
  ///
  /// 返回实际使用的登录方式（`"jw"` / `"cas"` / `"vruc"`）。
  /// 失败抛出分类后的 [LoginError]。
  static Future<String> loginByMode(
    HttpSession session,
    String username,
    String password, {
    String mode = defaultMode,
    String captcha = '',
    bool rememberMe = true,
  }) async {
    final actual = normalizeMode(mode);
    _logger.info('开始登录（方式=$actual, 用户=$username）');

    try {
      if (actual == modeJw) {
        await JwLogin.login(session, username, password, captcha: captcha);
      } else if (actual == modeCas) {
        await CasLogin.login(
          session,
          username,
          password,
          captcha,
          rememberMe: rememberMe,
        );
      } else {
        await loginAndBindJw(session, username, password);
      }
    } on LoginError {
      rethrow;
    } catch (e) {
      if (_isNetworkException(e)) {
        _logger.error('连接认证服务器失败: $e');
        throw LoginError(LoginError.kindNetwork, 'request failed: $e');
      }
      rethrow;
    }

    // 落盘会话，供监控循环与下次启动免登录复用
    try {
      SessionStore.saveSession(
        session,
        loginMode: actual,
        username: username,
      );
    } catch (e) {
      _logger.warning('会话持久化失败（不影响本次登录）: $e');
    }

    return actual;
  }

  /// 尝试用已保存的 Cookie 恢复会话（免登录）。
  ///
  /// 流程：
  /// 1. 读落盘 Cookie 灌进 [session]
  /// 2. jw token 本地未过期 → 向服务端探活确认
  /// 3. 服务端判定失效（如 401.1006 sid 不匹配）→ 用 CASTGC 静默续期
  /// 4. 都不行 → 返回 `false`，由调用方重新登录
  static Future<bool> tryRestoreSession(HttpSession session) async {
    final payload = SessionStore.load();
    if (payload == null) {
      return false;
    }

    final restored = SessionStore.loadSession(session);
    final jwCookies = session.getCookieDict(domain: 'jw.ruc.edu.cn');
    if (!restored || jwCookies.isEmpty) {
      return false;
    }

    if (JwLogin.tokenValid(session)) {
      // 本地 exp 通过，但必须再问一次服务端：会话可能已被提前清理
      final state = await JwLogin.probeSession(session);
      if (state == JwLogin.probeOk) {
        _logger.info('已保存的教务会话经探活确认有效，免登录恢复成功');
        return true;
      }
      if (state == JwLogin.probeExpired) {
        _logger.info('教务 token 本地未过期但服务端已失效，改用 CASTGC 静默续期');
      } else {
        // 网络异常等无法判定：保守沿用原会话，避免网络抖动时误踢用户
        _logger.warning('会话探活无法判定（网络异常），暂时沿用已保存会话');
        return true;
      }
    } else {
      _logger.info('教务 token 已过期，尝试用 CASTGC 静默续期');
    }

    if (await CasLogin.silentRenew(session)) {
      final state = await JwLogin.probeSession(session);
      if (state == JwLogin.probeExpired) {
        _logger.info('静默续期后探活仍判定失效，需要重新登录');
        return false;
      }
      try {
        SessionStore.saveSession(
          session,
          loginMode: (payload['login_mode'] ?? '').toString(),
          username: (payload['username'] ?? '').toString(),
        );
      } catch (_) {}
      return true;
    }

    _logger.info('静默续期失败，需要重新登录');
    return false;
  }

  /// 确保 [session] 处于已认证可用状态：
  /// 优先尝试恢复已保存会话（含探活与 CASTGC 静默续期），失败则使用凭据重新登录。
  static Future<bool> ensureSession(
    HttpSession session, {
    required String username,
    required String password,
    String mode = defaultMode,
  }) async {
    if (await tryRestoreSession(session)) {
      return true;
    }
    await loginByMode(session, username, password, mode: mode);
    return true;
  }

  /// 为后台任务（成绩/排名/监控）创建一个已认证的 [HttpSession]。
  ///
  /// 优先复用落盘会话；失效时用给定凭据重新登录。
  static Future<HttpSession> createAuthenticatedSession(
    String username,
    String password, {
    String mode = defaultMode,
    bool preferSaved = true,
  }) async {
    final actual = normalizeMode(mode);
    final session =
        actual == modeCas ? CasLogin.newSession() : JwLogin.newSession();

    if (preferSaved) {
      final payload = SessionStore.load() ?? <String, dynamic>{};
      final savedMode = (payload['login_mode'] ?? '').toString();
      if (savedMode.isNotEmpty && await tryRestoreSession(session)) {
        return session;
      }
    }

    try {
      await loginByMode(session, username, password, mode: actual);
    } catch (_) {
      try {
        session.close();
      } catch (_) {}
      rethrow;
    }

    // 登录后立即探活：尽早暴露风控/多端顶号异常
    final state = await JwLogin.probeSession(session);
    if (state == JwLogin.probeExpired) {
      _logger.warning('刚登录的会话探活即判定失效，本次查询可能失败');
    }
    return session;
  }

  /// 读取上次成功登录使用的方式（用于后台任务复用）。
  static String savedLoginMode() {
    final payload = SessionStore.load() ?? <String, dynamic>{};
    return normalizeMode((payload['login_mode'] ?? '').toString());
  }

  /// 后台任务（成绩/排名/监控）应使用的登录入口。
  ///
  /// 后台无人值守，不能选固定需要验证码的入口（如 CAS）：
  /// - 上次登录方式不需要验证码 → 沿用它
  /// - 上次是 CAS 等需要验证码的入口 → 回落到默认入口（`jw`）
  static String backgroundLoginMode() {
    final saved = savedLoginMode();
    if (saved.isNotEmpty && !modeNeedsCaptcha(saved)) {
      return saved;
    }
    return defaultMode;
  }

  /// 丢弃落盘会话，用凭据强制重新登录（后台 401 自愈用）。
  static Future<HttpSession> forceRelogin(
    String username,
    String password, {
    String preferredMode = '',
  }) async {
    try {
      SessionStore.clear();
    } catch (e) {
      _logger.warning('清除落盘会话失败（继续重登）: $e');
    }

    var mode = normalizeMode(
      preferredMode.isNotEmpty ? preferredMode : backgroundLoginMode(),
    );
    if (modeNeedsCaptcha(mode)) {
      _logger.info('后台重登：入口 $mode 需要验证码，回落默认入口 $defaultMode');
      mode = defaultMode;
    }

    final session =
        mode == modeCas ? CasLogin.newSession() : JwLogin.newSession();
    try {
      await loginByMode(session, username, password, mode: mode);
    } catch (_) {
      try {
        session.close();
      } catch (_) {}
      rethrow;
    }
    return session;
  }
}
