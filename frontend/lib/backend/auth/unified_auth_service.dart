/// 统一认证协调器。
///
/// 职责：
/// - 对外只暴露一个登录入口（学号 + 一套或两套密码 + 两套独立验证码）。
/// - 数智人大（CAS）与微人大（v.ruc）使用**完全独立**的 [HttpSession]、验证码上下文与凭据存储。
/// - 两平台均通过才提交登录状态。
/// - 以双平台主动登录成功时间为基准维护 144 小时（6 天）重新认证周期。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/backend/auth/career_oauth_service.dart';
import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/jw_login.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/v_login.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.auth.unified');

/// 统一认证协调器（进程内单例）。
class UnifiedAuthService {
  UnifiedAuthService({CareerOAuthService? career})
    : career = career ?? CareerOAuthService();

  /// 全局实例。
  static final UnifiedAuthService instance = UnifiedAuthService();

  /// `settings.json` 中保存统一认证生命周期记录的键（非敏感，仅时间戳与布尔值）。
  static const String recordKey = 'unified_auth';

  /// 微人大独立密码在安全存储中的名字；密码一致时不写入。
  static const String vPasswordSecret = 'v-password';

  /// 职业规划平台授权服务。
  final CareerOAuthService career;

  HttpSession? _mySession;
  VAuthContext? _vContext;
  Future<UnifiedLoginResult>? _loginFlight;
  bool _myVerifying = false;
  bool _vVerifying = false;

  /// 数智人大验证码会话是否已就绪。
  bool get hasMyCaptcha => _mySession != null;

  /// 微人大验证码会话是否已就绪。
  bool get hasVCaptcha => _vContext != null;

  // ---------------------------------------------------------------- 记录读写

  /// 读取持久化的生命周期记录。
  UnifiedAuthRecord loadRecord() {
    final raw = SettingsStorage.loadSettings()[recordKey];
    return UnifiedAuthRecord.fromJsonString(raw);
  }

  /// 是否已到 6 天统一重新认证周期。
  ///
  /// 只读持久化记录，不触发任何网络请求；后台任务在每轮开始前调用本方法，
  /// 到期即暂停，绝不因后台成功而续期（续期只能来自用户主动认证）。
  /// 单个平台会话失效只影响对应服务，不提前结束认证周期。
  static bool reauthRequired({DateTime? nowUtc}) {
    try {
      final settings = SettingsStorage.publicSettings();
      final raw = settings[recordKey];
      final record = UnifiedAuthRecord.fromJsonString(raw);
      final active = (settings['username'] ?? '').toString();
      if (active.isNotEmpty && active != record.account) return true;
      if (record.account.isEmpty) return false;
      return AuthPolicy.isReauthDue(record.lastActiveAuthUtc, nowUtc: nowUtc);
    } catch (_) {
      return false;
    }
  }

  /// 写入生命周期记录（可重复执行，不产生副作用）。
  void saveRecord(UnifiedAuthRecord record) {
    SettingsStorage.updateSettings(<String, dynamic>{
      recordKey: jsonEncode(record.toJson()),
    });
  }

  // ------------------------------------------------------------ 验证码获取

  /// 获取指定平台的独立验证码。
  ///
  /// 刷新其中一个平台不会影响另一个平台的会话或验证码。
  Future<AuthCaptchaResult> fetchCaptcha(AuthPlatform platform) async {
    if (platform == AuthPlatform.my) return _fetchMyCaptcha();
    return _fetchVCaptcha();
  }

  Future<AuthCaptchaResult> _fetchMyCaptcha() async {
    _mySession?.close();
    _mySession = null;
    final session = CasLogin.newSession();
    try {
      final result = await CasLogin.fetchCaptcha(session);
      _mySession = session;
      final image = base64Encode(result.$1);
      return AuthCaptchaResult(
        platform: AuthPlatform.my,
        captchaId: 'my-${DateTime.now().microsecondsSinceEpoch}',
        imageDataUrl: 'data:image/jpeg;base64,$image',
        required: true,
      );
    } on LoginError catch (error) {
      session.close();
      throw UnifiedAuthError(
        _mapLoginErrorKind(error.kind),
        platform: AuthPlatform.my,
        detail: error.message,
      );
    } on SocketException {
      session.close();
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.network,
        platform: AuthPlatform.my,
      );
    } catch (error) {
      session.close();
      _logger.warning('数智验证码获取失败: $error');
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.serverUnavailable,
        platform: AuthPlatform.my,
      );
    }
  }

  Future<AuthCaptchaResult> _fetchVCaptcha() async {
    final session = _vContext?.session ?? VLogin.newSession();
    try {
      VAuthContext context;
      if (_vContext != null) {
        context = await VLogin.fetchCaptcha(
          session,
          authorizeUri: _vContext!.authorizeUri,
          csrfToken: _vContext!.csrfToken,
        );
      } else {
        context = await VLogin.prepare(session);
      }
      _vContext = context;
      return context.toCaptchaResult();
    } on UnifiedAuthError {
      session.close();
      _vContext = null;
      rethrow;
    } catch (error) {
      session.close();
      _vContext = null;
      _logger.warning('微验证码获取失败: $error');
      throw const UnifiedAuthError(
        UnifiedAuthErrorKind.serverUnavailable,
        platform: AuthPlatform.v,
      );
    }
  }

  // ------------------------------------------------------------------ 登录

  /// 统一登录：并行执行两套独立认证，返回逐平台结果。
  ///
  /// [password] 在 [passwordsShared] 为 true 时同时用于两个平台；
  /// 为 false 时使用 [vPassword]，且绝不回退到另一套密码重试，
  /// 以免触发学校账号锁定。
  Future<UnifiedLoginResult> login({
    required String account,
    required String password,
    String? vPassword,
    bool passwordsShared = true,
    String myCaptcha = '',
    String vCaptcha = '',
    bool remember = true,
  }) {
    final running = _loginFlight;
    if (running != null) throw StateError('正在登录');
    final flight = _runLogin(
      account: account,
      password: password,
      vPassword: vPassword,
      passwordsShared: passwordsShared,
      myCaptcha: myCaptcha,
      vCaptcha: vCaptcha,
      remember: true,
    );
    _loginFlight = flight;
    return flight.whenComplete(() {
      if (identical(_loginFlight, flight)) _loginFlight = null;
    });
  }

  Future<UnifiedLoginResult> _runLogin({
    required String account,
    required String password,
    String? vPassword,
    required bool passwordsShared,
    required String myCaptcha,
    required String vCaptcha,
    required bool remember,
  }) async {
    final trimmed = account.trim();
    if (trimmed.isEmpty) {
      return UnifiedLoginResult(
        my: PlatformLoginResult.failed(
          AuthPlatform.my,
          const UnifiedAuthError(
            UnifiedAuthErrorKind.unknown,
            platform: AuthPlatform.my,
            message: '请输入学号',
          ),
        ),
        v: PlatformLoginResult.failed(
          AuthPlatform.v,
          const UnifiedAuthError(
            UnifiedAuthErrorKind.unknown,
            platform: AuthPlatform.v,
            message: '请输入学号',
          ),
        ),
        snapshot: snapshot(),
      );
    }
    _myVerifying = true;
    _vVerifying = true;
    VLoginOutcome? pending;
    try {
      final vFuture = _loginV(
        account: trimmed,
        password: passwordsShared ? password : (vPassword ?? ''),
        captcha: vCaptcha,
        stage: (value) => pending = value,
      );
      final my = await _loginMy(
        account: trimmed,
        password: password,
        captcha: myCaptcha,
        remember: true,
        beforeCommit: () async {
          if (!(await vFuture).ok) throw StateError('微未通过');
          final outcome = pending!;
          // 写入开始后若系统存储中断，下次启动必须重新完成认证。
          saveRecord(
            UnifiedAuthRecord(
              account: trimmed,
              passwordsShared: passwordsShared,
            ),
          );
          await career.clearAll();
          await career.saveVSession(account: trimmed, cookies: outcome.cookies);
          final token = outcome.careerToken;
          if (token != null && token.isNotEmpty) {
            try {
              await career.saveAuthorization(account: trimmed, token: token);
            } catch (_) {
              await career.clearAuthorization();
            }
          }
          final warning = await _persistCredentials(
            account: trimmed,
            password: password,
            vPassword: vPassword,
            passwordsShared: passwordsShared,
            remember: true,
          );
          if (warning != null) throw StateError(warning);
        },
      );
      final v = await vFuture;
      _myVerifying = _vVerifying = false;
      if (my.ok && v.ok) {
        saveRecord(
          UnifiedAuthRecord(
            account: trimmed,
            passwordsShared: passwordsShared,
            lastActiveAuthUtc: DateTime.now().toUtc(),
            mySessionSaved: true,
            vSessionSaved: true,
            careerAuthorized: career.hasToken,
            migratedLegacy: true,
          ),
        );
      }
      return UnifiedLoginResult(my: my, v: v, snapshot: snapshot());
    } finally {
      _myVerifying = false;
      _vVerifying = false;
    }
  }

  Future<PlatformLoginResult> _loginMy({
    required String account,
    required String password,
    required String captcha,
    required bool remember,
    required Future<void> Function() beforeCommit,
  }) async {
    if (password.isEmpty) {
      return PlatformLoginResult.failed(
        AuthPlatform.my,
        const UnifiedAuthError(
          UnifiedAuthErrorKind.myPassword,
          platform: AuthPlatform.my,
          message: '请输入数智密码',
        ),
      );
    }
    final session = _mySession ?? CasLogin.newSession();
    _mySession = null;
    try {
      await TeachingAuth.signIn(
        session,
        account,
        password,
        LoginManager.modeCas,
        captcha,
        remember,
        beforeCommit: beforeCommit,
      );
      return PlatformLoginResult.ok(AuthPlatform.my);
    } on StateError catch (error) {
      return PlatformLoginResult.failed(
        AuthPlatform.my,
        UnifiedAuthError(
          UnifiedAuthErrorKind.unknown,
          platform: AuthPlatform.my,
          message: error.message,
        ),
      );
    } on LoginError catch (error) {
      return PlatformLoginResult.failed(
        AuthPlatform.my,
        UnifiedAuthError(
          _mapLoginErrorKind(error.kind),
          platform: AuthPlatform.my,
          detail: error.message,
        ),
        state: _stateForLoginError(error.kind),
      );
    } catch (error) {
      _logger.warning('数智登录异常: $error');
      return PlatformLoginResult.failed(
        AuthPlatform.my,
        const UnifiedAuthError(
          UnifiedAuthErrorKind.unknown,
          platform: AuthPlatform.my,
        ),
      );
    } finally {
      session.close();
    }
  }

  Future<PlatformLoginResult> _loginV({
    required void Function(VLoginOutcome) stage,
    required String account,
    required String password,
    required String captcha,
  }) async {
    if (password.isEmpty) {
      return PlatformLoginResult.failed(
        AuthPlatform.v,
        const UnifiedAuthError(
          UnifiedAuthErrorKind.vPassword,
          platform: AuthPlatform.v,
          message: '请输入微密码',
        ),
      );
    }
    var context = _vContext;
    try {
      if (context == null) {
        final session = VLogin.newSession();
        context = await VLogin.prepare(session);
        _vContext = context;
      }
      final outcome = await VLogin.authenticate(
        context,
        account: account,
        password: password,
        captcha: captcha,
      );
      _vContext = null;
      if (outcome.cookies.isEmpty) throw StateError('缺少微会话');
      stage(outcome);
      context.session.close();
      return PlatformLoginResult.ok(AuthPlatform.v);
    } on UnifiedAuthError catch (error) {
      // 验证码/密码类失败后必须重新取验证码，避免复用已失效上下文。
      if (error.kind.needsFreshCaptcha || error.kind.isCredentialFailure) {
        _vContext?.session.close();
        _vContext = null;
      }
      return PlatformLoginResult.failed(
        AuthPlatform.v,
        error,
        state: _stateForUnifiedError(error.kind),
      );
    } catch (error) {
      _logger.warning('微登录异常: $error');
      _vContext?.session.close();
      _vContext = null;
      return PlatformLoginResult.failed(
        AuthPlatform.v,
        const UnifiedAuthError(
          UnifiedAuthErrorKind.unknown,
          platform: AuthPlatform.v,
        ),
      );
    }
  }

  // -------------------------------------------------------------- 凭据持久化

  Future<String?> _persistCredentials({
    required String account,
    required String password,
    String? vPassword,
    required bool passwordsShared,
    required bool remember,
  }) async {
    if (!CredentialsStorage.secureStorageSupported) {
      return '本机没有可用的系统安全存储，登录凭据未保存（本次登录仍有效）';
    }
    if (!remember) {
      await CredentialsStorage.clearPasswordAsync();
      CredentialsStorage.clearSecret(vPasswordSecret);
      return null;
    }
    final saved = CredentialsStorage.savePassword(password);
    if (!saved) {
      return '系统安全存储不可用，请开启后重试';
    }
    if (passwordsShared) {
      // 共用密码时不重复持久化，并清除不再使用的独立密码。
      CredentialsStorage.clearSecret(vPasswordSecret);
    } else if ((vPassword ?? '').isNotEmpty) {
      final ok = CredentialsStorage.saveSecret(vPasswordSecret, vPassword!);
      if (!ok) return '微密码未能写入系统安全存储';
    }

    return null;
  }

  // ---------------------------------------------------------------- 状态快照

  /// 当前统一认证状态（不发起网络请求）。
  UnifiedAuthSnapshot snapshot({DateTime? nowUtc}) {
    final record = loadRecord();
    final now = (nowUtc ?? DateTime.now()).toUtc();
    final due = AuthPolicy.isReauthDue(record.lastActiveAuthUtc, nowUtc: now);
    final myState = _myVerifying
        ? PlatformAuthState.verifying
        : record.lastActiveAuthUtc == null
        ? PlatformAuthState.signedOut
        : due
        ? PlatformAuthState.reauthRequired
        : record.mySessionSaved
        ? PlatformAuthState.authenticated
        : PlatformAuthState.sessionExpired;
    final vState = _vVerifying
        ? PlatformAuthState.verifying
        : record.vSessionSaved
        ? PlatformAuthState.authenticated
        : record.lastActiveAuthUtc == null
        ? PlatformAuthState.signedOut
        : PlatformAuthState.sessionExpired;
    return UnifiedAuthSnapshot(
      account: record.account,
      my: PlatformAuthSnapshot(
        platform: AuthPlatform.my,
        state: myState,
        lastActiveAuthUtc: record.lastActiveAuthUtc,
        nextReauthUtc: record.nextReauthUtc,
        sessionSaved: record.mySessionSaved,
      ),
      v: PlatformAuthSnapshot(
        platform: AuthPlatform.v,
        state: vState,
        sessionSaved: record.vSessionSaved,
      ),
      passwordsShared: record.passwordsShared,
      credentialSaved: CredentialsStorage.hasPassword(),
      secureStorageAvailable: CredentialsStorage.secureStorageSupported,
      careerAuthorized: record.careerAuthorized,
      careerState: career.state,
    );
  }

  /// 校验并刷新真实会话状态（用于启动、恢复前台、后台任务前）。
  ///
  /// 网络不可用时**不会**把账号判定为失效。
  Future<UnifiedAuthSnapshot> refresh({bool probe = true}) async {
    if (!probe) return snapshot();
    final record = loadRecord();
    if (record.account.isEmpty || reauthRequired() || _loginFlight != null)
      return snapshot();
    await career.load();
    final states = await Future.wait([_probeMy(), _probeV()]);
    final current = loadRecord();
    if (current.account != record.account ||
        current.cycleId != record.cycleId ||
        _loginFlight != null ||
        reauthRequired()) {
      return snapshot();
    }
    // 网络或服务异常时保留原状态，探测成功后允许恢复。
    bool saved(PlatformAuthState state, bool previous) => switch (state) {
      PlatformAuthState.authenticated => true,
      PlatformAuthState.sessionExpired || PlatformAuthState.signedOut => false,
      _ => previous,
    };
    final my = saved(states.first, current.mySessionSaved);
    final v = saved(states.last, current.vSessionSaved);
    if (my != current.mySessionSaved || v != current.vSessionSaved) {
      saveRecord(current.copyWith(mySessionSaved: my, vSessionSaved: v));
    }
    final base = snapshot();
    return base.copyWith(
      my: base.my.copyWith(state: states.first),
      v: base.v.copyWith(state: states.last),
      careerAuthorized: career.hasToken && career.account == record.account,
    );
  }

  Future<PlatformAuthState> _probeMy() async {
    final version = TeachingAuth.sessionVersion;
    final account = loadRecord().account;
    final payload = SessionStore.load();
    if (!TeachingAuth.owns(account, payload))
      return PlatformAuthState.signedOut;
    final session = CasLogin.newSession();
    try {
      if (!SessionStore.loadSession(session)) {
        return PlatformAuthState.sessionExpired;
      }
      final probe = await JwLogin.probeSession(session);
      if (probe == JwLogin.probeOk) return PlatformAuthState.authenticated;
      if (probe == JwLogin.probeExpired) {
        if (!CasLogin.hasCastgc(session)) return PlatformAuthState.sessionExpired;
        try {
          await TeachingAuth.renewAfterProbe(account, version);
          return PlatformAuthState.authenticated;
        } on LoginError catch (error) {
          if (error.kind == kindCaptchaRequired) return PlatformAuthState.sessionExpired;
          if (error.kind == kindNetwork) return PlatformAuthState.networkUnavailable;
          return PlatformAuthState.serverUnavailable;
        }
      }
      return PlatformAuthState.networkUnavailable;
    } on TimeoutException {
      return PlatformAuthState.networkUnavailable;
    } on IOException {
      return PlatformAuthState.networkUnavailable;
    } catch (_) {
      return PlatformAuthState.serverUnavailable;
    } finally {
      session.close();
    }
  }

  Future<PlatformAuthState> _probeV() async {
    final cookies = career.vAccount == loadRecord().account
        ? career.vCookies
        : null;
    if (cookies == null || cookies.isEmpty) {
      return PlatformAuthState.signedOut;
    }
    final session = VLogin.newSession();
    try {
      cookies.forEach((name, value) {
        session.setCookie(
          name,
          value,
          domain: VLogin.vHost,
          path: '/',
          secure: true,
        );
      });
      return await VLogin.probe(session);
    } finally {
      session.close();
    }
  }

  // ---------------------------------------------------------------- 清理

  /// 退出登录 / 切换账号：清除全部敏感数据与生命周期记录。
  Future<void> clearAll() async {
    _mySession?.close();
    _mySession = null;
    _vContext?.session.close();
    _vContext = null;
    await career.clearAll();
    CredentialsStorage.clearSecret(vPasswordSecret);
    saveRecord(const UnifiedAuthRecord(account: ''));
  }

  /// 只清除已保存的登录凭据，保留会话与缓存。
  Future<void> clearSavedCredentials() async {
    await CredentialsStorage.clearPasswordAsync();
    CredentialsStorage.clearSecret(vPasswordSecret);
  }

  /// 读取可用于自动填充的已保存密码（不会写日志）。
  Future<({String my, String? v})> loadSavedPasswords() async {
    final record = loadRecord();
    if (record.account.isEmpty ||
        record.account != SettingsStorage.publicSettings()['username'] ||
        record.lastActiveAuthUtc == null)
      return (my: '', v: null);
    final my = CredentialsStorage.loadPassword(useCache: false) ?? '';
    final v = record.passwordsShared
        ? null
        : CredentialsStorage.loadSecret(vPasswordSecret, useCache: false);
    return (my: my, v: v);
  }

  /// 释放内存中的验证码会话（不改动已持久化的登录状态）。
  void disposeCaptchaSessions() {
    _mySession?.close();
    _mySession = null;
    _vContext?.session.close();
    _vContext = null;
  }

  // ------------------------------------------------------------ 错误映射

  UnifiedAuthErrorKind _mapLoginErrorKind(String kind) {
    switch (kind) {
      case LoginError.kindBadCredentials:
        return UnifiedAuthErrorKind.myPassword;
      case LoginError.kindCaptchaInvalid:
        return UnifiedAuthErrorKind.myCaptcha;
      case LoginError.kindCaptchaRequired:
        return UnifiedAuthErrorKind.captchaExpired;
      case LoginError.kindNetwork:
        return UnifiedAuthErrorKind.network;
      case LoginError.kindMaintenance:
        return UnifiedAuthErrorKind.serverUnavailable;
      case LoginError.kindCampusNetwork:
        return UnifiedAuthErrorKind.network;
      case LoginError.kindAccountLocked:
        return UnifiedAuthErrorKind.accountLocked;
      case LoginError.kindSsoFailed:
        return UnifiedAuthErrorKind.sessionExpired;
      default:
        return UnifiedAuthErrorKind.unknown;
    }
  }

  PlatformAuthState _stateForLoginError(String kind) {
    switch (kind) {
      case LoginError.kindNetwork:
      case LoginError.kindCampusNetwork:
        return PlatformAuthState.networkUnavailable;
      case LoginError.kindMaintenance:
        return PlatformAuthState.serverUnavailable;
      case LoginError.kindSsoFailed:
        return PlatformAuthState.sessionExpired;
      default:
        return PlatformAuthState.signedOut;
    }
  }

  PlatformAuthState _stateForUnifiedError(UnifiedAuthErrorKind kind) {
    switch (kind) {
      case UnifiedAuthErrorKind.network:
        return PlatformAuthState.networkUnavailable;
      case UnifiedAuthErrorKind.serverUnavailable:
        return PlatformAuthState.serverUnavailable;
      case UnifiedAuthErrorKind.sessionExpired:
        return PlatformAuthState.sessionExpired;
      case UnifiedAuthErrorKind.oauthCallback:
        return PlatformAuthState.authorizationInvalid;
      default:
        return PlatformAuthState.signedOut;
    }
  }
}
