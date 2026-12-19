/// 排名查询服务。
///
/// 通过教务系统 `getStudentJczy013` 获取账号对应的官方排名学期列表，
/// 并调用 `professionalRankingQuery` 查询累计专业/班级排名；
/// 遇到服务端会话失效（401 / sid 不匹配）时强制重登重试一次。
library;

import 'dart:async';

import 'package:grademonitor/core/logger/app_logger.dart';

import '../auth/login_manager.dart';
import '../storage/cache_storage.dart';
import '../utils/http_session.dart';
import 'grade_service.dart';

final AppLogger _logger = AppLogger('backend.service.rank_service');

/// 排名查询服务封装。
///
/// 管理 [HttpSession] 生命周期，提供高层查询接口。
class RankService {
  /// 官方排名学期列表接口（按学生账号动态返回）。
  ///
  /// 与 `findKccjList` / `professionalRankingQuery` 同属 `resService/jwxtpt/v1/xsd/cjgl_xsxdsq`，
  /// 需携带网关路由参数 `resourceCode` 与 `apiCode`，否则教务网关会拦截请求。
  static const String semesterApiUrl =
      'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq/'
      'getStudentJczy013'
      '?resourceCode=XSMH0527'
      '&apiCode=jw.xsd.xsdInfo.controller.CjglKccjckController'
      '.getStudentJczy013';

  /// 教务系统专业/班级排名查询接口。
  static const String apiUrl =
      'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq/'
      'professionalRankingQuery'
      '?resourceCode=XSMH0527'
      '&apiCode=jw.xsd.xsdInfo.controller.CjglKccjckController'
      '.professionalRankingQuery';

  /// 教务系统域名（用于提取 JWT `token` Cookie）。
  static const String jwDomain = 'jw.ruc.edu.cn';

  static final Map<String, Future<List<String>>> _inFlightSemesterRequests =
      <String, Future<List<String>>>{};

  final String username;
  final String password;
  RankService(this.username, this.password);

  /// 注入教务系统网关所需的 JWT Bearer 与角色请求头。
  static String _applyJwAuthHeaders(HttpSession session) {
    final jwCookies = session.getCookieDict(domain: jwDomain);
    final jwtToken = jwCookies['token'];
    if (jwtToken == null || jwtToken.isEmpty) {
      _logger.error('Missing JWT token in session cookies');
      throw const SessionExpiredException(
        'Missing JWT token in session cookies. '
        'Authentication may have failed.',
      );
    }

    // userRoleCode 与 Accept 是教务网关（2026-11 起）的硬要求：
    // 缺 userRoleCode 时业务层直接报
    // security.SysPermissionService.userCurrentRole.isNull（HTTP 200，整单失败）。
    session.defaultHeaders.addAll(<String, String>{
      'Authorization': 'Bearer $jwtToken',
      'token': jwtToken,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'userRoleCode': 'student',
    });
    return jwtToken;
  }

  /// 解析单条原始排名记录为统一结构。
  ///
  /// 注意：`countnum` 表示统计范围内的课程数量，不代表参与排名人数。
  static Map<String, dynamic> parseRankInfo(
    Map<String, dynamic> rankInfo, {
    List<String>? semesters,
  }) {
    return <String, dynamic>{
      'pm': rankInfo['pm'] ?? 'N/A',
      'bjpm': rankInfo['bjpm'] ?? 'N/A',
      'countnum': rankInfo['countnum'] ?? 'N/A', // 课程数量，不代表参与排名人数
      'bjgms': rankInfo['bjgms'] ?? 'N/A',
      'sdxf': rankInfo['sdxf'] ?? 'N/A', // 已取得总学分
      'zjd': rankInfo['zjd'] ?? 'N/A', // 总学分绩点
      'pjxfjd': rankInfo['pjxfjd'] ?? 'N/A', // 平均学分绩点
      'ndzy_name': rankInfo['ndzy_name'] ?? '未知专业',
      'xs_name': rankInfo['xs_name'] ?? '未知姓名',
      'xh': rankInfo['xh'] ?? '未知学号',
      'xnxq': rankInfo['xnxq'] ?? '全部学年',
      if (semesters != null && semesters.isNotEmpty)
        'semesters': List<String>.from(semesters),
    };
  }

  /// 从排名记录中提取统计学期集合。
  static Set<String> extractSemesterSet(Map<String, dynamic>? rank) {
    if (rank == null) return const <String>{};
    final raw = rank['semesters'];
    if (raw is! List) return const <String>{};
    return <String>{
      for (final item in raw)
        if (item != null && item.toString().trim().isNotEmpty)
          item.toString().trim(),
    };
  }

  /// 比较新旧排名的统计学期范围是否一致（忽略纯顺序差异）。
  ///
  /// 旧版本缓存未记录 `semesters` 时返回 `false`，以便升级后重新建立基线而不误报变化。
  static bool hasSameSemesterScope(
    Map<String, dynamic>? oldRank,
    Map<String, dynamic> newRank,
  ) {
    if (oldRank == null || oldRank.isEmpty) return false;
    final oldSet = extractSemesterSet(oldRank);
    final newSet = extractSemesterSet(newRank);
    if (oldSet.isEmpty || newSet.isEmpty) return false;
    return oldSet.length == newSet.length && oldSet.containsAll(newSet);
  }

  /// 对比新旧排名，返回可读的变化描述列表（无变化、缺少基准或统计范围变更时返回空列表）。
  ///
  /// 注意：`countnum` 为课程数量而非专业总人数，因此专业排名不再拼接 `/countnum`。
  static List<String> diffRank(
    Map<String, dynamic>? oldRank,
    Map<String, dynamic> newRank,
  ) {
    if (oldRank == null || oldRank.isEmpty) {
      return <String>[];
    }
    if (!hasSameSemesterScope(oldRank, newRank)) {
      return <String>[];
    }
    final changes = <String>[];
    if (newRank['pm']?.toString() != oldRank['pm']?.toString()) {
      changes.add("专业排名: ${oldRank['pm']} → ${newRank['pm']}");
    }
    if (newRank['bjpm']?.toString() != oldRank['bjpm']?.toString()) {
      changes.add(
        "班级排名: ${oldRank['bjpm']}/${oldRank['bjgms']} "
        "→ ${newRank['bjpm']}/${newRank['bjgms']}",
      );
    }
    return changes;
  }

  /// 调用 `getStudentJczy013` 获取官方排名学期列表。
  ///
  /// - 保留官方返回顺序并去重。
  /// - 不按个人选课过滤、不自行猜测或排除国际小学期。
  static Future<List<String>> fetchRankSemesters(HttpSession session) async {
    _applyJwAuthHeaders(session);

    _logger.info('Requesting official rank semesters from getStudentJczy013...');
    final response = await session.post(
      semesterApiUrl,
      jsonBody: const <String, dynamic>{},
    );

    if (response.statusCode == 401) {
      _logger.error('Semester API request failed with status: 401');
      throw SessionExpiredException(
        'Semester API request failed with status: 401. 请重新验证会话',
      );
    }
    if (response.statusCode == 503) throw LoginError(kindMaintenance);
    if (response.statusCode != 200) {
      _logger.error(
        'Semester API request failed with status: ${response.statusCode}',
      );
      throw Exception(
        'Semester API request failed with status: ${response.statusCode}',
      );
    }

    final decoded = response.json;
    if (decoded is! Map) {
      throw Exception(
        'Unexpected semester API response format: ${decoded.runtimeType}',
      );
    }
    final respJson = Map<String, dynamic>.from(decoded);
    if (respJson['errorCode'] != 'success') {
      final errMsg = respJson['errorMessage'];
      _logger.error('Semester API returned error: $errMsg');
      if (GradeService.isAuthFailure(errMsg ?? '') ||
          GradeService.isAuthFailure(respJson['errorCode'] ?? '')) {
        throw SessionExpiredException('Semester API returned error: $errMsg');
      }
      throw Exception('Semester API returned error: $errMsg');
    }

    final data = respJson['data'];
    if (data is! List) {
      throw Exception('Semester API returned invalid data: ${data.runtimeType}');
    }

    final ids = <String>{};
    for (final item in data) {
      if (item is! Map) continue;
      final id = (item['id']?.toString() ?? '').trim();
      if (id.isNotEmpty) {
        ids.add(id);
      }
    }
    if (ids.isEmpty) {
      throw Exception('官方未返回有效排名学期列表');
    }
    return ids.toList(growable: false);
  }

  /// 解析并获取账号对应的官方排名学期列表（支持 24 小时账号级缓存、并发去重与临时失败缓存回退）。
  static Future<({List<String> semesters, bool usedFallbackCache})>
      resolveRankSemesters(
    HttpSession session, {
    required String account,
    bool forceRefresh = false,
    DateTime Function()? clock,
  }) async {
    final nowFn = clock ?? DateTime.now;
    final now = nowFn();
    final cached = CacheStorage.loadRankSemesters(account: account, now: now);

    if (!forceRefresh &&
        cached != null &&
        cached.isFresh &&
        cached.semesters.isNotEmpty) {
      return (semesters: cached.semesters, usedFallbackCache: false);
    }

    final cacheKey = '${CacheStorage.accountHash(account)}:$forceRefresh';
    Future<List<String>> request;
    final existing = _inFlightSemesterRequests[cacheKey];
    if (existing != null) {
      request = existing;
    } else {
      request = fetchRankSemesters(session);
      _inFlightSemesterRequests[cacheKey] = request;
    }

    try {
      final freshSemesters = await request;
      CacheStorage.saveRankSemesters(
        freshSemesters,
        account: account,
        fetchedAt: nowFn(),
      );
      return (semesters: freshSemesters, usedFallbackCache: false);
    } catch (e) {
      if (e is SessionExpiredException ||
          e is LoginError ||
          GradeService.isAuthFailure(e)) {
        rethrow;
      }
      if (cached != null && cached.semesters.isNotEmpty) {
        _logger.warning(
          '官方排名学期查询失败，回退至当前账号最近一次有效官方缓存（${cached.semesters.length} 个学期）: $e',
        );
        return (semesters: cached.semesters, usedFallbackCache: true);
      }
      rethrow;
    } finally {
      if (identical(_inFlightSemesterRequests[cacheKey], request)) {
        _inFlightSemesterRequests.remove(cacheKey);
      }
    }
  }

  static bool _isSemesterParamError(Object error) {
    final lower = error.toString().toLowerCase();
    return lower.contains('jczy013') ||
        lower.contains('eywxt.public.query.error') ||
        lower.contains('学期');
  }

  /// 调用排名接口，获取指定学期集合的累计专业排名和班级排名。
  ///
  /// - [session]: 已经过认证的 [HttpSession]
  /// - [semesters]: 来自官方 `getStudentJczy013` 的学期代码列表（保留官方顺序并去重）。
  static Future<Map<String, dynamic>?> fetchRank(
    HttpSession session, {
    required List<String> semesters,
  }) async {
    _applyJwAuthHeaders(session);

    final codes = <String>{
      for (final s in semesters)
        if (s.trim().isNotEmpty) s.trim(),
    }.toList(growable: false);
    if (codes.isEmpty) {
      throw ArgumentError('排名学期列表不能为空');
    }

    final semesterFilter = codes.join(',');
    final payload = <String, dynamic>{
      'jczy013id': semesterFilter,
      'kclbcode': '',
      'jczy010id': <dynamic>[],
      'jczy013idList': <dynamic>[],
    };

    _logger.debug(
      'Rank query semester filter: ${codes.length} terms '
      '(${codes.first} … ${codes.last})',
    );

    _logger.info('Requesting rank data from API (with JWT Bearer)...');
    final response = await session.post(apiUrl, jsonBody: payload);

    if (response.statusCode == 401) {
      _logger.error('Rank API request failed with status: 401');
      throw SessionExpiredException(
        'Rank API request failed with status: 401. '
        '请重新验证会话',
      );
    }

    if (response.statusCode == 503) throw LoginError(kindMaintenance);
    if (response.statusCode != 200) {
      _logger.error(
        'Rank API request failed with status: ${response.statusCode}',
      );
      throw Exception(
        'Rank API request failed with status: '
        '${response.statusCode}',
      );
    }

    final decoded = response.json;
    if (decoded is! Map) {
      throw Exception(
        'Unexpected rank API response format: ${decoded.runtimeType}',
      );
    }
    final respJson = Map<String, dynamic>.from(decoded);

    if (respJson['errorCode'] != 'success') {
      final errMsg = respJson['errorMessage'];
      _logger.error('Rank API returned error: $errMsg');
      if (GradeService.isAuthFailure(errMsg ?? '') ||
          GradeService.isAuthFailure(respJson['errorCode'] ?? '')) {
        throw SessionExpiredException('Rank API returned error: $errMsg');
      }
      throw Exception('Rank API returned error: $errMsg');
    }

    final data = respJson['data'];
    if (data is! List || data.isEmpty) {
      _logger.warning('Rank API returned empty data');
      return null;
    }

    // 取第一条记录（通常只有一条，包含所有汇总信息）
    final first = data.first;
    if (first is! Map) {
      _logger.warning('Rank API first item is not a Map');
      return null;
    }
    final rankInfo = Map<String, dynamic>.from(first);
    _logger.info(
      "Rank data fetched successfully (pm=${rankInfo['pm']}, bjpm=${rankInfo['bjpm']})",
    );
    return parseRankInfo(rankInfo, semesters: codes);
  }

  /// 使用已认证会话执行完整排名查询（获取/复用官方学期列表 -> 查询排名；学期失效时仅重拉重查一次）。
  static Future<Map<String, dynamic>?> fetchRankWithSession(
    HttpSession session, {
    required String account,
    bool forceRefreshSemesters = false,
    DateTime Function()? clock,
  }) async {
    var resolved = await resolveRankSemesters(
      session,
      account: account,
      forceRefresh: forceRefreshSemesters,
      clock: clock,
    );

    Map<String, dynamic>? result;
    try {
      result = await fetchRank(session, semesters: resolved.semesters);
    } catch (e) {
      if (e is SessionExpiredException ||
          e is LoginError ||
          GradeService.isAuthFailure(e)) {
        rethrow;
      }
      // 仅当非本次已强制刷新且命中疑似学期参数失效时，清缓存并重取一次（禁止无限重试）。
      final canRetryOnce =
          (!forceRefreshSemesters || resolved.usedFallbackCache) &&
              _isSemesterParamError(e);
      if (!canRetryOnce) rethrow;

      _logger.warning('排名查询怀疑学期参数失效，清除学期缓存并重新获取一次官方列表: $e');
      CacheStorage.clearRankSemestersCache(account: account);
      resolved = await resolveRankSemesters(
        session,
        account: account,
        forceRefresh: true,
        clock: clock,
      );
      result = await fetchRank(session, semesters: resolved.semesters);
    }

    if (result != null && resolved.usedFallbackCache) {
      result['semesters_from_fallback_cache'] = true;
    }
    return result;
  }

  // ---------- 高层查询接口 ----------

  /// 获取最新排名信息（自动复用或刷新官方学期列表）。
  Future<Map<String, dynamic>?> fetchLatestRank({
    bool forceRefreshSemesters = false,
    DateTime Function()? clock,
  }) async {
    return TeachingAuth.query(username, password, (session) async {
      return fetchRankWithSession(
        session,
        account: username,
        forceRefreshSemesters: forceRefreshSemesters,
        clock: clock,
      );
    }, GradeService.isAuthFailure);
  }
}
