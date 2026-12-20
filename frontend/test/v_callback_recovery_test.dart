import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/v_login.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/providers/unified_auth_provider.dart';

class _Server extends HttpSession {
  _Server(this.failures);
  int failures;
  int posts = 0;
  int entries = 0;
  static const authorize = 'https://v.ruc.edu.cn/oauth2/authorize?state=a%2Bb';
  @override
  Future<HttpSessionResponse> post(
    String url, {
    Object? body,
    Map<String, String>? formData,
    Map<String, dynamic>? jsonBody,
    Map<String, String>? headers,
    Duration timeout = Duration.zero,
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    posts++;
    setCookie('mock', 'ok', domain: VLogin.vHost);
    return HttpSessionResponse(
      statusCode: 200,
      url: url,
      headers: const {},
      bodyBytes: Uint8List.fromList(
        utf8.encode(
          jsonEncode({'redirect_uri': Uri.encodeComponent(authorize)}),
        ),
      ),
    );
  }

  @override
  Future<HttpSessionResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = Duration.zero,
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    String? next;
    if (url.endsWith('/oauth/authorization') && failures != -1) {
      entries++;
      next = authorize;
    } else if (url == authorize) {
      if (failures-- <= 0)
        next = 'https://career.ruc.edu.cn/oauth/callback?code=mock';
    } else if (url.startsWith('https://career.ruc.edu.cn/oauth/callback?')) {
      next = 'https://career.ruc.edu.cn/stu/#/home?token=mock';
    }
    return HttpSessionResponse(
      statusCode: next == null ? 200 : 302,
      url: url,
      headers: {
        if (next != null) 'location': [next],
      },
      bodyBytes: Uint8List(0),
    );
  }

  Future<VLoginOutcome> login() => VLogin.authenticate(
    VAuthContext(
      session: this,
      authorizeUri: Uri.parse(authorize),
      csrfToken: 'test',
      captchaId: '',
      captchaRequired: false,
    ),
    account: 'test',
    password: 'test',
  );
}

void main() {
  test('授权入口没有跳转时不能当作登录后回调失败', () async {
    final server = _Server(-1);
    addTearDown(server.close);
    await expectLater(
      VLogin.prepare(server),
      throwsA(
        isA<UnifiedAuthError>().having(
          (e) => e.kind,
          'kind',
          UnifiedAuthErrorKind.serverUnavailable,
        ),
      ),
    );
    expect(server.posts, 0);
  });
  for (final failures in [0, 1, 2]) {
    test('整体编码的授权地址，模拟 $failures 次异常，不重复提交密码', () async {
      final server = _Server(failures);
      addTearDown(server.close);
      if (failures == 2) {
        await expectLater(
          server.login(),
          throwsA(
            isA<UnifiedAuthError>().having(
              (e) => e.kind,
              'kind',
              UnifiedAuthErrorKind.oauthCallback,
            ),
          ),
        );
      } else {
        expect((await server.login()).careerToken, 'mock');
      }
      expect(server.posts, 1);
      expect(server.entries, failures == 0 ? 0 : 1);
    });
  }
  test('数智成功后任意微认证错误都不阻断', () {
    for (final kind in UnifiedAuthErrorKind.values) {
      for (final myOk in [true, false]) {
        final result = UnifiedLoginResult(
          my: myOk
              ? const PlatformLoginResult.ok(AuthPlatform.my)
              : const PlatformLoginResult(platform: AuthPlatform.my, ok: false),
          v: PlatformLoginResult.failed(
            AuthPlatform.v,
            UnifiedAuthError(kind, platform: AuthPlatform.v),
          ),
          snapshot: UnifiedAuthSnapshot.empty(),
        );
        final ui = UnifiedLoginOutcome.fromJson(result.toJson());
        expect(
          ui.canContinue,
          myOk,
        );
        expect(ui.vOk, isFalse);
      }
    }
  });
}
