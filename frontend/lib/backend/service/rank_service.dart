/// 排名查询服务。
///
/// 1:1 移植自 `backend/service/rank_service.py`：
/// 调用教务系统专业/班级排名接口，支持动态学期过滤与历史抓包兜底回退，
/// 并在遇到服务端会话失效（401 / sid 不匹配）时强制重登重试一次。
library;

import 'package:grademonitor/core/logger/app_logger.dart';

import '../auth/cas_login.dart';
import '../auth/jw_login.dart';
import '../auth/login_manager.dart';
import '../auth/session_store.dart';
import '../utils/http_session.dart';
import 'grade_service.dart';

final AppLogger _logger = AppLogger('backend.service.rank_service');

/// 排名查询服务封装。
///
/// 管理 [HttpSession] 生命周期，提供高层查询接口。
class RankService {
  /// 教务系统专业/班级排名查询接口。
  static const String apiUrl =
      'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq/'
      'professionalRankingQuery'
      '?resourceCode=XSMH0527'
      '&apiCode=jw.xsd.xsdInfo.controller.CjglKccjckController'
      '.professionalRankingQuery';

  /// 教务系统域名（用于提取 JWT `token` Cookie）。
  static const String jwDomain = 'jw.ruc.edu.cn';

  /// 学期过滤兜底列表：2026-08 抓包验证可用（当时学生全部已出分学期）。
  ///
  /// 主策略是动态推导（`CacheStorage.deriveSemestersFromLocalGrades`：
  /// 从学生本人成绩的 `cjlrxq` 收集真实学期代码）。真机验证结论：排名接口
  /// 对学期代码做字典校验，传入字典外的代码会被整单拒绝
  /// （`eywxt.public.query.error`，2026-10-20 实测）——所以不能枚举全量学期，
  /// 只能传真实出现过的代码。
  static const String fallbackSemesters =
      '2025-2026-2,2025-2026-1,'
      '2024-2025-4,2024-2025-2,2024-2025-1';

  /// 后台无人值守场景默认使用的无验证码入口。
  static const String backgroundDefaultMode = 'jw';

  final String username;
  final String password;
  final String loginMode;

  RankService(this.username, this.password, {String loginMode = ''})
      : loginMode = _resolveLoginMode(loginMode);

  static String _resolveLoginMode(String rawMode) {
    final trimmed = rawMode.trim();
    if (trimmed.isEmpty) {
      // 未显式指定时用后台安全入口（避免落到需要验证码的 CAS 上）
      return backgroundDefaultMode;
    }
    return LoginManager.normalizeMode(trimmed);
  }

  static String _snippet(String text, [int maxLen = 300]) {
    if (text.length <= maxLen) return text;
    return text.substring(0, maxLen);
  }

  /// 解析单条原始排名记录为统一结构。
  static Map<String, dynamic> parseRankInfo(Map<String, dynamic> rankInfo) {
    return <String, dynamic>{
      'pm': rankInfo['pm'] ?? 'N/A',
      'bjpm': rankInfo['bjpm'] ?? 'N/A',
      'countnum': rankInfo['countnum'] ?? 'N/A',
      'bjgms': rankInfo['bjgms'] ?? 'N/A',
      'sdxf': rankInfo['sdxf'] ?? 'N/A', // 已取得总学分
      'zjd': rankInfo['zjd'] ?? 'N/A', // 总学分绩点
      'pjxfjd': rankInfo['pjxfjd'] ?? 'N/A', // 平均学分绩点
      'ndzy_name': rankInfo['ndzy_name'] ?? '未知专业',
      'xs_name': rankInfo['xs_name'] ?? '未知姓名',
      'xh': rankInfo['xh'] ?? '未知学号',
      'xnxq': rankInfo['xnxq'] ?? '全部学年',
    };
  }

  /// 对比新旧排名，返回可读的变化描述列表（无变化或缺少基准时返回空列表）。
  static List<String> diffRank(
    Map<String, dynamic>? oldRank,
    Map<String, dynamic> newRank,
  ) {
    if (oldRank == null || oldRank.isEmpty) {
      return <String>[];
    }
    final changes = <String>[];
    if (newRank['pm'] != oldRank['pm']) {
      changes.add(
        "专业排名: ${oldRank['pm']}/${oldRank['countnum']} "
        "→ ${newRank['pm']}/${newRank['countnum']}",
      );
    }
    if (newRank['bjpm'] != oldRank['bjpm']) {
      changes.add(
        "班级排名: ${oldRank['bjpm']}/${oldRank['bjgms']} "
        "→ ${newRank['bjpm']}/${newRank['bjgms']}",
      );
    }
    return changes;
  }

  /// 调用排名接口，获取所有学期的专业排名和班级排名。
  ///
  /// - [session]: 已经过认证的 [HttpSession]
  /// - [semesters]: 参与累计计算的学期代码列表（来自学生本人成绩的
  ///   `cjlrxq` 去重集合，含小学期）。为 `null` 或空时使用 [fallbackSemesters]。
  static Future<Map<String, dynamic>?> fetchRank(
    HttpSession session, {
    List<String>? semesters,
  }) async {
    final jwCookies = session.getCookieDict(domain: jwDomain);
    final jwtToken = jwCookies['token'];
    if (jwtToken == null || jwtToken.isEmpty) {
      _logger.error('Missing JWT token in session cookies');
      throw const SessionExpiredException(
        'Missing JWT token in session cookies. '
        'Authentication may have failed.',
      );
    }

    // 注入认证头。userRoleCode 与 Accept 是教务网关（2026-11 起）的硬要求：
    // 缺 userRoleCode 时业务层直接报
    // security.SysPermissionService.userCurrentRole.isNull（HTTP 200，整单失败）。
    session.defaultHeaders.addAll(<String, String>{
      'Authorization': 'Bearer $jwtToken',
      'token': jwtToken,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      'userRoleCode': 'student',
    });

    // 学期过滤：优先用学生本人成绩推导的真实学期代码（动态、含小学期）；
    // 未提供或为空时回退历史抓包列表（见 fallbackSemesters 注释）
    late final List<String> codes;
    late final String semesterFilter;
    if (semesters != null && semesters.isNotEmpty) {
      codes = semesters.toSet().toList()..sort((a, b) => b.compareTo(a));
      semesterFilter = codes.join(',');
    } else {
      semesterFilter = fallbackSemesters;
      codes = semesterFilter.split(',');
    }

    final payload = <String, dynamic>{
      'jczy013id': semesterFilter,
      'kclbcode': '',
      'jczy010id': <dynamic>[],
      'jczy013idList': <dynamic>[],
    };

    _logger.debug(
      'Rank query semester filter: ${codes.length} terms '
      '(${codes.last} … ${codes.first})',
    );

    _logger.info('Requesting rank data from API (with JWT Bearer)...');
    final response = await session.post(apiUrl, jsonBody: payload);

    if (response.statusCode == 401) {
      _logger.error('Rank API request failed with status: 401');
      throw SessionExpiredException(
        'Rank API request failed with status: 401. '
        'Response: ${_snippet(response.text)}',
      );
    }

    if (response.statusCode != 200) {
      _logger.error(
        'Rank API request failed with status: ${response.statusCode}',
      );
      throw Exception(
        'Rank API request failed with status: '
        '${response.statusCode}. Response: ${_snippet(response.text)}',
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
      if (errMsg == GradeService.gateway401ErrorMessage) {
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
    return parseRankInfo(rankInfo);
  }

  // ---------- 会话生命周期 ----------

  HttpSession _newSessionForMode(String mode) {
    return mode == 'cas' ? CasLogin.newSession() : JwLogin.newSession();
  }

  /// 创建并认证一个新的 [HttpSession]（优先复用已保存会话）。
  Future<HttpSession> _createSession({bool preferSaved = true}) async {
    final session = _newSessionForMode(loginMode);
    try {
      if (preferSaved) {
        final ensured = await LoginManager.ensureSession(
          session,
          username: username,
          password: password,
          mode: loginMode,
        );
        if (!ensured) {
          throw const SessionExpiredException(
            'Unable to establish authenticated session.',
          );
        }
      } else {
        await LoginManager.loginByMode(
          session,
          username,
          password,
          mode: loginMode,
        );
      }
      return session;
    } catch (_) {
      try {
        session.close();
      } catch (_) {}
      rethrow;
    }
  }

  /// 丢弃落盘会话，强制用凭据重新登录（用于 401 自愈）。
  Future<HttpSession> _reloginSession() async {
    try {
      SessionStore.clearSession();
    } catch (e) {
      _logger.warning('清除落盘会话失败（继续重登）: $e');
    }

    var mode = LoginManager.normalizeMode(loginMode);
    if (mode == 'cas') {
      _logger.info(
        '后台重登：入口 $mode 需要验证码，回落默认入口 $backgroundDefaultMode',
      );
      mode = backgroundDefaultMode;
    }

    final session = _newSessionForMode(mode);
    try {
      await LoginManager.loginByMode(
        session,
        username,
        password,
        mode: mode,
      );
      return session;
    } catch (_) {
      try {
        session.close();
      } catch (_) {}
      rethrow;
    }
  }

  // ---------- 高层查询接口 ----------

  /// 获取最新排名信息。
  ///
  /// - [semesters]: 参与累计计算的学期代码列表（来自学生本人成绩的
  ///   `cjlrxq` 去重集合）。为 `null` 或空时使用历史抓包 5 学期列表；
  ///   动态列表被教务接口拒绝时自动回退该列表重试一次。
  Future<Map<String, dynamic>?> fetchLatestRank({
    List<String>? semesters,
  }) async {
    var session = await _createSession();
    try {
      if (semesters != null && semesters.isNotEmpty) {
        try {
          return await fetchRank(session, semesters: semesters);
        } catch (e) {
          _logger.warning('动态学期列表查询被拒($e)，回退历史列表重试');
        }
      }

      try {
        return await fetchRank(session);
      } catch (e) {
        // 服务端会话失效（401.1006）→ 强制重登后重试一次，
        // 否则监控循环整轮白跑（2026-11-07 真机故障）
        if (!GradeService.isAuthFailure(e)) {
          rethrow;
        }
        _logger.warning('排名查询遇认证失效，强制重登后重试一次: $e');
        try {
          session.close();
        } catch (_) {}
        session = await _reloginSession();
        return await fetchRank(session);
      }
    } finally {
      try {
        session.close();
      } catch (_) {}
    }
  }
}
