import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const academicKey = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';
  late Directory tempDir;
  late Map<String, String> keychain;
  late bool locked;
  late bool failWrites;
  late bool failDeletes;

  Future<Object?> handleChannel(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
    switch (call.method) {
      case 'secureGetAll':
        if (locked) {
          throw PlatformException(code: 'keychain_locked');
        }
        final keys = (args['keys'] as List).cast<String>();
        return <String, String>{
          for (final key in keys)
            if (keychain[key] != null) key: keychain[key]!,
        };
      case 'securePut':
        if (failWrites) throw PlatformException(code: 'keychain_error');
        keychain[args['key'] as String] = args['value'] as String;
        return true;
      case 'secureDelete':
        if (failDeletes) throw PlatformException(code: 'keychain_error');
        keychain.remove(args['key'] as String);
        return true;
      case 'secureGetOrCreateAcademicCacheKey':
        final existing = keychain['secret_academic-cache-key-v1'];
        if (existing != null) return existing;
        if (args['allowCreate'] != true) return null;
        keychain['secret_academic-cache-key-v1'] = academicKey;
        return academicKey;
      case 'openPdfBytes':
        return true;
      default:
        return null;
    }
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('gm_ios_storage_');
    keychain = <String, String>{};
    locked = false;
    failWrites = false;
    failDeletes = false;

    IosPlatformService.debugEnabledOverride = true;
    IosPlatformService.debugAppSupportProvider = () async => tempDir;
    IosPlatformService.debugTempProvider = () async => tempDir;
    IosPlatformService.instance.resetForTest();

    CredentialsStorage.resetTestOverrides();
    CredentialsStorage.testBackendOverride = null;
    CredentialsStorage.blockRealStorage = false;
    SessionStore.resetTestOverrides();
    SessionStore.testBackendOverride = null;
    CacheStorage.testDataDirOverride = null;
    CacheStorage.testAcademicCacheKey = null;
    CacheStorage.resetDataDirCache();
    CacheStorage.resetAcademicKeyForTest();
    CacheStorage.setActiveAccount(null);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(IosPlatformService.channel, handleChannel);
    await IosPlatformService.instance.init();
  });

  tearDown(() async {
    await IosPlatformService.instance.flushSecureWrites();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(IosPlatformService.channel, null);
    IosPlatformService.debugEnabledOverride = null;
    IosPlatformService.debugAppSupportProvider = null;
    IosPlatformService.debugTempProvider = null;
    IosPlatformService.instance.resetForTest();
    CredentialsStorage.resetTestOverrides();
    SessionStore.resetTestOverrides();
    CacheStorage.resetDataDirCache();
    CacheStorage.resetAcademicKeyForTest();
    CacheStorage.setActiveAccount(null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Future<void> simulateRestart() async {
    await IosPlatformService.instance.flushSecureWrites();
    CredentialsStorage.resetMemoryCache();
    SessionStore.resetMemoryCache();
    IosPlatformService.instance.resetForTest();
    await IosPlatformService.instance.init();
  }

  test('iOS 冷启动预加载、写入提交与重启后恢复（凭据/会话/命名密钥）', () async {
    keychain['jw-password'] = 'old-pass';
    keychain['secret_v-password'] = 'old-v';
    keychain['session-cookies'] = jsonEncode(<String, dynamic>{
      'version': 1,
      'login_mode': 'cas',
      'username': '2024000001',
      'jw': <String, String>{'SESSION': 'jw-cookie'},
      'cas': <String, String>{'CASTGC': 'cas-ticket'},
    });
    await simulateRestart();

    expect(IosPlatformService.instance.isSecureLoaded, isTrue);
    expect(IosPlatformService.instance.appDataDir, endsWith('GradeMonitor'));
    expect(CredentialsStorage.secureStorageSupported, isTrue);
    expect(CredentialsStorage.loadPassword(), 'old-pass');
    expect(CredentialsStorage.loadSecret('v-password'), 'old-v');
    expect(SessionStore.load()?['username'], '2024000001');
    expect(
      CredentialsStorage.lastPasswordReadState,
      CredentialReadState.present,
    );
    expect(SessionStore.lastReadState, CredentialReadState.present);

    expect(CredentialsStorage.savePassword('new-pass'), isTrue);
    expect(CredentialsStorage.saveSecret('v-password', 'new-v'), isTrue);
    expect(
      SessionStore.save(
        <String, dynamic>{
          'jw': <String, String>{'SESSION': 'new-jw'},
          'cas': <String, String>{'CASTGC': 'new-cas'},
        },
        loginMode: 'cas',
        username: '2024000002',
      ),
      isTrue,
    );
    expect(await IosPlatformService.instance.commitSecureWrites(), isTrue);

    await simulateRestart();
    expect(CredentialsStorage.loadPassword(), 'new-pass');
    expect(CredentialsStorage.loadSecret('v-password'), 'new-v');
    expect(SessionStore.load()?['username'], '2024000002');
    expect(keychain['jw-password'], 'new-pass');
    expect(keychain['session-cookies'], contains('new-cas'));

    expect(await CredentialsStorage.clearPasswordAsync(), isTrue);
    expect(
      await SessionStore.clearSessionAsync(
        reason: CredentialClearReason.userLogout,
      ),
      isTrue,
    );
    expect(keychain.containsKey('jw-password'), isFalse);
    expect(keychain.containsKey('session-cookies'), isFalse);

    await simulateRestart();
    expect(CredentialsStorage.loadPassword(), isNull);
    expect(SessionStore.load(), isNull);
  });

  test('设备锁定或 Keychain 读取失败不覆盖旧值，解锁后可重试恢复', () async {
    keychain['jw-password'] = 'keep-pass';
    keychain['session-cookies'] = jsonEncode(<String, dynamic>{
      'version': 1,
      'username': '2024000001',
      'jw': <String, String>{'SESSION': 'keep'},
      'cas': <String, String>{},
    });
    locked = true;
    await simulateRestart();

    expect(IosPlatformService.instance.isSecureLoaded, isFalse);
    expect(CredentialsStorage.loadPassword(), isNull);
    expect(
      CredentialsStorage.lastPasswordReadState,
      CredentialReadState.tempUnavailable,
    );
    expect(CredentialsStorage.savePassword('should-not-write'), isFalse);
    expect(keychain['jw-password'], 'keep-pass');
    expect(SessionStore.load(), isNull);
    expect(SessionStore.lastReadState, CredentialReadState.tempUnavailable);

    locked = false;
    expect(await IosPlatformService.instance.reloadSecure(), isTrue);
    expect(CredentialsStorage.loadPassword(), 'keep-pass');
    expect(SessionStore.load()?['username'], '2024000001');
  });

  test('写入/删除失败时 commit 返回失败并可重新读取旧数据', () async {
    keychain['jw-password'] = 'old-pass';
    await simulateRestart();
    expect(CredentialsStorage.loadPassword(), 'old-pass');

    failWrites = true;
    expect(CredentialsStorage.savePassword('new-pass'), isTrue);
    expect(await IosPlatformService.instance.commitSecureWrites(), isFalse);
    await IosPlatformService.instance.reloadSecure();
    CredentialsStorage.resetMemoryCache();
    expect(CredentialsStorage.loadPassword(), 'old-pass');
    expect(keychain['jw-password'], 'old-pass');

    failWrites = false;
    failDeletes = true;
    expect(await CredentialsStorage.clearPasswordAsync(), isFalse);
    await IosPlatformService.instance.reloadSecure();
    CredentialsStorage.resetMemoryCache();
    expect(CredentialsStorage.loadPassword(), 'old-pass');
    expect(keychain['jw-password'], 'old-pass');

    failDeletes = false;
    expect(await CredentialsStorage.clearPasswordAsync(), isTrue);
    expect(keychain.containsKey('jw-password'), isFalse);
  });

  test('成绩缓存密钥来自 Keychain，密文落盘且重启后可解密', () async {
    await CacheStorage.initializeAcademicCache();
    CacheStorage.setActiveAccount('2024000001');
    CacheStorage.saveLocalGrades(<String, dynamic>{
      'k1': <String, dynamic>{'kcname': '高等数学', 'zcj': '90'},
    });

    final path = CacheStorage.localGradesFile;
    final raw = File(path).readAsStringSync();
    expect(raw, startsWith('GM-CACHE-1:'));
    expect(raw, isNot(contains('高等数学')));
    expect(keychain['secret_academic-cache-key-v1'], academicKey);

    CacheStorage.resetAcademicKeyForTest();
    await CacheStorage.initializeAcademicCache();
    expect(CacheStorage.loadLocalGrades()['k1']['kcname'], '高等数学');
  });
}
