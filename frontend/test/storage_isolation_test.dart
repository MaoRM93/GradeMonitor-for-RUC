import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

import 'support/test_storage_isolation.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_storage_isolation_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
  });

  tearDown(() {
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('未配置测试安全存储隔离时拒绝访问正式系统存储', () {
    CredentialsStorage.testBackendOverride = null;
    SessionStore.testBackendOverride = null;

    expect(() => CredentialsStorage.loadPassword(), throwsStateError);
    expect(() => CredentialsStorage.savePassword('x'), throwsStateError);
    expect(() => CredentialsStorage.clearPassword(), throwsStateError);
    expect(() => CredentialsStorage.loadSecret('v-password'), throwsStateError);
    expect(
      () => CredentialsStorage.saveSecret('v-password', 'x'),
      throwsStateError,
    );
    expect(
      () => CredentialsStorage.clearSecret('v-password'),
      throwsStateError,
    );
    expect(() => SessionStore.load(), throwsStateError);
    expect(
      () => SessionStore.save(const <String, dynamic>{'jw': {}, 'cas': {}}),
      throwsStateError,
    );
    expect(() => SessionStore.clear(), throwsStateError);
  });

  test('初始化普通设置不会触碰或清除已保存凭据', () {
    expect(CredentialsStorage.savePassword('fake-test-pass'), isTrue);
    final clearBefore = TestStorageIsolation.credentials!.clearPasswordCalls;

    SettingsStorage.saveSettings(<String, dynamic>{
      ...SettingsStorage.defaultSettingsWithoutPassword,
      'username': '2024000001',
      'remember_me': true,
    });

    expect(TestStorageIsolation.credentials!.clearPasswordCalls, clearBefore);
    expect(CredentialsStorage.loadPassword(), 'fake-test-pass');
  });

  test('updateSettings 修改非认证设置不触碰凭据', () {
    expect(CredentialsStorage.savePassword('fake-test-pass'), isTrue);
    final clearBefore = TestStorageIsolation.credentials!.clearPasswordCalls;
    final saveBefore = TestStorageIsolation.credentials!.savePasswordCalls;

    SettingsStorage.updateSettings(<String, dynamic>{
      'interval_seconds': 300,
      'notify_mode': '简洁',
    });

    expect(TestStorageIsolation.credentials!.clearPasswordCalls, clearBefore);
    expect(TestStorageIsolation.credentials!.savePasswordCalls, saveBefore);
    expect(CredentialsStorage.loadPassword(), 'fake-test-pass');
  });

  test('模拟会话写入与清除均隔离在内存后端', () {
    final session = HttpSession();
    try {
      session.setCookie(
        'CASTGC',
        'fake-tgt',
        domain: 'cas.ruc.edu.cn',
        path: '/cas/',
      );
      expect(
        SessionStore.saveSession(
          session,
          loginMode: 'cas',
          username: '2024000001',
        ),
        isTrue,
      );
      expect(TestStorageIsolation.sessions!.saveCalls, 1);
      expect(SessionStore.load()?['username'], '2024000001');
      expect(
        SessionStore.clearSession(
          reason: CredentialClearReason.userLogout,
          source: 'storage_isolation_test',
        ),
        isTrue,
      );
      expect(TestStorageIsolation.sessions!.clearCalls, 1);
      expect(SessionStore.load(), isNull);
    } finally {
      session.close();
    }
  });

  test('uninstall 后重置静态缓存与状态元数据', () {
    CredentialsStorage.savePassword('fake-test-pass');
    CredentialsStorage.saveSecret('v-password', 'fake-v-pass');
    TestStorageIsolation.uninstall(clearDataDirOverride: true);

    expect(CredentialsStorage.testBackendOverride, isNull);
    expect(SessionStore.testBackendOverride, isNull);
    expect(
      CredentialsStorage.blockRealStorage,
      Platform.environment['FLUTTER_TEST'] == 'true',
    );
    expect(CacheStorage.testDataDirOverride, isNull);
    expect(
      CredentialsStorage.lastPasswordReadState,
      CredentialReadState.missing,
    );
    expect(SessionStore.lastReadState, CredentialReadState.missing);
  });

  test('clearPassword 记录结构化清除原因与来源', () {
    CredentialsStorage.savePassword('fake-test-pass');
    CredentialsStorage.clearPassword(
      reason: CredentialClearReason.userLogout,
      source: 'unit_test',
    );
    expect(
      CredentialsStorage.lastClearReason,
      CredentialClearReason.userLogout,
    );
    expect(CredentialsStorage.lastChangeSource, 'unit_test');
    expect(
      CredentialsStorage.lastPasswordReadState,
      CredentialReadState.missing,
    );
  });
}
