/// 签到码解析：只接受学校官方 HTTPS 活动详情地址或纯数字活动编号。
///
/// 绝不自动访问任意链接，也不从二维码内容中猜测活动名称。
library;

/// 解析得到的码类型。
enum CheckinCodeKind {
  /// 官方活动详情地址（HTTPS，xwzx.ruc.edu.cn/campus#/activity/partakedetail/{aid}/show）。
  officialUrl,

  /// 纯数字活动编号（仍须用户在官方流程中确认活动关联）。
  aid,

  /// 未知或不安全的内容。
  unknown,
}

/// 解析结果。未知内容不携带任何可执行信息。
class CheckinCodeParseResult {
  const CheckinCodeParseResult._({
    required this.kind,
    required this.rawPayload,
    this.aid,
    this.uri,
    this.reason,
  });

  final CheckinCodeKind kind;

  /// 原始码内容，仅用于去重与展示，不应写入日志。
  final String rawPayload;

  /// 提取到的纯数字活动编号；未知时为 null。
  final String? aid;

  /// 规范化后的官方 HTTPS 地址；未知时为 null。
  final Uri? uri;

  /// 拒绝原因代码（稳定、可测试）。
  final CheckinCodeReason? reason;

  bool get isOfficial => kind == CheckinCodeKind.officialUrl;

  bool get isRecognized => kind != CheckinCodeKind.unknown;
}

/// 未知格式的细分原因。
enum CheckinCodeReason {
  empty,
  notOfficialHost,
  insecureScheme,
  unsupportedScheme,
  missingActivityId,
  unsupportedPath,
  unsupportedContent,
}

/// 学校官方活动域名、路径与路由格式。
class CheckinOfficial {
  CheckinOfficial._();

  static const String host = 'xwzx.ruc.edu.cn';
  static const String campusPath = '/campus';

  /// 纯数字 [aid] 构造官方详情地址；非法编号返回 null。
  static Uri? activityUri(String aid) {
    if (!RegExp(r'^[0-9]{1,12}$').hasMatch(aid)) return null;
    return Uri.parse('https://$host$campusPath#/activity/partakedetail/$aid/show');
  }
}

/// 解析器。无状态，可直接调用 [parse]。
class CheckinCodeParser {
  CheckinCodeParser._();

  static final RegExp _aidRe = RegExp(r'^[0-9]{1,12}$');
  static final RegExp _hashRouteRe =
      RegExp(r'^/activity/partakedetail/([0-9]{1,12})/show/?$');
  static final RegExp _banRe = RegExp(
    r'^(javascript|data|file|vbscript)[ \t]*:',
    caseSensitive: false,
  );

  static CheckinCodeParseResult _reject(
    String payload,
    CheckinCodeReason reason,
  ) =>
      CheckinCodeParseResult._(
        kind: CheckinCodeKind.unknown,
        rawPayload: payload,
        reason: reason,
      );

  /// 尝试把二维码文本解析为官方活动码。
  static CheckinCodeParseResult parse(String payload) {
    final trimmed = payload.trim();
    if (trimmed.isEmpty) return _reject(payload, CheckinCodeReason.empty);
    if (_aidRe.hasMatch(trimmed)) {
      return CheckinCodeParseResult._(
        kind: CheckinCodeKind.aid,
        rawPayload: payload,
        aid: trimmed,
        uri: CheckinOfficial.activityUri(trimmed),
      );
    }
    if (_banRe.hasMatch(trimmed)) {
      return _reject(payload, CheckinCodeReason.unsupportedScheme);
    }
    final Uri uri;
    try {
      uri = Uri.parse(trimmed);
    } on FormatException {
      return _reject(payload, CheckinCodeReason.unsupportedContent);
    }
    if (!uri.hasScheme) {
      // 无 scheme 的字符串不是纯 aid，不猜。
      return _reject(payload, CheckinCodeReason.unsupportedContent);
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https') {
      return _reject(
        payload,
        scheme == 'http'
            ? CheckinCodeReason.insecureScheme
            : CheckinCodeReason.unsupportedScheme,
      );
    }
    // 用户信息（user@host）与显式非默认端口一律拒绝，避免伪装。
    if (uri.userInfo.isNotEmpty || uri.host.toLowerCase() != CheckinOfficial.host) {
      return _reject(payload, CheckinCodeReason.notOfficialHost);
    }
    if (uri.hasPort && uri.port != 443) {
      return _reject(payload, CheckinCodeReason.notOfficialHost);
    }
    if (uri.path != CheckinOfficial.campusPath && uri.path != '/campus/') {
      return _reject(payload, CheckinCodeReason.unsupportedPath);
    }
    final match = _hashRouteRe.firstMatch(uri.fragment);
    if (match == null) {
      final fragment = uri.fragment;
      final looksLikeActivity = fragment.contains('/activity/');
      return _reject(
        payload,
        looksLikeActivity
            ? CheckinCodeReason.missingActivityId
            : CheckinCodeReason.unsupportedPath,
      );
    }
    final aid = match.group(1)!;
    // 官方入口地址允许带 query（如来源参数），但最终只使用规范地址。
    return CheckinCodeParseResult._(
      kind: CheckinCodeKind.officialUrl,
      rawPayload: payload,
      aid: aid,
      uri: CheckinOfficial.activityUri(aid),
    );
  }
}
