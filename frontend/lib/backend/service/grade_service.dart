/// 成绩查询服务。
///
/// 1:1 移植自 `backend/service/grade_service.py`：
/// 使用已认证的 [HttpSession] 请求教务系统成绩 API，自动翻页、解析课程字段，
/// 并在遇到服务端会话失效（HTTP 401 / `security.httpstatu.401.1006`）时强制重登重试一次。
library;

import 'package:grademonitor/core/logger/app_logger.dart';

import '../auth/cas_login.dart';
import '../auth/jw_login.dart';
import '../auth/login_manager.dart';
import '../auth/session_store.dart';
import '../utils/http_session.dart';

final AppLogger _logger = AppLogger('backend.service.grade_service');

/// 教务会话在服务端已失效或缺少必要认证凭据（可通过重登自愈）。
class SessionExpiredException implements Exception {
  final String message;

  const SessionExpiredException(this.message);

  @override
  String toString() => 'SessionExpiredException: $message';
}

/// 成绩查询服务封装。
///
/// 管理 [HttpSession] 生命周期，提供高层查询接口。
class GradeService {
  /// 教务系统课程成绩查询接口。
  static const String apiUrl =
      'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq/findKccjList'
      '?resourceCode=XSMH0526'
      '&apiCode=jw.xsd.xsdInfo.controller.CjglKccjckController.findKccjList';

  /// 教务系统域名（用于提取 JWT `token` Cookie）。
  static const String jwDomain = 'jw.ruc.edu.cn';

  /// 单页查询条数上限。
  static const int defaultPageSize = 200;

  /// 默认排序参数。
  static const String defaultOrderBy =
      '[{"field":"jczy013id","sortType":"asc"}]';

  /// 教务网关 HTTP 200 内嵌的 401 失效错误码。
  static const String gateway401ErrorMessage = 'security.httpstatu.401.1006';

  /// 后台无人值守场景默认使用的无验证码入口。
  static const String backgroundDefaultMode = 'jw';

  final String username;
  final String password;
  final String loginMode;

  GradeService(this.username, this.password, {String loginMode = ''})
      : loginMode = _resolveLoginMode(loginMode);

  static String _resolveLoginMode(String rawMode) {
    final trimmed = rawMode.trim();
    if (trimmed.isEmpty) {
      // 未显式指定时用后台安全入口：后台无人值守，不能选需要验证码的入口
      return backgroundDefaultMode;
    }
    return LoginManager.normalizeMode(trimmed);
  }

  static String _snippet(String text, [int maxLen = 300]) {
    if (text.length <= maxLen) return text;
    return text.substring(0, maxLen);
  }

  /// 判断异常是否属于"会话在服务端已失效"（可重登恢复）。
  ///
  /// 教务网关的典型响应：
  ///   HTTP 401，或 HTTP 200 但 `errorMessage=security.httpstatu.401.1006`
  ///   （The Claim 'sid' value doesn't match the required one.）
  static bool isAuthFailure(Object exc) {
    if (exc is SessionExpiredException) return true;
    final text = exc.toString();
    return text.contains('401') ||
        text.toLowerCase().contains('sid') ||
        text.contains('Unauthorized');
  }

  /// 构造单页成绩查询请求体。
  static Map<String, dynamic> buildPayload({
    int pageIndex = 1,
    int pageSize = defaultPageSize,
    List<dynamic> jczy013id = const <dynamic>[],
    List<dynamic> kthList = const <dynamic>[],
  }) {
    return <String, dynamic>{
      'pyfa007id': '1',
      'jczy013id': jczy013id,
      'fxjczy005id': '',
      'cjckflag': 'xsdcjck',
      'kthList': kthList,
      'page': <String, dynamic>{
        'pageIndex': pageIndex,
        'pageSize': pageSize,
        'orderBy': defaultOrderBy,
      },
    };
  }

  /// 将课程列表按课程号（`kth`）索引为 Map。
  static Map<String, dynamic> indexByKth(Iterable<dynamic> courses) {
    final gradesDict = <String, dynamic>{};
    for (final item in courses) {
      if (item is! Map) continue;
      final course = Map<String, dynamic>.from(item);
      final kth = course['kth']?.toString();
      if (kth != null && kth.isNotEmpty) {
        gradesDict[kth] = course;
      }
    }
    return gradesDict;
  }

  /// 从课程集合推导真实学期代码列表（取 `cjlrxq`，格式 `YYYY-YYYY-N`，去重、新学期在前）。
  static List<String> deriveSemesters(Iterable<dynamic> courses) {
    final codes = <String>{};
    final digitsOnly = RegExp(r'^\d+$');
    for (final row in courses) {
      if (row is! Map) continue;
      final code = (row['cjlrxq']?.toString() ?? '').trim();
      final parts = code.split('-');
      if (parts.length == 3 &&
          parts.every((part) => digitsOnly.hasMatch(part))) {
        codes.add(code);
      }
    }
    final sorted = codes.toList()..sort((a, b) => b.compareTo(a));
    return sorted;
  }

  /// 使用已授权的 [HttpSession] 获取全部成绩列表（自动翻页）。
  ///
  /// 返回 `{ errorCode, errorMessage, data: [...] }`。
  static Future<Map<String, dynamic>> fetchAllGrades(
    HttpSession session,
  ) async {
    final jwCookies = session.getCookieDict(domain: jwDomain);
    final jwtToken = jwCookies['token'];
    if (jwtToken == null || jwtToken.isEmpty) {
      throw const SessionExpiredException(
        'Missing JWT token in session cookies. '
        'Authentication may have failed.',
      );
    }

    // 教务网关（2026-11 起的行为变化）对这两个头是硬要求，缺一不可：
    //   1) Accept: application/json —— 缺失时网关返回 application/xml 包装体
    //      （<errorMessage>success</errorMessage>，没有 data），看起来"成功但 0 门课"；
    //   2) userRoleCode: student —— 缺失时业务层报
    //      security.SysPermissionService.userCurrentRole.isNull，同样拿不到数据。
    // 两者同时存在才返回 errorCode=success + 真实成绩列表。
    session.defaultHeaders.addAll(<String, String>{
      'Authorization': 'Bearer $jwtToken',
      'token': jwtToken,
      'Accept': 'application/json',
      'userRoleCode': 'student',
    });

    final allCourses = <Map<String, dynamic>>[];
    var pageIndex = 1;
    const pageSize = defaultPageSize;

    _logger.info('Requesting grade data from API (paginated)...');

    while (true) {
      final payload = buildPayload(pageIndex: pageIndex, pageSize: pageSize);
      final response = await session.post(apiUrl, jsonBody: payload);

      if (response.statusCode == 401) {
        _logger.error('API request failed at page $pageIndex: 401');
        throw SessionExpiredException(
          'API request failed with status: 401. '
          'Response: ${_snippet(response.text)}',
        );
      }

      if (response.statusCode != 200) {
        _logger.error(
          'API request failed at page $pageIndex: ${response.statusCode}',
        );
        throw Exception(
          'API request failed with status: ${response.statusCode}. '
          'Response: ${_snippet(response.text)}',
        );
      }

      final decoded = response.json;
      if (decoded is! Map) {
        throw Exception(
          'Unexpected grade API response format: ${decoded.runtimeType}',
        );
      }
      final respJson = Map<String, dynamic>.from(decoded);

      if (respJson['errorMessage'] == gateway401ErrorMessage) {
        _logger.error('API returned 401 Unauthorized');
        throw const SessionExpiredException(
          'API returned 401 Unauthorized inside HTTP 200 payload.',
        );
      }

      final rawPageData = respJson['data'];
      if (rawPageData is! List || rawPageData.isEmpty) {
        break;
      }

      for (final item in rawPageData) {
        if (item is Map) {
          allCourses.add(Map<String, dynamic>.from(item));
        }
      }
      _logger.debug(
        'Page $pageIndex: ${rawPageData.length} courses '
        '(total: ${allCourses.length})',
      );

      // 检查是否还有下一页
      final totalPages = _parseInt(respJson['totalPages']);
      if (totalPages != null && totalPages > 0 && pageIndex >= totalPages) {
        break;
      }
      if (rawPageData.length < pageSize) {
        break;
      }

      pageIndex++;
    }

    _logger.info(
      'Grade data fetched: ${allCourses.length} courses across $pageIndex pages',
    );
    return <String, dynamic>{
      'errorCode': 'success',
      'errorMessage': null,
      'data': allCourses,
    };
  }

  static int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  // ---------- 会话生命周期 ----------

  HttpSession _newSessionForMode(String mode) {
    return mode == 'cas' ? CasLogin.newSession() : JwLogin.newSession();
  }

  /// 创建并认证一个新的 [HttpSession]。
  ///
  /// 优先复用已保存的登录会话（省掉一次登录、也避开验证码）；
  /// 失效时用凭据重新登录。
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
  ///
  /// 若当前模式为需要验证码的 `cas`，自动回落到默认无验证码入口 `jw`。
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

  /// 获取最新成绩，返回按课程号（`kth`）索引的字典。
  Future<Map<String, dynamic>> fetchGrades() => fetchLatestGrades();

  /// 获取最新成绩，返回按课程号（`kth`）索引的字典（对齐 Python `fetch_latest_grades`）。
  Future<Map<String, dynamic>> fetchLatestGrades() async {
    final result = await _fetchJsonWithRetry();
    final data = result['data'];
    if (data is! List) {
      return <String, dynamic>{};
    }
    return indexByKth(data);
  }

  /// 获取原始成绩 JSON（用于 API 透传，对齐 Python `fetch_grade_json`）。
  Future<Map<String, dynamic>> fetchGradeJson() {
    return _fetchJsonWithRetry();
  }

  /// 拉取成绩；遇到服务端会话失效时强制重登并重试一次。
  ///
  /// 背景（2026-11-07 真机故障）：落盘会话的 JWT 还有效，但服务端
  /// session 已被清理，查询一路 401.1006。监控循环里异常只被记录，
  /// 于是通知静默失效。这里做一次自愈重登，避免整轮白跑。
  Future<Map<String, dynamic>> _fetchJsonWithRetry() async {
    var session = await _createSession();
    late Map<String, dynamic> result;
    try {
      try {
        result = await fetchAllGrades(session);
      } catch (e) {
        if (!isAuthFailure(e)) {
          rethrow;
        }
        _logger.warning('成绩查询遇认证失效，强制重登后重试一次: $e');
        try {
          session.close();
        } catch (_) {}
        session = await _reloginSession();
        result = await fetchAllGrades(session);
      }
    } finally {
      try {
        session.close();
      } catch (_) {}
    }

    if (result['errorCode'] != 'success') {
      throw Exception("成绩 API 返回错误: ${result['errorMessage']}");
    }
    return result;
  }
}
