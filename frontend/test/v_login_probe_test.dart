import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/v_login.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

class _Session extends HttpSession {
  _Session(this.target, this.html);
  final String? target;
  final String html;
  final urls = <String>[];

  @override
  Future<HttpSessionResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 1),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) async {
    urls.add(url);
    if (allowRedirects || urls.length > 2)
      throw StateError('unexpected request');
    final next = urls.length == 1
        ? 'https://v.ruc.edu.cn/oauth2/authorize'
        : target;
    return HttpSessionResponse(
      statusCode: next == null ? 200 : 302,
      url: url,
      headers: {
        if (next != null) 'location': [next],
      },
      bodyBytes: Uint8List.fromList(utf8.encode(html)),
    );
  }
}

void main() {
  const callback = 'https://career.ruc.edu.cn/oauth/callback';
  for (final (target, html, expected) in [
    ('$callback?code=test', '', PlatformAuthState.authenticated),
    ('/auth/login', '', PlatformAuthState.sessionExpired),
    (
      null,
      '<iframe src="/auth/login"></iframe>',
      PlatformAuthState.sessionExpired,
    ),
    ('$callback?error=denied', '', PlatformAuthState.serverUnavailable),
    (
      'https://example.org/oauth/callback?code=test',
      '',
      PlatformAuthState.serverUnavailable,
    ),
    (null, 'unknown', PlatformAuthState.serverUnavailable),
  ]) {
    test('微人大检查 $target $html', () async {
      final session = _Session(target, html);
      addTearDown(session.close);
      expect(await VLogin.probe(session), expected);
      expect(session.urls, [
        'https://career.ruc.edu.cn/oauth/authorization',
        'https://v.ruc.edu.cn/oauth2/authorize',
      ]);
    });
  }
}
