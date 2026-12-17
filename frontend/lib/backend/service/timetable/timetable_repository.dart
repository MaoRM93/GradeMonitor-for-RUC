/// 课表数据仓库：可注入 transport/fetch，真实实现走 TeachingAuth + HttpSession。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/service/grade_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

import 'timetable_models.dart';
import 'timetable_parser.dart';
import 'timetable_time.dart';

const String timetableBaseUrl = 'https://jw.ruc.edu.cn/resService/jwxtpt/v1';

const String pathFindSemesterList = '/jczy/jwPublic_dic/findPublicDic';
const String pathSearchPlanList = '/xsd/xsdjsjygl_info/searchPkgl002List';
const String pathFindWeekCalendar = '/jczy/educationInfo_jxzlInfo/findWeekCalendarList';
const String pathSearchOneXskbList = '/xsd/xsdqxxkb_info/searchOneXskbList';
const String pathFindXsdTtkMx = '/xsd/xsdqxxkb_info/findXsdTtkMx';

// 学生课表菜单的网关路由。逻辑路径保持不变，只有真实传输需要查询参数。
Uri timetableEndpoint(String baseUrl, String path) {
  const codes = {
    pathFindSemesterList: 'com.qzdatasoft.jwPublic.controller.JwPublicController.findPublicDic',
    pathSearchPlanList: 'jw.xsd.xsdInfo.controller.XsdJsjyglController.searchPkgl002List',
    pathFindWeekCalendar: 'com.qzdatasoft.jw.jczy.educationinfo.controller.WeekCalendarInfoController.findWeekCalendarList',
    pathSearchOneXskbList: 'jw.xsd.xsdInfo.controller.XsdQxxkbController.searchOneXskbList',
    pathFindXsdTtkMx: 'jw.xsd.xsdInfo.controller.XsdQxxkbController.findXsdTtkMx',
  };
  return Uri.parse('$baseUrl$path').replace(queryParameters: {
    'resourceCode': path == pathFindSemesterList ? 'ZYGL08' : 'XSMH0701',
    'apiCode': codes[path]!,
  });
}

/// 业务/网络异常（消息不含个人明细）。
class TimetableApiException implements Exception {
  final String code;
  final String message;
  final bool authFailure;
  final bool offline;

  const TimetableApiException(
    this.message, {
    this.code = '',
    this.authFailure = false,
    this.offline = false,
  });

  @override
  String toString() => 'TimetableApiException($code): $message';
}

/// 可注入传输层抽象。
abstract class TimetableTransport {
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
    HttpSession session,
  );
}

/// 也可以注入纯函数形式的 fetch。
typedef TimetableFetch = Future<Map<String, dynamic>> Function(
  String path,
  Map<String, dynamic> body,
  HttpSession session,
);

/// 测试用/无会话传输器包装。
class TimetableFetchTransport implements TimetableTransport {
  final TimetableFetch fetch;

  const TimetableFetchTransport(this.fetch);

  @override
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
    HttpSession session,
  ) =>
      fetch(path, body, session);
}

/// 真实传输实现：TeachingAuth.query + HttpSession.post。
class TimetableRemoteTransport implements TimetableTransport {
  final String account;
  final String password;
  final String baseUrl;
  final Duration timeout;

  TimetableRemoteTransport({
    required this.account,
    required this.password,
    this.baseUrl = timetableBaseUrl,
    this.timeout = const Duration(seconds: 20),
  });

  @override
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
    HttpSession session,
  ) async {
    return TeachingAuth.query(
      account,
      password,
      (authorizedSession) => _postWithSession(authorizedSession, path, body),
      GradeService.isAuthFailure,
    );
  }

  Future<Map<String, dynamic>> _postWithSession(
    HttpSession session,
    String path,
    Map<String, dynamic> body,
  ) async {
    final url = timetableEndpoint(baseUrl, path).toString();
    final jwt = session.getCookieDict(domain: GradeService.jwDomain)['token'];
    if (jwt == null || jwt.isEmpty) {
      throw const SessionExpiredException('Missing JWT token in session cookies.');
    }
    final headers = <String, String>{
      'Accept': 'application/json',
      'Authorization': 'Bearer $jwt',
      'token': jwt,
    };
    headers['userRoleCode'] = 'student';
    try {
      final response = await session.post(
        url,
        jsonBody: body,
        headers: headers,
        timeout: timeout,
      );
      if (response.statusCode == 401) {
        throw TimetableApiException('HTTP 401', code: 'http_401', authFailure: true);
      }
      if (response.statusCode == 429) {
        final retryAfter = response.header('retry-after') ?? '';
        throw TimetableApiException(
          retryAfter.isNotEmpty ? '请求过于频繁，请 $retryAfter 秒后再试' : '请求过于频繁，请稍后再试',
          code: 'http_429',
        );
      }
      if (response.statusCode == 503) {
        throw LoginError(kindMaintenance);
      }
      if (!response.ok) {
        throw TimetableApiException('HTTP ${response.statusCode}', code: 'http_${response.statusCode}');
      }
      final dynamic decoded;
      try {
        decoded = jsonDecode(response.text);
      } catch (_) {
        throw const TimetableApiException('响应不是合法 JSON', code: 'bad_json');
      }
      if (decoded is! Map) {
        throw const TimetableApiException('响应结构异常', code: 'bad_shape');
      }
      final map = Map<String, dynamic>.from(decoded);
      // 网关 401 内嵌错误：交由 TeachingAuth.query 重登重试。
      final errorCode = (map['errorCode'] ?? '').toString();
      final errorMessage = (map['errorMessage'] ?? '').toString();
      if (GradeService.isAuthFailure(errorCode) || GradeService.isAuthFailure(errorMessage)) {
        throw TimetableApiException('HTTP 401', code: errorCode, authFailure: true);
      }
      return map;
    } on TimetableApiException {
      rethrow;
    } on LoginError {
      rethrow;
    } on SessionExpiredException {
      rethrow;
    } on TimeoutException {
      throw const TimetableApiException('请求超时', code: 'timeout', offline: true);
    } on SocketException {
      throw const TimetableApiException('网络不可用', code: 'offline', offline: true);
    } on HandshakeException {
      throw const TimetableApiException('网络连接失败', code: 'offline', offline: true);
    } on TlsException {
      throw const TimetableApiException('网络连接失败', code: 'offline', offline: true);
    } on HttpException {
      throw const TimetableApiException('网络请求异常', code: 'offline', offline: true);
    } on IOException {
      throw const TimetableApiException('网络不可用', code: 'offline', offline: true);
    } catch (e) {
      final text = e.toString();
      if (GradeService.isAuthFailure(text) || text.contains('HTTP 401')) {
        throw TimetableApiException('HTTP 401', code: 'http_401', authFailure: true);
      }
      if (text.contains('SocketException') || text.contains('Failed host lookup') || text.contains('Network is unreachable')) {
        throw const TimetableApiException('网络不可用', code: 'offline', offline: true);
      }
      rethrow;
    }
  }
}

/// 课表仓库。
class TimetableRepository {
  final TimetableTransport transport;

  /// 多方案时优先选择的方案 id；未指定或无匹配则取第一个。
  final String? selectedPlanId;
  final DateTime Function() clock;

  TimetableRepository({
    required this.transport,
    this.selectedPlanId,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  factory TimetableRepository.fromFetch(
    TimetableFetch fetch, {
    String? selectedPlanId,
    DateTime Function()? clock,
  }) =>
      TimetableRepository(
        transport: TimetableFetchTransport(fetch),
        selectedPlanId: selectedPlanId,
        clock: clock,
      );

  factory TimetableRepository.live({
    required String account,
    required String password,
    String? selectedPlanId,
    String baseUrl = timetableBaseUrl,
    Duration timeout = const Duration(seconds: 20),
  }) =>
      TimetableRepository(
        transport: TimetableRemoteTransport(
          account: account,
          password: password,
          baseUrl: baseUrl,
          timeout: timeout,
        ),
        selectedPlanId: selectedPlanId,
      );

  Future<Map<String, dynamic>> _call(
    String path,
    Map<String, dynamic> body,
  ) async {
    final session = HttpSession();
    try {
      final response = await transport.post(path, body, session);
      _validateBusiness(response, path);
      return response;
    } finally {
      session.close();
    }
  }

  /// 仅 errorCode=='success' 才视为成功。
  void _validateBusiness(Map<String, dynamic> response, String path) {
    final code = response['errorCode'];
    if (code == 'success') return;
    final message = (response['errorMessage'] ?? response['msg'] ?? '').toString();
    throw TimetableApiException(
      message.isEmpty ? '服务返回错误' : message,
      code: (code ?? '').toString(),
      authFailure: GradeService.isAuthFailure(code ?? '') || GradeService.isAuthFailure(message),
    );
  }

  /// 枚举学期。
  Future<List<Semester>> fetchSemesters() async {
    final data = await _call(pathFindSemesterList, const <String, dynamic>{
      'JwPublicXnxq': <String, dynamic>{},
    });
    return parseSemesterList(data);
  }

  /// 读取培养方案列表（多方案时优先 selectedPlanId，否则第一个）。
  Future<List<TimetablePlan>> fetchPlans(String semesterId) async {
    final data = await _call(pathSearchPlanList, <String, dynamic>{
      'jczy013id': semesterId,
      'dwcheck': '1',
    });
    return parsePlans(data);
  }

  /// 周历。
  Future<WeekCalendar> fetchWeekCalendar(String semesterId) async {
    final data = await _call(pathFindWeekCalendar, <String, dynamic>{
      'xnxq': semesterId,
    });
    return parseWeekCalendar(data);
  }

  /// 拉取完整课表快照（基础课表 + 调停课合并去重）。
  Future<TimetableSnapshot> fetchSnapshot(
    String semesterId, {
    String? semesterName,
    String? planId,
    bool includeAdjustments = true,
  }) async {
    final plans = await fetchPlans(semesterId);
    String resolvedPlan = '';
    if (plans.isNotEmpty) {
      final wanted = planId ?? selectedPlanId;
      if (wanted != null && wanted.isNotEmpty) {
        final match = plans.where((p) => p.id == wanted);
        resolvedPlan = match.isNotEmpty ? match.first.id : plans.first.id;
      } else {
        resolvedPlan = plans.first.id;
      }
    }

    if (resolvedPlan.isEmpty) {
      throw const TimetableApiException('该学期暂无排课方案', code: 'no_plan');
    }
    final calendar = await fetchWeekCalendar(semesterId);

    final baseResponse = await _call(pathSearchOneXskbList, <String, dynamic>{
      'jczy013id': semesterId,
      if (resolvedPlan.isNotEmpty) 'pkgl002id': resolvedPlan,
    });
    final baseExtract = extractScheduleItems(baseResponse);
    final baseCourses = parseCourseList(
      baseExtract.items,
      weekStartDate: calendar.weekStartDate,
    );

    // 仅 errorCode success 且 data 是空数组才算“确认空表”。
    final dataField = baseResponse['data'];
    final bool baseConfirmedEmpty =
        baseExtract.confirmedEmpty && dataField is List && dataField.isEmpty;

    var adjustments = <TimetableCourse>[];
    if (includeAdjustments && baseCourses.isNotEmpty) {
      // 调停课查询键来自基础课表记录，不假定等于 kkgl004id。
      final ids = <String>[];
      for (final c in baseCourses) {
        if (c.pkgl004id.isNotEmpty && !ids.contains(c.pkgl004id)) ids.add(c.pkgl004id);
      }
      if (ids.isNotEmpty) {
        try {
          final adjustResponse = await _call(pathFindXsdTtkMx, <String, dynamic>{
            'jczy013id': semesterId,
            'pkgl004idList': ids,
            'page': {'pageIndex': 1, 'pageSize': 30, 'orderBy': '[{"field":"id","sortType":"asc"}]'},
          });
          final adjustExtract = extractScheduleItems(adjustResponse);
          // 变更历史可能只有审批字段，不能用这种记录覆盖可用的基础课表。
          adjustments = parseCourseList(
            adjustExtract.items,
            weekStartDate: calendar.weekStartDate,
            fromAdjustment: true,
          ).where((c) => c.weekday > 0 && c.kcName.isNotEmpty && c.sections.isNotEmpty).toList();
        } on TimetableApiException catch (e) {
          // 调停课接口失败不丢弃基础课表；认证失败向上抛。
          if (e.authFailure) rethrow;
        } catch (_) {
          // 调停课字段/接口尚未核实，宽容降级为仅基础课表。
        }
      }
    }

    final merged = mergeAdjustments(baseCourses, adjustments);
    final confirmedEmpty = baseConfirmedEmpty && merged.isEmpty;
    final nowWall = beijingWallClock(clock());
    return TimetableSnapshot(
      semesterId: semesterId,
      semesterName: semesterName ?? semesterId,
      courses: merged,
      fetchedAt: nowWall,
      confirmedEmpty: confirmedEmpty,
      weekStartDate: calendar.weekStartDate,
      teachingWeekCount: calendar.teachingWeekCount,
    );
  }
}
