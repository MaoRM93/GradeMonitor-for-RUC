import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/v_login.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

/// 模拟微人大 + 职业平台的完整链路，只用于验证自动识别登录的重试语义。
///
/// - `prepare`：授权入口 → authorize（带 iframe 的登录页）→ login 页（含 CSRF）
///   → 验证码接口；
/// - `authenticate`：POST 登录 → 授权跳转链 → 落地页 fragment 带 token。
class _Server extends HttpSession {
  _Server({this.rejectCodes = const <String>[], this.captchaRequired = true});

  /// 这些验证码会被服务端判为错误（模拟识别结果不准）。
  final List<String> rejectCodes;
  final bool captchaRequired;

  final List<String> urls = <String>[];
  final List<String> submittedCodes = <String>[];
  int captchaFetches = 0;
  int posts = 0;
  bool authorized = false;

  static const String _authorize =
      'https://v.ruc.edu.cn/oauth2/authorize?state=mock';

  @override
  Future<HttpSessionResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 1),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    urls.add(url);
    String? next;
    var body = '';

    if (url == '${VLogin.careerOrigin}${VLogin.careerEntryPath}') {
      next = _authorize;
    } else if (url == _authorize) {
      // 登录前 authorize 是带登录框的页面；密码通过后同一地址改为下发回调。
      if (authorized) {
        next = 'https://career.ruc.edu.cn/oauth/callback?code=mock';
      } else {
        body = '<html><iframe src="/auth/login?proxy=true"></iframe></html>';
      }
    } else if (url.startsWith('${VLogin.vOrigin}${VLogin.loginPath}')) {
      body = '<html><input id="csrftoken" value="csrf-mock"/></html>';
    } else if (url == '${VLogin.vOrigin}${VLogin.captchaPath}') {
      captchaFetches++;
      return HttpSessionResponse(
        statusCode: 200,
        url: url,
        headers: const <String, List<String>>{},
        bodyBytes: Uint8List.fromList(
          utf8.encode(
            jsonEncode(
              captchaRequired
                  ? <String, dynamic>{
                      'check': 'yes',
                      'id': 'captcha-$captchaFetches',
                      'b64s': 'iVBORw0KGgo=',
                    }
                  : <String, dynamic>{'check': 'no'},
            ),
          ),
        ),
      );
    } else if (url.startsWith('https://career.ruc.edu.cn/oauth/callback?')) {
      next = 'https://career.ruc.edu.cn/stu/#/home?token=career-mock';
    }

    return HttpSessionResponse(
      statusCode: next == null ? 200 : 302,
      url: url,
      headers: <String, List<String>>{
        if (next != null) 'location': <String>[next],
      },
      bodyBytes: Uint8List.fromList(utf8.encode(body)),
    );
  }

  @override
  Future<HttpSessionResponse> post(
    String url, {
    Object? body,
    Map<String, String>? formData,
    Map<String, dynamic>? jsonBody,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 1),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    posts++;
    final code = (jsonBody?['code'] ?? '').toString();
    submittedCodes.add(code);
    if (rejectCodes.contains(code)) {
      return HttpSessionResponse(
        statusCode: 200,
        url: url,
        headers: const <String, List<String>>{},
        bodyBytes: Uint8List.fromList(utf8.encode('验证码错误')),
      );
    }
    authorized = true;
    setCookie('v-session', 'ok', domain: VLogin.vHost, path: '/');
    return HttpSessionResponse(
      statusCode: 200,
      url: url,
      headers: const <String, List<String>>{},
      bodyBytes: Uint8List.fromList(
        utf8.encode(
          jsonEncode(<String, dynamic>{
            'redirect_uri': Uri.encodeComponent(_authorize),
          }),
        ),
      ),
    );
  }
}

Future<VLoginOutcome> _solve(
  _Server server, {
  required String Function(String dataUrl) recognise,
  int attempts = 3,
}) {
  return VLogin.loginWithSolver(
    server,
    account: 'student',
    password: 'secret',
    recognise: recognise,
    attempts: attempts,
  );
}

void main() {
  test('识别正确时一次成功并拿到职业令牌', () async {
    final server = _Server();
    addTearDown(server.close);
    final outcome = await _solve(server, recognise: (_) => 'abcd');
    expect(outcome.careerToken, 'career-mock');
    expect(outcome.cookies, isNotEmpty);
    expect(server.submittedCodes, <String>['abcd']);
    expect(server.posts, 1);
  });

  test('验证码被拒后重新取图重试，密码只提交有效的那一次', () async {
    final server = _Server(rejectCodes: <String>['bad1', 'bad2']);
    addTearDown(server.close);
    var round = 0;
    final outcome = await _solve(
      server,
      recognise: (_) => <String>['bad1', 'bad2', 'good'][round++],
    );
    expect(outcome.careerToken, 'career-mock');
    expect(server.submittedCodes, <String>['bad1', 'bad2', 'good']);
    // 每轮都重新取登录页与验证码，避免复用已作废的 CSRF。
    expect(server.captchaFetches, 3);
  });

  test('识别返回空串时换图，不提交空验证码', () async {
    final server = _Server();
    addTearDown(server.close);
    var round = 0;
    final outcome = await _solve(
      server,
      recognise: (_) => round++ == 0 ? '' : 'good',
    );
    expect(outcome.careerToken, 'career-mock');
    expect(server.submittedCodes, <String>['good']);
    expect(server.posts, 1);
  });

  test('识别全部不可用时抛出验证码错误，不误报密码错误', () async {
    final server = _Server();
    addTearDown(server.close);
    await expectLater(
      _solve(server, recognise: (_) => ''),
      throwsA(
        isA<UnifiedAuthError>().having(
          (e) => e.kind,
          'kind',
          UnifiedAuthErrorKind.vCaptcha,
        ),
      ),
    );
    expect(server.posts, 0);
  });

  test('尝试次数用尽后抛出最后一次分类错误', () async {
    final server = _Server(rejectCodes: <String>['bad']);
    addTearDown(server.close);
    await expectLater(
      _solve(server, recognise: (_) => 'bad', attempts: 2),
      throwsA(
        isA<UnifiedAuthError>().having(
          (e) => e.kind,
          'kind',
          UnifiedAuthErrorKind.vCaptcha,
        ),
      ),
    );
    expect(server.submittedCodes, <String>['bad', 'bad']);
  });

  test('服务端不需要验证码时直接登录，不调用识别', () async {
    final server = _Server(captchaRequired: false);
    addTearDown(server.close);
    var recognised = 0;
    final outcome = await _solve(
      server,
      recognise: (_) {
        recognised++;
        return 'unused';
      },
    );
    expect(outcome.careerToken, 'career-mock');
    expect(recognised, 0);
    expect(server.submittedCodes, <String>['']);
  });

  test('attempts 小于 1 直接拒绝，不发起任何请求', () async {
    final server = _Server();
    addTearDown(server.close);
    await expectLater(
      _solve(server, recognise: (_) => 'abcd', attempts: 0),
      throwsA(
        isA<UnifiedAuthError>().having(
          (e) => e.kind,
          'kind',
          UnifiedAuthErrorKind.vCaptcha,
        ),
      ),
    );
    expect(server.urls, isEmpty);
  });
}
