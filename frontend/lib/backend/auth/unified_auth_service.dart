/// 统一认证协调器。
///
/// 职责：
/// - 默认只登录数智人大，选择职业讲座时再同时登录微人大。
/// - 数智人大（CAS）与微人大（v.ruc）使用**完全独立**的 [HttpSession]、验证码上下文与凭据存储。
/// - 职业授权回调失败时保留已验证的数智会话，微人大可单独补登录。
/// - 以数智主动登录成功时间为基准维护 168 小时（7 天）重新认证周期。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';

import 'package:grademonitor/backend/auth/auth_auto_refresh.dart';
import 'package:grademonitor/backend/auth/career_oauth_service.dart';
import 'package:grademonitor/backend/auth/captcha_autofill.dart';
import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/jw_login.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/silent_renewal.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/v_login.dart';
import 'package:grademonitor/backend/service/auth_reminder_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';

final AppLogger _logger = AppLogger('backend.auth.unified');

/// 统一认证协调器（进程内单例）。
class UnifiedAuthService {
  UnifiedAuthService({
    CareerOAuthService? career,
    this._clock,
    this._refreshMyHandler,
    this._refreshVHandler,
    this._onRefreshSuccess,
    this._hasCredentialHandler,
  }) : career = career ?? CareerOAuthService() {
    this.career.onVExpired = _markVExpired;
  }

  final DateTime Function()? _clock;
  final Future<void> Function(String user, {String? expectedCycleId})?
  _refreshMyHandler;
  final Future<bool> Function(UnifiedAuthRecord record)? _refreshVHandler;
  final Future<void> Function()? _onRefreshSuccess;
  final bool Function()? _hasCredentialHandler;

  DateTime _nowUtc() => (_clock?.call() ?? DateTime.now()).toUtc();

  final _expired = StreamController<String>.broadcast();
  Stream<String> get vExpired => _expired.stream;
  int _vRevision = 0;
  DateTime? _lastProbeAt;

  void _markVExpired(String account) {
    final record = loadRecord();
    if (record.account != account || !record.vSessionSaved || _vVerifying)
      return;
    _vRevision++;
    saveRecord(record.copyWith(vSessionSaved: false, careerAuthorized: false));
    _expired.add(account);
  }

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
  Future<AutoRefreshResult>? _autoRefreshFlight;
  bool _myVerifying = false;
  bool _vVerifying = false;

  static const Duration _autoRefreshLockTimeout = Duration(minutes: 2);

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

  /// 是否已到 7 天统一重新认证周期。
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

  /// 仅在职业授权成功保存后开启，供已挂载的讲座页和设置页同步更新。
  late final careerEnabled = ValueNotifier<bool>(loadRecord().careerEnabled);

  Future<void> disableCareer() async {
    _vRevision++;
    saveRecord(
      loadRecord().copyWith(
        careerEnabled: false,
        vSessionSaved: false,
        careerAuthorized: false,
      ),
    );
    _vContext?.session.close();
    _vContext = null;
    try {
      await career.clearAll();
    } catch (_) {
      _logger.warning('未能清理职业平台安全存储，已停用职业授权');
    }
    CredentialsStorage.clearSecret(vPasswordSecret);
  }

  void saveRecord(UnifiedAuthRecord record) {
    SettingsStorage.updateSettings(<String, dynamic>{
      recordKey: jsonEncode(record.toJson()),
    });
    careerEnabled.value = record.careerEnabled;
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
    bool includeCareer = false,
    bool renewCasOnly = false,
    required String account,
    required String password,
    String? vPassword,
    bool passwordsShared = true,
    String myCaptcha = '',
    String vCaptcha = '',
    bool remember = true,
  }) {
    final running = _loginFlight;
    if (running != null || _vVerifying) throw StateError('正在登录');
    final flight = _runLogin(
      includeCareer: includeCareer,
      renewCasOnly: renewCasOnly,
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
    required bool includeCareer,
    required bool renewCasOnly,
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
    _vVerifying = includeCareer;
    final previous = loadRecord();
    final preserve =
        renewCasOnly &&
        !includeCareer &&
        previous.account == trimmed &&
        previous.careerEnabled;
    PlatformLoginResult? storageFailure;
    VLoginOutcome? pending;
    try {
      final vFuture = !includeCareer
          ? Future.value(
              const PlatformLoginResult(platform: AuthPlatform.v, ok: false),
            )
          : _loginV(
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
          await vFuture;
          // 写入开始后若系统存储中断，下次启动必须重新完成认证。
          saveRecord(
            UnifiedAuthRecord(
              account: trimmed,
              passwordsShared: passwordsShared,
            ),
          );
          if (!preserve) {
            try {
              await career.clearAll();
              final outcome = pending;
              if (outcome != null) {
                await career.saveVSession(
                  account: trimmed,
                  cookies: outcome.cookies,
                );
                await career.saveAuthorization(
                  account: trimmed,
                  token: outcome.careerToken!,
                );
              }
            } catch (_) {
              storageFailure = const PlatformLoginResult.failed(
                AuthPlatform.v,
                UnifiedAuthError(
                  UnifiedAuthErrorKind.secureStorage,
                  platform: AuthPlatform.v,
                ),
              );
            }
          }
          final warning = await _persistCredentials(
            account: trimmed,
            password: password,
            vPassword: pending == null || storageFailure != null
                ? null
                : vPassword,
            passwordsShared: preserve
                ? previous.passwordsShared
                : pending == null || passwordsShared,
            remember: true,
          );
          if (warning != null) {
            // 凭据写入失败时回滚尚未完成提交的认证记录，避免下次启动停在半登录态。
            saveRecord(previous);
            throw StateError(warning);
          }
        },
      );
      final v = storageFailure ?? await vFuture;
      _myVerifying = _vVerifying = false;
      if (my.ok) {
        final now = _nowUtc();
        saveRecord(
          UnifiedAuthRecord(
            account: trimmed,
            passwordsShared: preserve
                ? previous.passwordsShared
                : !v.ok || passwordsShared,
            lastActiveAuthUtc: now,
            lastUserAuthUtc: now,
            mySessionSaved: true,
            careerEnabled: preserve || v.ok,
            vSessionSaved: preserve ? previous.vSessionSaved : v.ok,
            careerAuthorized: preserve
                ? previous.careerAuthorized
                : v.ok && career.hasToken,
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

  /// 只修复本轮已登录账号的微人大会话，不更新 CAS、密码或统一认证时间。
  Future<Map<String, dynamic>> reauthenticateV({
    required String account,
    required String password,
    required String captcha,
  }) async {
    final original = loadRecord();
    bool sameCycle() {
      final current = loadRecord();
      return account.isNotEmpty &&
          account == original.account &&
          account == current.account &&
          account == SettingsStorage.publicSettings()['username'] &&
          current.cycleId == original.cycleId &&
          !AuthPolicy.isReauthDue(current.lastActiveAuthUtc);
    }

    const changed = {'ok': false, 'message': '账号或认证周期已变更，请重新登录校园账号'};
    if (!sameCycle()) return changed;
    if (_loginFlight != null || _vVerifying) {
      return {'ok': false, 'message': '正在登录，请稍候'};
    }
    _vVerifying = true;
    final expectedRevision = ++_vRevision;
    try {
      late VLoginOutcome pending;
      final result = await _loginV(
        account: account,
        password: password,
        captcha: captcha,
        stage: (outcome) => pending = outcome,
      );
      if (!result.ok) return result.toJson();
      if (_vRevision != expectedRevision || !sameCycle()) return changed;
      final token = pending.careerToken;
      if (token == null || token.isEmpty) {
        return {'ok': false, 'message': '未取得职业平台授权，请在校园网下重试'};
      }
      await career.saveVSession(account: account, cookies: pending.cookies);
      if (_vRevision != expectedRevision || !sameCycle()) return changed;
      await career.saveAuthorization(account: account, token: token);
      if (_vRevision != expectedRevision || !sameCycle()) return changed;
      saveRecord(
        loadRecord().copyWith(
          careerEnabled: true,
          vSessionSaved: true,
          careerAuthorized: true,
        ),
      );
      return result.toJson();
    } catch (_) {
      return {'ok': false, 'message': '微平台授权保存失败，请检查系统安全存储'};
    } finally {
      _vVerifying = false;
      _vRevision++;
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
        try {
          context = await VLogin.prepare(session);
          _vContext = context;
        } catch (_) {
          session.close();
          rethrow;
        }
      }
      final outcome = await VLogin.authenticate(
        context,
        account: account,
        password: password,
        captcha: captcha,
      );
      if (outcome.cookies.isEmpty || (outcome.careerToken ?? '').isEmpty) {
        throw const UnifiedAuthError(
          UnifiedAuthErrorKind.oauthCallback,
          platform: AuthPlatform.v,
        );
      }
      _vContext = null;
      stage(outcome);
      context.session.close();
      return PlatformLoginResult.ok(AuthPlatform.v);
    } on UnifiedAuthError catch (error) {
      // 登录提交后原授权地址和 CSRF 可能已经消耗，重试必须从新会话开始。
      _vContext?.session.close();
      _vContext = null;
      return PlatformLoginResult.failed(
        AuthPlatform.v,
        error,
        state: _stateForUnifiedError(error.kind),
      );
    } catch (error) {
      _logger.warning('微登录异常: ${error.runtimeType}');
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
      final cleared = await CredentialsStorage.clearSecretAsync(
        vPasswordSecret,
      );
      if (IosPlatformService.instance.isSupported && !cleared) {
        return '系统安全存储清理失败，请保持设备解锁后重试';
      }
      return null;
    }
    final saved = CredentialsStorage.savePassword(password);
    if (!saved) {
      return '系统安全存储不可用，请保持设备解锁后重试';
    }
    if (passwordsShared) {
      // 共用密码时不重复持久化，并清除不再使用的独立密码。
      final cleared = await CredentialsStorage.clearSecretAsync(
        vPasswordSecret,
      );
      if (IosPlatformService.instance.isSupported && !cleared) {
        return '系统安全存储写入失败，请保持设备解锁后重试';
      }
    } else if ((vPassword ?? '').isNotEmpty) {
      final ok = CredentialsStorage.saveSecret(vPasswordSecret, vPassword!);
      if (!ok) {
        await CredentialsStorage.clearSecretAsync(vPasswordSecret);
        return '系统安全存储写入失败，请保持设备解锁后重试';
      }
    }
    if (IosPlatformService.instance.isSupported) {
      final committed = await IosPlatformService.instance.commitSecureWrites();
      if (!committed) {
        await IosPlatformService.instance.reloadSecure();
        CredentialsStorage.resetMemoryCache();
        return '系统安全存储写入失败，请保持设备解锁后重试';
      }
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
    final vState = !record.careerEnabled
        ? PlatformAuthState.signedOut
        : _vVerifying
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

  /// 后台/前台共用的一次性续期入口：真正探测并（必要时）静默重建两条会话。
  ///
  /// 后台每轮任务都会调用它，因此按 [minInterval] 去重，避免同一时间段内
  /// 反复探测学校服务；[force] 用于任务已明确报会话失效时立即重试。
  Future<UnifiedAuthSnapshot> ensureFresh({
    Duration minInterval = const Duration(minutes: 5),
    bool force = false,
  }) async {
    final now = DateTime.now();
    final last = _lastProbeAt;
    if (!force && last != null && now.difference(last) < minInterval) {
      return snapshot();
    }
    _lastProbeAt = now;
    try {
      return await refresh();
    } finally {
      // 探测失败也记录时间，避免异常路径变成连续重试。
      _lastProbeAt = DateTime.now();
    }
  }

  /// 校验并刷新真实会话状态（用于启动、恢复前台、后台任务前）。
  ///
  /// 网络不可用时**不会**把账号判定为失效。
  Future<UnifiedAuthSnapshot> refresh({bool probe = true}) async {
    if (!probe) return snapshot();
    final record = loadRecord();
    if (record.account.isEmpty || reauthRequired() || _loginFlight != null)
      return snapshot();
    final revision = _vRevision;
    if (_vVerifying) return snapshot();
    if (record.careerEnabled) await career.load();
    final states = await Future.wait([
      _probeMy(),
      if (record.careerEnabled)
        _probeV()
      else
        Future.value(PlatformAuthState.signedOut),
    ]);
    final current = loadRecord();
    if (revision != _vRevision ||
        current.account != record.account ||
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
    final authorized =
        v && career.hasToken && career.account == current.account;
    if (my != current.mySessionSaved ||
        v != current.vSessionSaved ||
        authorized != current.careerAuthorized) {
      saveRecord(
        current.copyWith(
          mySessionSaved: my,
          vSessionSaved: v,
          careerAuthorized: authorized,
        ),
      );
    }
    final base = snapshot();
    return base.copyWith(
      my: base.my.copyWith(state: states.first),
      v: base.v.copyWith(
        state: !record.careerEnabled || v
            ? states.last
            : PlatformAuthState.sessionExpired,
      ),
      careerAuthorized: authorized,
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
        // 有 CASTGC 时先走免验证码续期；CASTGC 也已过期则用已保存密码 +
        // 本地验证码识别补一次完整登录。两条路径都在 [TeachingAuth] 内按
        // 频率闸门节流，失败才把状态判为失效。
        try {
          await TeachingAuth.renewAfterProbe(account, version);
          return PlatformAuthState.authenticated;
        } on LoginError catch (error) {
          switch (error.kind) {
            case kindNetwork:
              return PlatformAuthState.networkUnavailable;
            case kindMaintenance:
              return PlatformAuthState.serverUnavailable;
            case kindCaptchaRequired:
            case kindCaptchaInvalid:
            case kindBadCredentials:
            case kindAccountLocked:
            case kindSsoFailed:
              return PlatformAuthState.sessionExpired;
            default:
              return PlatformAuthState.serverUnavailable;
          }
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
      final state = await VLogin.probe(session);
      if (state != PlatformAuthState.sessionExpired) return state;
      // 会话已明确失效：先用已保存密码 + 本地识别静默重建，失败才保持失效。
      if (await renewVSilently()) return PlatformAuthState.authenticated;
      return state;
    } finally {
      session.close();
    }
  }

  // ------------------------------------------------------------ 120h 主动刷新

  /// 到达 120 小时主动刷新窗口时执行一次授权会话刷新。
  ///
  /// - 进程内通过 [_autoRefreshFlight] 单飞；
  /// - 跨 Isolate / 跨进程通过独占锁文件防止重复执行；
  /// - 主平台（数智人大）成功即重置滚动周期并重新排程 6/6.5/7 天提醒；
  /// - 明确离线且未完成请求时不消耗本周期尝试机会；
  /// - 非离线失败时保留原认证时间、原会话及原有提醒，本周期不再重试。
  /// 当前进程内是否已有主动刷新任务正在执行。
  bool get isAutoRefreshInFlight => _autoRefreshFlight != null;

  Future<AutoRefreshResult> autoRefreshIfDue() {
    final running = _autoRefreshFlight;
    if (running != null) return running;
    final flight = _runAutoRefresh();
    _autoRefreshFlight = flight;
    return flight.whenComplete(() {
      if (identical(_autoRefreshFlight, flight)) _autoRefreshFlight = null;
    });
  }

  String _newLockToken() {
    final rand = Random.secure().nextInt(1 << 30);
    return '$pid:${DateTime.now().microsecondsSinceEpoch}:$rand';
  }

  _AutoRefreshLockHandle? _tryAcquireAutoRefreshLock() {
    final lockFile = File(
      CacheStorage.getDataFilePath('auth_auto_refresh.lock'),
    );
    try {
      lockFile.parent.createSync(recursive: true);
      if (lockFile.existsSync()) {
        DateTime? modified;
        try {
          modified = lockFile.lastModifiedSync();
        } on FileSystemException {
          modified = null;
        }
        if (modified != null &&
            DateTime.now().difference(modified) > _autoRefreshLockTimeout) {
          try {
            lockFile.deleteSync();
          } catch (_) {}
        }
      }
      lockFile.createSync(exclusive: true);
      final token = _newLockToken();
      lockFile.writeAsStringSync(token, flush: true);
      return _AutoRefreshLockHandle(lockFile, token);
    } on FileSystemException {
      return null;
    } catch (_) {
      return null;
    }
  }

  void _releaseAutoRefreshLock(_AutoRefreshLockHandle? handle) {
    if (handle == null) return;
    try {
      if (!handle.file.existsSync()) return;
      final current = handle.file.readAsStringSync().trim();
      // 仅当锁文件内容与当前持有者令牌一致时才删除，防止过期接管后误删新锁。
      if (current == handle.token) {
        handle.file.deleteSync();
      }
    } catch (_) {}
  }

  /// 测试用：验证跨进程锁过期接管与持有者校验。
  @visibleForTesting
  String? tryAcquireAutoRefreshLockForTest() =>
      _tryAcquireAutoRefreshLock()?.token;

  /// 测试用：按令牌释放锁文件。
  @visibleForTesting
  void releaseAutoRefreshLockForTest(String token) {
    _releaseAutoRefreshLock(
      _AutoRefreshLockHandle(
        File(CacheStorage.getDataFilePath('auth_auto_refresh.lock')),
        token,
      ),
    );
  }

  bool _hasMyCredential() {
    final override = _hasCredentialHandler;
    if (override != null) return override();
    final pwd = (SettingsStorage.loadSettings()['password'] ?? '').toString();
    return pwd.isNotEmpty;
  }

  bool _isSameCycle(UnifiedAuthRecord expected) {
    final settings = SettingsStorage.publicSettings();
    final active = (settings['username'] ?? '').toString();
    final current = loadRecord();
    return expected.account.isNotEmpty &&
        active == expected.account &&
        current.account == expected.account &&
        current.cycleId == expected.cycleId &&
        _loginFlight == null;
  }

  Future<AutoRefreshResult> _runAutoRefresh() async {
    if (_loginFlight != null) {
      return const AutoRefreshResult(
        status: AutoRefreshStatus.skipped,
        reason: 'login_in_progress',
      );
    }
    final initialSettings = SettingsStorage.publicSettings();
    final initialUser = (initialSettings['username'] ?? '').toString();
    final initialRecord = loadRecord();
    final now = _nowUtc();
    final initialDecision = evaluateAutoRefresh(
      initialRecord,
      nowUtc: now,
      activeUsername: initialUser,
    );
    if (initialDecision != AutoRefreshDecision.due) {
      return AutoRefreshResult(
        status: AutoRefreshStatus.skipped,
        decision: initialDecision,
        completedAtUtc: now,
      );
    }

    final lockFile = _tryAcquireAutoRefreshLock();
    if (lockFile == null) {
      return AutoRefreshResult(
        status: AutoRefreshStatus.skipped,
        reason: 'locked',
        completedAtUtc: now,
      );
    }

    try {
      final settings = SettingsStorage.publicSettings();
      final activeUser = (settings['username'] ?? '').toString();
      final record = loadRecord();
      final attemptAt = _nowUtc();
      final decision = evaluateAutoRefresh(
        record,
        nowUtc: attemptAt,
        activeUsername: activeUser,
      );
      if (decision != AutoRefreshDecision.due) {
        return AutoRefreshResult(
          status: AutoRefreshStatus.skipped,
          decision: decision,
          completedAtUtc: attemptAt,
        );
      }

      if (!_hasMyCredential()) {
        return AutoRefreshResult(
          status: AutoRefreshStatus.interactionRequired,
          decision: decision,
          reason: 'no_credential',
          completedAtUtc: attemptAt,
        );
      }

      // 先落盘占位标记，防止崩溃或重启导致同周期重复尝试。
      saveRecord(
        record.copyWith(
          lastAutoRefreshUtc: attemptAt,
          autoRefreshCycle: record.cycleId,
        ),
      );

      final expectedCycle = record.cycleId;
      try {
        final handler = _refreshMyHandler;
        if (handler != null) {
          await handler(record.account, expectedCycleId: expectedCycle);
        } else {
          await TeachingAuth.forceRelogin(
            record.account,
            expectedCycleId: expectedCycle,
          );
        }
      } catch (error) {
        if (!_isSameCycle(record)) {
          return AutoRefreshResult(
            status: AutoRefreshStatus.skipped,
            reason: 'state_changed',
            completedAtUtc: _nowUtc(),
          );
        }
        final kind = _classifyRefreshError(error);
        if (_isDefinitelyOffline(error, kind)) {
          // 明确离线且未发出请求时，不消耗本周期刷新机会，留待恢复后补偿。
          saveRecord(loadRecord().copyWith(clearAutoRefreshCycle: true));
          _logger.info('主动刷新因明确离线跳过，保留本周期重试机会');
          return AutoRefreshResult(
            status: AutoRefreshStatus.offline,
            decision: decision,
            errorKind: kind,
            reason: 'offline',
            completedAtUtc: _nowUtc(),
          );
        }
        final needsInteraction = const <String>{
          kindCaptchaRequired,
          kindCaptchaInvalid,
          kindBadCredentials,
          kindAccountLocked,
          kindSsoFailed,
        }.contains(kind);
        _logger.warning('主动刷新未完成，分类=$kind');
        return AutoRefreshResult(
          status: needsInteraction
              ? AutoRefreshStatus.interactionRequired
              : AutoRefreshStatus.failed,
          decision: decision,
          errorKind: kind,
          completedAtUtc: _nowUtc(),
        );
      }

      if (!_isSameCycle(record)) {
        return AutoRefreshResult(
          status: AutoRefreshStatus.skipped,
          reason: 'state_changed',
          completedAtUtc: _nowUtc(),
        );
      }

      bool? vRefreshed;
      if (record.careerEnabled) {
        try {
          final vHandler = _refreshVHandler;
          if (vHandler != null) {
            vRefreshed = await vHandler(record);
          } else {
            vRefreshed = await _refreshVForAutoRefresh(record);
          }
        } catch (error) {
          vRefreshed = false;
          _logger.info('辅助平台主动刷新未完成: ${error.runtimeType}');
        }
      }

      if (!_isSameCycle(record)) {
        return AutoRefreshResult(
          status: AutoRefreshStatus.skipped,
          reason: 'state_changed',
          completedAtUtc: _nowUtc(),
        );
      }

      final completedAt = _nowUtc();
      final latest = loadRecord();
      saveRecord(
        latest.copyWith(
          lastActiveAuthUtc: completedAt,
          lastAutoRefreshUtc: completedAt,
          lastAutoRefreshOkUtc: completedAt,
          mySessionSaved: true,
          clearAutoRefreshCycle: true,
          clearLastReminder: true,
        ),
      );
      _logger.info('主动刷新成功，认证周期已重置');

      try {
        final callback = _onRefreshSuccess;
        if (callback != null) {
          await callback();
        } else {
          await AuthReminderService.instance.onLoginSuccess();
        }
      } catch (error) {
        _logger.warning('主动刷新后重新排程提醒失败: ${error.runtimeType}');
      }

      return AutoRefreshResult(
        status: AutoRefreshStatus.refreshed,
        decision: decision,
        completedAtUtc: completedAt,
        vRefreshed: vRefreshed,
      );
    } finally {
      _releaseAutoRefreshLock(lockFile);
    }
  }

  bool _isDefinitelyOffline(Object error, String kind) {
    // 超时可能发生在请求已送达服务器之后，结果未知，绝不能按离线重试。
    if (error is TimeoutException) return false;
    if (error is SocketException) return true;
    if (error is LoginError) {
      if (kind == kindCampusNetwork) return true;
      if (kind == kindNetwork) {
        final msg = error.message.toLowerCase();
        if (msg.contains('timeout') ||
            msg.contains('超时') ||
            msg.contains('429') ||
            msg.contains('过于频繁') ||
            msg.contains('ticket') ||
            msg.contains('暂未建立')) {
          return false;
        }
        return msg.contains('socketexception') ||
            msg.contains('network unreachable') ||
            msg.contains('connection refused') ||
            msg.contains('failed host lookup') ||
            msg.contains('no route to host') ||
            msg.contains('offline') ||
            msg.contains('离线');
      }
    }
    return false;
  }

  String _classifyRefreshError(Object error) {
    if (error is LoginError) return error.kind;
    if (error is TimeoutException) return 'timeout';
    if (error is SocketException ||
        error is HttpException ||
        error is IOException) {
      return kindNetwork;
    }
    return kindUnknown;
  }

  Future<bool> _refreshVForAutoRefresh(UnifiedAuthRecord record) async {
    if (_vVerifying || _loginFlight != null) return false;
    final secret = await _vSecret(record);
    if (secret.isEmpty) return false;
    final now = _nowUtc();
    if (!SilentRenewal.instance.v.allows(record.account, now)) {
      _logger.info('微人大自动重登过于频繁，跳过辅助平台本次刷新');
      return false;
    }
    SilentRenewal.instance.v.note(record.account, now);
    return _renewV(record, secret);
  }

  // ------------------------------------------------------------ 微会话静默续期

  /// 微人大会话失效时，用已保存密码 + 本地验证码识别静默重建会话与职业授权。
  ///
  /// 只在当前认证周期内、账号未变更、无进行中的登录时执行；每次重登都会
  /// 消耗学校账号的登录次数，因此统一由 [SilentRenewal] 节流。
  /// 返回 `true` 表示微会话与职业令牌都已刷新并写回记录。
  Future<bool> renewVSilently() async {
    final record = loadRecord();
    if (!_canRenewV(record)) return false;
    final secret = await _vSecret(record);
    if (secret.isEmpty) return false;
    final now = DateTime.now().toUtc();
    if (!SilentRenewal.instance.v.allows(record.account, now)) {
      _logger.info('微人大自动重登过于频繁，跳过本次续期');
      return false;
    }
    SilentRenewal.instance.v.note(record.account, now);
    return _renewV(record, secret);
  }

  bool _canRenewV(UnifiedAuthRecord record) =>
      record.account.isNotEmpty &&
      record.careerEnabled &&
      record.account == SettingsStorage.publicSettings()['username'] &&
      !AuthPolicy.isReauthDue(record.lastActiveAuthUtc) &&
      _loginFlight == null &&
      !_vVerifying;

  Future<String> _vSecret(UnifiedAuthRecord record) async {
    final saved = await loadSavedPasswords();
    final v = saved.v;
    if (v != null && v.isNotEmpty) return v;
    if (record.passwordsShared && saved.my.isNotEmpty) return saved.my;
    return '';
  }

  Future<bool> _renewV(UnifiedAuthRecord record, String secret) async {
    _vVerifying = true;
    final session = VLogin.newSession();
    try {
      final outcome = await VLogin.loginWithSolver(
        session,
        account: record.account,
        password: secret,
        recognise: (dataUrl) =>
            recogniseTextFromDataUrl(CaptchaSite.vruc, dataUrl),
        attempts: suggestedAttempts(CaptchaSite.vruc),
      );
      final token = outcome.careerToken;
      if (token == null || token.isEmpty) return false;
      final current = loadRecord();
      if (current.account != record.account ||
          current.cycleId != record.cycleId) {
        return false;
      }
      await career.saveVSession(
        account: record.account,
        cookies: outcome.cookies,
      );
      await career.saveAuthorization(account: record.account, token: token);
      saveRecord(
        loadRecord().copyWith(
          careerEnabled: true,
          vSessionSaved: true,
          careerAuthorized: true,
        ),
      );
      _logger.info('微人大静默续期完成');
      return true;
    } catch (error) {
      _logger.info('微人大静默续期未完成: ${error.runtimeType}');
      return false;
    } finally {
      session.close();
      _vVerifying = false;
    }
  }

  // ---------------------------------------------------------------- 清理

  /// 退出登录 / 切换账号：清除全部敏感数据与生命周期记录。
  ///
  /// 即使安全存储删除失败，也会立即释放当前会话并清空内存认证记录以阻止继续
  /// 发起自动认证，同时返回 `false` 供上层提示用户重新清理。
  Future<bool> clearAll() async {
    _mySession?.close();
    _mySession = null;
    _vContext?.session.close();
    _vContext = null;
    final careerOk = await career.clearAll();
    final vOk = await CredentialsStorage.clearSecretAsync(
      vPasswordSecret,
      reason: CredentialClearReason.userLogout,
      source: 'UnifiedAuthService.clearAll',
    );
    saveRecord(const UnifiedAuthRecord(account: ''));
    final ok = careerOk && vOk;
    if (!ok) {
      _logger.warning(
        '退出登录清理安全存储未全部成功: career=$careerOk, vPassword=$vOk',
      );
    }
    return ok;
  }

  /// 只清除已保存的登录凭据，保留会话与缓存；返回是否全部清理成功。
  Future<bool> clearSavedCredentials() async {
    final pwOk = await CredentialsStorage.clearPasswordAsync(
      reason: CredentialClearReason.userRequested,
      source: 'UnifiedAuthService.clearSavedCredentials',
    );
    final vOk = await CredentialsStorage.clearSecretAsync(
      vPasswordSecret,
      reason: CredentialClearReason.userRequested,
      source: 'UnifiedAuthService.clearSavedCredentials',
    );
    final ok = pwOk && vOk;
    if (!ok) {
      _logger.warning(
        '清除已保存凭据未全部成功: password=$pwOk, vPassword=$vOk',
      );
    }
    return ok;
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

/// 跨进程主动刷新文件锁句柄，携带唯一持有者令牌。
class _AutoRefreshLockHandle {
  const _AutoRefreshLockHandle(this.file, this.token);

  final File file;
  final String token;
}
