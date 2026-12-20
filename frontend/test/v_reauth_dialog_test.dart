import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/service/nav_signal.dart';
import 'package:grademonitor/providers/unified_auth_provider.dart';
import 'package:grademonitor/views/auth/v_reauth_dialog.dart';

class _Api extends Fake implements ApiClient {
  final calls = <String>[];
  bool fail = false;

  @override
  Future<Response> getUnifiedCaptcha(String platform) async {
    calls.add('captcha:$platform');
    return Response(
      requestOptions: RequestOptions(),
      data: {'platform': platform, 'required': false},
    );
  }

  @override
  Future<Response> reauthPlatform({
    required String username,
    required String platform,
    required String password,
    String captcha = '',
  }) async {
    calls.add('login:$platform:$username');
    expect(password, 'mock-password');
    return Response(
      requestOptions: RequestOptions(),
      data: {'ok': !fail, 'message': '授权回调失败'},
    );
  }
}

class _Controller extends UnifiedAuthController {
  _Controller(_Api api) : super(api) {
    state = const UnifiedAuthView(
      account: 'student',
      my: PlatformAuthView(state: 'authenticated', sessionSaved: true),
      v: PlatformAuthView(state: 'sessionExpired'),
      lastActiveAuthUtc: '2026-12-18T00:00:00Z',
      nextReauthUtc: '2026-12-24T00:00:00Z',
    );
  }
  UnifiedAuthView get current => state;
}

void main() {
  testWidgets('单独登录微人大，不请求数智验证码、不延长统一周期', (tester) async {
    final api = _Api();
    final auth = _Controller(api);
    final before = auth.current;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [unifiedAuthProvider.overrideWith((ref) => auth)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showVReauthDialog(context, ref),
                child: const Text('微账号'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('微账号'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('微密码'), findsOneWidget);
    expect(find.text('数智密码'), findsNothing);
    await tester.enterText(find.byType(TextField), 'mock-password');
    await tester.tap(find.text('重新登录'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(api.calls, ['captcha:v', 'login:v:student']);
    expect(auth.current.my, same(before.my));
    expect(auth.current.vSignedIn, isTrue);
    expect(auth.current.careerAuthorized, isTrue);
    expect(auth.current.showVExpiry, isFalse);
    expect(auth.current.lastActiveAuthUtc, before.lastActiveAuthUtc);
    expect(auth.current.nextReauthUtc, before.nextReauthUtc);
  });

  testWidgets('从高级设置开启失败时回退并保留数智登录', (tester) async {
    final api = _Api()..fail = true;
    final auth = _Controller(api);
    final before = auth.current;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [unifiedAuthProvider.overrideWith((_) => auth)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () =>
                    showVReauthDialog(context, ref, enabling: true),
                child: const Text('开启'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('开启'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'mock-password');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.text('认证失败，原因是：授权回调失败，已为您回退到功能关闭状态，敬请关注后续修复。'), findsOneWidget);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('开启'), findsOneWidget);
    expect(auth.current.my, same(before.my));
    expect(auth.current.careerAuthorized, isFalse);
  });

  test('旧微账号通知不触发全屏，统一到期通知仍保留全屏路由', () {
    addTearDown(() {
      navRequest.value = null;
      authDeepLinkSignal.value = null;
    });
    requestAuthDeepLink(
      parseAuthDeepLink('grademonitor://auth?route=reminder')!,
    );
    expect(authDeepLinkSignal.value, isNull);
    expect(navRequest.value, AppNavTarget.settings);
    requestAuthDeepLink(
      const AuthDeepLinkTarget(route: 'reauth', platform: 'v'),
    );
    expect(authDeepLinkSignal.value, isNull);
    expect(navRequest.value, AppNavTarget.settings);
    requestAuthDeepLink(const AuthDeepLinkTarget(route: 'reauth'));
    expect(navRequest.value, AppNavTarget.reauth);
  });
}
