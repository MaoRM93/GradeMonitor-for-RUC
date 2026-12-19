import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../utils/http_session.dart';
import 'career_practice_models.dart';

/// 官方平台地址。所有请求都必须命中这个 https 源。
const String careerPracticeOrigin = 'https://career.ruc.edu.cn';
const String careerPracticeHost = 'career.ruc.edu.cn';

const String _detailPath = '/open/api/activity/guiding/show';
const String _profilePath = '/api/student/odata/info';
const String _enrollRecordPath = '/open/api/activity/guiding/enroll';
const String _submitPath = '/api/activity/guiding/enroll';
const String _removePath = '/api/activity/enroll/remove';

/// 会话来源：微人大 + 职业平台授权后的 Cookie 会话由上层注入。
abstract class CareerSessionProvider {
  /// 返回已授权的 [HttpSession]；拿不到授权时抛
  /// [CareerPracticeFailure]（kind 为 [CareerPracticeFailureKind.auth]）。
  Future<HttpSession> requireSession();

  /// 服务层发现授权失效时通知上层清理。
  void invalidate();
}

/// HTTP 传输抽象。默认实现走 [HttpSession]，测试可注入假实现。
abstract class CareerPracticeTransport {
  Future<HttpSessionResponse> get(
    HttpSession session,
    Uri uri, {
    required Duration timeout,
    required Map<String, String> headers,
  });

  Future<HttpSessionResponse> post(
    HttpSession session,
    Uri uri, {
    required Map<String, dynamic> jsonBody,
    required Duration timeout,
    required Map<String, String> headers,
  });

  void close();
}

class HttpCareerPracticeTransport implements CareerPracticeTransport {
  bool _closed = false;

  @override
  Future<HttpSessionResponse> get(
    HttpSession session,
    Uri uri, {
    required Duration timeout,
    required Map<String, String> headers,
  }) {
    _ensureOpen();
    return session.get(
      uri.toString(),
      headers: headers,
      timeout: timeout,
      allowRedirects: false,
    );
  }

  @override
  Future<HttpSessionResponse> post(
    HttpSession session,
    Uri uri, {
    required Map<String, dynamic> jsonBody,
    required Duration timeout,
    required Map<String, String> headers,
  }) {
    _ensureOpen();
    return session.post(
      uri.toString(),
      jsonBody: jsonBody,
      headers: headers,
      timeout: timeout,
      allowRedirects: false,
    );
  }

  void _ensureOpen() {
    if (_closed) {
      throw const CareerPracticeFailure(CareerPracticeFailureKind.unavailable);
    }
  }

  @override
  void close() {
    _closed = true;
  }
}

/// 职业指导活动的报名服务。
///
/// 约定：
/// - 只访问 `https://career.ruc.edu.cn`；
/// - 单次请求超时 8 秒；
/// - 写操作（报名、退报）只发一次请求，绝不自动重试；
/// - 不打印 Cookie、个人资料或表单答案。
class CareerPracticeService {
  CareerPracticeService({
    required this.sessionProvider,
    CareerPracticeTransport? transport,
    this.timeout = const Duration(seconds: 8),
  }) : _transport = transport ?? HttpCareerPracticeTransport();

  final CareerSessionProvider sessionProvider;
  final CareerPracticeTransport _transport;
  final Duration timeout;

  static const Map<String, String> _readHeaders = <String, String>{
    'Accept': 'application/json',
  };

  static const Map<String, String> _writeHeaders = <String, String>{
    'Accept': 'application/json',
    'Content-Type': 'application/json',
  };

  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    _transport.close();
  }

  // ------------------------------------------------------------ 公开接口

  Future<CareerActivityDetail> fetchDetail(String activityId) async {
    final id = activityId.trim();
    if (id.isEmpty) throw ArgumentError('活动 ID 不能为空');
    final uri = _uri(_detailPath, <String, String>{'id': id});
    final data = await _readData(uri);
    final detail = _parseOrUnavailable(
      () => CareerActivityDetail.fromJson(data),
    );
    if (detail.id.isNotEmpty && detail.id != id) {
      throw const CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        serverMessage: '活动详情与请求不一致',
      );
    }
    return detail;
  }

  Future<CareerStudentProfile> fetchProfile() async {
    final uri = _uri(_profilePath);
    final data = await _readData(uri);
    final profile = _parseOrUnavailable(
      () => CareerStudentProfile.fromJson(data),
    );
    if (!profile.hasIdentity) {
      throw const CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        serverMessage: '未取到学号或姓名，请稍后重试',
      );
    }
    return profile;
  }

  /// 未报名返回 null；有记录返回其原始 Map（不持久化、不打日志）。
  Future<Map<String, dynamic>?> fetchEnrollRecord(String activityId) async {
    final id = activityId.trim();
    if (id.isEmpty) throw ArgumentError('活动 ID 不能为空');
    final uri = _uri(_enrollRecordPath, <String, String>{'activity_id': id});
    final session = await _session();
    final HttpSessionResponse response;
    try {
      response = await _send(
        () => _transport.get(
          session,
          uri,
          timeout: timeout,
          headers: _readHeaders,
        ),
      );
    } finally {
      session.close();
    }
    _ensureSuccessStatus(response);
    final body = _decodeEnvelope(response);
    final code = _codeOf(body);
    if (code == 0 || code == 200) {
      final data = body['data'];
      if (data is Map) return Map<String, dynamic>.from(data);
      return null;
    }
    // 只有 code==500 且 msg 明确是“未找到报名记录”才算未报名。
    if (code == 500) {
      final msg = _messageOf(body);
      if (msg.contains('未找到报名记录')) return null;
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: response.statusCode,
        serverMessage: msg.isEmpty ? null : msg,
      );
    }
    throw CareerPracticeFailure(
      CareerPracticeFailureKind.unavailable,
      statusCode: response.statusCode,
      serverMessage: _messageOf(body).isEmpty ? null : _messageOf(body),
    );
  }

  Future<CareerEnrollOutcome> submitEnroll({
    required CareerActivityDetail detail,
    required CareerStudentProfile profile,
    required List<CareerFormField> form,
  }) async {
    final id = detail.id.trim();
    if (id.isEmpty) {
      return CareerEnrollOutcome.failed(
        const CareerPracticeFailure(
          CareerPracticeFailureKind.business,
          serverMessage: '活动信息不完整，无法报名',
        ),
      );
    }
    if (!profile.hasIdentity) {
      return CareerEnrollOutcome.failed(
        const CareerPracticeFailure(
          CareerPracticeFailureKind.business,
          serverMessage: '缺少学号或姓名，无法报名',
        ),
      );
    }
    // 不支持的字段类型：直接拒绝，不发请求。
    for (final field in form) {
      if (!field.supported) {
        return CareerEnrollOutcome.failed(
          CareerPracticeFailure(
            CareerPracticeFailureKind.unsupportedForm,
            serverMessage: '“${field.label}”使用了暂不支持的填写类型',
          ),
        );
      }
    }
    // 校验失败：取第一条错误，不发请求。
    for (final field in form) {
      final error = field.validate();
      if (error != null) {
        return CareerEnrollOutcome.failed(
          CareerPracticeFailure(
            CareerPracticeFailureKind.business,
            serverMessage: error,
          ),
        );
      }
    }

    final formJson = jsonEncode(
      <Map<String, dynamic>>[for (final field in form) field.toJson()],
    );
    final body = <String, dynamic>{
      'userNumber': profile.userNumber,
      'userName': profile.userName,
      'userDepartment': profile.userDepartment,
      'userClass': profile.userClass,
      'activityId': id,
      'userEducation': profile.userEducation,
      'userGender': profile.userGender,
      'formJson': formJson,
    };

    final uri = _uri(_submitPath);
    try {
      final data = await _writeData(uri, body);
      return CareerEnrollOutcome.success(
        data['msg'] is String && (data['msg'] as String).trim().isNotEmpty
            ? (data['msg'] as String).trim()
            : '报名已提交，请在活动详情查看报名状态',
      );
    } on CareerPracticeFailure catch (failure) {
      return CareerEnrollOutcome.failed(
        failure,
        message: _writeFailureMessage(failure, '报名'),
      );
    }
  }

  Future<CareerEnrollOutcome> removeEnroll(String activityId) async {
    final id = activityId.trim();
    if (id.isEmpty) {
      return CareerEnrollOutcome.failed(
        const CareerPracticeFailure(
          CareerPracticeFailureKind.business,
          serverMessage: '活动 ID 不能为空',
        ),
      );
    }
    final uri = _uri(_removePath);
    final body = <String, dynamic>{'activityId': id, 'type': 'guiding'};
    try {
      final data = await _writeData(uri, body);
      return CareerEnrollOutcome.success(
        data['msg'] is String && (data['msg'] as String).trim().isNotEmpty
            ? (data['msg'] as String).trim()
            : '已取消报名，请在活动详情确认报名状态',
      );
    } on CareerPracticeFailure catch (failure) {
      return CareerEnrollOutcome.failed(
        failure,
        message: _writeFailureMessage(failure, '取消报名'),
      );
    }
  }

  // ------------------------------------------------------------ 内部实现

  /// 写操作失败文案：超时/断网时明确要求用户自行去详情页确认，避免重复提交。
  String _writeFailureMessage(CareerPracticeFailure failure, String action) {
    switch (failure.kind) {
      case CareerPracticeFailureKind.network:
        return failure.timedOut
            ? '$action请求超时，请稍后在活动详情确认报名状态'
            : '$action时网络异常，请稍后在活动详情确认报名状态';
      case CareerPracticeFailureKind.auth:
        return '职业发展平台授权已失效，请重新授权后再试';
      case CareerPracticeFailureKind.unavailable:
        return failure.serverMessage?.trim().isNotEmpty == true
            ? failure.serverMessage!.trim()
            : '职业发展平台暂时不可用，请稍后在活动详情确认报名状态';
      case CareerPracticeFailureKind.unsupportedForm:
      case CareerPracticeFailureKind.business:
        return failure.message;
    }
  }

  Future<HttpSession> _session() async {
    if (_closed) {
      throw const CareerPracticeFailure(CareerPracticeFailureKind.unavailable);
    }
    try {
      return await sessionProvider.requireSession();
    } on CareerPracticeFailure {
      rethrow;
    } catch (_) {
      throw const CareerPracticeFailure(CareerPracticeFailureKind.auth);
    }
  }

  /// 所有 URL 都必须落在固定官方源上。
  Uri _uri(String path, [Map<String, String>? query]) {
    final uri = Uri.parse('$careerPracticeOrigin$path')
        .replace(queryParameters: query == null || query.isEmpty ? null : query);
    if (uri.scheme != 'https' ||
        uri.host != careerPracticeHost ||
        (uri.hasPort && uri.port != 443)) {
      throw const CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        serverMessage: '仅允许访问职业发展平台官方地址',
      );
    }
    return uri;
  }

  /// 统一捕获超时与网络异常，不在这里重试。
  Future<HttpSessionResponse> _send(
    Future<HttpSessionResponse> Function() send,
  ) async {
    if (_closed) {
      throw const CareerPracticeFailure(CareerPracticeFailureKind.unavailable);
    }
    try {
      return await send();
    } on TimeoutException {
      throw const CareerPracticeFailure(
        CareerPracticeFailureKind.network,
        timedOut: true,
      );
    } on IOException {
      // 断网、DNS 失败、TLS 握手失败（HandshakeException 是 IOException 子类）
      // 都归为网络异常；写操作不在这里重试。
      throw const CareerPracticeFailure(CareerPracticeFailureKind.network);
    } on CareerPracticeFailure {
      rethrow;
    } catch (_) {
      throw const CareerPracticeFailure(CareerPracticeFailureKind.unavailable);
    }
  }

  void _ensureSuccessStatus(HttpSessionResponse response) {
    final status = response.statusCode;
    if (status == 401 || status == 403) {
      _invalidate();
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.auth,
        statusCode: status,
      );
    }
    if (status >= 300 && status < 400) {
      final location = (response.header('location') ?? '').toLowerCase();
      final isLogin =
          location.contains('login') ||
          location.contains('oauth') ||
          location.contains('authorization') ||
          location.contains('v.ruc.edu.cn');
      if (isLogin) {
        _invalidate();
        throw CareerPracticeFailure(
          CareerPracticeFailureKind.auth,
          statusCode: status,
        );
      }
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: status,
      );
    }
    if (status < 200 || status >= 300) {
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: status,
      );
    }
  }

  void _invalidate() {
    try {
      sessionProvider.invalidate();
    } catch (_) {
      // 清理失败不影响本次错误上报。
    }
  }

  Map<String, dynamic> _decodeEnvelope(HttpSessionResponse response) {
    dynamic decoded;
    try {
      decoded = jsonDecode(response.text);
    } catch (_) {
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: response.statusCode,
      );
    }
    if (decoded is! Map) {
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: response.statusCode,
      );
    }
    return Map<String, dynamic>.from(decoded);
  }

  int? _codeOf(Map<String, dynamic> body) {
    final code = body['code'];
    if (code is int) return code;
    if (code is num) return code.toInt();
    if (code is String) return int.tryParse(code.trim());
    return null;
  }

  String _messageOf(Map<String, dynamic> body) {
    final msg = body['msg'] ?? body['message'];
    return msg is String ? msg.trim() : '';
  }

  /// 读接口：要求 code ∈ {0, 200} 且 data 是对象。
  Future<Map<String, dynamic>> _readData(Uri uri) async {
    final session = await _session();
    final HttpSessionResponse response;
    try {
      response = await _send(
        () => _transport.get(
          session,
          uri,
          timeout: timeout,
          headers: _readHeaders,
        ),
      );
    } finally {
      session.close();
    }
    _ensureSuccessStatus(response);
    final body = _decodeEnvelope(response);
    final code = _codeOf(body);
    if (code == 401 || code == 403) {
      _invalidate();
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.auth,
        statusCode: response.statusCode,
      );
    }
    if (code != 0 && code != 200) {
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: response.statusCode,
        serverMessage: _messageOf(body).isEmpty ? null : _messageOf(body),
      );
    }
    final data = body['data'];
    if (data is! Map) {
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        statusCode: response.statusCode,
      );
    }
    return Map<String, dynamic>.from(data);
  }

  /// 写接口：只发一次请求；业务拒绝归为 business，其余归为 unavailable。
  Future<Map<String, dynamic>> _writeData(
    Uri uri,
    Map<String, dynamic> body,
  ) async {
    final session = await _session();
    final HttpSessionResponse response;
    try {
      response = await _send(
        () => _transport.post(
          session,
          uri,
          jsonBody: body,
          timeout: timeout,
          headers: _writeHeaders,
        ),
      );
    } finally {
      session.close();
    }
    _ensureSuccessStatus(response);
    final envelope = _decodeEnvelope(response);
    final code = _codeOf(envelope);
    if (code == 401 || code == 403) {
      _invalidate();
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.auth,
        statusCode: response.statusCode,
      );
    }
    if (code != 0 && code != 200) {
      final msg = _messageOf(envelope);
      throw CareerPracticeFailure(
        CareerPracticeFailureKind.business,
        statusCode: response.statusCode,
        serverMessage: msg.isEmpty ? null : msg,
      );
    }
    return envelope;
  }

  T _parseOrUnavailable<T>(T Function() parse) {
    try {
      return parse();
    } on CareerPracticeFailure {
      rethrow;
    } catch (_) {
      throw const CareerPracticeFailure(
        CareerPracticeFailureKind.unavailable,
        serverMessage: '职业发展平台返回的数据无法解析',
      );
    }
  }
}
