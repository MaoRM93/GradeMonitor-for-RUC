/// 认证周期 120 小时主动刷新的纯函数判定与结果模型。
///
/// 零网络、零存储依赖，便于独立单测与前后台共用。
library;

import 'package:grademonitor/backend/auth/unified_auth_models.dart';

/// 一次主动刷新判定的结论。
enum AutoRefreshDecision {
  /// 未登录或账号已切换，不执行刷新。
  signedOut,

  /// 已满 168 小时，交给原有 7 天到期流程处理。
  expired,

  /// 当前认证周期已经尝试过主动刷新，不重复尝试。
  alreadyTried,

  /// 未满 120 小时，尚未进入刷新窗口。
  tooEarly,

  /// 处于 [120h, 168h) 窗口且本周期尚未尝试，可执行一次刷新。
  due,
}

/// 一次主动刷新执行的最终状态。
enum AutoRefreshStatus {
  /// 主平台刷新成功，认证周期已按实际成功时间重置。
  refreshed,

  /// 未满足触发条件或被并发锁跳过，未发起网络请求。
  skipped,

  /// 明确离线或网络不可达，未消耗本周期刷新机会，可稍后补偿。
  offline,

  /// 刷新失败（非离线），本周期不再主动重试，沿用旧的 6/6.5/7 天流程。
  failed,

  /// 需要用户交互（验证码、密码错误、账号锁定等），沿用原有人工认证流程。
  interactionRequired,
}

/// 主动刷新的结构化结果。
class AutoRefreshResult {
  const AutoRefreshResult({
    required this.status,
    this.decision,
    this.errorKind,
    this.reason,
    this.completedAtUtc,
    this.vRefreshed,
  });

  final AutoRefreshStatus status;
  final AutoRefreshDecision? decision;
  final String? errorKind;
  final String? reason;
  final DateTime? completedAtUtc;

  /// 若本次启用了职业授权且主平台成功，记录辅助平台（微人大）是否同时刷新成功。
  final bool? vRefreshed;

  @override
  String toString() =>
      'AutoRefreshResult(${status.name}'
      '${decision == null ? '' : ', decision=${decision!.name}'}'
      '${errorKind == null ? '' : ', errorKind=$errorKind'}'
      '${reason == null ? '' : ', reason=$reason'}'
      '${vRefreshed == null ? '' : ', vRefreshed=$vRefreshed'})';
}

/// 评估当前认证记录是否应触发 120 小时主动刷新。
///
/// 窗口语义：
/// - `< 120h` → [AutoRefreshDecision.tooEarly]
/// - `[120h, 168h)` 且本周期未尝试 → [AutoRefreshDecision.due]
/// - `[120h, 168h)` 且本周期已尝试 → [AutoRefreshDecision.alreadyTried]
/// - `>= 168h` → [AutoRefreshDecision.expired]
AutoRefreshDecision evaluateAutoRefresh(
  UnifiedAuthRecord record, {
  required DateTime nowUtc,
  String? activeUsername,
}) {
  final last = record.lastActiveAuthUtc;
  if (record.account.isEmpty || last == null) {
    return AutoRefreshDecision.signedOut;
  }
  if (activeUsername != null &&
      activeUsername.isNotEmpty &&
      activeUsername != record.account) {
    return AutoRefreshDecision.signedOut;
  }
  final now = nowUtc.toUtc();
  if (AuthPolicy.isReauthDue(last, nowUtc: now)) {
    return AutoRefreshDecision.expired;
  }
  final cycle = record.cycleId;
  if (cycle != null && record.autoRefreshCycle == cycle) {
    return AutoRefreshDecision.alreadyTried;
  }
  if (now.isBefore(AuthPolicy.autoRefreshDueAt(last))) {
    return AutoRefreshDecision.tooEarly;
  }
  return AutoRefreshDecision.due;
}
