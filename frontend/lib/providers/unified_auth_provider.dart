import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/network/api_client.dart';
import '../backend/auth/unified_auth_service.dart';

/// 单个平台的认证视图状态。
class PlatformAuthView {
  const PlatformAuthView({
    this.state = 'signedOut',
    this.label = '未登录',
    this.sessionSaved = false,
    this.errorMessage,
  });

  final String state;
  final String label;
  final bool sessionSaved;
  final String? errorMessage;

  bool get authenticated => state == 'authenticated';
  bool get verifying => state == 'verifying';
  bool get needsAttention =>
      state == 'reauthRequired' ||
      state == 'sessionExpired' ||
      state == 'authorizationInvalid';
  bool get offline =>
      state == 'networkUnavailable' || state == 'serverUnavailable';

  factory PlatformAuthView.fromJson(Object? raw) {
    if (raw is! Map) return const PlatformAuthView();
    return PlatformAuthView(
      state: raw['state']?.toString() ?? 'signedOut',
      label: raw['label']?.toString() ?? '未登录',
      sessionSaved: raw['session_saved'] == true,
      errorMessage: raw['error_message']?.toString(),
    );
  }

  PlatformAuthView copyWith({
    String? state,
    String? label,
    bool? sessionSaved,
    String? errorMessage,
    bool clearError = false,
  }) => PlatformAuthView(
    state: state ?? this.state,
    label: label ?? this.label,
    sessionSaved: sessionSaved ?? this.sessionSaved,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
  );
}

/// 统一认证页/设置页共用的账号视图。
class UnifiedAuthView {
  const UnifiedAuthView({
    this.account = '',
    this.maskedAccount = '',
    this.passwordsShared = true,
    this.credentialSaved = false,
    this.secureStorageAvailable = true,
    this.careerAuthorized = false,
    this.careerState = 'signedOut',
    this.needsReauth = false,
    this.lastActiveAuthUtc,
    this.nextReauthUtc,
    this.my = const PlatformAuthView(),
    this.v = const PlatformAuthView(),
    this.loading = false,
  });

  final String account;
  final String maskedAccount;
  final bool passwordsShared;
  final bool credentialSaved;
  final bool secureStorageAvailable;
  final bool careerAuthorized;
  final String careerState;
  final bool needsReauth;
  final String? lastActiveAuthUtc;
  final String? nextReauthUtc;
  final PlatformAuthView my;
  final PlatformAuthView v;
  final bool loading;

  bool get hasAccount => account.isNotEmpty;
  bool get mySignedIn => my.authenticated;
  bool get showVExpiry =>
      hasAccount && !needsReauth && v.state == 'sessionExpired';
  bool get vSignedIn => v.authenticated;
  bool get allSignedIn => mySignedIn && vSignedIn;

  /// 下次需要重新认证的时间（本地时区展示用）。
  DateTime? get nextReauthLocal {
    final raw = nextReauthUtc;
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toLocal();
  }

  DateTime? get lastActiveAuthLocal {
    final raw = lastActiveAuthUtc;
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toLocal();
  }

  factory UnifiedAuthView.fromJson(Map<String, dynamic> json) {
    return UnifiedAuthView(
      account: json['account']?.toString() ?? '',
      maskedAccount: json['masked_account']?.toString() ?? '',
      passwordsShared: json['passwords_shared'] != false,
      credentialSaved: json['credential_saved'] == true,
      secureStorageAvailable: json['secure_storage_available'] != false,
      careerAuthorized: json['career_authorized'] == true,
      careerState: json['career_state']?.toString() ?? 'signedOut',
      needsReauth: json['needs_reauth'] == true,
      lastActiveAuthUtc: json['last_active_auth_utc']?.toString(),
      nextReauthUtc: json['next_reauth_utc']?.toString(),
      my: PlatformAuthView.fromJson(json['my']),
      v: PlatformAuthView.fromJson(json['v']),
    );
  }

  UnifiedAuthView copyWith({
    bool? careerAuthorized,
    String? careerState,
    bool? passwordsShared,
    bool? credentialSaved,
    bool? loading,
    PlatformAuthView? my,
    PlatformAuthView? v,
  }) => UnifiedAuthView(
    account: account,
    maskedAccount: maskedAccount,
    passwordsShared: passwordsShared ?? this.passwordsShared,
    credentialSaved: credentialSaved ?? this.credentialSaved,
    secureStorageAvailable: secureStorageAvailable,
    careerAuthorized: careerAuthorized ?? this.careerAuthorized,
    careerState: careerState ?? this.careerState,
    needsReauth: needsReauth,
    lastActiveAuthUtc: lastActiveAuthUtc,
    nextReauthUtc: nextReauthUtc,
    my: my ?? this.my,
    v: v ?? this.v,
    loading: loading ?? this.loading,
  );
}

/// 一次统一登录（或重新认证）的结果，供登录页展示逐平台进度。
class UnifiedLoginOutcome {
  const UnifiedLoginOutcome({
    required this.myOk,
    required this.vOk,
    required this.myMessage,
    required this.vMessage,
    required this.myKind,
    required this.vKind,
    this.credentialWarning,
    this.fatal,
    this.remembered = true,
    this.teachingCommitted = false,
  });

  final bool myOk;
  final bool vOk;
  final String myMessage;
  final String vMessage;
  final String myKind;
  final String vKind;
  final String? credentialWarning;

  /// 请求整体失败（网络异常、接口 4xx 等）时的文案。
  final String? fatal;

  /// 本次登录是否选择“记住凭据 / 后台监控”（仅查看模式为 false）。
  final bool remembered;

  final bool teachingCommitted;
  bool get canContinue => allOk || (myOk && teachingCommitted);
  bool get allOk => myOk && vOk;
  bool get anyOk => myOk || vOk;
  bool get partial => anyOk && !allOk;

  UnifiedLoginOutcome copyWith({
    bool? myOk,
    bool? vOk,
    String? myMessage,
    String? vMessage,
    String? myKind,
    String? vKind,
    String? credentialWarning,
    String? fatal,
    bool? remembered,
  }) => UnifiedLoginOutcome(
    teachingCommitted: teachingCommitted,
    myOk: myOk ?? this.myOk,
    vOk: vOk ?? this.vOk,
    myMessage: myMessage ?? this.myMessage,
    vMessage: vMessage ?? this.vMessage,
    myKind: myKind ?? this.myKind,
    vKind: vKind ?? this.vKind,
    credentialWarning: credentialWarning ?? this.credentialWarning,
    fatal: fatal ?? this.fatal,
    remembered: remembered ?? this.remembered,
  );

  factory UnifiedLoginOutcome.failure(String message, {bool remembered = true}) =>
      UnifiedLoginOutcome(
        myOk: false,
        vOk: false,
        myMessage: message,
        vMessage: message,
        myKind: 'unknown',
        vKind: 'unknown',
        fatal: message,
        remembered: remembered,
      );

  factory UnifiedLoginOutcome.fromJson(
    Map<String, dynamic> json, {
    bool remembered = true,
  }) {
    final my = json['my'];
    final v = json['v'];
    return UnifiedLoginOutcome(
      teachingCommitted: json['teaching_committed'] == true,
      myOk: my is Map && my['ok'] == true,
      vOk: v is Map && v['ok'] == true,
      myMessage: my is Map ? (my['message']?.toString() ?? '') : '',
      vMessage: v is Map ? (v['message']?.toString() ?? '') : '',
      myKind: my is Map ? (my['error_kind']?.toString() ?? '') : '',
      vKind: v is Map ? (v['error_kind']?.toString() ?? '') : '',
      credentialWarning: json['credential_warning']?.toString(),
      remembered: remembered,
    );
  }
}

/// 验证码结果（图片为 data URI）。
class AuthCaptchaView {
  const AuthCaptchaView({
    required this.platform,
    required this.captchaId,
    required this.image,
    required this.required,
  });

  final String platform;
  final String captchaId;
  final String image;
  final bool required;

  factory AuthCaptchaView.fromJson(Map<String, dynamic> json) =>
      AuthCaptchaView(
        platform: json['platform']?.toString() ?? '',
        captchaId: json['captcha_id']?.toString() ?? '',
        image: json['image']?.toString() ?? '',
        required: json['required'] != false,
      );
}

final unifiedAuthProvider =
    StateNotifierProvider<UnifiedAuthController, UnifiedAuthView>((ref) {
      return UnifiedAuthController(ApiClient());
    });

class UnifiedAuthController extends StateNotifier<UnifiedAuthView> {
  UnifiedAuthController(this._api) : super(const UnifiedAuthView()) {
    _expiry = UnifiedAuthService.instance.vExpired.listen((account) {
      if (state.account != account) return;
      _revision++;
      state = state.copyWith(
        loading: false,
        careerAuthorized: false,
        careerState: 'authorizationInvalid',
        v: const PlatformAuthView(state: 'sessionExpired', label: '登录已失效'),
      );
    });
  }

  late final StreamSubscription<String> _expiry;
  int _revision = 0;

  @override
  void dispose() {
    _expiry.cancel();
    super.dispose();
  }

  final ApiClient _api;
  bool _inFlight = false;

  /// 是否已有登录请求在飞，供按钮禁用判断（禁止重复点击并发登录）。
  bool get busy => _inFlight;

  Future<void> refresh() async {
    final revision = ++_revision;
    state = state.copyWith(loading: true);
    try {
      final resp = await _api.getUnifiedAuthStatus();
      if (!mounted || revision != _revision) return;
      final data = resp.data;
      if (data is Map) {
        state = UnifiedAuthView.fromJson(Map<String, dynamic>.from(data));
        return;
      }
    } catch (_) {
      // 状态查询失败不改变已有视图，避免把网络抖动误判成未登录。
    }
    if (mounted && revision == _revision) state = state.copyWith(loading: false);
  }

  Future<AuthCaptchaView?> fetchCaptcha(String platform) async {
    try {
      final resp = await _api.getUnifiedCaptcha(platform);
      final data = resp.data;
      if (data is Map) {
        return AuthCaptchaView.fromJson(Map<String, dynamic>.from(data));
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<UnifiedLoginOutcome> login({
    bool includeCareer = false,
    bool renewCasOnly = false,
    required String username,
    required String password,
    String? vPassword,
    bool passwordsShared = true,
    String myCaptcha = '',
    String vCaptcha = '',
    bool rememberMe = true,
  }) async {
    if (_inFlight) return UnifiedLoginOutcome.failure('登录请求正在进行中');
    _inFlight = true;
    try {
      final resp = await _api.unifiedLogin(
        includeCareer: includeCareer, renewCasOnly: renewCasOnly,
        username: username,
        password: password,
        vPassword: vPassword,
        passwordsShared: passwordsShared,
        myCaptcha: myCaptcha,
        vCaptcha: vCaptcha,
        rememberMe: rememberMe,
      );
      final data = resp.data;
      final outcome = data is Map
          ? UnifiedLoginOutcome.fromJson(
              Map<String, dynamic>.from(data),
              remembered: rememberMe,
            )
          : UnifiedLoginOutcome.failure('登录响应无法解析', remembered: rememberMe);
      if (outcome.anyOk) unawaited(refresh());
      return outcome;
    } on DioException catch (error) {
      return UnifiedLoginOutcome.failure(_message(error));
    } finally {
      _inFlight = false;
    }
  }

  /// 七天周期到点后的统一重新认证（只重新认证数智人大）。
  Future<UnifiedLoginOutcome> reauthenticate({
    required String password,
    String myCaptcha = '',
    bool rememberMe = true,
  }) async {
    if (_inFlight) return UnifiedLoginOutcome.failure('登录请求正在进行中');
    _inFlight = true;
    try {
      final resp = await _api.unifiedReauth(
        password: password,
        myCaptcha: myCaptcha,
        rememberMe: rememberMe,
      );
      final data = resp.data;
      final outcome = data is Map
          ? UnifiedLoginOutcome.fromJson(
              Map<String, dynamic>.from(data),
              remembered: rememberMe,
            )
          : UnifiedLoginOutcome.failure('登录响应无法解析', remembered: rememberMe);
      if (outcome.anyOk) unawaited(refresh());
      return outcome;
    } on DioException catch (error) {
      return UnifiedLoginOutcome.failure(_message(error));
    } finally {
      _inFlight = false;
    }
  }

  /// 单独重新验证某个平台；返回 (是否成功, 提示文案)。
  Future<(bool, String)> reauthPlatform({
    required String platform,
    required String password,
    String captcha = '',
  }) async {
    try {
      final account = state.account;
      final resp = await _api.reauthPlatform(
        username: account,
        platform: platform,
        password: password,
        captcha: captcha,
      );
      final data = resp.data;
      if (data is Map && data['ok'] == true) {
        if (!mounted || state.account != account) return (false, '账号已切换');
        _revision++;
        state = state.copyWith(
          loading: false,
          v: const PlatformAuthView(state: 'authenticated', label: '已登录', sessionSaved: true),
          careerAuthorized: true,
          careerState: 'authenticated',
        );
        return (true, '已重新登录');
      }
      final message = data is Map ? (data['message']?.toString() ?? '') : '';
      return (false, message.isEmpty ? '验证失败，请重试' : message);
    } on DioException catch (error) {
      return (false, _message(error));
    }
  }

  Future<String?> clearCredentials() async {
    try {
      await _api.clearUnifiedCredentials();
      unawaited(refresh());
      return null;
    } on DioException catch (error) {
      return _message(error);
    }
  }

  String _message(DioException error) {
    final detail = error.response?.data;
    if (detail is Map) {
      final inner = detail['detail'];
      if (inner is Map && inner['message'] != null) {
        return inner['message'].toString();
      }
      if (inner != null) return inner.toString();
    }
    return _api.errorMessage(error, fallback: '无法连接到本地服务，请稍后重试');
  }
}
