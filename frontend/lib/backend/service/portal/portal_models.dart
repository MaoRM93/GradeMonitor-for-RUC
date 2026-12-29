/// 校园服务门户模型、URL 安全策略与 Cookie 桥接校验规则。
library;

import 'package:grademonitor/backend/utils/http_session.dart';

/// 单个校园服务门户入口。
class PortalEntry {
  const PortalEntry({
    required this.id,
    required this.stableKey,
    required this.source,
    required this.sourceLabel,
    required this.serviceNumber,
    this.appId,
    this.portalId,
    required this.group,
    required this.category,
    required this.fullCategory,
    required this.batch,
    required this.name,
    required this.department,
    required this.mode,
    required this.isOffline,
    required this.applyUserScope,
    required this.campus,
    required this.primaryUrl,
    required this.rawUrl,
    required this.guideUrl,
    required this.host,
    required this.isExternal,
    required this.isHttpSource,
    this.isAllow,
    this.isOpen,
    this.denyReason = '',
    required this.iconAsset,
    required this.iconSha256,
    this.requiresInSiteSelect = false,
    this.inSitePathHint = '',
    this.mergedTargetId = '',
    this.excludedReason = '',
    this.nativeRoute = '',
    this.defaultHidden = false,
    this.sortInitial = '#',
    this.iconFillMode = 'plate',
  });

  final String id;
  final String stableKey;
  final String source; // 'mgmt' | 'hall'
  final String sourceLabel;
  final String serviceNumber;
  final int? appId;
  final int? portalId;
  final String group; // '学习' | '预约'
  final String category;
  final String fullCategory;
  final String batch; // '核心' | '扩展' | '条件'
  final String name;
  final String department;
  final String mode;
  final bool isOffline;
  final String applyUserScope;
  final String campus; // '全校' | '中关村' | '通州'
  final String primaryUrl;
  final String rawUrl;
  final String guideUrl;
  final String host;
  final bool isExternal;
  final bool isHttpSource;
  final bool? isAllow;
  final bool? isOpen;
  final String denyReason;
  final String iconAsset;
  final String iconSha256;
  final bool requiresInSiteSelect;
  final String inSitePathHint;
  final String mergedTargetId;
  final String excludedReason;
  final String nativeRoute;
  final bool defaultHidden;
  final String sortInitial;
  final String iconFillMode; // 'cover' | 'plate'

  bool get useCoverIcon => iconFillMode == 'cover';

  bool get isExplicitlyDenied => isAllow == false;
  bool get isExplicitlyClosed => isOpen == false;
  bool get isPermissionUnknown => isAllow == null;
  bool get isOpenUnknown => isOpen == null;
  bool get isExcludedFromUndergrad => excludedReason.isNotEmpty;
  bool get isMergedDuplicate => mergedTargetId.isNotEmpty;

  /// 是否允许用户从前端点击发起访问。
  /// 未知权限不会直接宣称“已允许”，但仍允许只读核验；明确拒绝则禁止发起。
  bool get canAttemptOpen =>
      !isExplicitlyDenied && !isExplicitlyClosed && primaryUrl.isNotEmpty;

  PortalEntry copyWith({
    bool? isAllow,
    bool? isOpen,
    String? denyReason,
    String? primaryUrl,
    String? guideUrl,
  }) {
    return PortalEntry(
      id: id,
      stableKey: stableKey,
      source: source,
      sourceLabel: sourceLabel,
      serviceNumber: serviceNumber,
      appId: appId,
      portalId: portalId,
      group: group,
      category: category,
      fullCategory: fullCategory,
      batch: batch,
      name: name,
      department: department,
      mode: mode,
      isOffline: isOffline,
      applyUserScope: applyUserScope,
      campus: campus,
      primaryUrl: primaryUrl ?? this.primaryUrl,
      rawUrl: rawUrl,
      guideUrl: guideUrl ?? this.guideUrl,
      host: host,
      isExternal: isExternal,
      isHttpSource: isHttpSource,
      isAllow: isAllow ?? this.isAllow,
      isOpen: isOpen ?? this.isOpen,
      denyReason: denyReason ?? this.denyReason,
      iconAsset: iconAsset,
      iconSha256: iconSha256,
      requiresInSiteSelect: requiresInSiteSelect,
      inSitePathHint: inSitePathHint,
      mergedTargetId: mergedTargetId,
      excludedReason: excludedReason,
      nativeRoute: nativeRoute,
      defaultHidden: defaultHidden,
      sortInitial: sortInitial,
      iconFillMode: iconFillMode,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'stableKey': stableKey,
        'source': source,
        'sourceLabel': sourceLabel,
        'serviceNumber': serviceNumber,
        'appId': appId,
        'portalId': portalId,
        'group': group,
        'category': category,
        'fullCategory': fullCategory,
        'batch': batch,
        'name': name,
        'department': department,
        'mode': mode,
        'isOffline': isOffline,
        'applyUserScope': applyUserScope,
        'campus': campus,
        'primaryUrl': primaryUrl,
        'rawUrl': rawUrl,
        'guideUrl': guideUrl,
        'host': host,
        'isExternal': isExternal,
        'isHttpSource': isHttpSource,
        'isAllow': isAllow,
        'isOpen': isOpen,
        'denyReason': denyReason,
        'iconAsset': iconAsset,
        'iconSha256': iconSha256,
        'requiresInSiteSelect': requiresInSiteSelect,
        'inSitePathHint': inSitePathHint,
        'mergedTargetId': mergedTargetId,
        'excludedReason': excludedReason,
        'nativeRoute': nativeRoute,
        'defaultHidden': defaultHidden,
        'sortInitial': sortInitial,
        'iconFillMode': iconFillMode,
      };

  factory PortalEntry.fromJson(Map<String, dynamic> json) {
    return PortalEntry(
      id: (json['id'] ?? '').toString(),
      stableKey: (json['stableKey'] ?? '').toString(),
      source: (json['source'] ?? '').toString(),
      sourceLabel: (json['sourceLabel'] ?? '').toString(),
      serviceNumber: (json['serviceNumber'] ?? '').toString(),
      appId: (json['appId'] as num?)?.toInt(),
      portalId: (json['portalId'] as num?)?.toInt(),
      group: (json['group'] ?? '').toString(),
      category: (json['category'] ?? '').toString(),
      fullCategory: (json['fullCategory'] ?? '').toString(),
      batch: (json['batch'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      department: (json['department'] ?? '').toString(),
      mode: (json['mode'] ?? '').toString(),
      isOffline: json['isOffline'] == true,
      applyUserScope: (json['applyUserScope'] ?? '').toString(),
      campus: (json['campus'] ?? '全校').toString(),
      primaryUrl: (json['primaryUrl'] ?? '').toString(),
      rawUrl: (json['rawUrl'] ?? '').toString(),
      guideUrl: (json['guideUrl'] ?? '').toString(),
      host: (json['host'] ?? '').toString(),
      isExternal: json['isExternal'] == true,
      isHttpSource: json['isHttpSource'] == true,
      isAllow: json['isAllow'] is bool ? json['isAllow'] as bool : null,
      isOpen: json['isOpen'] is bool ? json['isOpen'] as bool : null,
      denyReason: (json['denyReason'] ?? '').toString(),
      iconAsset: (json['iconAsset'] ?? '').toString(),
      iconSha256: (json['iconSha256'] ?? '').toString(),
      requiresInSiteSelect: json['requiresInSiteSelect'] == true,
      inSitePathHint: (json['inSitePathHint'] ?? '').toString(),
      mergedTargetId: (json['mergedTargetId'] ?? '').toString(),
      excludedReason: (json['excludedReason'] ?? '').toString(),
      nativeRoute: (json['nativeRoute'] ?? '').toString(),
      defaultHidden: json['defaultHidden'] == true,
      sortInitial: (json['sortInitial'] ?? '#').toString().trim().isEmpty
          ? '#'
          : (json['sortInitial'] ?? '#').toString().trim().toUpperCase(),
      iconFillMode: (json['iconFillMode'] ?? 'plate').toString(),
    );
  }
}

/// 门户单来源同步状态。
enum PortalSourceSyncStatus {
  never,
  ok,
  failed,
}

/// 门户目录快照（含账号隔离与分来源新鲜度标记）。
class PortalCatalogSnapshot {
  const PortalCatalogSnapshot({
    required this.account,
    required this.snapshotDate,
    required this.fetchedAtUtc,
    required this.isLiveSynced,
    required this.items,
    this.hallFetchedAtUtc,
    this.mgmtFetchedAtUtc,
    this.hallSyncStatus = PortalSourceSyncStatus.never,
    this.mgmtSyncStatus = PortalSourceSyncStatus.never,
  });

  final String account;
  final String snapshotDate;
  final DateTime fetchedAtUtc;
  final bool isLiveSynced;
  final List<PortalEntry> items;
  final DateTime? hallFetchedAtUtc;
  final DateTime? mgmtFetchedAtUtc;
  final PortalSourceSyncStatus hallSyncStatus;
  final PortalSourceSyncStatus mgmtSyncStatus;

  bool isStale({Duration maxAge = const Duration(hours: 24), DateTime? now}) {
    final current = (now ?? DateTime.now()).toUtc();
    if (hallSyncStatus != PortalSourceSyncStatus.never ||
        mgmtSyncStatus != PortalSourceSyncStatus.never) {
      final hallStale = hallFetchedAtUtc == null ||
          current.difference(hallFetchedAtUtc!.toUtc()) > maxAge;
      final mgmtStale = mgmtFetchedAtUtc == null ||
          current.difference(mgmtFetchedAtUtc!.toUtc()) > maxAge;
      return hallStale || mgmtStale;
    }
    return current.difference(fetchedAtUtc.toUtc()) > maxAge;
  }
}

/// 导航安全判定结果。
enum PortalNavigationDecision {
  /// 可信学校 HTTPS 页面，允许在应用内 WebView 打开。
  allowInApp,

  /// 外部或未知 HTTPS 站点，必须先提示用户再外开浏览器。
  promptExternal,

  /// 拒绝（不安全协议如 HTTP/javascript/file/data 或非法 URL）。
  blockInsecure,
}

/// 门户 URL 安全策略。
class PortalUrlPolicy {
  PortalUrlPolicy._();

  static bool isCampusIntranetIp(String host) {
    final parts = host.trim().split('.');
    if (parts.length != 4) return false;
    final nums = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return false;
      nums.add(n);
    }
    if (nums[0] == 10) return true;
    if (nums[0] == 192 && nums[1] == 168) return true;
    if (nums[0] == 172 && nums[1] >= 16 && nums[1] <= 31) return true;
    return false;
  }

  static bool isTrustedRucHost(String host) {
    final h = host.trim().toLowerCase();
    return h == 'ruc.edu.cn' ||
        h.endsWith('.ruc.edu.cn') ||
        isCampusIntranetIp(h);
  }

  static PortalNavigationDecision evaluate(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return PortalNavigationDecision.blockInsecure;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      return PortalNavigationDecision.blockInsecure;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'javascript' ||
        scheme == 'file' ||
        scheme == 'data' ||
        scheme == 'content' ||
        scheme == 'about' ||
        scheme == 'blob') {
      return PortalNavigationDecision.blockInsecure;
    }
    if (scheme != 'https' && scheme != 'http') {
      return PortalNavigationDecision.blockInsecure;
    }
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return PortalNavigationDecision.blockInsecure;
    // 禁止异常端口访问
    if (uri.hasPort && uri.port != 443) {
      return PortalNavigationDecision.promptExternal;
    }
    if (isTrustedRucHost(host)) {
      return PortalNavigationDecision.allowInApp;
    }
    return PortalNavigationDecision.promptExternal;
  }

  static String displayHost(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) return '';
    return uri.host.toLowerCase();
  }
}

/// WebView Cookie 安全桥接计划。
class PortalCookieBridgePlan {
  const PortalCookieBridgePlan({
    required this.canBridge,
    required this.cookies,
    required this.skippedCount,
    this.reason = '',
  });

  final bool canBridge;
  final List<Map<String, dynamic>> cookies;
  final int skippedCount;
  final String reason;

  /// 允许桥接的必要 CAS/教务主机（绝不把 Cookie 扩散到其他站点）。
  static const Set<String> allowedHosts = <String>{
    'cas.ruc.edu.cn',
    'jw.ruc.edu.cn',
  };

  /// 从 [StoredCookie] 列表筛选满足完整属性与来源约束的 Cookie。
  /// 若发现缺少 RFC 6265 完整属性的旧记录，安全拒绝桥接并说明原因。
  static PortalCookieBridgePlan build(List<StoredCookie> source) {
    if (source.isEmpty) {
      return const PortalCookieBridgePlan(
        canBridge: false,
        cookies: <Map<String, dynamic>>[],
        skippedCount: 0,
        reason: 'no_stored_cookies',
      );
    }

    final payload = <Map<String, dynamic>>[];
    var skipped = 0;
    var incompleteCount = 0;

    for (final c in source) {
      if (c.isExpired || c.value.isEmpty || c.name.isEmpty) {
        skipped++;
        continue;
      }
      final bareDomain = c.domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
      if (!allowedHosts.contains(bareDomain)) {
        skipped++;
        continue;
      }
      if (!c.hasCompleteAttributes) {
        incompleteCount++;
        continue;
      }
      payload.add(<String, dynamic>{
        'originUrl': 'https://$bareDomain',
        'name': c.name,
        'value': c.value,
        'domain': c.domain.toLowerCase(),
        'path': c.path.isEmpty ? '/' : c.path,
        'secure': c.secure,
        'httpOnly': c.httpOnly,
        'hostOnly': c.hostOnly,
        if (c.sameSite != null && c.sameSite!.isNotEmpty) 'sameSite': c.sameSite,
        if (c.expires != null) 'expires': c.expires,
        'attrComplete': true,
      });
    }

    if (payload.isEmpty) {
      return PortalCookieBridgePlan(
        canBridge: false,
        cookies: const <Map<String, dynamic>>[],
        skippedCount: skipped + incompleteCount,
        reason: incompleteCount > 0
            ? 'legacy_incomplete_cookie_attributes'
            : 'no_allowed_cas_cookies',
      );
    }

    return PortalCookieBridgePlan(
      canBridge: true,
      cookies: payload,
      skippedCount: skipped + incompleteCount,
      reason: incompleteCount > 0 ? 'partial_legacy_attributes_skipped' : '',
    );
  }
}
