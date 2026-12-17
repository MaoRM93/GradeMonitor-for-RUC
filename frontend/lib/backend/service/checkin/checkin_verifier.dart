/// 签到状态校验：识别 ≠ 签到成功。
///
/// CheckinVerifier 本身不访问网络。它只做本地判定；真实官方签到需要注入
/// CheckinGateway，并且必须显式开启 nativeWriteVerified。默认仅打开官方流程。
library;

/// 结构化签到状态。
enum CheckinStatus {
  /// 尚未签到，且本地信息不足以判断是否可签。
  notSigned,

  /// 可签到但尚未。
  ready,

  /// 官方记录显示已签到。
  signed,

  /// 官方确认签到成功（唯一能展示签到成功的状态）。
  success,

  /// 活动已过期。
  expired,

  /// 活动尚未开始。
  notStarted,

  /// 未报名。
  notRegistered,

  /// 登录过期，需要重新登录。
  sessionExpired,

  /// 网络异常。
  networkError,

  /// 当前客户端不支持原生签到。
  unsupported,

  /// 信息不足或未知。
  unknown,
}

/// 签到判定输入上下文。时间均可为空（未知）。
class CheckinContext {
  const CheckinContext({
    required this.now,
    this.activityStart,
    this.activityEnd,
    this.signStart,
    this.signEnd,
    this.registered,
    this.alreadySigned,
    this.sessionValid,
    this.serverReachable,
    this.nativeSupported,
  });

  /// 本地当前时间（或注入的假时钟）。
  final DateTime now;

  /// 活动起止时间（官方详情）。
  final DateTime? activityStart;
  final DateTime? activityEnd;

  /// 签到开放时间（若官方提供）。
  final DateTime? signStart;
  final DateTime? signEnd;

  /// 用户是否已报名；null 表示未知。
  final bool? registered;

  /// 官方状态是否显示已签到；null 表示未知。
  final bool? alreadySigned;

  /// 登录态是否有效；null 表示未知。
  final bool? sessionValid;

  /// 服务是否可达；null 表示未知。
  final bool? serverReachable;

  /// 原生签到是否受支持且有已验证实现。
  final bool? nativeSupported;
}

/// 校验结果。
class CheckinVerification {
  const CheckinVerification({
    required this.status,
    required this.message,
    this.recognized = true,
    this.aid,
    this.canOpenOfficialFlow = false,
    this.officialUri,
    this.nativeWriteVerified = false,
    this.nativeWriteExecuted = false,
  });

  final CheckinStatus status;
  final String message;

  /// 是否识别到官方签到码。
  final bool recognized;
  final String? aid;

  /// 是否允许打开官方签到流程（需要用户确认）。
  final bool canOpenOfficialFlow;
  final Uri? officialUri;

  /// 原生签到默认关闭；只有 lead 接入独立开关并验证后才为 true。
  final bool nativeWriteVerified;

  /// 是否已通过网关真正执行过原生写操作。
  final bool nativeWriteExecuted;

  /// 只有官方确认后才是成功。
  bool get isSuccess => status == CheckinStatus.success;
}

/// 网关返回的官方确认。
class CheckinOfficialConfirmation {
  const CheckinOfficialConfirmation({
    required this.status,
    this.message,
    this.serverNow,
  });

  final CheckinStatus status;
  final String? message;
  final DateTime? serverNow;
}

/// 可注入的官方签到网关（真实实现由 lead 接入官方流程，测试用假网关）。
abstract class CheckinGateway {
  /// 提交签到。返回官方确认后的状态；网络错误返回 networkError，
  /// 登录过期返回 sessionExpired。
  Future<CheckinOfficialConfirmation> submit({
    required String aid,
    required String rawCode,
  });
}

/// 官方签到动作抽象（便于测试与解耦）。
class CheckinVerifier {
  CheckinVerifier({
    this.gateway,
    this.nativeWriteVerified = false,
    this.clockSkewTolerance = const Duration(minutes: 2),
  });

  final CheckinGateway? gateway;

  /// 首版默认关闭：只打开官方 URL，不执行原生写请求。
  final bool nativeWriteVerified;

  /// 允许的本地时钟偏差；用于过期/未开始判断，避免临界误判。
  final Duration clockSkewTolerance;

  static const String recognizedMessage = '已识别';
  static const String openOfficialMessage = '请确认进入官方签到流程';

  static final RegExp _aidPattern = RegExp(r'^[0-9]{1,12}$');

  /// 仅基于本地信息的判定（同步、离线）。
  CheckinVerification evaluateLocal({
    required String officialAid,
    required Uri officialUri,
    required CheckinContext context,
  }) {
    if (context.sessionValid == false) {
      return CheckinVerification(
        status: CheckinStatus.sessionExpired,
        message: '登录已过期，请重新登录',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    if (context.serverReachable == false) {
      return CheckinVerification(
        status: CheckinStatus.networkError,
        message: '网络异常，无法确认签到状态',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    if (context.alreadySigned == true) {
      return CheckinVerification(
        status: CheckinStatus.signed,
        message: '官方记录显示已签到',
        aid: officialAid,
        officialUri: officialUri,
        canOpenOfficialFlow: true,
      );
    }
    if (context.registered == false) {
      return CheckinVerification(
        status: CheckinStatus.notRegistered,
        message: '未报名该活动',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    final now = context.now;
    final tol = clockSkewTolerance;
    final start = context.activityStart;
    if (start != null && now.add(tol).isBefore(start)) {
      return CheckinVerification(
        status: CheckinStatus.notStarted,
        message: '活动尚未开始',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    final end = context.activityEnd;
    if (end != null && now.subtract(tol).isAfter(end)) {
      return CheckinVerification(
        status: CheckinStatus.expired,
        message: '活动已过期',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    final signStart = context.signStart;
    if (signStart != null && now.add(tol).isBefore(signStart)) {
      return CheckinVerification(
        status: CheckinStatus.notStarted,
        message: '签到尚未开始',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    final signEnd = context.signEnd ?? end;
    if (signEnd != null && now.subtract(tol).isAfter(signEnd)) {
      return CheckinVerification(
        status: CheckinStatus.expired,
        message: '签到已截止',
        aid: officialAid,
        officialUri: officialUri,
      );
    }
    if (context.registered == true &&
        ((start != null && end != null) || (start == null && end == null))) {
      return CheckinVerification(
        status: CheckinStatus.ready,
        message: '可签到',
        aid: officialAid,
        officialUri: officialUri,
        canOpenOfficialFlow: true,
      );
    }
    return CheckinVerification(
      status: CheckinStatus.notSigned,
      message: '尚未签到',
      aid: officialAid,
      officialUri: officialUri,
      canOpenOfficialFlow: true,
    );
  }

  /// 完整校验：先本地判定；若开启已验证的原生写并注入网关，才调用官方网关。
  /// confirm 必须为 true 才进行写操作；否则只返回本地判定。
  Future<CheckinVerification> verify({
    required String aid,
    required Uri officialUri,
    required CheckinContext context,
    String rawCode = '',
    bool confirm = false,
  }) async {
    if (!_aidPattern.hasMatch(aid)) {
      return const CheckinVerification(
        status: CheckinStatus.unknown,
        message: '无法确认活动',
        recognized: false,
      );
    }
    final local = evaluateLocal(
      officialAid: aid,
      officialUri: officialUri,
      context: context,
    );
    if (context.nativeSupported == false && local.status == CheckinStatus.ready) {
      return CheckinVerification(
        status: CheckinStatus.unsupported,
        message: '当前平台不支持原生签到',
        aid: aid,
        officialUri: officialUri,
        canOpenOfficialFlow: local.canOpenOfficialFlow,
        nativeWriteVerified: false,
      );
    }
    if (!nativeWriteVerified || gateway == null || !confirm) {
      return local;
    }
    if (local.status == CheckinStatus.expired ||
        local.status == CheckinStatus.notStarted ||
        local.status == CheckinStatus.notRegistered ||
        local.status == CheckinStatus.sessionExpired ||
        local.status == CheckinStatus.networkError ||
        local.status == CheckinStatus.signed) {
      return local;
    }
    try {
      final confirmation = await gateway!.submit(aid: aid, rawCode: rawCode);
      final status = confirmation.status;
      return CheckinVerification(
        status: status,
        message: confirmation.message ?? _messageFor(status),
        aid: aid,
        officialUri: officialUri,
        canOpenOfficialFlow: status != CheckinStatus.success,
        nativeWriteVerified: true,
        nativeWriteExecuted: true,
      );
    } on Object {
      return CheckinVerification(
        status: CheckinStatus.networkError,
        message: '网络异常，无法确认签到状态',
        aid: aid,
        officialUri: officialUri,
        canOpenOfficialFlow: true,
        nativeWriteVerified: true,
        nativeWriteExecuted: true,
      );
    }
  }

  static String _messageFor(CheckinStatus status) => switch (status) {
        CheckinStatus.success => '官方已确认签到成功',
        CheckinStatus.signed => '官方记录显示已签到',
        CheckinStatus.expired => '签到已截止',
        CheckinStatus.notStarted => '签到尚未开始',
        CheckinStatus.notRegistered => '未报名该活动',
        CheckinStatus.sessionExpired => '登录已过期，请重新登录',
        CheckinStatus.networkError => '网络异常，无法确认签到状态',
        CheckinStatus.unsupported => '当前平台不支持',
        CheckinStatus.notSigned => '尚未签到',
        CheckinStatus.ready => '可签到',
        CheckinStatus.unknown => '无法确认签到状态',
      };
}

/// 默认校验器：原生签到关闭。
CheckinVerifier defaultCheckinVerifier() => CheckinVerifier();
