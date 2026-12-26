/// 统一身份认证的状态模型与时间策略。
///
/// 学校存在两套相互独立的认证体系：
/// - [AuthPlatform.my]：数智人大 / CAS（`my.ruc.edu.cn`、`cas.ruc.edu.cn`），
///   为教务系统（成绩/排名/课表）与学务中心（形策讲座/活动积分）提供会话。
/// - [AuthPlatform.v]：微人大（`v.ruc.edu.cn`），为职业规划平台提供 OAuth 授权。
///
/// 两套体系使用相同学号，但密码、验证码与会话完全独立，任何 Cookie / Token /
/// 验证码上下文都不得混用。
library;

import 'dart:convert';

/// 认证平台。
enum AuthPlatform {
  /// 数智人大（CAS 统一身份认证入口）。
  my,

  /// 微人大（传统身份认证 + OAuth 授权）。
  v,
}

extension AuthPlatformLabel on AuthPlatform {
  /// 界面上展示的平台名称。
  String get label => switch (this) {
    AuthPlatform.my => '数智',
    AuthPlatform.v => '微平台',
  };

  /// 该平台依赖的业务能力描述（用于设置页说明）。
  String get servicesLabel => switch (this) {
    AuthPlatform.my => '成绩、排名、课表、形策讲座',
    AuthPlatform.v => '职业实践活动',
  };
}

/// 单个平台的认证状态。
///
/// 注意：[networkUnavailable] 与 [serverUnavailable] 都不代表账号失效，
/// 不得据此清除凭据或判定为需要重新登录。
enum PlatformAuthState {
  /// 未登录。
  signedOut,

  /// 正在验证。
  verifying,

  /// 已登录且会话可用。
  authenticated,

  /// 需要重新登录（主动认证已超过重新认证周期）。
  reauthRequired,

  /// 会话已失效（服务端提前判定失效）。
  sessionExpired,

  /// 授权失效（职业规划平台 OAuth 授权需要重建）。
  authorizationInvalid,

  /// 网络暂不可用，保留原有状态。
  networkUnavailable,

  /// 官方平台服务异常，保留原有状态。
  serverUnavailable,
}

extension PlatformAuthStateLabel on PlatformAuthState {
  /// 设置页使用的状态文案（不暴露任何技术信息）。
  String get label => switch (this) {
    PlatformAuthState.signedOut => '未登录',
    PlatformAuthState.verifying => '正在验证',
    PlatformAuthState.authenticated => '已登录',
    PlatformAuthState.reauthRequired => '需要重新登录',
    PlatformAuthState.sessionExpired => '登录已失效',
    PlatformAuthState.authorizationInvalid => '授权失效',
    PlatformAuthState.networkUnavailable => '网络暂不可用',
    PlatformAuthState.serverUnavailable => '服务暂不可用',
  };

  /// 是否代表“已获得可用认证”。
  bool get isUsable =>
      this == PlatformAuthState.authenticated ||
      this == PlatformAuthState.authorizationInvalid;
}

/// 登录/认证失败的分类。
///
/// 需求明确禁止把所有异常笼统显示为“登录失败”，因此每一种可区分的失败
/// 都必须映射到这里的某个取值。
enum UnifiedAuthErrorKind {
  /// 数智人大密码错误。
  myPassword,

  /// 微人大密码错误。
  vPassword,

  /// 数智人大验证码错误。
  myCaptcha,

  /// 微人大验证码错误。
  vCaptcha,

  /// 验证码已失效（需要重新获取）。
  captchaExpired,

  /// 学校认证服务器暂时不可用。
  serverUnavailable,

  /// 网络连接失败。
  network,

  /// 授权回调失败。
  oauthCallback,

  /// 账号受到限制（被临时锁定）。
  accountLocked,

  /// 会话已失效。
  sessionExpired,

  /// 本机安全存储不可用。
  secureStorage,

  /// 无法归类的其它失败。
  unknown,
}

extension UnifiedAuthErrorKindInfo on UnifiedAuthErrorKind {
  /// 默认中文文案（[UnifiedAuthError.message] 未显式指定时使用）。
  String get defaultMessage => switch (this) {
    UnifiedAuthErrorKind.myPassword => '数智密码不正确，请重新输入',
    UnifiedAuthErrorKind.vPassword => '微密码不正确，请重新输入',
    UnifiedAuthErrorKind.myCaptcha => '数智验证码不正确，请重新输入',
    UnifiedAuthErrorKind.vCaptcha => '微验证码不正确，请重新输入',
    UnifiedAuthErrorKind.captchaExpired => '验证码已失效，请点击图片刷新后重试',
    UnifiedAuthErrorKind.serverUnavailable => '学校认证服务器暂时不可用，请稍后重试',
    UnifiedAuthErrorKind.network => '网络连接失败，请检查网络后重试',
    UnifiedAuthErrorKind.oauthCallback => '职业规划平台授权回调失败，请重新授权',
    UnifiedAuthErrorKind.accountLocked => '账号已被临时限制，请稍后再试',
    UnifiedAuthErrorKind.sessionExpired => '登录会话已失效，请重新登录',
    UnifiedAuthErrorKind.secureStorage => '本机安全存储不可用，无法保存登录凭据',
    UnifiedAuthErrorKind.unknown => '认证未完成，请稍后重试',
  };

  /// 该失败是否意味着需要用户重新输入验证码。
  bool get needsFreshCaptcha =>
      this == UnifiedAuthErrorKind.myCaptcha ||
      this == UnifiedAuthErrorKind.vCaptcha ||
      this == UnifiedAuthErrorKind.captchaExpired;

  /// 该失败是否意味着需要用户重新输入密码。
  bool get needsPassword =>
      this == UnifiedAuthErrorKind.myPassword ||
      this == UnifiedAuthErrorKind.vPassword;

  /// 该失败是否属于“账号被判定失效”。
  bool get isCredentialFailure =>
      this == UnifiedAuthErrorKind.myPassword ||
      this == UnifiedAuthErrorKind.vPassword ||
      this == UnifiedAuthErrorKind.accountLocked;
}

/// 一次认证失败的结构化描述。
class UnifiedAuthError {
  const UnifiedAuthError(this.kind, {this.platform, this.message, this.detail});

  final UnifiedAuthErrorKind kind;

  /// 出错的平台；跨平台失败（网络、安全存储）为 null。
  final AuthPlatform? platform;

  /// 面向用户的文案。
  final String? message;

  /// 仅供日志排查的技术细节（绝不包含密码 / Cookie / 验证码）。
  final String? detail;

  /// 实际展示文案。
  String get userMessage => message ?? kind.defaultMessage;

  @override
  String toString() =>
      'UnifiedAuthError(${kind.name}${platform == null ? '' : ', ${platform!.name}'})';
}

/// 单个平台的认证快照。
class PlatformAuthSnapshot {
  const PlatformAuthSnapshot({
    required this.platform,
    required this.state,
    this.lastActiveAuthUtc,
    this.nextReauthUtc,
    this.errorMessage,
    this.sessionSaved = false,
  });

  const PlatformAuthSnapshot.signedOut(this.platform)
    : state = PlatformAuthState.signedOut,
      lastActiveAuthUtc = null,
      nextReauthUtc = null,
      errorMessage = null,
      sessionSaved = false;

  final AuthPlatform platform;
  final PlatformAuthState state;

  /// 最近一次主动认证成功的时间（UTC）。
  final DateTime? lastActiveAuthUtc;

  /// 下次要求重新认证的时间（UTC）。
  final DateTime? nextReauthUtc;

  /// 当前需要展示的错误文案。
  final String? errorMessage;

  /// 是否已持久化会话。
  final bool sessionSaved;

  PlatformAuthSnapshot copyWith({
    PlatformAuthState? state,
    DateTime? lastActiveAuthUtc,
    DateTime? nextReauthUtc,
    String? errorMessage,
    bool? sessionSaved,
    bool clearError = false,
  }) {
    return PlatformAuthSnapshot(
      platform: platform,
      state: state ?? this.state,
      lastActiveAuthUtc: lastActiveAuthUtc ?? this.lastActiveAuthUtc,
      nextReauthUtc: nextReauthUtc ?? this.nextReauthUtc,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      sessionSaved: sessionSaved ?? this.sessionSaved,
    );
  }
}

/// 统一认证的完整快照（设置页与重新认证页共用）。
class UnifiedAuthSnapshot {
  const UnifiedAuthSnapshot({
    this.account = '',
    required this.my,
    required this.v,
    this.passwordsShared = true,
    this.credentialSaved = false,
    this.secureStorageAvailable = true,
    this.careerAuthorized = false,
    this.careerState = PlatformAuthState.signedOut,
    this.pending = false,
  });

  factory UnifiedAuthSnapshot.empty() => UnifiedAuthSnapshot(
    my: const PlatformAuthSnapshot.signedOut(AuthPlatform.my),
    v: const PlatformAuthSnapshot.signedOut(AuthPlatform.v),
  );

  /// 学号（未脱敏，仅用于展示掩码计算）。
  final String account;

  final PlatformAuthSnapshot my;
  final PlatformAuthSnapshot v;

  /// 两个平台是否使用同一密码。
  final bool passwordsShared;

  /// 是否已把凭据保存到本机安全存储。
  final bool credentialSaved;

  /// 本机安全存储是否可用。
  final bool secureStorageAvailable;

  /// 职业规划平台是否已授权。
  final bool careerAuthorized;

  /// 职业规划平台的授权状态。
  final PlatformAuthState careerState;

  /// 是否正在执行登录。
  final bool pending;

  /// 统一认证周期与各平台的临时会话状态独立。
  bool get needsReauth =>
      my.state == PlatformAuthState.reauthRequired ||
      (account.isNotEmpty && my.lastActiveAuthUtc == null);

  /// 是否两个平台都已登录。
  bool get allAuthenticated =>
      my.state == PlatformAuthState.authenticated &&
      v.state == PlatformAuthState.authenticated;

  /// 是否有任意一个平台已登录（仅用于状态展示）。
  bool get anyAuthenticated =>
      my.state == PlatformAuthState.authenticated ||
      v.state == PlatformAuthState.authenticated;

  /// 脱敏学号，例如 20******01。
  String get maskedAccount => maskAccount(account);

  UnifiedAuthSnapshot copyWith({
    String? account,
    PlatformAuthSnapshot? my,
    PlatformAuthSnapshot? v,
    bool? passwordsShared,
    bool? credentialSaved,
    bool? secureStorageAvailable,
    bool? careerAuthorized,
    PlatformAuthState? careerState,
    bool? pending,
  }) {
    return UnifiedAuthSnapshot(
      account: account ?? this.account,
      my: my ?? this.my,
      v: v ?? this.v,
      passwordsShared: passwordsShared ?? this.passwordsShared,
      credentialSaved: credentialSaved ?? this.credentialSaved,
      secureStorageAvailable:
          secureStorageAvailable ?? this.secureStorageAvailable,
      careerAuthorized: careerAuthorized ?? this.careerAuthorized,
      careerState: careerState ?? this.careerState,
      pending: pending ?? this.pending,
    );
  }
}

/// 学号脱敏：遮挡中间 6 位，露出末 2 位。
String maskAccount(String account) {
  final trimmed = account.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.length <= 2) return trimmed;
  final suffix = trimmed.substring(trimmed.length - 2);
  if (trimmed.length <= 8) {
    return '${'*' * (trimmed.length - 2)}$suffix';
  }
  final prefix = trimmed.substring(0, trimmed.length - 8);
  return '$prefix******$suffix';
}

/// 认证生命周期策略（七天统一重新认证）。
///
/// 以数智人大**实际登录成功时间**为基准，按真实经过时长计算 168 小时，
/// 避免按自然日做减法导致认证时间提前。
class AuthPolicy {
  AuthPolicy._();

  /// 主动授权刷新窗口起点：5 天 = 120 小时。
  static const Duration autoRefreshLead = Duration(hours: 120);

  /// 第一次到期前提醒：6 天 = 144 小时（与 [AuthReminderService] 共用）。
  static const Duration reminderLead = Duration(hours: 144);

  /// 第二次到期前提醒：6.5 天 = 156 小时（与 [AuthReminderService] 共用）。
  static const Duration lateReminderLead = Duration(hours: 156);

  /// 重新认证周期：7 天 = 168 小时。
  static const Duration reauthInterval = Duration(days: 7);

  /// 强制重新登录迁移版本号（从 148 版本起，无论全新安装还是增量更新，
  /// 都必须清空旧登录状态并完整重新走一次职业功能选择及数智登录流程）。
  static const int requiredAuthMigrationBuild = 148;

  /// 预计凭据有效期（约 7 天），仅用于文案说明。
  static const Duration credentialLifetime = Duration(days: 7);

  /// 预留缓冲（约 24 小时）。
  static const Duration buffer = Duration(hours: 24);

  /// 由当前周期基准时间计算下次主动刷新时间（+120 小时）。
  static DateTime autoRefreshDueAt(DateTime lastActiveAuthUtc) =>
      lastActiveAuthUtc.toUtc().add(autoRefreshLead);

  /// 由最近一次有效认证时间计算下次要求重新认证的时间（+168 小时）。
  static DateTime nextReauthAt(DateTime lastActiveAuthUtc) =>
      lastActiveAuthUtc.toUtc().add(reauthInterval);

  /// 判定是否已经到期需要重新认证。
  ///
  /// [nowUtc] 允许注入以便测试。
  static bool isReauthDue(DateTime? lastActiveAuthUtc, {DateTime? nowUtc}) {
    if (lastActiveAuthUtc == null) return true;
    final now = (nowUtc ?? DateTime.now()).toUtc();
    return !now.isBefore(nextReauthAt(lastActiveAuthUtc));
  }
}

/// 平台验证码下发结果。
class AuthCaptchaResult {
  const AuthCaptchaResult({
    required this.platform,
    required this.captchaId,
    required this.imageDataUrl,
    required this.required,
  });

  final AuthPlatform platform;

  /// 与本次验证码绑定的会话 id；登录时必须原样回传。
  final String captchaId;

  /// `data:image/jpeg;base64,...` 形式的图片。
  final String imageDataUrl;

  /// 该平台当前是否要求验证码。
  final bool required;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'platform': platform.name,
    'captcha_id': captchaId,
    'image': imageDataUrl,
    'required': required,
  };
}

/// 单个平台的登录结果。
class PlatformLoginResult {
  const PlatformLoginResult({
    required this.platform,
    required this.ok,
    this.error,
    this.state = PlatformAuthState.signedOut,
  });

  /// 成功结果。
  const PlatformLoginResult.ok(this.platform)
    : ok = true,
      error = null,
      state = PlatformAuthState.authenticated;

  /// 失败结果。
  const PlatformLoginResult.failed(
    this.platform,
    this.error, {
    this.state = PlatformAuthState.signedOut,
  }) : ok = false;

  final AuthPlatform platform;
  final bool ok;
  final UnifiedAuthError? error;
  final PlatformAuthState state;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'platform': platform.name,
    'ok': ok,
    'state': state.name,
    if (error != null) ...<String, dynamic>{
      'error_kind': error!.kind.name,
      'message': error!.userMessage,
      'captcha_required': error!.kind.needsFreshCaptcha,
    },
  };
}

/// 统一登录结果（可能部分成功）。
class UnifiedLoginResult {
  const UnifiedLoginResult({
    required this.my,
    required this.v,
    required this.snapshot,
    this.credentialWarning,
  });

  final PlatformLoginResult my;
  final PlatformLoginResult v;
  final UnifiedAuthSnapshot snapshot;

  /// 安全存储不可用等非致命提示。
  final String? credentialWarning;

  /// 是否两个平台都成功。
  bool get allOk => my.ok && v.ok;
  bool get teachingCommitted => my.ok;

  /// 是否至少一个平台成功（仅用于展示错误）。
  bool get anyOk => my.ok || v.ok;

  /// 失败列表。
  List<PlatformLoginResult> get failures =>
      <PlatformLoginResult>[my, v].where((r) => !r.ok).toList();

  Map<String, dynamic> toJson() => <String, dynamic>{
    'success': teachingCommitted,
    'teaching_committed': teachingCommitted,
    'partial': anyOk && !allOk,
    'my': my.toJson(),
    'v': v.toJson(),
    if (credentialWarning != null) 'credential_warning': credentialWarning,
    'account': snapshot.account,
    'needs_reauth': snapshot.needsReauth,
    'next_reauth_utc': snapshot.my.nextReauthUtc?.toIso8601String(),
  };
}

/// 统一认证状态在 settings.json 中的持久化结构（不含任何密码/令牌）。
class UnifiedAuthRecord {
  const UnifiedAuthRecord({
    this.account = '',
    this.passwordsShared = true,
    this.lastActiveAuthUtc,
    this.lastUserAuthUtc,
    this.mySessionSaved = false,
    this.careerEnabled = false,
    this.vSessionSaved = false,
    this.careerAuthorized = false,
    this.lastReminderCycle,
    this.lastReminderUtc,
    this.lastAutoRefreshUtc,
    this.lastAutoRefreshOkUtc,
    this.autoRefreshCycle,
    this.migratedLegacy = false,
    this.myLoginMode = 'cas',
  });

  final String account;
  final bool passwordsShared;

  /// 当前滚动认证周期基准时间（UTC）。
  ///
  /// 用户主动登录成功与 120 小时授权刷新成功都会更新本字段；
  /// 第 120/144/156/168 小时的业务节点全部基于此时间计算。
  final DateTime? lastActiveAuthUtc;

  /// 最近一次用户主动登录成功时间（UTC），用于保留历史语义。
  final DateTime? lastUserAuthUtc;

  final bool mySessionSaved;
  final bool careerEnabled;
  final bool vSessionSaved;
  final bool careerAuthorized;

  /// 已提醒过的认证周期标识（ISO8601 的 lastActiveAuthUtc），用于去重。
  final String? lastReminderCycle;

  /// 最近一次重新登录提醒的时间（UTC），用于区分两次到期前提醒。
  final DateTime? lastReminderUtc;

  /// 最近一次自动刷新尝试时间（UTC）。
  final DateTime? lastAutoRefreshUtc;

  /// 最近一次自动刷新成功时间（UTC）。
  final DateTime? lastAutoRefreshOkUtc;

  /// 最近一次自动刷新尝试所属的认证周期标识（幂等键）。
  final String? autoRefreshCycle;

  /// 旧版本凭据是否已完成迁移。
  final bool migratedLegacy;

  /// 数智人大实际使用的登录方式（cas / jw / vruc）。
  final String myLoginMode;

  /// 下次要求重新认证的时间。
  DateTime? get nextReauthUtc => lastActiveAuthUtc == null
      ? null
      : AuthPolicy.nextReauthAt(lastActiveAuthUtc!);

  /// 下次主动刷新的时间。
  DateTime? get nextAutoRefreshUtc => lastActiveAuthUtc == null
      ? null
      : AuthPolicy.autoRefreshDueAt(lastActiveAuthUtc!);

  /// 当前周期标识。
  String? get cycleId => lastActiveAuthUtc?.toUtc().toIso8601String();

  UnifiedAuthRecord copyWith({
    String? account,
    bool? passwordsShared,
    DateTime? lastActiveAuthUtc,
    DateTime? lastUserAuthUtc,
    bool? mySessionSaved,
    bool? careerEnabled,
    bool? vSessionSaved,
    bool? careerAuthorized,
    String? lastReminderCycle,
    DateTime? lastReminderUtc,
    DateTime? lastAutoRefreshUtc,
    DateTime? lastAutoRefreshOkUtc,
    String? autoRefreshCycle,
    bool? migratedLegacy,
    String? myLoginMode,
    bool clearLastActiveAuth = false,
    bool clearLastUserAuth = false,
    bool clearLastReminder = false,
    bool clearAutoRefreshCycle = false,
  }) {
    return UnifiedAuthRecord(
      account: account ?? this.account,
      passwordsShared: passwordsShared ?? this.passwordsShared,
      lastActiveAuthUtc: clearLastActiveAuth
          ? null
          : (lastActiveAuthUtc ?? this.lastActiveAuthUtc),
      lastUserAuthUtc: clearLastUserAuth
          ? null
          : (lastUserAuthUtc ?? this.lastUserAuthUtc),
      mySessionSaved: mySessionSaved ?? this.mySessionSaved,
      careerEnabled: careerEnabled ?? this.careerEnabled,
      vSessionSaved: vSessionSaved ?? this.vSessionSaved,
      careerAuthorized: careerAuthorized ?? this.careerAuthorized,
      lastReminderCycle: clearLastReminder
          ? null
          : (lastReminderCycle ?? this.lastReminderCycle),
      lastReminderUtc: clearLastReminder
          ? null
          : (lastReminderUtc ?? this.lastReminderUtc),
      lastAutoRefreshUtc: lastAutoRefreshUtc ?? this.lastAutoRefreshUtc,
      lastAutoRefreshOkUtc: lastAutoRefreshOkUtc ?? this.lastAutoRefreshOkUtc,
      autoRefreshCycle: clearAutoRefreshCycle
          ? null
          : (autoRefreshCycle ?? this.autoRefreshCycle),
      migratedLegacy: migratedLegacy ?? this.migratedLegacy,
      myLoginMode: myLoginMode ?? this.myLoginMode,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'account': account,
    'passwords_shared': passwordsShared,
    'last_active_auth_utc': lastActiveAuthUtc?.toUtc().toIso8601String(),
    'last_user_auth_utc': lastUserAuthUtc?.toUtc().toIso8601String(),
    'my_session_saved': mySessionSaved,
    'career_enabled': careerEnabled,
    'v_session_saved': vSessionSaved,
    'career_authorized': careerAuthorized,
    'last_reminder_cycle': lastReminderCycle,
    'last_reminder_utc': lastReminderUtc?.toUtc().toIso8601String(),
    'last_auto_refresh_utc': lastAutoRefreshUtc?.toUtc().toIso8601String(),
    'last_auto_refresh_ok_utc': lastAutoRefreshOkUtc?.toUtc().toIso8601String(),
    'auto_refresh_cycle': autoRefreshCycle,
    'migrated_legacy': migratedLegacy,
    'my_login_mode': myLoginMode,
  };

  factory UnifiedAuthRecord.fromJson(Map<String, dynamic> json) {
    DateTime? parse(Object? raw) {
      if (raw is! String || raw.trim().isEmpty) return null;
      return DateTime.tryParse(raw)?.toUtc();
    }

    return UnifiedAuthRecord(
      account: json['account']?.toString() ?? '',
      passwordsShared: json['passwords_shared'] != false,
      lastActiveAuthUtc: parse(json['last_active_auth_utc']),
      lastUserAuthUtc: parse(json['last_user_auth_utc']),
      mySessionSaved: json['my_session_saved'] == true,
      careerEnabled: json['career_enabled'] == true,
      vSessionSaved: json['v_session_saved'] == true,
      careerAuthorized: json['career_authorized'] == true,
      lastReminderCycle: json['last_reminder_cycle']?.toString(),
      lastReminderUtc: parse(json['last_reminder_utc']),
      lastAutoRefreshUtc: parse(json['last_auto_refresh_utc']),
      lastAutoRefreshOkUtc: parse(json['last_auto_refresh_ok_utc']),
      autoRefreshCycle: json['auto_refresh_cycle']?.toString(),
      migratedLegacy: json['migrated_legacy'] == true,
      myLoginMode: (json['my_login_mode']?.toString().isNotEmpty ?? false)
          ? json['my_login_mode'].toString()
          : 'cas',
    );
  }

  /// 解析 settings.json 中的 `unified_auth` 字段。
  static UnifiedAuthRecord fromJsonString(Object? raw) {
    if (raw is Map) {
      return UnifiedAuthRecord.fromJson(
        raw.map((k, v) => MapEntry(k.toString(), v)),
      );
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return UnifiedAuthRecord.fromJson(
            decoded.map((k, v) => MapEntry(k.toString(), v)),
          );
        }
      } catch (_) {}
    }
    return const UnifiedAuthRecord();
  }
}
