import 'dart:io';
import 'package:grademonitor/backend/service/career_practice/career_practice_models.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/career_oauth_service.dart';
import 'package:grademonitor/backend/auth/legacy_auth_migration.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';

/// 模拟的系统安全存储：全部在内存里，不接触钥匙串 / DPAPI。
class _FakeBackend implements CredentialBackend {
  final Map<String, String> secrets = <String, String>{};
  String? password;
  int deletePasswordCalls = 0;

  @override
  bool get secureStorageAvailable => true;

  @override
  Future<String?> readSecret(String name) async => secrets[name];

  @override
  Future<bool> writeSecret(String name, String value) async {
    secrets[name] = value;
    return true;
  }

  @override
  Future<void> deleteSecret(String name) async {
    secrets.remove(name);
  }

  @override
  Future<String?> readPassword() async => password;

  @override
  Future<bool> writePassword(String value) async {
    password = value;
    return true;
  }

  @override
  Future<void> deletePassword() async {
    deletePasswordCount++;
  }

  int deletePasswordCount = 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late UnifiedAuthService auth;
  late _FakeBackend backend;
  late LegacyAuthMigration migration;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_legacy_migration_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    auth = UnifiedAuthService();
    backend = _FakeBackend();
    migration = LegacyAuthMigration(auth: auth, backend: backend);
  });

  test('职业平台拒绝复用上一学号的授权和会话', () async {
    final career = CareerOAuthService(backend: backend);
    await career.saveAuthorization(
      account: 'A',
      token: 'test',
      cookies: {'session': 'test'},
    );
    for (final user in ['A', 'B']) {
      SettingsStorage.updateSettings({'username': user});
      auth.saveRecord(
        UnifiedAuthRecord(
          account: user,
          mySessionSaved: true,
          careerEnabled:true,vSessionSaved: true,
          lastActiveAuthUtc: DateTime.now().toUtc(),
        ),
      );
      expect(career.matchesAccount, user == 'A');
    }
    await expectLater(
      career.requireSession(),
      throwsA(isA<CareerPracticeFailure>()),
    );
    await career.clearAll();
    await career.saveVSession(account: 'B', cookies: {'session': 'new'});
    expect(career.hasToken, isFalse);
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void seedLegacy({String? account, String? loginMode, String? password}) {
    final Map<String, dynamic> updates = <String, dynamic>{};
    if (account != null) updates['username'] = account;
    if (loginMode != null) updates['login_mode'] = loginMode;
    if (updates.isNotEmpty) SettingsStorage.updateSettings(updates);
    if (password != null) backend.password = password;
  }

  group('基础迁移', () {
    test('没有旧账号信息时不写记录，等用户首次登录', () async {
      expect(migration.needsMigration, isFalse);
      final LegacyMigrationResult result = await migration.run();
      expect(result.ran, isFalse);
      expect(auth.loadRecord().migratedLegacy, isFalse);
      expect(auth.loadRecord().account, isEmpty);
    });

    test('保留原有学号，且绝不伪造主动认证时间', () async {
      seedLegacy(account: '2024000002', loginMode: 'cas');
      final LegacyMigrationResult result = await migration.run();
      expect(result.ran, isTrue);
      expect(result.account, '2024000002');
      final UnifiedAuthRecord record = auth.loadRecord();
      expect(record.account, '2024000002');
      expect(record.migratedLegacy, isTrue);
      expect(record.myLoginMode, LoginManager.modeCas);
      // 没有可靠的旧认证时间：保持为空，六天周期从下次主动认证开始。
      expect(record.lastActiveAuthUtc, isNull);
      expect(UnifiedAuthService.reauthRequired(), isTrue);
    });

    test('迁移过程不删除成绩、课表等本地缓存', () async {
      final File cache = File('${tempDir.path}/grades_cache.json');
      cache.writeAsStringSync('{"keep":true}');
      seedLegacy(account: '2024000003', loginMode: 'cas');
      await migration.run();
      expect(cache.existsSync(), isTrue);
      expect(cache.readAsStringSync(), '{"keep":true}');
    });

    test('清理旧版本不安全的兜底凭据文件', () async {
      final File fallback = File('${tempDir.path}/credentials.bin');
      fallback.writeAsBytesSync(<int>[1, 2, 3]);
      seedLegacy(account: '2024000004', loginMode: 'cas');
      final LegacyMigrationResult result = await migration.run();
      expect(result.purgedLegacyFiles, isTrue);
      expect(fallback.existsSync(), isFalse);
    });
  });

  group('旧登录方式与密码归属', () {
    test('CAS 登录的旧密码保持为共用密码', () async {
      seedLegacy(account: '2024000005', loginMode: 'cas', password: 'p@ss');
      final LegacyMigrationResult result = await migration.run();
      expect(result.loginMode, LoginManager.modeCas);
      expect(auth.loadRecord().passwordsShared, isTrue);
      expect(result.vPasswordMoved, isFalse);
      expect(backend.password, 'p@ss');
      expect(backend.secrets, isEmpty);
    });

    test('传统登录（微人大）的旧密码归位到微人大独立密码槽', () async {
      seedLegacy(account: '2024000006', loginMode: 'vruc', password: 'vpass');
      final LegacyMigrationResult result = await migration.run();
      expect(result.vPasswordMoved, isTrue);
      expect(auth.loadRecord().passwordsShared, isFalse);
      expect(backend.secrets[UnifiedAuthService.vPasswordSecret], 'vpass');
      // 归位后教务密码槽不再保留同一份密码。
      expect(backend.deletePasswordCount, 1);
      expect(result.needsManualReauth, isTrue);
    });

    test('微人大密码槽已有值时不被旧密码覆盖', () async {
      backend.secrets[UnifiedAuthService.vPasswordSecret] = 'existing';
      seedLegacy(account: '2024000007', loginMode: 'vruc', password: 'legacy');
      final LegacyMigrationResult result = await migration.run();
      expect(result.vPasswordMoved, isFalse);
      expect(backend.secrets[UnifiedAuthService.vPasswordSecret], 'existing');
      expect(backend.deletePasswordCount, 0);
    });

    test('没有旧密码时不会凭空写入微人大密码', () async {
      seedLegacy(account: '2024000008', loginMode: 'vruc');
      final LegacyMigrationResult result = await migration.run();
      expect(result.vPasswordMoved, isFalse);
      expect(backend.secrets, isEmpty);
    });
  });

  group('会话保留与幂等', () {
    test('保留已有会话，不因缺少微人大认证而清除教务状态', () async {
      auth.saveRecord(
        const UnifiedAuthRecord(account: '2024000009', mySessionSaved: true),
      );
      final LegacyMigrationResult result = await migration.run();
      expect(result.sessionRetained, isTrue);
      expect(auth.loadRecord().mySessionSaved, isTrue);
      expect(auth.loadRecord().vSessionSaved, isFalse);
    });

    test('迁移可以重复执行且不重复写入', () async {
      seedLegacy(account: '2024000010', loginMode: 'vruc', password: 'vpass');
      final LegacyMigrationResult first = await migration.run();
      expect(first.ran, isTrue);
      final UnifiedAuthRecord afterFirst = auth.loadRecord();
      final LegacyMigrationResult second = await migration.run();
      expect(second.ran, isFalse);
      expect(second.account, afterFirst.account);
      expect(migration.needsMigration, isFalse);
      final UnifiedAuthRecord afterSecond = auth.loadRecord();
      expect(afterSecond.account, afterFirst.account);
      expect(afterSecond.myLoginMode, afterFirst.myLoginMode);
      expect(afterSecond.passwordsShared, afterFirst.passwordsShared);
      expect(afterSecond.lastActiveAuthUtc, isNull);
    });

    test('已有统一认证记录的学号优先于旧版本学号', () async {
      auth.saveRecord(const UnifiedAuthRecord(account: '2024999999'));
      seedLegacy(account: '2024111111', loginMode: 'cas');
      final LegacyMigrationResult result = await migration.run();
      expect(result.account, '2024999999');
      expect(auth.loadRecord().account, '2024999999');
    });
  });
}
