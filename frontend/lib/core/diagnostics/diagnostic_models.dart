/// 开发者诊断模块的数据模型。
library;

/// 检查类型：决定是否允许纳入批量检查。
enum DiagnosticKind {
  /// 本地只读检查（状态读取、配置检查、纯计算）
  localCheck,

  /// 无副作用的内存模拟测试
  simulation,

  /// 受支持的只读网络检查（不纳入默认批量检查）
  networkCheck,

  /// 实际操作（可能产生通知或外部消息），禁止纳入批量检查
  liveAction,

  /// 界面预览（不纳入默认批量检查）
  uiPreview,
}

extension DiagnosticKindLabel on DiagnosticKind {
  String get label => switch (this) {
    DiagnosticKind.localCheck => '只读检查',
    DiagnosticKind.simulation => '模拟测试',
    DiagnosticKind.networkCheck => '网络检查',
    DiagnosticKind.liveAction => '实际操作',
    DiagnosticKind.uiPreview => '界面预览',
  };
}

/// 单项检查的执行状态。
enum DiagnosticStatus {
  idle,
  running,
  passed,
  failed,
  needsConfig,
  noData,
  skipped,
  unsupported,
  cancelled,
}

/// 单次检查结果。
class DiagnosticResult {
  const DiagnosticResult({
    required this.status,
    required this.summary,
    required this.durationMs,
    required this.executedAt,
    this.detail,
    this.suggestion,
  });

  final DiagnosticStatus status;
  final String summary;
  final int durationMs;
  final DateTime executedAt;
  final String? detail;
  final String? suggestion;

  bool get isOk => status == DiagnosticStatus.passed;
  bool get isFailure => status == DiagnosticStatus.failed;
  bool get isSkippedLike =>
      status == DiagnosticStatus.skipped ||
      status == DiagnosticStatus.unsupported ||
      status == DiagnosticStatus.needsConfig ||
      status == DiagnosticStatus.noData ||
      status == DiagnosticStatus.cancelled;
}

/// 一项可注册的诊断检查定义。
class DiagnosticItem {
  const DiagnosticItem({
    required this.id,
    required this.category,
    required this.title,
    required this.kind,
    required this.run,
    this.moduleFilter,
  });

  final String id;
  final String category;
  final String title;
  final DiagnosticKind kind;
  final String? moduleFilter;
  final Future<DiagnosticResult> Function() run;

  bool get batchAllowed =>
      kind == DiagnosticKind.localCheck || kind == DiagnosticKind.simulation;
}
