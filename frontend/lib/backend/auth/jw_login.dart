/// 教务系统直连登录（登录方式 2：`jw.ruc.edu.cn`）。
///
/// 1:1 移植自 `backend/auth/jw_login.py`：
/// - 通常不需要验证码（`secService/kaptcha/check/must.json` 返回 `data: false`），
///   风控触发时保留验证码分支（无验证码时 `kaptcha` 传字面量 `"testa"`）。
/// - `userCodeType` 必须是 `"ldap"`（微人大账号）。
/// - 必须携带固定网关请求头：`app: PCWEB`、`userRoleCode: student`、
///   `Accept: application/json`、`KAPTCHA-KEY-GENERATOR-REDIS`、`Origin`、`Referer`。
/// - 登录成功后手工将 `data.token` 与 `data.authcode` 写入 `jw.ruc.edu.cn` Cookie。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.auth.jw_login');

/// 教务系统直连登录与会话探活。
class JwLogin {
  JwLogin._();

  static const String jwBase = 'https://jw.ruc.edu.cn';
  static const String secApi = '$jwBase/secService';
  static const String loginPage = '$jwBase/Njw2017/login.html';

  /// 成绩接口地址（探活与查询共用同一 resourceCode/apiCode）。
  static const String gradeApiUrl =
      '$jwBase/resService/jwxtpt/v1/xsd/cjgl_xsxdsq/findKccjList'
      '?resourceCode=XSMH0526'
      '&apiCode=jw.xsd.xsdInfo.controller.CjglKccjckController.findKccjList';

  static const Map<String, String> _kaptchaHeader = <String, String>{
    'KAPTCHA-KEY-GENERATOR-REDIS': 'securityKaptchaRedisServiceAdapter',
  };

  /// 教务网关（2026-11 起）要求的固定请求头。
  static const Map<String, String> jwHeaders = <String, String>{
    'app': 'PCWEB',
    'X-Requested-With': 'XMLHttpRequest',
    'locale': 'zh_CN',
    'userRoleCode': 'student',
    'Accept': 'application/json',
    'Origin': jwBase,
    'Referer': loginPage,
  };

  static const String _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// 探活结果常量。
  static const String probeOk = 'ok';
  static const String probeExpired = 'expired';
  static const String probeError = 'error';

  /// 创建带教务系统必需请求头的 [HttpSession]。
  static HttpSession newSession() {
    return HttpSession(
      defaultHeaders: <String, String>{
        'User-Agent': _userAgent,
        'Accept-Language': 'zh-CN,zh;q=0.9',
        ..._kaptchaHeader,
        ...jwHeaders,
      },
      trustEnv: false,
    );
  }

  /// 询问服务端本次登录是否需要验证码。
  ///
  /// 失败时保守返回 `false`（当成不需要），让登录 POST 去给出真实错误。
  static Future<bool> captchaRequired(HttpSession session) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final url = '$secApi/kaptcha/check/must.json?resourceCode=resourceCode&t=$ts';
    try {
      final resp = await session.get(
        url,
        timeout: const Duration(seconds: 15),
      );
      final payload = resp.json;
      final need = payload is Map && _isTruthy(payload['data']);
      _logger.info('教务系统登录是否需要验证码: $need');
      return need;
    } catch (e) {
      _logger.warning('查询验证码要求失败（按不需要处理）: $e');
      return false;
    }
  }

  /// 下载验证码图片（通常为 4 位，可能包含字母或数字）。
  static Future<Uint8List> fetchCaptcha(HttpSession session) async {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final url =
        '$secApi/kaptcha?t=$ts'
        '&KAPTCHA-KEY-GENERATOR-REDIS=securityKaptchaRedisServiceAdapter';
    final resp = await session.get(
      url,
      timeout: const Duration(seconds: 20),
    );
    if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) {
      throw StateError('获取验证码失败: HTTP ${resp.statusCode}');
    }
    return resp.bodyBytes;
  }

  /// 把登录响应里的 `token` / `authcode` 写进 `jw.ruc.edu.cn` Cookie。
  static void _applyTokens(
    HttpSession session,
    Map<String, dynamic> data,
    String username,
  ) {
    final token = (data['token'] ?? '').toString();
    final rawAuthcode = data['authcode'];
    final authcode =
        (rawAuthcode != null && rawAuthcode.toString().isNotEmpty)
            ? rawAuthcode.toString()
            : username;
    if (token.isNotEmpty) {
      session.setCookie(
        'token',
        token,
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );
    }
    if (authcode.isNotEmpty) {
      session.setCookie(
        'authcode',
        authcode,
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );
    }
  }

  /// 执行教务系统直连登录。
  ///
  /// 成功后 [session] 内会带上 jw 的 `SESSION` / `token` / `authcode`。
  /// 失败抛出分类后的 [LoginError]。
  static Future<void> login(
    HttpSession session,
    String username,
    String password, {
    String captcha = '',
  }) async {
    // 先访问登录页，让服务端种下会话 cookie（风控/验证码都绑在这个会话上）
    try {
      await session.get(loginPage, timeout: const Duration(seconds: 20));
    } catch (e) {
      if (_isNetworkException(e)) {
        throw LoginError(LoginError.kindNetwork, '无法访问教务系统登录页: $e');
      }
      rethrow;
    }

    final need = await captchaRequired(session);
    if (need && captcha.isEmpty) {
      throw LoginError(
        LoginError.kindCaptchaRequired,
        '教务系统本次登录需要验证码',
      );
    }

    final body = <String, dynamic>{
      'userCode': username,
      'password': password,
      // 无验证码时前端也传字面量 "testa"，服务端会忽略
      'kaptcha': captcha.isNotEmpty ? captcha : 'testa',
      'userCodeType': 'ldap',
    };

    HttpSessionResponse resp;
    try {
      resp = await session.post(
        '$secApi/login',
        jsonBody: body,
        timeout: const Duration(seconds: 30),
        allowRedirects: false,
      );
    } catch (e) {
      if (_isNetworkException(e)) {
        throw LoginError(LoginError.kindNetwork, '登录请求失败: $e');
      }
      rethrow;
    }

    if (resp.statusCode >= 500) {
      throw LoginError(
        LoginError.kindMaintenance,
        '教务系统登录接口异常 (HTTP ${resp.statusCode})',
      );
    }

    Map<String, dynamic> payload;
    try {
      final decoded = resp.json;
      if (decoded is! Map) {
        throw const FormatException('response root is not a JSON object');
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      final preview =
          resp.text.length > 200 ? resp.text.substring(0, 200) : resp.text;
      throw LoginError(
        LoginError.kindMaintenance,
        '登录响应不是 JSON (HTTP ${resp.statusCode}): $preview',
      );
    }

    final errorCode = (payload['errorCode'] ?? '').toString();
    if (errorCode == 'success') {
      final rawData = payload['data'];
      if (rawData is! Map ||
          (rawData['token'] == null ||
              rawData['token'].toString().isEmpty)) {
        final summary = payload.toString();
        final preview =
            summary.length > 200 ? summary.substring(0, 200) : summary;
        throw LoginError(
          LoginError.kindMaintenance,
          '登录成功但未返回 token: $preview',
        );
      }
      final data = Map<String, dynamic>.from(rawData);
      _applyTokens(session, data, username);
      final keys = session.getCookieDict(domain: 'jw.ruc.edu.cn').keys.toList();
      _logger.info(
        '教务系统直连登录成功 (userCodeType=ldap, cookies: $keys)',
      );
      return;
    }

    // ---- 失败分类 ----
    final message = (payload['errorMessage'] ?? '').toString();
    final rawParams = payload['errorMessageParam'];
    final paramsList = rawParams is List
        ? rawParams.map((e) => e.toString()).toList()
        : (rawParams != null ? <String>[rawParams.toString()] : <String>[]);
    final paramsJoined = paramsList.join(' ');
    final lowered = '$message $paramsJoined'.toLowerCase();

    if (lowered.contains('kaptcha') || paramsJoined.contains('验证码')) {
      throw LoginError(
        LoginError.kindCaptchaInvalid,
        '验证码错误: $message $paramsList',
      );
    }

    if (errorCode.endsWith('401.1001') || paramsJoined.contains('密码')) {
      throw LoginError(
        LoginError.kindBadCredentials,
        '账号或密码错误: $message $paramsList',
      );
    }

    if (paramsList.toString().contains('维护') || lowered.contains('maintain')) {
      throw LoginError(
        LoginError.kindMaintenance,
        '教务系统维护中: $message $paramsList',
      );
    }

    throw LoginError(
      errorCode.startsWith('security.httpstatu.401')
          ? LoginError.kindBadCredentials
          : LoginError.kindMaintenance,
      '登录失败 ($errorCode): $message $paramsList',
    );
  }

  /// 解析 jw `token` (JWT) 的过期时间戳（秒）；解析失败返回 `null`。
  static double? tokenExpiry(HttpSession session) {
    final token = session.getCookieDict(domain: 'jw.ruc.edu.cn')['token'];
    if (token == null || token.isEmpty) {
      return null;
    }
    final parts = token.split('.');
    if (parts.length < 2) {
      return null;
    }
    try {
      final normalized = base64Url.normalize(parts[1]);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is! Map) return null;
      final expRaw = decoded['exp'];
      double? exp;
      if (expRaw is num) {
        exp = expRaw.toDouble();
      } else if (expRaw is String) {
        exp = double.tryParse(expRaw);
      }
      if (exp == null || exp == 0) return null;
      return exp;
    } catch (_) {
      return null;
    }
  }

  /// jw `token` 是否仍在有效期内（预留 [skewSeconds] 秒余量）。
  static bool tokenValid(HttpSession session, {int skewSeconds = 300}) {
    final exp = tokenExpiry(session);
    if (exp == null) return false;
    final nowSeconds = DateTime.now().millisecondsSinceEpoch / 1000.0;
    return exp > nowSeconds + skewSeconds;
  }

  /// 向服务端探活，确认会话**真的**还能用（[tokenValid] 只查本地 exp）。
  ///
  /// 用 `pageSize=1` 的极小请求探测，返回 [probeOk] / [probeExpired] / [probeError]。
  static Future<String> probeSession(
    HttpSession session, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final jwtToken = session.getCookieDict(domain: 'jw.ruc.edu.cn')['token'];
    if (jwtToken == null || jwtToken.isEmpty) {
      return probeExpired;
    }

    final headers = <String, String>{
      'Authorization': 'Bearer $jwtToken',
      'token': jwtToken,
      'Accept': 'application/json',
      'userRoleCode': 'student',
    };
    final payload = <String, dynamic>{
      'pyfa007id': '1',
      'jczy013id': <dynamic>[],
      'fxjczy005id': '',
      'cjckflag': 'xsdcjck',
      'kthList': <dynamic>[],
      'page': <String, dynamic>{
        'pageIndex': 1,
        'pageSize': 1,
        'orderBy': '[{"field":"jczy013id","sortType":"asc"}]',
      },
    };

    HttpSessionResponse resp;
    try {
      resp = await session.post(
        gradeApiUrl,
        jsonBody: payload,
        headers: headers,
        timeout: timeout,
      );
    } catch (e) {
      if (_isNetworkException(e)) {
        _logger.warning('会话探活请求失败（按无法判定处理）: $e');
        return probeError;
      }
      _logger.warning('会话探活异常（按无法判定处理）: $e');
      return probeError;
    }

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      _logger.info('会话探活：服务端返回 HTTP ${resp.statusCode}，判定会话已失效');
      return probeExpired;
    }

    if (resp.statusCode != 200) {
      _logger.warning('会话探活：HTTP ${resp.statusCode}，按无法判定处理');
      return probeError;
    }

    Map<String, dynamic> body;
    try {
      final decoded = resp.json;
      if (decoded is! Map) {
        _logger.warning('会话探活：响应不是 JSON 对象，按无法判定处理');
        return probeError;
      }
      body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      _logger.warning('会话探活：响应不是 JSON，按无法判定处理');
      return probeError;
    }

    final errorCode = (body['errorCode'] ?? '').toString();
    final errorMessage = (body['errorMessage'] ?? '').toString();

    // 401.1006 = "The Claim 'sid' value doesn't match the required one."
    if (errorCode.endsWith('401.1006') ||
        errorMessage.toLowerCase().contains('sid')) {
      _logger.info('会话探活：服务端判定 sid 失效（$errorCode），需要续期');
      return probeExpired;
    }

    if (errorCode == 'success') {
      return probeOk;
    }

    // 其他业务错误（权限、参数等）说明会话本身是通的，不能据此判定失效
    _logger.warning('会话探活：业务返回 $errorCode $errorMessage，按会话有效处理');
    return probeOk;
  }

  /// 验证当前会话是否有效（对 [probeSession] 的布尔封装）。
  static Future<bool> verifySession(
    HttpSession session, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    return (await probeSession(session, timeout: timeout)) == probeOk;
  }

  static bool _isTruthy(dynamic value) {
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) return value.isNotEmpty && value.toLowerCase() != 'false';
    if (value is Iterable) return value.isNotEmpty;
    if (value is Map) return value.isNotEmpty;
    return true;
  }

  static bool _isNetworkException(Object e) {
    return e is SocketException ||
        e is HttpException ||
        e is HandshakeException ||
        e is TlsException ||
        e is TimeoutException ||
        e is IOException;
  }
}
