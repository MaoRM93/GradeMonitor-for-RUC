import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/career_oauth_service.dart';
import 'package:grademonitor/backend/auth/legacy_auth_migration.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/unified_auth_provider.dart';
import 'package:grademonitor/views/auth/force_login_page.dart';

class _MemoryCredentialBackend implements CredentialBackend {
  final Map<String, String> secrets = <String, String>{};
  String? password;

  @override
  Future<void> deletePassword() async => password = null;

  @override
  Future<void> deleteSecret(String name) async => secrets.remove(name);

  @override
  Future<String?> readPassword() async => password;

  @override
  Future<String?> readSecret(String name) async => secrets[name];

  @override
  bool get secureStorageAvailable => true;

  @override
  Future<bool> writePassword(String value) async {
    password = value;
    return true;
  }

  @override
  Future<bool> writeSecret(String name, String value) async {
    secrets[name] = value;
    return true;
  }
}

void main() {
  late Directory tempDir;
  String? prevPrefsPath;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('force_relogin_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    CacheStorage.setActiveAccount(null);
    SessionStore.resetMemoryCache();
    TeachingAuth.reset();
    prevPrefsPath = AppPrefsStorage.debugFilePath;
    AppPrefsStorage.debugFilePath = '${tempDir.path}/app_prefs.json';
    AppPrefsStorage.reload();
  });

  tearDown(() {
    AppPrefsStorage.debugFilePath = prevPrefsPath;
    AppPrefsStorage.reload();
    SessionStore.resetMemoryCache();
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    CacheStorage.setActiveAccount(null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('148 强制重登清理：清空全部旧登录态，同时完整保留成绩、排名与常规设置', () async {
    ForceReloginMigration.markCompleted(requiredBuild: 147);
    // 模拟 147 老用户：已完成引导、已登录、有成绩与排名缓存。
    const account = '20240001';
    CacheStorage.setActiveAccount(account);
    SettingsStorage.saveSettings(<String, dynamic>{
      'username': account,
      'remember_me': true,
      'welcome_completed': true,
      'work_mode': 'full',
      'interval_seconds': 300,
      'auto_monitor_enabled': true,
      'unified_auth': jsonEncode(
        UnifiedAuthRecord(
          account: account,
          lastActiveAuthUtc: DateTime.utc(2026, 12, 18, 12),
          mySessionSaved: true,
          vSessionSaved: true,
          careerAuthorized: true,
          migratedLegacy: true,
        ).toJson(),
      ),
    });

    // 写入用户成绩与排名文件，确认迁移后字节级原样保留。
    final gradesFile = File(CacheStorage.localGradesFileFor(account));
    final ranksFile = File(CacheStorage.localRanksFileFor(account));
    gradesFile.parent.createSync(recursive: true);
    const gradesContent = '{"course_1":{"name":"高等数学","score":"95"}}';
    const ranksContent = '{"rank":5,"total":100}';
    gradesFile.writeAsStringSync(gradesContent);
    ranksFile.writeAsStringSync(ranksContent);

    final backend = _MemoryCredentialBackend();
    final career = CareerOAuthService(backend: backend);
    await career.saveAuthorization(
      account: account,
      token: 'old-career-token',
      cookies: const <String, String>{'sid': 'old-v-cookie'},
    );
    final auth = UnifiedAuthService(career: career);

    SessionStore.memoryOnly = true;
    SessionStore.save(const <String, Map<String, String>>{
      'jw': <String, String>{'token': 'old-jw-jwt'},
    }, username: account);

    expect(ForceReloginMigration.needsClear(), isTrue);
    expect(ForceReloginMigration.needsRelogin(), isTrue);

    final ran = await ForceReloginMigration.runIfNeeded(
      auth: auth,
      cancelReminders: false,
    );
    expect(ran, isTrue);

    // 1. 全部旧登录态已移除。
    expect(SessionStore.hasSession(), isFalse);
    expect(career.hasToken, isFalse);
    expect(career.vCookies, isNull);
    expect(auth.loadRecord().account, isEmpty);
    expect(auth.loadRecord().mySessionSaved, isFalse);
    expect(auth.loadRecord().vSessionSaved, isFalse);
    expect(auth.loadRecord().lastActiveAuthUtc, isNull);
    expect(CacheStorage.activeAccount, isNull);
    final settingsAfter = SettingsStorage.loadSettings();
    expect(settingsAfter['username'], isEmpty);
    expect(settingsAfter['remember_me'], isFalse);

    // 2. 成绩、排名与常规设置 100% 保留。
    expect(gradesFile.existsSync(), isTrue);
    expect(gradesFile.readAsStringSync(), gradesContent);
    expect(ranksFile.existsSync(), isTrue);
    expect(ranksFile.readAsStringSync(), ranksContent);
    expect(settingsAfter['welcome_completed'], isTrue);
    expect(settingsAfter['work_mode'], 'full');
    expect(settingsAfter['interval_seconds'], 300);
    expect(settingsAfter['auto_monitor_enabled'], isTrue);

    // 3. 尚未完成登录，重启仍需强制登录，但不会再次清理新登录态。
    expect(ForceReloginMigration.needsClear(), isFalse);
    expect(ForceReloginMigration.needsRelogin(), isTrue);

    auth.saveRecord(
      UnifiedAuthRecord(
        account: account,
        lastActiveAuthUtc: DateTime.utc(2026, 12, 19, 12),
        mySessionSaved: true,
        vSessionSaved: true,
      ),
    );
    final ranAgain = await ForceReloginMigration.runIfNeeded(
      auth: auth,
      cancelReminders: false,
    );
    expect(ranAgain, isFalse);
    expect(auth.loadRecord().account, account);
    expect(auth.loadRecord().mySessionSaved, isTrue);

    // 4. 完成新版登录后放行。
    ForceReloginMigration.markCompleted();
    expect(ForceReloginMigration.needsRelogin(), isFalse);
  });

  testWidgets('升级后必须选择，默认仅请求数智验证码，选择是才请求微验证码', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _FakeAuthController();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [unifiedAuthProvider.overrideWith((_) => controller)],
        child: MaterialApp(
          theme: AppTheme.lightThemeFor(ThemePreset.classicBlue),
          home: ForceLoginPage(onCompleted: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('您是否希望使用职业规划讲座功能'), findsOneWidget);
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('微验证码'), findsNothing);
    expect(find.text('数智验证码'), findsOneWidget);
    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('是'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('学号'), findsOneWidget);
    expect(find.text('数智与微密码一致'), findsOneWidget);
    expect(find.text('数智验证码'), findsOneWidget);
    expect(controller.requests, ['my', 'my', 'v']);
    expect(find.text('微验证码'), findsOneWidget);
    expect(find.text('验证码加载失败，请您在校园网下重试。'), findsOneWidget);
    expect(find.text('登录凭据仅保存在本机，用于后台监控。'), findsNothing);
    expect(find.textContaining('人大'), findsNothing);
    expect(
      find.textContaining(RegExp('ruc', caseSensitive: false)),
      findsNothing,
    );
    expect(find.widgetWithText(TextButton, '点击此处↗'), findsOneWidget);
    final loginBtn = find.widgetWithText(FilledButton, '登录');
    expect(loginBtn, findsOneWidget);
    final btnWidget = tester.widget<FilledButton>(loginBtn);
    expect(btnWidget.style?.shape?.resolve({}), isA<StadiumBorder>());
    // 强制重登页绝不能提供跳过入口。
    expect(find.textContaining('跳过'), findsNothing);
    expect(find.textContaining('稍后'), findsNothing);
    expect(find.textContaining('暂时进入'), findsNothing);

    // 取消勾选密码一致 → 展示数智密码与微密码两个输入框，依然无“人大”。
    await tester.tap(find.text('数智与微密码一致'));
    await tester.pumpAndSettle();
    expect(find.text('数智密码'), findsOneWidget);
    expect(find.text('微密码'), findsOneWidget);
    expect(find.textContaining('人大'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _FakeAuthController extends StateNotifier<UnifiedAuthView>
    implements UnifiedAuthController {
  final requests = <String>[];
  _FakeAuthController() : super(const UnifiedAuthView());

  @override
  bool get busy => false;

  @override
  Future<String?> clearCredentials() async => null;

  @override
  Future<AuthCaptchaView?> fetchCaptcha(String platform) async {
    requests.add(platform);
    if (platform == 'v') return null;
    return AuthCaptchaView(
      platform: platform,
      captchaId: '$platform-1',
      image: '',
      required: true,
    );
  }

  @override
  Future<UnifiedLoginOutcome> login({
    required String username,
    required String password,
    String? vPassword,
    bool passwordsShared = true,
    String myCaptcha = '',
    String vCaptcha = '',
    bool includeCareer = false,
    bool renewCasOnly = false,
    bool rememberMe = true,
  }) async => UnifiedLoginOutcome.failure('mock');

  @override
  Future<(bool, String)> reauthPlatform({
    required String platform,
    required String password,
    String captcha = '',
  }) async => (false, 'mock');

  @override
  Future<UnifiedLoginOutcome> reauthenticate({
    required String password,
    String myCaptcha = '',
    bool includeCareer = false,
    bool renewCasOnly = false,
    bool rememberMe = true,
  }) async => UnifiedLoginOutcome.failure('mock');

  @override
  Future<void> refresh() async {}
}
