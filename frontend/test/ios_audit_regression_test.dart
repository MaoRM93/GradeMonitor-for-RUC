import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/service/new_background_scheduler.dart';
import 'package:grademonitor/backend/service/schedule/schedule_coordinator.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/service/foreground_lifecycle_coordinator.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Map<String, String> keychain;
  late bool locked;
  late bool Function(String key, String value)? shouldFailPut;
  late bool Function(String key)? shouldFailDelete;
  late Future<void> Function(String method, String key)? onNativeCall;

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
        final key = args['key'] as String;
        final value = args['value'] as String;
        if (onNativeCall != null) {
          await onNativeCall!('securePut', key);
        }
        if (shouldFailPut != null && shouldFailPut!(key, value)) {
          return false;
        }
        keychain[key] = value;
        return true;
      case 'secureDelete':
        final key = args['key'] as String;
        if (onNativeCall != null) {
          await onNativeCall!('secureDelete', key);
        }
        if (shouldFailDelete != null && shouldFailDelete!(key)) {
          return false;
        }
        keychain.remove(key);
        return true;
      default:
        return null;
    }
  }

  HttpSession makeSession(String sessionCookie) {
    final session = HttpSession();
    session.setCookie(
      'SESSION',
      sessionCookie,
      domain: 'jw.ruc.edu.cn',
      path: '/',
    );
    return session;
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('gm_ios_audit_');
    keychain = <String, String>{};
    locked = false;
    shouldFailPut = null;
    shouldFailDelete = null;
    onNativeCall = null;

    IosPlatformService.debugEnabledOverride = true;
    IosPlatformService.debugAppSupportProvider = () async => tempDir;
    IosPlatformService.debugTempProvider = () async => tempDir;
    IosPlatformService.instance.resetForTest();

    ForegroundLifecycleCoordinator.debugEnabledOverride = true;
    ForegroundLifecycleCoordinator.debugRetryDelayOverride = null;
    ForegroundLifecycleCoordinator.instance.resetForTest();
    NewMonitorScheduler.instance.resetForTest();
    NewMonitorScheduler.instance.clearRunner();

    CredentialsStorage.resetTestOverrides();
    CredentialsStorage.testBackendOverride = null;
    CredentialsStorage.blockRealStorage = false;
    SessionStore.resetTestOverrides();
    SessionStore.testBackendOverride = null;
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(IosPlatformService.channel, handleChannel);
    await IosPlatformService.instance.init();

    SettingsStorage.updateSettings({
      'username': '',
      'remember_me': false,
      'login_mode': 'cas',
    });

    TeachingAuth.reset();
    TeachingAuth.debugLoginOverride =
        (session, user, password, mode, captcha, remember) async => mode;
  });

  tearDown(() async {
    await IosPlatformService.instance.flushSecureWrites();
    await NewMonitorScheduler.instance.stop();
    NewMonitorScheduler.instance.clearRunner();
    NewMonitorScheduler.instance.resetForTest();
    ScheduleCoordinator.instance.stopForegroundReminderTimer();
    ForegroundLifecycleCoordinator.instance.resetForTest();
    ForegroundLifecycleCoordinator.debugEnabledOverride = null;
    ForegroundLifecycleCoordinator.debugRetryDelayOverride = null;
    TeachingAuth.debugLoginOverride = null;
    TeachingAuth.reset();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(IosPlatformService.channel, null);
    IosPlatformService.debugEnabledOverride = null;
    IosPlatformService.debugAppSupportProvider = null;
    IosPlatformService.debugTempProvider = null;
    IosPlatformService.instance.resetForTest();
    CredentialsStorage.resetTestOverrides();
    SessionStore.resetTestOverrides();
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('P0 - 登录提交并发与账号隔离', () {
    test('登录写入 Keychain 期间退出登录，旧账号不得重新生效', () async {
      final putGate = Completer<void>();
      final putStarted = Completer<void>();
      onNativeCall = (method, key) async {
        if (method == 'securePut' &&
            key == IosPlatformService.keySessionCookies) {
          if (!putStarted.isCompleted) putStarted.complete();
          await putGate.future;
        }
      };

      final session = makeSession('old-session');
      final loginFuture = TeachingAuth.signIn(
        session,
        '2024000001',
        'pass-a',
        'cas',
        '',
        true,
      );

      await putStarted.future;
      // 模拟用户在 Keychain 写入期间退出登录。
      TeachingAuth.reset();
      putGate.complete();

      await expectLater(loginFuture, throwsA(isA<StateError>()));
      expect(TeachingAuth.state.value, AuthState.signedOut);
      expect(TeachingAuth.owns('2024000001', SessionStore.load()), isTrue);
      // TeachingAuth 内部状态不得恢复为已认证。
      expect(TeachingAuth.state.value, isNot(AuthState.authenticated));
      session.close();
    });

    test('登录写入 Keychain 期间切换到账号 B，仅新账号有效', () async {
      final gateA = Completer<void>();
      final aStarted = Completer<void>();
      var blockNextSessionPut = true;
      onNativeCall = (method, key) async {
        if (method == 'securePut' &&
            key == IosPlatformService.keySessionCookies &&
            blockNextSessionPut) {
          blockNextSessionPut = false;
          if (!aStarted.isCompleted) aStarted.complete();
          await gateA.future;
        }
      };

      final sessionA = makeSession('session-a');
      final loginA = TeachingAuth.signIn(
        sessionA,
        '202400000A',
        'pass-a',
        'cas',
        '',
        true,
      );

      await aStarted.future;
      // 模拟账号 A 仍在等待提交时，用户切换登录账号 B。
      TeachingAuth.reset();
      final sessionB = makeSession('session-b');
      final loginB = TeachingAuth.signIn(
        sessionB,
        '202400000B',
        'pass-b',
        'cas',
        '',
        true,
      );

      // 让账号 A 的写入失败，验证旧任务也不会误回滚账号 B。
      shouldFailPut = (key, value) => value.contains('pass-a');
      gateA.complete();

      await expectLater(loginA, throwsA(isA<StateError>()));
      await loginB;

      expect(TeachingAuth.state.value, AuthState.authenticated);
      expect(SettingsStorage.publicSettings()['username'], '202400000B');
      expect(keychain[IosPlatformService.keyJwPassword], 'pass-b');
      expect(keychain[IosPlatformService.keySessionCookies], contains('202400000B'));
      sessionA.close();
      sessionB.close();
    });
  });

  group('P0 - Keychain 失败回滚与事务补偿', () {
    test('密码写入成功、会话写入失败时完整恢复旧账号/旧密码/旧会话', () async {
      keychain[IosPlatformService.keyJwPassword] = 'old-pass';
      keychain[IosPlatformService.keySessionCookies] = jsonEncode({
        'version': 1,
        'login_mode': 'cas',
        'username': '2024000001',
        'jw': {'SESSION': 'old-session'},
        'cas': <String, String>{},
      });
      await IosPlatformService.instance.reloadSecure();
      CredentialsStorage.resetMemoryCache();
      SessionStore.resetMemoryCache();
      SettingsStorage.updateSettings({
        'username': '2024000001',
        'remember_me': true,
        'login_mode': 'cas',
      });

      // 新密码写入成功，但新会话写入失败；随后的补偿恢复允许成功。
      var failedNewSession = false;
      shouldFailPut = (key, value) {
        if (key == IosPlatformService.keySessionCookies &&
            value.contains('2024000002') &&
            !failedNewSession) {
          failedNewSession = true;
          return true;
        }
        return false;
      };

      final session = makeSession('new-session');
      await expectLater(
        TeachingAuth.signIn(
          session,
          '2024000002',
          'new-pass',
          'cas',
          '',
          true,
        ),
        throwsA(isA<StateError>()),
      );

      expect(failedNewSession, isTrue);
      expect(SettingsStorage.publicSettings()['username'], '2024000001');
      expect(keychain[IosPlatformService.keyJwPassword], 'old-pass');
      expect(CredentialsStorage.loadPassword(useCache: false), 'old-pass');
      expect(SessionStore.load()?['username'], '2024000001');
      expect(TeachingAuth.state.value, isNot(AuthState.authenticated));
      session.close();
    });

    test('补偿恢复也失败时清空当前账号配置并退出认证状态', () async {
      keychain[IosPlatformService.keyJwPassword] = 'old-pass';
      await IosPlatformService.instance.reloadSecure();
      SettingsStorage.updateSettings({
        'username': '2024000001',
        'remember_me': true,
        'login_mode': 'cas',
      });

      // 所有 Keychain 写入都失败（含补偿恢复）。
      shouldFailPut = (_, _) => true;

      final session = makeSession('new-session');
      await expectLater(
        TeachingAuth.signIn(
          session,
          '2024000002',
          'new-pass',
          'cas',
          '',
          true,
        ),
        throwsA(isA<StateError>()),
      );

      expect(SettingsStorage.publicSettings()['username'], '');
      expect(TeachingAuth.state.value, AuthState.signedOut);
      session.close();
    });
  });

  group('P0 - 并发提交与独立批次结果', () {
    test('并发提交发生一次失败时，两个等待者都能获得失败结果', () async {
      final gate = Completer<void>();
      onNativeCall = (method, key) async {
        if (method == 'securePut' && key == IosPlatformService.keyJwPassword) {
          await gate.future;
        }
      };
      shouldFailPut = (key, _) => key == IosPlatformService.keyJwPassword;

      expect(
        IosPlatformService.instance.writeSecureSync(
          IosPlatformService.keyJwPassword,
          'fail-pass',
        ),
        isTrue,
      );

      final wait1 = IosPlatformService.instance.commitSecureWrites();
      final wait2 = IosPlatformService.instance.commitSecureWrites();
      gate.complete();

      expect(await wait1, isFalse);
      expect(await wait2, isFalse);
    });

    test('captureWrites 批次隔离：批次 A 失败不影响批次 B 成功', () async {
      shouldFailPut = (key, _) => key == IosPlatformService.keyVPassword;

      final batchA = IosPlatformService.instance.captureWrites(() {
        IosPlatformService.instance.writeSecureSync(
          IosPlatformService.keyVPassword,
          'will-fail',
        );
      });
      final batchB = IosPlatformService.instance.captureWrites(() {
        IosPlatformService.instance.writeSecureSync(
          IosPlatformService.keyJwPassword,
          'will-succeed',
        );
      });

      expect(await batchA.commit(), isFalse);
      expect(await batchB.commit(), isTrue);
      expect(keychain[IosPlatformService.keyJwPassword], 'will-succeed');
      expect(keychain.containsKey(IosPlatformService.keyVPassword), isFalse);
    });
  });

  group('P0 - 清除凭据失败如实反馈', () {
    test('删除密码失败时 clearSavedCredentials 返回 false', () async {
      keychain[IosPlatformService.keyJwPassword] = 'keep-pass';
      shouldFailDelete = (key) => key == IosPlatformService.keyJwPassword;

      expect(await UnifiedAuthService.instance.clearSavedCredentials(), isFalse);
      expect(keychain[IosPlatformService.keyJwPassword], 'keep-pass');
    });

    test('删除会话失败时 clearSessionAsync 返回 false', () async {
      keychain[IosPlatformService.keySessionCookies] = '{"version":1}';
      shouldFailDelete = (key) => key == IosPlatformService.keySessionCookies;

      expect(
        await SessionStore.clearSessionAsync(
          reason: CredentialClearReason.userLogout,
        ),
        isFalse,
      );
      expect(keychain.containsKey(IosPlatformService.keySessionCookies), isTrue);
    });

    test('删除微人大密码失败时 clearAll 返回 false 且清空内存记录停止自动认证', () async {
      keychain[IosPlatformService.keyVPassword] = 'keep-v';
      UnifiedAuthService.instance.saveRecord(
        const UnifiedAuthRecord(account: '2024000001'),
      );
      shouldFailDelete = (key) => key == IosPlatformService.keyVPassword;

      expect(await UnifiedAuthService.instance.clearAll(), isFalse);
      expect(UnifiedAuthService.instance.loadRecord().account, isEmpty);
      expect(keychain[IosPlatformService.keyVPassword], 'keep-v');
    });
  });

  group('P1 - 前后台生命周期协调器', () {
    test('Keychain 锁定时恢复前台不启动自动认证，解锁后自动重试恢复', () async {
      final retryRan = Completer<void>();
      var resumeCount = 0;
      ForegroundLifecycleCoordinator.debugRetryDelayOverride =
          (_) => const Duration(milliseconds: 20);

      locked = true;
      IosPlatformService.instance.resetForTest();

      await ForegroundLifecycleCoordinator.instance.handleState(
        AppLifecycleState.resumed,
        onResume: () async {
          resumeCount++;
          if (!retryRan.isCompleted) retryRan.complete();
        },
      );

      // 锁定时绝不执行恢复回调。
      expect(resumeCount, 0);

      // 解锁后等待受控退避自动重试成功。
      locked = false;
      await retryRan.future.timeout(const Duration(seconds: 2));
      expect(resumeCount, 1);
      expect(IosPlatformService.instance.secureReady, isTrue);
    });

    test('快速连续切换前后台：过期恢复任务不提交状态，不重复补查', () async {
      final firstStarted = Completer<void>();
      final firstGate = Completer<void>();
      var resumeCalls = 0;
      var schedulerRuns = 0;

      NewMonitorScheduler.instance.setRunner(() async {
        schedulerRuns++;
        return const Duration(minutes: 10);
      }, eligibility: () => true);

      final future1 = ForegroundLifecycleCoordinator.instance.handleState(
        AppLifecycleState.resumed,
        onResume: () async {
          resumeCalls++;
          if (resumeCalls == 1) {
            if (!firstStarted.isCompleted) firstStarted.complete();
            await firstGate.future;
          }
        },
      );

      await firstStarted.future;
      // 第一次恢复尚未完成时快速切后台再切前台。
      await ForegroundLifecycleCoordinator.instance.handleState(
        AppLifecycleState.inactive,
        onResume: () async {},
      );
      final future2 = ForegroundLifecycleCoordinator.instance.handleState(
        AppLifecycleState.resumed,
        onResume: () async {
          resumeCalls++;
        },
      );
      // 放行第一次任务：过期 epoch 不会启动调度器，循环会按新 epoch 跑一次。
      firstGate.complete();
      await Future.wait([future1, future2]);

      expect(resumeCalls, 2);
      expect(schedulerRuns, 0);
    });

    test('关闭监控后恢复前台不重新启动监控', () async {
      var runs = 0;
      NewMonitorScheduler.instance.setRunner(() async {
        runs++;
        return const Duration(minutes: 10);
      }, eligibility: () => true);

      await NewMonitorScheduler.instance.start();
      expect(runs, 1);

      await ForegroundLifecycleCoordinator.instance.handleState(
        AppLifecycleState.paused,
        onResume: () async {},
      );
      await NewMonitorScheduler.instance.stop();

      await ForegroundLifecycleCoordinator.instance.handleState(
        AppLifecycleState.resumed,
        onResume: () async {},
      );
      expect(runs, 1);
    });
  });

  group('P1 - Keychain 键名常量与重启恢复', () {
    test('未注册 Keychain 键名在调试/测试模式下触发断言', () {
      expect(
        () => IosPlatformService.instance.readSecure('secret_unregistered-key'),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => IosPlatformService.instance.writeSecureSync(
          'secret_unregistered-key',
          'value',
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('所有统一声明的命名密钥写入后模拟重启均可正确读取', () async {
      for (final key in IosPlatformService.preloadedKeys) {
        if (key == IosPlatformService.keyJwPassword ||
            key == IosPlatformService.keySessionCookies) {
          continue;
        }
        final name = key.startsWith(IosPlatformService.secretPrefix)
            ? key.substring(IosPlatformService.secretPrefix.length)
            : key;
        expect(CredentialsStorage.saveSecret(name, 'val-$name'), isTrue);
      }
      expect(await IosPlatformService.instance.commitSecureWrites(), isTrue);

      CredentialsStorage.resetMemoryCache();
      IosPlatformService.instance.resetForTest();
      await IosPlatformService.instance.init();

      for (final key in IosPlatformService.preloadedKeys) {
        if (key == IosPlatformService.keyJwPassword ||
            key == IosPlatformService.keySessionCookies) {
          continue;
        }
        final name = key.startsWith(IosPlatformService.secretPrefix)
            ? key.substring(IosPlatformService.secretPrefix.length)
            : key;
        expect(CredentialsStorage.loadSecret(name), 'val-$name');
      }
    });
  });
}
