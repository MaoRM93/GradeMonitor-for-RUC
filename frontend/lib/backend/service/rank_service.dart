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

/// 核心绩排除课程集合解析结果。
class CoreRankExclusionResult {
  const CoreRankExclusionResult({
    required this.excludedCourseIds,
    required this.includedRecordCount,
    required this.excludedRecordCount,
    required this.missingIdCount,
    required this.conflictingIds,
    this.errorReason,
  });

  /// 去重并排序后的官方排除课程 ID（保留原始字符串及前导零）。
  final List<String> excludedCourseIds;

  /// 计入核心绩的原始成绩记录数。
  final int includedRecordCount;

  /// 应排除的原始成绩记录数。
  final int excludedRecordCount;

  /// 缺少官方 `jczy010id` 的记录数。
  final int missingIdCount;

  /// 同时出现在计入记录与排除记录中的冲突 `jczy010id`。
  final List<String> conflictingIds;

  /// 无法安全查询时的简要原因。
  final String? errorReason;

  /// 是否允许向官方排名接口发起排除课程查询。
  bool get canQuery =>
      errorReason == null && missingIdCount == 0 && conflictingIds.isEmpty;
}

/// 核心排名统计口径核对结果。
class CoreRankVerificationResult {
  const CoreRankVerificationResult({
    required this.verified,
    this.mismatchReason,
  });

  final bool verified;
  final String? mismatchReason;
}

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

  /// 教务系统「排除课程」弹窗使用的已修课程列表接口（返回 `kcbh` 与官方 `jczy010id` 映射）。
  static const String existsCourseApiUrl =
      'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq/'
      'getStudentExistsCourse'
      '?resourceCode=ZYGL08'
      '&apiCode=jw.xsd.xsdInfo.controller.CjglKccjckController'
      '.getStudentExistsCourse';

  static const String _existsCourseEmptyConditions =
      'QZDATASOFTJddJJVIJY29uZGl0aW9uR3JvdXAlMjIlM0ElNUIlN0IlMjJsaW5rJTIyJTNBJTIyYW5kJTIyJTJDJTIyY29uZGl0aW9uJTIyJTNBJTVCJTVEJTdEyTTECTTE';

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

    _logger.info(
      'Requesting official rank semesters from getStudentJczy013...',
    );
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
      throw Exception(
        'Semester API returned invalid data: ${data.runtimeType}',
      );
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

  /// 基于完整原始成绩记录与统一核心绩判定函数生成 `jczy010id` 排除集合。
  ///
  /// - 严禁使用 `kth`、`kcbh` 或课程名称替代 `jczy010id`。
  /// - 保留原始字符串与前导零，自动去重并排序。
  /// - `xf <= 0` 的零学分记录本身不进入 `getStudentExistsCourse` 及排名计算，自动跳过缺失 ID 检查。
  /// - 若任一有效学分记录缺少 `jczy010id` 或同一 ID 同时出现于计入/排除记录，则标记为不可查询。
  static CoreRankExclusionResult buildCoreExclusionList(
    Iterable<Map<String, dynamic>> rawGrades, {
    required bool Function(Map<String, dynamic> row) isIncluded,
  }) {
    final includedIds = <String>{};
    final excludedIds = <String>{};
    var includedCount = 0;
    var excludedCount = 0;
    var missingIdCount = 0;

    for (final row in rawGrades) {
      final included = isIncluded(row);
      if (included) {
        includedCount++;
      } else {
        excludedCount++;
      }

      // 零学分记录不在官方排除课程弹窗列表中，且不计入排名统计
      final xfVal = double.tryParse(row['xf']?.toString().trim() ?? '');
      if (xfVal != null && xfVal <= 0) {
        continue;
      }

      final id = (row['jczy010id']?.toString() ?? '').trim();
      if (id.isEmpty) {
        missingIdCount++;
        continue;
      }
      if (included) {
        includedIds.add(id);
      } else {
        excludedIds.add(id);
      }
    }

    final conflicts = includedIds.intersection(excludedIds).toList()..sort();
    final sortedExcluded = excludedIds.toList()..sort();

    String? errorReason;
    if (missingIdCount > 0) {
      errorReason = '缺少官方课程标识 jczy010id（$missingIdCount 条）';
    } else if (conflicts.isNotEmpty) {
      errorReason = '存在计入与排除冲突的课程标识（${conflicts.length} 个）';
    }

    return CoreRankExclusionResult(
      excludedCourseIds: sortedExcluded,
      includedRecordCount: includedCount,
      excludedRecordCount: excludedCount,
      missingIdCount: missingIdCount,
      conflictingIds: conflicts,
      errorReason: errorReason,
    );
  }

  /// 核对官方核心排名返回的统计口径是否与本地核心绩计算一致。
  static CoreRankVerificationResult verifyCoreRankStats(
    Map<String, dynamic>? rank, {
    required int expectedCount,
    required double expectedSumXf,
    required double expectedSumJd,
    required double? expectedGpa,
  }) {
    if (rank == null || rank.isEmpty) {
      return const CoreRankVerificationResult(
        verified: false,
        mismatchReason: '官方未返回核心排名数据',
      );
    }

    double? parseNum(dynamic v) {
      if (v is num) return v.toDouble();
      if (v is String) {
        final s = v.trim();
        if (s.isEmpty || s == 'N/A' || s == '-') return null;
        return double.tryParse(s);
      }
      return null;
    }

    final officialCountRaw = parseNum(rank['countnum']);
    final officialSumXf = parseNum(rank['sdxf']);
    final officialSumJd = parseNum(rank['zjd']);
    final officialGpa = parseNum(rank['pjxfjd']);

    if (officialCountRaw == null ||
        officialSumXf == null ||
        officialSumJd == null ||
        officialGpa == null ||
        expectedGpa == null) {
      return const CoreRankVerificationResult(
        verified: false,
        mismatchReason: '官方返回统计字段不完整',
      );
    }

    final officialCount = officialCountRaw.round();
    if (officialCount != expectedCount) {
      return CoreRankVerificationResult(
        verified: false,
        mismatchReason: '课程数不一致（官方 $officialCount，本地 $expectedCount）',
      );
    }
    if ((officialSumXf - expectedSumXf).abs() > 0.05) {
      return CoreRankVerificationResult(
        verified: false,
        mismatchReason: '总学分不一致（官方 $officialSumXf，本地 $expectedSumXf）',
      );
    }
    if ((officialSumJd - expectedSumJd).abs() > 0.15) {
      return CoreRankVerificationResult(
        verified: false,
        mismatchReason: '总学分绩点不一致（官方 $officialSumJd，本地 $expectedSumJd）',
      );
    }
    if ((officialGpa - expectedGpa).abs() > 0.02) {
      return CoreRankVerificationResult(
        verified: false,
        mismatchReason:
            '平均学分绩点不一致（官方 $officialGpa，本地 ${expectedGpa.toStringAsFixed(2)}）',
      );
    }

    return const CoreRankVerificationResult(verified: true);
  }

  /// 分页拉取辅助函数：完整读取所有分页，直到返回空页、达到 `totalPages` 或本页条数不足 `pageSize`。
  static Future<List<Map<String, dynamic>>> fetchAllPaginatedPages({
    required Future<Map<String, dynamic>> Function(int pageIndex, int pageSize)
    fetchPage,
    int pageSize = 200,
  }) async {
    final all = <Map<String, dynamic>>[];
    var pageIndex = 1;
    while (true) {
      final respJson = await fetchPage(pageIndex, pageSize);
      final rawData = respJson['data'];
      if (rawData is! List || rawData.isEmpty) {
        break;
      }
      for (final item in rawData) {
        if (item is Map) {
          all.add(Map<String, dynamic>.from(item));
        }
      }
      final rawTotalPages = respJson['totalPages'];
      final totalPages = rawTotalPages is num
          ? rawTotalPages.toInt()
          : int.tryParse(rawTotalPages?.toString().trim() ?? '');
      if (totalPages != null && totalPages > 0 && pageIndex >= totalPages) {
        break;
      }
      if (rawData.length < pageSize) {
        break;
      }
      pageIndex++;
    }
    return all;
  }

  /// 调用排名接口，获取指定学期集合的累计专业排名和班级排名。
  ///
  /// - [session]: 已经过认证的 [HttpSession]
  /// - [semesters]: 来自官方 `getStudentJczy013` 的学期代码列表（保留官方顺序并去重）。
  /// - [excludedCourseIds]: 核心排名查询时通过 `jczy010id` 传入的排除课程 ID 集合（保留前导零并去重）。
  static Future<Map<String, dynamic>?> fetchRank(
    HttpSession session, {
    required List<String> semesters,
    List<String> excludedCourseIds = const <String>[],
  }) async {
    _applyJwAuthHeaders(session);

    final codes = <String>{
      for (final s in semesters)
        if (s.trim().isNotEmpty) s.trim(),
    }.toList(growable: false);
    if (codes.isEmpty) {
      throw ArgumentError('排名学期列表不能为空');
    }

    final excludedIds = <String>{
      for (final id in excludedCourseIds)
        if (id.trim().isNotEmpty) id.trim(),
    }.toList(growable: false);

    final semesterFilter = codes.join(',');
    final payload = <String, dynamic>{
      'jczy013id': semesterFilter,
      'kclbcode': '',
      'jczy010id': excludedIds,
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
    List<String> excludedCourseIds = const <String>[],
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
      result = await fetchRank(
        session,
        semesters: resolved.semesters,
        excludedCourseIds: excludedCourseIds,
      );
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
      result = await fetchRank(
        session,
        semesters: resolved.semesters,
        excludedCourseIds: excludedCourseIds,
      );
    }

    if (result != null && resolved.usedFallbackCache) {
      result['semesters_from_fallback_cache'] = true;
    }
    return result;
  }

  // ---------- 高层查询接口 ----------

  /// 分页拉取官方 `getStudentExistsCourse` 并构造 `kcbh -> 唯一 jczy010id` 映射。
  ///
  /// 仅保留单一无歧义映射，遇到同一 `kcbh` 对应多个不同 `jczy010id` 时不填入结果，交由调用方拦截。
  static Future<Map<String, String>> fetchCourseIdMapByKcbh(
    HttpSession session, {
    required List<String> semesters,
    int pageSize = 50,
  }) async {
    _applyJwAuthHeaders(session);
    final codes = <String>{
      for (final s in semesters)
        if (s.trim().isNotEmpty) s.trim(),
    }.toList(growable: false);
    if (codes.isEmpty) {
      throw ArgumentError('课程映射查询学期列表不能为空');
    }

    final semesterFilter = codes.join(',');
    final allItems = <Map<String, dynamic>>[];
    var pageIndex = 1;
    const maxPages = 50;

    while (pageIndex <= maxPages) {
      final payload = <String, dynamic>{
        'jczy013id': semesterFilter,
        'page': <String, dynamic>{
          'pageIndex': pageIndex,
          'pageSize': pageSize,
          'conditions': _existsCourseEmptyConditions,
        },
      };
      final response = await session.post(
        existsCourseApiUrl,
        jsonBody: payload,
      );

      if (response.statusCode == 401) {
        throw const SessionExpiredException(
          'ExistsCourse API request failed with status: 401. 请重新验证会话',
        );
      }
      if (response.statusCode == 503) throw LoginError(kindMaintenance);
      if (response.statusCode != 200) {
        throw Exception(
          'ExistsCourse API request failed with status: ${response.statusCode}',
        );
      }

      final decoded = response.json;
      if (decoded is! Map) {
        throw Exception(
          'Unexpected ExistsCourse API response format: ${decoded.runtimeType}',
        );
      }
      final respJson = Map<String, dynamic>.from(decoded);
      if (respJson['errorCode'] != 'success') {
        final errMsg = respJson['errorMessage'];
        if (GradeService.isAuthFailure(errMsg ?? '') ||
            GradeService.isAuthFailure(respJson['errorCode'] ?? '')) {
          throw SessionExpiredException(
            'ExistsCourse API returned error: $errMsg',
          );
        }
        throw Exception('ExistsCourse API returned error: $errMsg');
      }

      final data = respJson['data'];
      if (data is! Map) {
        throw Exception(
          'ExistsCourse API returned invalid data: ${data.runtimeType}',
        );
      }
      final rawItems = data['items'];
      if (rawItems is! List || rawItems.isEmpty) {
        break;
      }
      for (final item in rawItems) {
        if (item is Map) {
          allItems.add(Map<String, dynamic>.from(item));
        }
      }

      final rawRowCount = data['rowCount'];
      final rowCount = rawRowCount is num
          ? rawRowCount.toInt()
          : int.tryParse(rawRowCount?.toString().trim() ?? '');
      if (rowCount != null && rowCount >= 0) {
        if (allItems.length >= rowCount) {
          break;
        }
      } else if (rawItems.length < pageSize) {
        break;
      }
      pageIndex++;
    }

    final candidates = <String, Set<String>>{};
    for (final item in allItems) {
      final kcbh = (item['kcbh']?.toString() ?? '').trim();
      final id = (item['jczy010id']?.toString() ?? '').trim();
      if (kcbh.isEmpty || id.isEmpty) continue;
      candidates.putIfAbsent(kcbh, () => <String>{}).add(id);
    }

    final resolved = <String, String>{};
    candidates.forEach((kcbh, ids) {
      if (ids.length == 1) {
        resolved[kcbh] = ids.first;
      }
    });
    _logger.info(
      'ExistsCourse mapped ${resolved.length} kcbh -> jczy010id '
      '(${allItems.length} items across $pageIndex pages)',
    );
    return resolved;
  }

  /// 用 `kcbh -> jczy010id` 映射补全成绩记录中缺失的 `jczy010id`（不修改原 Map）。
  static List<Map<String, dynamic>> attachCourseIdsByKcbh(
    Iterable<Map<String, dynamic>> rawGrades,
    Map<String, String> kcbhToId,
  ) {
    return rawGrades
        .map((row) {
          final existing = (row['jczy010id']?.toString() ?? '').trim();
          if (existing.isNotEmpty) return row;
          final kcbh = (row['kcbh']?.toString() ?? '').trim();
          final mapped = kcbhToId[kcbh];
          if (mapped == null || mapped.isEmpty) return row;
          return <String, dynamic>{...row, 'jczy010id': mapped};
        })
        .toList(growable: false);
  }

  /// 使用已认证会话解析官方 `jczy010id` 排除名单并执行核心排名查询。
  static Future<
    ({
      Map<String, dynamic>? rank,
      CoreRankExclusionResult exclusion,
      List<String> semesters,
    })
  >
  fetchCoreRankWithSession(
    HttpSession session, {
    required String account,
    required List<Map<String, dynamic>> rawGrades,
    required bool Function(Map<String, dynamic> row) isIncluded,
    bool forceRefreshSemesters = false,
    DateTime Function()? clock,
  }) async {
    final resolved = await resolveRankSemesters(
      session,
      account: account,
      forceRefresh: forceRefreshSemesters,
      clock: clock,
    );

    final needsMapping = rawGrades.any((row) {
      final xfVal = double.tryParse(row['xf']?.toString().trim() ?? '');
      if (xfVal != null && xfVal <= 0) return false;
      return (row['jczy010id']?.toString() ?? '').trim().isEmpty;
    });

    final enrichedGrades = needsMapping
        ? attachCourseIdsByKcbh(
            rawGrades,
            await fetchCourseIdMapByKcbh(
              session,
              semesters: resolved.semesters,
            ),
          )
        : rawGrades;

    final exclusion = buildCoreExclusionList(
      enrichedGrades,
      isIncluded: isIncluded,
    );
    if (!exclusion.canQuery) {
      return (rank: null, exclusion: exclusion, semesters: resolved.semesters);
    }

    final rank = await fetchRankWithSession(
      session,
      account: account,
      forceRefreshSemesters: forceRefreshSemesters,
      excludedCourseIds: exclusion.excludedCourseIds,
      clock: clock,
    );
    return (rank: rank, exclusion: exclusion, semesters: resolved.semesters);
  }

  /// 获取最新核心排名（自动按需调用 `getStudentExistsCourse` 补全 `jczy010id`）。
  Future<
    ({
      Map<String, dynamic>? rank,
      CoreRankExclusionResult exclusion,
      List<String> semesters,
    })
  >
  fetchLatestCoreRank({
    required List<Map<String, dynamic>> rawGrades,
    required bool Function(Map<String, dynamic> row) isIncluded,
    bool forceRefreshSemesters = false,
    DateTime Function()? clock,
  }) async {
    return TeachingAuth.query(username, password, (session) async {
      return fetchCoreRankWithSession(
        session,
        account: username,
        rawGrades: rawGrades,
        isIncluded: isIncluded,
        forceRefreshSemesters: forceRefreshSemesters,
        clock: clock,
      );
    }, GradeService.isAuthFailure);
  }

  /// 获取最新排名信息（自动复用或刷新官方学期列表）。
  Future<Map<String, dynamic>?> fetchLatestRank({
    bool forceRefreshSemesters = false,
    List<String> excludedCourseIds = const <String>[],
    DateTime Function()? clock,
  }) async {
    return TeachingAuth.query(username, password, (session) async {
      return fetchRankWithSession(
        session,
        account: username,
        excludedCourseIds: excludedCourseIds,
        forceRefreshSemesters: forceRefreshSemesters,
        clock: clock,
      );
    }, GradeService.isAuthFailure);
  }
}
