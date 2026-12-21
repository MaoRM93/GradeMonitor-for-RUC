import 'dart:async';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/cas_login.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/service/grade_service.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

class _MockCasSession extends HttpSession {
  _MockCasSession(this._handler);

  final Future<HttpSessionResponse> Function(
    String url,
    _MockCasSession session,
  )
  _handler;
  final List<String> requestedUrls = <String>[];

  @override
  Future<HttpSessionResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) {
    requestedUrls.add(url);
    return _handler(url, this);
  }
}

void main() {
  test('教务缺少 Cookie 且没有跳转登录页时保留父域 CASTGC 并允许重试', () async {
    final session = _MockCasSession(
      (url, _) async => HttpSessionResponse(
        statusCode: 200,
        url: url,
        headers: const {},
        bodyBytes: Uint8List(0),
      ),
    );
    addTearDown(session.close);
    session.setCookie('CASTGC', 'active', domain: '.ruc.edu.cn', path: '/cas/');
    await expectLater(
      CasLogin.silentRenew(session),
      throwsA(
        isA<LoginError>().having((e) => e.kind, 'kind', LoginError.kindNetwork),
      ),
    );
    expect(CasLogin.hasCastgc(session), isTrue);
  });
  test('仅同账号 CAS 在主动认证后 168 小时内可续期，并开启静默密码重登', () {
    final start = DateTime.utc(2026, 1, 1);
    final record = UnifiedAuthRecord(account: 'a', lastActiveAuthUtc: start);
    final end = start.add(const Duration(hours: 168));
    final before = end.subtract(const Duration(seconds: 1));
    expect(LoginManager.canRenewCas('a', record, nowUtc: before), isTrue);
    expect(LoginManager.canRenewCas('a', record, nowUtc: end), isFalse);
    expect(LoginManager.canRenewCas('b', record, nowUtc: before), isFalse);
    expect(
      LoginManager.canRenewCas('a', const UnifiedAuthRecord(account: 'a')),
      isFalse,
    );
    expect(
      LoginManager.canRenewCas(
        'a',
        record.copyWith(myLoginMode: 'jw'),
        nowUtc: before,
      ),
      isFalse,
    );
    expect(LoginManager.automaticRenewal, isTrue);
  });

  test('相同版本的多个401仅续期一次，迟到的401复用新版本', () async {
    final gate = SessionFlight<int>();
    await gate.run(() async => 1);
    final old = gate.version;
    final pending = Completer<int>();
    var calls = 0;
    Future<int> renew() {
      calls++;
      return pending.future;
    }

    final batch = List.generate(20, (_) => gate.run(renew, rejected: old));
    pending.complete(2);
    expect(await Future.wait(batch), everyElement(2));
    expect(await gate.run(renew, rejected: old), 2);
    expect(calls, 1);
  });
  test('退出和切换账号后旧续期不得覆盖新会话', () async {
    final gate = SessionFlight<String>();
    final old = Completer<String>();
    final future = gate.run(() => old.future);
    gate.reset();
    expect(await gate.run(() async => 'B'), 'B');
    final check = expectLater(future, throwsStateError);
    old.complete('A');
    await check;
    expect(gate.current, 'B');
  });
  test('失败后释放互斥并允许重试', () async {
    final gate = SessionFlight<int>();
    await expectLater(
      gate.run(() async => throw TimeoutException('timeout')),
      throwsA(isA<TimeoutException>()),
    );
    expect(await gate.run(() async => 3), 3);
  });
  test('仅接受当前账号的缓存', () {
    expect(TeachingAuth.owns('A', {'username': 'A'}), isTrue);
    expect(TeachingAuth.owns('B', {'username': 'A'}), isFalse);
    expect(TeachingAuth.owns('A', {}), isFalse);
    expect(TeachingAuth.owns('', {'username': ''}), isFalse);
  });
  test('区分会话失效和普通业务错误', () {
    for (final message in [
      'HTTP 401',
      'security.httpstatu.401.1006',
      "The Claim 'sid' value doesn't match the required one.",
    ]) {
      expect(GradeService.isAuthFailure(message), isTrue);
    }
    for (final message in [
      'HTTP 403',
      'HTTP 503',
      'course 4012',
      'outside campus',
      'TimeoutException',
    ]) {
      expect(GradeService.isAuthFailure(message), isFalse);
    }
  });

  test(
    'CasLogin.silentRenew 清除过期 jw Cookie 并在 callbackAuthorize 停顿后补跳成功',
    () async {
      var step = 0;
      final session = _MockCasSession((url, s) async {
        // 确认发起 oauthlogin 时旧的失效 jw cookie 已被清除，但 CASTGC 保留
        expect(s.getCookieDict(domain: 'jw.ruc.edu.cn'), isEmpty);
        expect(CasLogin.hasCastgc(s), isTrue);
        step++;
        if (step == 1 && url == CasLogin.oauthloginEntry) {
          return HttpSessionResponse(
            statusCode: 200,
            url:
                'https://cas.ruc.edu.cn/cas/oauth2.0/callbackAuthorize?ticket=ST-1',
            headers: const <String, List<String>>{},
            bodyBytes: Uint8List(0),
          );
        }
        s.setCookie(
          'SESSION',
          'new-session',
          domain: 'jw.ruc.edu.cn',
          path: '/',
        );
        s.setCookie('token', 'new-jwt', domain: 'jw.ruc.edu.cn', path: '/');
        s.setCookie(
          'authcode',
          '2024000001',
          domain: 'jw.ruc.edu.cn',
          path: '/',
        );
        return HttpSessionResponse(
          statusCode: 200,
          url: 'https://jw.ruc.edu.cn/Njw2017/index.html',
          headers: const <String, List<String>>{},
          bodyBytes: Uint8List(0),
        );
      });
      addTearDown(session.close);

      session.setCookie(
        'CASTGC',
        'tgt-7d',
        domain: '.cas.ruc.edu.cn',
        path: '/cas/',
      );
      session.setCookie(
        'SESSION',
        'stale-session',
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );
      session.setCookie(
        'token',
        'stale-jwt',
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );
      session.setCookie(
        'authcode',
        '2024000001',
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );

      final ok = await CasLogin.silentRenew(session);
      expect(ok, isTrue);
      expect(step, 2);
      expect(session.requestedUrls, [
        CasLogin.oauthloginEntry,
        CasLogin.oauthloginEntry,
      ]);
      expect(
        session.getCookieDict(domain: 'jw.ruc.edu.cn')['token'],
        'new-jwt',
      );
      expect(
        session.getCookieDict(domain: 'cas.ruc.edu.cn')['CASTGC'],
        'tgt-7d',
      );
    },
  );

  test('CasLogin.silentRenew 遇到服务端维护或网关时不误判为 CASTGC 失效', () async {
    final maintSession = _MockCasSession((url, s) async {
      return HttpSessionResponse(
        statusCode: 503,
        url: url,
        headers: const <String, List<String>>{},
        bodyBytes: Uint8List.fromList(utf8.encode('系统维护中')),
      );
    });
    addTearDown(maintSession.close);
    maintSession.setCookie(
      'CASTGC',
      'tgt-7d',
      domain: 'cas.ruc.edu.cn',
      path: '/cas/',
    );

    await expectLater(
      CasLogin.silentRenew(maintSession),
      throwsA(
        isA<LoginError>().having(
          (e) => e.kind,
          'kind',
          LoginError.kindMaintenance,
        ),
      ),
    );

    final expiredSession = _MockCasSession((url, s) async {
      return HttpSessionResponse(
        statusCode: 200,
        url:
            'https://cas.ruc.edu.cn/cas/login?service=https%3A%2F%2Fjw.ruc.edu.cn',
        headers: const <String, List<String>>{},
        bodyBytes: Uint8List(0),
      );
    });
    addTearDown(expiredSession.close);
    expiredSession.setCookie(
      'CASTGC',
      'tgt-expired',
      domain: 'cas.ruc.edu.cn',
      path: '/cas/',
    );

    expect(await CasLogin.silentRenew(expiredSession), isFalse);
  });
}
