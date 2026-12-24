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
import 'unified_auth_models.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import '../storage/credentials_storage.dart';
import '../storage/settings_storage.dart';
import '../../core/service/ios_platform_service.dart';
import 'dart:io';

import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/captcha_autofill.dart';
import 'package:grademonitor/backend/auth/jw_login.dart';
import 'package:grademonitor/backend/auth/oauth.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/silent_renewal.dart';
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

  LoginError(this.kind, [String detail = '', String userMessage = ''])
    : userMessage = userMessage.isNotEmpty
          ? userMessage
          : (userMessages[kind] ?? ''),
      detail = detail.isNotEmpty
          ? detail
          : (userMessage.isNotEmpty ? userMessage : (userMessages[kind] ?? ''));

  /// 兼容别名：返回 [detail]。
  String get message => detail;

  @override
  String toString() => 'LoginError($kind): $detail';
}

/// RUC 登录多入口管理、传统 v.ruc OAuth 登录与会话恢复。
class LoginManager {
  /// 允许在会话失效时用已保存密码 + 本地验证码识别自动重登。
  ///
  /// 只覆盖 CAS（数智人大）与 v.ruc（微人大）两条入口；教务直连（jw）
  /// 的验证码识别准确率不足，始终需要人工输入。
  static const automaticRenewal = true;

  static bool canRenewCas(
    String user,
    UnifiedAuthRecord record, {
    DateTime? nowUtc,
  }) =>
      user.isNotEmpty &&
      record.account == user &&
      record.myLoginMode == modeCas &&
      !AuthPolicy.isReauthDue(record.lastActiveAuthUtc, nowUtc: nowUtc);

  static bool _withinCasCycle(String user) {
    final settings = SettingsStorage.publicSettings();
    return settings['username'] == user &&
        canRenewCas(
          user,
          UnifiedAuthRecord.fromJsonString(settings['unified_auth']),
        );
  }

  LoginManager._();

  static const String modeJw = 'jw';
  static const String modeCas = 'cas';
  static const String modeVruc = 'vruc';
  static const String defaultMode = modeJw;
  static const List<String> allModes = <String>[modeJw, modeCas, modeVruc];

  /// 固定需要验证码的登录入口。
  static const List<String> modesNeedCaptcha = <String>[modeCas];

  /// 判定“教务系统维护中”的页面特征词。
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
    return _maintenanceHints.any(
      (hint) => lowered.contains(hint.toLowerCase()),
    );
  }

  static bool _looksLikeSsoFailure(String text) {
    if (text.isEmpty) return false;
    return _ssoFailureHints.any((hint) => text.contains(hint));
  }

  /// 请求是否被重定向到校外网关。
  ///
  /// 返回命中的网关标识（域名或路径）；没命中返回空串。
  static String _offCampusGateway(HttpSessionResponse resp) {
    final urls = <String>[resp.url, resp.header('location') ?? ''];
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

    // 先判断是不是被 WebVPN / CAS 劫走了 —— 这是“不在校园网”，不是“维护”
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
    _logger.error('登录页结构异常（无 csrftoken），长度 ${resp.text.length}');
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
        _logger.error('连接教务系统失败: ${e.runtimeType}');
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

    _logger.info('Authentication successful. Redirecting to OAuth2');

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
    _logger.info(
      'OAuth2 Code obtained. Establishing Session: $callbackBase...',
    );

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
      throw LoginError(LoginError.kindMaintenance, '教务系统返回维护提示页，未能建立会话。');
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
  static Future<String> _loginByMode(
    HttpSession session,
    String username,
    String password, {
    String mode = defaultMode,
    String captcha = '',
    bool rememberMe = true,
  }) async {
    final actual = normalizeMode(mode);
    _logger.info('开始登录（方式=$actual）');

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
        _logger.error('连接认证服务器失败: ${e.runtimeType}');
        throw LoginError(LoginError.kindNetwork, 'request failed: $e');
      }
      rethrow;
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
  static Future<bool> _tryRestoreSession(
    HttpSession session,
    String user,
    bool renew,
  ) async {
    final payload = SessionStore.load();
    if (!TeachingAuth.owns(user, payload)) {
      return false;
    }

    final restored = SessionStore.loadSession(session);
    final jwCookies = session.getCookieDict(domain: 'jw.ruc.edu.cn');
    if (!restored || (jwCookies.isEmpty && !CasLogin.hasCastgc(session))) {
      return false;
    }

    if (!renew && JwLogin.tokenValid(session)) {
      // 本地 exp 通过，但必须再问一次服务端：会话可能已被提前清理
      final state = await JwLogin.probeSession(session);
      if (state == JwLogin.probeOk) {
        _logger.info('已保存的教务会话经探活确认有效，免登录恢复成功');
        return true;
      }
      if (state == JwLogin.probeExpired) {
        _logger.info('教务 token 本地未过期但服务端已失效，需要重新认证');
      } else {
        // 网络异常等无法判定：保守沿用原会话，避免网络抖动时误踢用户
        _logger.warning('会话探活无法判定（网络异常），保留原会话等待重试');
        throw LoginError(kindNetwork, '探活暂不可用');
      }
    } else {
      _logger.info('教务 token 已过期');
    }

    if (CasLogin.hasCastgc(session) &&
        _withinCasCycle(user) &&
        await CasLogin.silentRenew(session)) {
      final state = await JwLogin.probeSession(session);
      if (state == JwLogin.probeExpired) {
        _logger.info('静默续期后探活仍判定失效，需要重新登录');
        return false;
      }
      if (state == JwLogin.probeError)
        throw LoginError(kindNetwork, '教务续期验证暂不可用');
      return _withinCasCycle(user);
    }
    return false;
  }

  /// 会话失效后的自动重登。
  ///
  /// `cas` 用本地验证码识别补上验证码，因此需要节流：每次失败都会消耗学校
  /// 账号的登录次数。`jw` / `vruc` 本来就不需要验证码，直接按密码重登。
  static Future<void> _relogin(
    HttpSession session,
    String user,
    String password,
    String mode,
    Map<String, dynamic> settings,
  ) async {
    if (!automaticRenewal) {
      throw LoginError(kindCaptchaRequired, '请在设置中完成验证码登录');
    }
    // 后台轮次拿不到明文密码，统一从设置里的安全存储回填值取。
    final secret = (settings['password'] ?? '').toString();
    if (secret.isEmpty) {
      throw LoginError(kindSsoFailed, '请在设置中重新登录');
    }
    if (password.isNotEmpty && password != secret) {
      throw LoginError(kindSsoFailed, '请在设置中重新登录');
    }
    if (mode != modeCas) {
      await _loginByMode(session, user, secret, mode: mode);
      return;
    }
    if (!SilentRenewal.instance.my.allows(user, DateTime.now().toUtc())) {
      throw LoginError(kindCaptchaRequired, '自动重登过于频繁，请稍后重试');
    }
    SilentRenewal.instance.my.note(user, DateTime.now().toUtc());
    final ok = await CasLogin.loginWithSolver(
      session,
      user,
      secret,
      recognise: (bytes) => recogniseText(CaptchaSite.cas, bytes),
      attempts: suggestedAttempts(CaptchaSite.cas),
    );
    if (!ok) {
      throw LoginError(kindCaptchaRequired, '自动识别验证码失败，请手动登录');
    }
  }
}

enum AuthState {
  signedOut,
  authenticated,
  refreshing,
  offline,
  captchaRequired,
  credentialsInvalid,
  serverMaintenance,
  loginRequired,
}

/// A failed request can only renew the generation it actually used.
class SessionFlight<T> {
  int epoch = 0;
  int version = 0;
  T? current;
  Future<T>? _pending;
  void reset() {
    epoch++;
    version++;
    current = null;
    _pending = null;
  }

  void check(int expected) {
    if (epoch != expected) throw StateError('登录账号已切换，请重新查询');
  }

  Future<T> run(Future<T> Function() work, {int? rejected}) {
    final active = _pending;
    if (active != null) return active;
    if (current != null && rejected != version)
      return Future.value(current as T);
    final expected = epoch;
    current = null;
    return _pending = Future.sync(work)
        .then((value) {
          check(expected);
          current = value;
          version++;
          return value;
        })
        .whenComplete(() {
          if (epoch == expected) _pending = null;
        });
  }
}

class TeachingAuth {
  static final _flight = SessionFlight<List<StoredCookie>>();
  static final state = ValueNotifier(AuthState.signedOut);
  static String? _account;
  static DateTime? _retryAfter;
  static LoginError? _blocked;
  static bool _interactive = false;
  static int get epoch => _flight.epoch;

  static void reset() {
    _flight.reset();
    _account = null;
    _blocked = null;
    _retryAfter = null;
    _interactive = false;
    state.value = AuthState.signedOut;
  }

  static bool owns(String user, Map<String, dynamic>? data) =>
      user.isNotEmpty && data?['username'] == user;

  static bool get paused =>
      _interactive ||
      _blocked != null ||
      (_retryAfter?.isAfter(DateTime.now()) ?? false);

  static bool canQuery(String user, String password) =>
      user.isNotEmpty &&
      (password.isNotEmpty || owns(user, SessionStore.load()));

  static Future<void> _rollbackIosCommit(
    _IosSecureSnapshot snapshot,
    int expected, {
    required bool restorePassword,
  }) async {
    _flight.check(expected);
    final restored = await snapshot.restore(restorePassword: restorePassword);
    _flight.check(expected);
    if (!restored) {
      _account = null;
      _flight.current = const <StoredCookie>[];
      state.value = AuthState.signedOut;
      throw StateError('登录状态写入及回滚均失败，已退出当前账号状态，请解锁设备后重新登录');
    }
    throw StateError('登录状态写入系统安全存储失败，请保持设备解锁后重试');
  }

  @visibleForTesting
  static Future<String> Function(
    HttpSession session,
    String user,
    String password,
    String mode,
    String captcha,
    bool remember,
  )? debugLoginOverride;

  static Future<String> signIn(
    HttpSession session,
    String user,
    String password,
    String mode,
    String captcha,
    bool remember, {
    Future<void> Function()? beforeCommit,
  }) async {
    if (_interactive) throw StateError('正在登录');
    reset();
    final expected = epoch;
    _interactive = true;
    state.value = AuthState.refreshing;
    try {
      final actual = debugLoginOverride != null
          ? await debugLoginOverride!(
              session,
              user,
              password,
              mode,
              captcha,
              remember,
            )
          : await LoginManager._loginByMode(
              session,
              user,
              password,
              mode: mode,
              captcha: captcha,
              rememberMe: remember,
            );
      _flight.check(expected);
      await beforeCommit?.call();
      _flight.check(expected);
      final iosSupported = IosPlatformService.instance.isSupported;
      final snapshot = iosSupported ? _IosSecureSnapshot.capture() : null;
      var stored = false;
      final batch = iosSupported
          ? IosPlatformService.instance.captureWrites(() {
              SettingsStorage.updateSettings({
                'username': user,
                'password': password,
                'remember_me': remember,
                'login_mode': actual,
              });
              SessionStore.clearSession();
              SessionStore.memoryOnly = !remember;
              stored = _store(session, user, actual);
            })
          : null;
      if (!iosSupported) {
        SettingsStorage.updateSettings({
          'username': user,
          'password': password,
          'remember_me': remember,
          'login_mode': actual,
        });
        SessionStore.clearSession();
        SessionStore.memoryOnly = !remember;
        stored = _store(session, user, actual);
      }
      if (batch != null) {
        final committed = stored && await batch.commit();
        _flight.check(expected);
        if (!committed) {
          await _rollbackIosCommit(
            snapshot!,
            expected,
            restorePassword: true,
          );
        }
      }
      _flight.check(expected);
      _account = user;
      _flight.current = session.exportCookies();
      state.value = AuthState.authenticated;
      return actual;
    } finally {
      if (epoch == expected) {
        _interactive = false;
        if (state.value == AuthState.refreshing)
          state.value = AuthState.loginRequired;
      }
    }
  }

  static bool _store(HttpSession session, String user, String mode) {
    if (!SessionStore.saveSession(session, loginMode: mode, username: user)) {
      _logger.warning('会话仅在当前进程可用');
      return false;
    }
    return true;
  }

  static Future<List<StoredCookie>> _restore(
    String user,
    String password,
    int expected,
    bool renew,
  ) async {
    final settings = SettingsStorage.loadSettings();
    if (settings['username'] != user || user.isEmpty || _interactive) {
      throw StateError('当前登录身份已变化');
    }
    if (_blocked != null) throw _blocked!;
    if (_retryAfter?.isAfter(DateTime.now()) == true) {
      throw LoginError(kindNetwork, '等待下次认证重试');
    }
    final mode = LoginManager.normalizeMode(settings['login_mode']?.toString());
    final session = mode == 'cas'
        ? CasLogin.newSession()
        : JwLogin.newSession();
    state.value = AuthState.refreshing;
    try {
      final restored = await LoginManager._tryRestoreSession(
        session,
        user,
        renew,
      );
      _flight.check(expected);
      if (!restored) {
        await LoginManager._relogin(session, user, password, mode, settings);
        _flight.check(expected);
      }
      if (!restored ||
          renew ||
          session.getCookieDict(domain: 'cas.ruc.edu.cn').isNotEmpty) {
        if (IosPlatformService.instance.isSupported) {
          final snapshot = _IosSecureSnapshot.capture();
          var stored = false;
          final batch = IosPlatformService.instance.captureWrites(() {
            stored = _store(session, user, mode);
          });
          final committed = stored && await batch.commit();
          _flight.check(expected);
          if (!committed) {
            await _rollbackIosCommit(
              snapshot,
              expected,
              restorePassword: false,
            );
          }
        } else {
          _store(session, user, mode);
        }
      }
      _flight.check(expected);
      state.value = AuthState.authenticated;
      _logger.info('教务认证完成，渠道=$mode，恢复=$restored，续期=$renew');
      return session.exportCookies();
    } catch (e) {
      _flight.check(expected);
      final kind = e is LoginError ? e.kind : kindNetwork;
      state.value = switch (kind) {
        kindCaptchaRequired || kindCaptchaInvalid => AuthState.captchaRequired,
        kindBadCredentials || kindAccountLocked => AuthState.credentialsInvalid,
        kindMaintenance => AuthState.serverMaintenance,
        kindSsoFailed => AuthState.loginRequired,
        _ => AuthState.offline,
      };
      if (e is LoginError &&
          [
            kindCaptchaInvalid,
            kindBadCredentials,
            kindAccountLocked,
          ].contains(kind)) {
        _blocked = e;
      } else {
        _retryAfter = DateTime.now().add(const Duration(seconds: 30));
      }
      _logger.warning('教务认证未完成，分类=$kind');
      rethrow;
    } finally {
      session.close();
    }
  }

  static int get sessionVersion => _flight.version;

  /// 120 小时主动刷新入口：使用已保存凭据执行一次受节流的静默重登。
  ///
  /// - 仅在账号未变更、认证周期未变更、无交互式登录进行中时执行。
  /// - 失败时绝不清除 [SessionStore] 或修改既有设置与认证周期。
  /// - 遵守 [SilentRenewal] 频率限制。
  static Future<void> forceRelogin(
    String user, {
    String? expectedCycleId,
  }) async {
    final settings = SettingsStorage.loadSettings();
    final activeUser = (settings['username'] ?? '').toString();
    if (user.isEmpty || activeUser != user || _interactive) {
      throw StateError('当前登录身份已变化');
    }
    if (expectedCycleId != null) {
      final record = UnifiedAuthRecord.fromJsonString(settings['unified_auth']);
      if (record.account != user || record.cycleId != expectedCycleId) {
        throw StateError('当前认证周期已变化');
      }
    }
    final expectedEpoch = epoch;
    final mode = LoginManager.normalizeMode(settings['login_mode']?.toString());
    final session = mode == LoginManager.modeCas
        ? CasLogin.newSession()
        : JwLogin.newSession();
    try {
      await LoginManager._relogin(session, user, '', mode, settings);
      _flight.check(expectedEpoch);
      final latestSettings = SettingsStorage.publicSettings();
      if ((latestSettings['username'] ?? '').toString() != user ||
          _interactive) {
        throw StateError('刷新期间登录身份已变化');
      }
      if (expectedCycleId != null) {
        final latestRecord = UnifiedAuthRecord.fromJsonString(
          latestSettings['unified_auth'],
        );
        if (latestRecord.account != user ||
            latestRecord.cycleId != expectedCycleId) {
          throw StateError('刷新期间认证周期已变化');
        }
      }
      if (IosPlatformService.instance.isSupported) {
        final snapshot = _IosSecureSnapshot.capture();
        var stored = false;
        final batch = IosPlatformService.instance.captureWrites(() {
          stored = _store(session, user, mode);
        });
        final committed = stored && await batch.commit();
        _flight.check(expectedEpoch);
        final afterSettings = SettingsStorage.publicSettings();
        if ((afterSettings['username'] ?? '').toString() != user ||
            _interactive) {
          throw StateError('刷新提交期间登录身份已变化');
        }
        if (expectedCycleId != null) {
          final afterRecord = UnifiedAuthRecord.fromJsonString(
            afterSettings['unified_auth'],
          );
          if (afterRecord.account != user ||
              afterRecord.cycleId != expectedCycleId) {
            throw StateError('刷新提交期间认证周期已变化');
          }
        }
        if (!committed) {
          await _rollbackIosCommit(
            snapshot,
            expectedEpoch,
            restorePassword: false,
          );
        }
      } else {
        _store(session, user, mode);
      }
      _flight.check(expectedEpoch);
      _account = user;
      _flight.current = session.exportCookies();
      _flight.version++;
      state.value = AuthState.authenticated;
    } finally {
      session.close();
    }
  }

  /// 状态探测和业务请求共用同一轮恢复，避免旧探测触发重复续期。
  static Future<void> renewAfterProbe(String user, int version) async {
    if (_interactive ||
        (_account != null && _account != user) ||
        !LoginManager._withinCasCycle(user)) {
      throw StateError('认证周期或账号已变化');
    }
    _account = user;
    final expected = epoch;
    await _flight.run(
      () => _restore(user, '', expected, true),
      rejected: version,
    );
    _flight.check(expected);
  }

  static Future<void> restoreStatus(String user, String password) async {
    if (_interactive ||
        ![
          AuthState.signedOut,
          AuthState.offline,
          AuthState.serverMaintenance,
          if (_blocked == null) AuthState.captchaRequired,
          if (_blocked == null) AuthState.loginRequired,
        ].contains(state.value) ||
        !owns(user, SessionStore.load()))
      return;
    final expected = epoch;
    _account = user;
    try {
      await _flight.run(() => _restore(user, password, expected, false));
    } on Object {
      // 恢复失败已按类别发布给界面，保留本地会话。
    }
  }

  static Future<T> query<T>(
    String user,
    String password,
    Future<T> Function(HttpSession) fetch,
    bool Function(Object) expired,
  ) async {
    final settings = SettingsStorage.publicSettings();
    final record = UnifiedAuthRecord.fromJsonString(settings['unified_auth']);
    if (record.account == user &&
        user.isNotEmpty &&
        AuthPolicy.isReauthDue(record.lastActiveAuthUtc)) {
      throw LoginError(kindCaptchaRequired, '数智登录已到期，请重新登录');
    }
    if (_interactive ||
        (_account != null && _account != user) ||
        settings['username'] != user ||
        user.isEmpty) {
      throw StateError('登录状态已变化');
    }
    _account = user;
    final expected = epoch;
    int? rejected;
    while (true) {
      final cookies = await _flight.run(
        () => _restore(user, password, expected, rejected != null),
        rejected: rejected,
      );
      _flight.check(expected);
      final version = _flight.version;
      final session = JwLogin.newSession();
      try {
        session.importCookies(cookies);
        final result = await fetch(session);
        _flight.check(expected);
        if (version == _flight.version && _flight.current != null)
          state.value = AuthState.authenticated;
        return result;
      } catch (e) {
        _flight.check(expected);
        if (!expired(e)) {
          if (version == _flight.version &&
              e is LoginError &&
              e.kind == kindMaintenance)
            state.value = AuthState.serverMaintenance;
          if (version == _flight.version &&
              (e is SocketException || e is TimeoutException))
            state.value = AuthState.offline;
          rethrow;
        }
        if (rejected != null) {
          if (version == _flight.version && _flight.current != null) {
            _flight.current = null;
            _retryAfter = DateTime.now().add(const Duration(seconds: 30));
            state.value = AuthState.loginRequired;
          }
          rethrow;
        }
        rejected = version;
      } finally {
        session.close();
      }
    }
  }
}

/// iOS Keychain 登录提交前的状态快照与补偿恢复。
class _IosSecureSnapshot {
  const _IosSecureSnapshot({
    required this.password,
    required this.session,
    required this.settings,
    required this.memoryOnly,
  });

  final SecureReadResult password;
  final SecureReadResult session;
  final Map<String, dynamic> settings;
  final bool memoryOnly;

  static _IosSecureSnapshot capture() {
    final ios = IosPlatformService.instance;
    return _IosSecureSnapshot(
      password: ios.readSecure(IosPlatformService.keyJwPassword),
      session: ios.readSecure(IosPlatformService.keySessionCookies),
      settings: Map<String, dynamic>.from(SettingsStorage.publicSettings()),
      memoryOnly: SessionStore.memoryOnly,
    );
  }

  /// 执行补偿恢复，返回 Keychain 恢复操作是否全部成功。
  Future<bool> restore({required bool restorePassword}) async {
    final ios = IosPlatformService.instance;
    final ops = <Future<bool>>[];
    if (restorePassword) {
      if (password.state == SecureReadState.present &&
          password.value != null &&
          password.value!.isNotEmpty) {
        ops.add(
          ios.putSecure(IosPlatformService.keyJwPassword, password.value!),
        );
      } else if (password.state == SecureReadState.missing) {
        ops.add(ios.deleteSecure(IosPlatformService.keyJwPassword));
      }
    }
    if (session.state == SecureReadState.present &&
        session.value != null &&
        session.value!.isNotEmpty) {
      ops.add(
        ios.putSecure(IosPlatformService.keySessionCookies, session.value!),
      );
    } else if (session.state == SecureReadState.missing) {
      ops.add(ios.deleteSecure(IosPlatformService.keySessionCookies));
    }

    var restored = true;
    if (ops.isNotEmpty) {
      final results = await Future.wait<bool>(ops);
      restored = results.every((ok) => ok);
    }
    await ios.reloadSecure();
    CredentialsStorage.resetMemoryCache();
    SessionStore.resetMemoryCache();
    SessionStore.memoryOnly = memoryOnly;
    if (restored) {
      SettingsStorage.updateSettings({
        'username': settings['username'] ?? '',
        'remember_me': settings['remember_me'] ?? false,
        'login_mode': settings['login_mode'] ?? 'cas',
      });
    } else {
      // 补偿恢复本身失败：清空当前账号配置，避免混用旧用户名与新凭据或继续自动认证。
      SettingsStorage.updateSettings({
        'username': '',
        'remember_me': false,
        'login_mode': settings['login_mode'] ?? 'cas',
      });
    }
    return restored;
  }
}
