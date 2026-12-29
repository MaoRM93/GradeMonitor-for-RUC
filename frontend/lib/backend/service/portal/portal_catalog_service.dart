/// 校园服务门户目录与收藏管理服务（按账号严格隔离缓存）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:grademonitor/backend/service/portal/portal_models.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.service.portal.catalog');

class PortalCatalogService {
  PortalCatalogService._();

  static final PortalCatalogService instance = PortalCatalogService._();

  static const String seedAssetPath = 'assets/portal_catalog_seed.json';

  static const String hallCatalogEndpoint =
      'https://my.ruc.edu.cn/sopplus/_web/customized/loadAllServiceApps.jsp'
      '?_p=YXM9MiZwPTEmbT1OJg__&categoryId=&orgId=&modeId=&uniqueIden=&appName=&sortType=default&parentCategoryId=50';
  static const String mgmtCatalogEndpoint =
      'https://my.ruc.edu.cn/sopplus/_web/customized/loadAllServiceAppsByGlpt.jsp'
      '?_p=YXM9MiZwPTEmbT1OJg__&categoryId=&parentCategoryId=51&appName=';
  static const String remoteFavoritesEndpoint =
      'https://my.ruc.edu.cn/sopplus/_web/customized/getMyFavoriteAppsByCategoryId.jsp'
      '?_p=YXM9MSZwPTEmbT1OJg__&clientType=2&parentCategoryId=51';

  List<PortalEntry>? _seedCache;

  /// 计算账号哈希（仅用于隔离本地缓存文件名，不存明文学号）。
  static String accountKey(String account) {
    final normalized = account.trim();
    if (normalized.isEmpty) return 'anonymous';
    return sha256.convert(utf8.encode(normalized)).toString().substring(0, 16);
  }

  /// 读取内建已核验的种子目录（106 条真实 DevTools 快照）。
  Future<List<PortalEntry>> loadSeed({String? overrideJson}) async {
    if (overrideJson == null && _seedCache != null) {
      return _seedCache!;
    }
    final raw = overrideJson ?? await rootBundle.loadString(seedAssetPath);
    final decoded = jsonDecode(raw);
    final list = (decoded is Map ? decoded['items'] : null) as List? ?? const [];
    final items = <PortalEntry>[
      for (final item in list)
        if (item is Map) PortalEntry.fromJson(Map<String, dynamic>.from(item)),
    ];
    if (overrideJson == null) {
      _seedCache = List<PortalEntry>.unmodifiable(items);
    }
    return items;
  }

  File _cacheFile(String account) =>
      File(CacheStorage.getDataFilePath('portal_catalog_${accountKey(account)}.json'));

  File _favoritesFile(String account) =>
      File(CacheStorage.getDataFilePath('portal_favorites_${accountKey(account)}.json'));

  static const int currentCatalogVersion = 2;

  static PortalSourceSyncStatus _parseSyncStatus(Object? raw) {
    final name = (raw ?? '').toString();
    for (final s in PortalSourceSyncStatus.values) {
      if (s.name == name) return s;
    }
    return PortalSourceSyncStatus.never;
  }

  /// 读取当前账号缓存的目录快照；无缓存或版本过期时回退到种子目录并标为非实时同步。
  Future<PortalCatalogSnapshot> loadSnapshot({
    required String account,
    String? overrideSeedJson,
  }) async {
    final file = _cacheFile(account);
    if (file.existsSync()) {
      try {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map &&
            decoded['catalogVersion'] == currentCatalogVersion &&
            decoded['accountKey'] == accountKey(account) &&
            decoded['items'] is List) {
          final items = <PortalEntry>[
            for (final raw in decoded['items'] as List)
              if (raw is Map) PortalEntry.fromJson(Map<String, dynamic>.from(raw)),
          ];
          if (items.isNotEmpty) {
            return PortalCatalogSnapshot(
              account: account,
              snapshotDate: (decoded['snapshotDate'] ?? '').toString(),
              fetchedAtUtc:
                  DateTime.tryParse((decoded['fetchedAtUtc'] ?? '').toString())
                          ?.toUtc() ??
                      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
              isLiveSynced: decoded['isLiveSynced'] == true,
              items: items,
              hallFetchedAtUtc: DateTime.tryParse(
                (decoded['hallFetchedAtUtc'] ?? '').toString(),
              )?.toUtc(),
              mgmtFetchedAtUtc: DateTime.tryParse(
                (decoded['mgmtFetchedAtUtc'] ?? '').toString(),
              )?.toUtc(),
              hallSyncStatus: _parseSyncStatus(decoded['hallSyncStatus']),
              mgmtSyncStatus: _parseSyncStatus(decoded['mgmtSyncStatus']),
            );
          }
        }
      } catch (e) {
        _logger.warning('读取门户目录缓存失败: ${e.runtimeType}');
      }
    }

    final seed = await loadSeed(overrideJson: overrideSeedJson);
    return PortalCatalogSnapshot(
      account: account,
      snapshotDate: '2026-12-28',
      fetchedAtUtc: DateTime.utc(2026, 12, 28),
      isLiveSynced: false,
      items: seed,
    );
  }

  /// 使用当前已认证会话尝试实时同步门户目录权限与入口地址。
  /// 仅按 `stableKey` / `serviceNumber` / `appId` 匹配合并，严禁按列表下标匹配。
  /// 计算与落盘分离：传入 [shouldPersist] 时仅在提交前校验通过才写盘。
  Future<PortalCatalogSnapshot> mergeLiveResponses({
    required String account,
    required List<PortalEntry> baseItems,
    required List<Map<String, dynamic>> hallApps,
    required List<Map<String, dynamic>> mgmtApps,
    PortalCatalogSnapshot? previousSnapshot,
    bool? hallSucceeded,
    bool? mgmtSucceeded,
    bool Function()? shouldPersist,
    DateTime? nowUtc,
  }) async {
    final hallOk = hallSucceeded ?? hallApps.isNotEmpty;
    final mgmtOk = mgmtSucceeded ?? mgmtApps.isNotEmpty;

    final hallByNum = <String, Map<String, dynamic>>{};
    if (hallOk) {
      for (final a in hallApps) {
        final sn = (a['serviceNumber'] ?? '').toString().trim();
        if (sn.isNotEmpty) hallByNum[sn] = a;
      }
    }

    final mgmtByAppId = <int, Map<String, dynamic>>{};
    if (mgmtOk) {
      for (final a in mgmtApps) {
        final aid = (a['appId'] as num?)?.toInt();
        if (aid != null) mgmtByAppId[aid] = a;
      }
    }

    final merged = <PortalEntry>[];
    for (final entry in baseItems) {
      Map<String, dynamic>? live;
      if (entry.source == 'hall' && entry.serviceNumber.isNotEmpty) {
        live = hallByNum[entry.serviceNumber];
      } else if (entry.source == 'mgmt' && entry.appId != null) {
        live = mgmtByAppId[entry.appId];
      }
      if (live == null) {
        merged.add(entry);
        continue;
      }

      final liveAllow = live['isAllow'] is bool ? live['isAllow'] as bool : null;
      final liveOpen = live['isOpen'] is bool ? live['isOpen'] as bool : null;
      final liveReason = (live['reason'] ?? '').toString().trim();
      merged.add(
        entry.copyWith(
          isAllow: liveAllow ?? entry.isAllow,
          isOpen: liveOpen ?? entry.isOpen,
          denyReason: liveReason.isNotEmpty ? liveReason : entry.denyReason,
        ),
      );
    }

    final timestamp = (nowUtc ?? DateTime.now()).toUtc();
    final nextHallAt = hallOk ? timestamp : previousSnapshot?.hallFetchedAtUtc;
    final nextMgmtAt = mgmtOk ? timestamp : previousSnapshot?.mgmtFetchedAtUtc;
    final nextHallStatus = hallOk
        ? PortalSourceSyncStatus.ok
        : (hallSucceeded == false
            ? PortalSourceSyncStatus.failed
            : (previousSnapshot?.hallSyncStatus ?? PortalSourceSyncStatus.never));
    final nextMgmtStatus = mgmtOk
        ? PortalSourceSyncStatus.ok
        : (mgmtSucceeded == false
            ? PortalSourceSyncStatus.failed
            : (previousSnapshot?.mgmtSyncStatus ?? PortalSourceSyncStatus.never));
    final overallFetchedAt = (hallOk && mgmtOk)
        ? timestamp
        : (previousSnapshot?.fetchedAtUtc ?? timestamp);

    final snapshot = PortalCatalogSnapshot(
      account: account,
      snapshotDate: timestamp.toIso8601String().substring(0, 10),
      fetchedAtUtc: overallFetchedAt,
      isLiveSynced: hallOk || mgmtOk || (previousSnapshot?.isLiveSynced ?? false),
      items: merged,
      hallFetchedAtUtc: nextHallAt,
      mgmtFetchedAtUtc: nextMgmtAt,
      hallSyncStatus: nextHallStatus,
      mgmtSyncStatus: nextMgmtStatus,
    );
    if (shouldPersist == null || shouldPersist()) {
      _saveSnapshot(snapshot);
    }
    return snapshot;
  }

  void _saveSnapshot(PortalCatalogSnapshot snapshot) {
    try {
      final file = _cacheFile(snapshot.account);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'catalogVersion': currentCatalogVersion,
          'accountKey': accountKey(snapshot.account),
          'snapshotDate': snapshot.snapshotDate,
          'fetchedAtUtc': snapshot.fetchedAtUtc.toIso8601String(),
          'isLiveSynced': snapshot.isLiveSynced,
          'hallFetchedAtUtc': snapshot.hallFetchedAtUtc?.toIso8601String(),
          'mgmtFetchedAtUtc': snapshot.mgmtFetchedAtUtc?.toIso8601String(),
          'hallSyncStatus': snapshot.hallSyncStatus.name,
          'mgmtSyncStatus': snapshot.mgmtSyncStatus.name,
          'items': snapshot.items.map((e) => e.toJson()).toList(),
        }),
        flush: true,
      );
    } catch (e) {
      _logger.warning('保存门户目录缓存失败: ${e.runtimeType}');
    }
  }

  Map<String, dynamic> _readFavoritesStore(String account) {
    final file = _favoritesFile(account);
    if (!file.existsSync()) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map && decoded['accountKey'] == accountKey(account)) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Set<String> _toStringSet(Object? raw) {
    if (raw is! List) return <String>{};
    return raw.map((e) => e.toString()).where((e) => e.isNotEmpty).toSet();
  }

  void _writeFavoritesStore(
    String account, {
    required Set<String> localFavorites,
    required Set<String> remoteFavorites,
    required Set<String> hiddenRemoteFavorites,
    List<String>? homeOrder,
  }) {
    try {
      final file = _favoritesFile(account);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode(<String, dynamic>{
          'accountKey': accountKey(account),
          'homeOrder': homeOrder ?? _toStringSet(_readFavoritesStore(account)['homeOrder']).toList(),
          'favorites': localFavorites.toList(),
          'remoteFavorites': remoteFavorites.toList(),
          'hiddenRemoteFavorites': hiddenRemoteFavorites.toList()..sort(),
        }),
        flush: true,
      );
    } catch (e) {
      _logger.warning('保存门户收藏失败: ${e.runtimeType}');
    }
  }

  // 首页排序独立于远端收藏归属，不向学校写入。
  List<String> homeKeys(String account, Set<String> favorites) {
    final order = _toStringSet(_readFavoritesStore(account)['homeOrder']);
    return <String>{...order.where(favorites.contains), ...favorites}.toList();
  }

  void saveHomeOrder(String account, List<String> keys) {
    final store = _readFavoritesStore(account);
    if (store.isEmpty) return;
    _writeFavoritesStore(
      account,
      localFavorites: _toStringSet(store['favorites']),
      remoteFavorites: _toStringSet(store['remoteFavorites']),
      hiddenRemoteFavorites: _toStringSet(store['hiddenRemoteFavorites']),
      homeOrder: keys.toSet().toList(),
    );
  }

  /// 读取当前账号最终生效的收藏集合（数智人大远端收藏优先 ∪ 本地自添加 - 仅当前未冲突的手动隐藏）。
  Set<String> loadFavorites(String account) {
    final store = _readFavoritesStore(account);
    final local = _toStringSet(store['favorites']);
    final remote = _toStringSet(store['remoteFavorites']);
    final hidden = _toStringSet(store['hiddenRemoteFavorites']);
    final visibleRemote = remote.difference(hidden);
    return <String>{...visibleRemote, ...local.difference(remote)};
  }

  /// 读取仅从数智人大同步得到的远端收藏集合。
  Set<String> loadRemoteFavorites(String account) =>
      _toStringSet(_readFavoritesStore(account)['remoteFavorites']);

  /// 切换指定账号下某入口的收藏状态（本地与远端收藏并存且可独立隐藏）。
  Set<String> toggleFavorite(String account, String stableKey) {
    final store = _readFavoritesStore(account);
    final local = _toStringSet(store['favorites']);
    final remote = _toStringSet(store['remoteFavorites']);
    final hidden = _toStringSet(store['hiddenRemoteFavorites']);
    final effective = <String>{...local, ...remote.difference(hidden)};

    if (effective.contains(stableKey)) {
      local.remove(stableKey);
      if (remote.contains(stableKey)) {
        hidden.add(stableKey);
      }
    } else {
      hidden.remove(stableKey);
      if (!remote.contains(stableKey)) {
        local.add(stableKey);
      }
    }
    _writeFavoritesStore(
      account,
      localFavorites: local,
      remoteFavorites: remote,
      hiddenRemoteFavorites: hidden,
    );
    return <String>{...local, ...remote.difference(hidden)};
  }

  /// 整体覆盖保存指定账号的收藏选择（同时保留与数智人大远端收藏的并存关系）。
  void saveFavorites(String account, Set<String> favorites) {
    final store = _readFavoritesStore(account);
    final remote = _toStringSet(store['remoteFavorites']);
    final newLocal = <String>{};
    final newHidden = <String>{};

    for (final key in favorites) {
      if (!remote.contains(key)) {
        newLocal.add(key);
      }
    }
    for (final rKey in remote) {
      if (!favorites.contains(rKey)) {
        newHidden.add(rKey);
      }
    }
    _writeFavoritesStore(
      account,
      localFavorites: newLocal,
      remoteFavorites: remote,
      hiddenRemoteFavorites: newHidden,
    );
  }

  /// 解析数智人大 `getMyFavoriteAppsByCategoryId.jsp` 响应（兼容 JSON/JSONP）。
  static List<Map<String, dynamic>> parseFavoriteAppList(String body) {
    final text = body.trim();
    if (text.isEmpty) return const <Map<String, dynamic>>[];
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      final start = text.indexOf('(');
      final end = text.lastIndexOf(')');
      if (start >= 0 && end > start) {
        decoded = jsonDecode(text.substring(start + 1, end));
      } else {
        return const <Map<String, dynamic>>[];
      }
    }
    if (decoded is! Map) return const <Map<String, dynamic>>[];
    if (decoded.containsKey('result') && decoded['result'].toString() != '1') {
      return const <Map<String, dynamic>>[];
    }
    final data = decoded['data'];
    if (data is! List) return const <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final item in data)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 将数智人大远端收藏条目映射回本地目录的 `stableKey` 集合。
  static Set<String> matchRemoteFavorites(
    List<PortalEntry> catalog,
    List<Map<String, dynamic>> remoteApps,
  ) {
    final byAppId = <int, String>{};
    final byServiceNumber = <String, String>{};
    final byName = <String, String>{};
    for (final e in catalog) {
      if (e.source == 'mgmt' && e.appId != null) {
        byAppId[e.appId!] = e.stableKey;
      }
      if (e.source == 'hall' && e.serviceNumber.isNotEmpty) {
        byServiceNumber[e.serviceNumber] = e.stableKey;
      }
      final trimmed = e.name.trim();
      if (trimmed.isNotEmpty) {
        byName.putIfAbsent(trimmed, () => e.stableKey);
      }
    }

    final matched = <String>{};
    for (final app in remoteApps) {
      final appId = (app['appId'] as num?)?.toInt();
      final sn = (app['serviceNumber'] ?? '').toString().trim();
      final name = (app['name'] ?? '').toString().trim();
      String? key;
      if (appId != null) key = byAppId[appId];
      key ??= sn.isNotEmpty ? byServiceNumber[sn] : null;
      key ??= name.isNotEmpty ? byName[name] : null;
      if (key != null && key.isNotEmpty) {
        matched.add(key);
      }
    }
    return matched;
  }

  /// 应用已解析的数智人大远端收藏列表（去重、远端冲突覆盖本地，保留非冲突本地项）。
  Future<Set<String>> applyRemoteFavorites({
    required String account,
    required Set<String> remoteFavorites,
  }) async {
    if (remoteFavorites.isEmpty) return loadFavorites(account);
    final store = _readFavoritesStore(account);
    final local = _toStringSet(store['favorites'])..removeAll(remoteFavorites);
    final hidden = _toStringSet(store['hiddenRemoteFavorites'])
      ..removeAll(remoteFavorites);
    _writeFavoritesStore(
      account,
      localFavorites: local,
      remoteFavorites: remoteFavorites,
      hiddenRemoteFavorites: hidden,
    );
    return <String>{...remoteFavorites, ...local};
  }

  /// 退出账号时清理该账号的门户缓存与收藏（不影响其他账号）。
  void clearAccountCache(String account) {
    try {
      final cf = _cacheFile(account);
      if (cf.existsSync()) cf.deleteSync();
    } catch (_) {}
    try {
      final ff = _favoritesFile(account);
      if (ff.existsSync()) ff.deleteSync();
    } catch (_) {}
  }

  /// 按当前授权 HttpSession 解析 JSON（兼容 JSONP 响应体）。
  static List<Map<String, dynamic>> parseCatalogAppList(String body) {
    var text = body.trim();
    if (text.isEmpty) return const <Map<String, dynamic>>[];
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      final start = text.indexOf('(');
      final end = text.lastIndexOf(')');
      if (start >= 0 && end > start) {
        decoded = jsonDecode(text.substring(start + 1, end));
      } else {
        return const <Map<String, dynamic>>[];
      }
    }
    if (decoded is! Map) return const <Map<String, dynamic>>[];
    final data = decoded['data'];
    if (data is! Map) return const <Map<String, dynamic>>[];
    final list = data['appList'];
    if (list is! List) return const <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final item in list)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 通过当前已登录的 [HttpSession] 尝试实时刷新目录（双来源独立容错，失败保留既有权限）。
  Future<PortalCatalogSnapshot> refreshFromSession({
    required String account,
    required HttpSession session,
    bool Function()? shouldPersist,
  }) async {
    final current = await loadSnapshot(account: account);
    List<Map<String, dynamic>> hallList = const <Map<String, dynamic>>[];
    List<Map<String, dynamic>> mgmtList = const <Map<String, dynamic>>[];
    var hallSucceeded = false;
    var mgmtSucceeded = false;

    try {
      final hallResp = await session.get(
        hallCatalogEndpoint,
        timeout: const Duration(seconds: 15),
      );
      if (hallResp.ok) {
        hallList = parseCatalogAppList(hallResp.text);
        hallSucceeded = hallList.isNotEmpty;
      }
    } catch (e) {
      _logger.info('刷新大厅目录失败，保留既有权限: ${e.runtimeType}');
    }

    try {
      final mgmtResp = await session.get(
        mgmtCatalogEndpoint,
        timeout: const Duration(seconds: 15),
      );
      if (mgmtResp.ok) {
        mgmtList = parseCatalogAppList(mgmtResp.text);
        mgmtSucceeded = mgmtList.isNotEmpty;
      }
    } catch (e) {
      _logger.info('刷新管理目录失败，保留既有权限: ${e.runtimeType}');
    }

    if (!hallSucceeded && !mgmtSucceeded) {
      return current;
    }

    return await mergeLiveResponses(
      account: account,
      baseItems: current.items,
      previousSnapshot: current,
      hallApps: hallList,
      mgmtApps: mgmtList,
      hallSucceeded: hallSucceeded,
      mgmtSucceeded: mgmtSucceeded,
      shouldPersist: shouldPersist,
    );
  }
}
