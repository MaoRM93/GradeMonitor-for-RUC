import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/auth_auto_refresh.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/service/auth_reminder_service.dart';
import 'package:grademonitor/backend/service/schedule/schedule_widget_bridge.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/service/nav_signal.dart';

import 'support/test_storage_isolation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bridgeChannel = MethodChannel(ScheduleWidgetBridge.channelName);
  late Directory tempDir;
  late DateTime nowUtc;
  late List<(String, String, String)> delivered;
  late List<MethodCall> bridgeCalls;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_auto_refresh_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    nowUtc = DateTime.utc(2026, 3, 1, 8, 0);
    delivered = <(String, String, String)>[];
    bridgeCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(bridgeChannel, (MethodCall call) async {
          bridgeCalls.add(call);
          return true;
        });
  });

  tearDown(() {
    authDeepLinkSignal.value = null;
    navRequest.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(bridgeChannel, null);
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void seedAccount({
    String account = '2024000001',
    required DateTime lastActiveAuthUtc,
    DateTime? lastUserAuthUtc,
    bool careerEnabled = false,
    bool vSessionSaved = false,
    String? autoRefreshCycle,
    String? lastReminderCycle,
    DateTime? lastReminderUtc,
  }) {
    SettingsStorage.saveSettings(<String, dynamic>{
      ...SettingsStorage.defaultSettingsWithoutPassword,
      'username': account,
      'login_mode': 'cas',
      'remember_me': true,
    });
    final record = UnifiedAuthRecord(
      account: account,
      lastActiveAuthUtc: lastActiveAuthUtc,
      lastUserAuthUtc: lastUserAuthUtc ?? lastActiveAuthUtc,
      mySessionSaved: true,
      careerEnabled: careerEnabled,
      vSessionSaved: vSessionSaved,
      autoRefreshCycle: autoRefreshCycle,
      lastReminderCycle: lastReminderCycle,
      lastReminderUtc: lastReminderUtc,
    );
    UnifiedAuthService().saveRecord(record);
  }

  void seedSessionStore(String account) {
    final session = HttpSession();
    try {
      session.setCookie(
        'CASTGC',
        'tgt-valid',
        domain: 'cas.ruc.edu.cn',
        path: '/cas/',
      );
      session.setCookie(
        'SESSION',
        'sess-valid',
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );
      SessionStore.saveSession(session, loginMode: 'cas', username: account);
    } finally {
      session.close();
    }
  }

  group('evaluateAutoRefresh 时间边界与纯函数判定', () {
    final base = DateTime.utc(2026, 3, 1, 0, 0);
    final record = UnifiedAuthRecord(
      account: '2024000001',
      lastActiveAuthUtc: base,
      mySessionSaved: true,
    );

    test('119:59:59 不触发，120:00:00 进入窗口，167:59:59 仍在窗口，168:00:00 过期', () {
      expect(
        evaluateAutoRefresh(
          record,
          nowUtc: base.add(
            const Duration(hours: 119, minutes: 59, seconds: 59),
          ),
        ),
        AutoRefreshDecision.tooEarly,
      );
      expect(
        evaluateAutoRefresh(
          record,
          nowUtc: base.add(const Duration(hours: 120)),
        ),
        AutoRefreshDecision.due,
      );
      expect(
        evaluateAutoRefresh(
          record,
          nowUtc: base.add(
            const Duration(hours: 167, minutes: 59, seconds: 59),
          ),
        ),
        AutoRefreshDecision.due,
      );
      expect(
        evaluateAutoRefresh(
          record,
          nowUtc: base.add(const Duration(hours: 168)),
        ),
        AutoRefreshDecision.expired,
      );
    });

    test('未登录、账号不一致或同周期已尝试时正确跳过', () {
      expect(
        evaluateAutoRefresh(
          const UnifiedAuthRecord(),
          nowUtc: base.add(const Duration(hours: 120)),
        ),
        AutoRefreshDecision.signedOut,
      );
      expect(
        evaluateAutoRefresh(
          record,
          nowUtc: base.add(const Duration(hours: 120)),
          activeUsername: '2024999999',
        ),
        AutoRefreshDecision.signedOut,
      );
      expect(
        evaluateAutoRefresh(
          record.copyWith(autoRefreshCycle: record.cycleId),
          nowUtc: base.add(const Duration(hours: 130)),
        ),
        AutoRefreshDecision.alreadyTried,
      );
    });

    test('旧版本配置缺少新字段时迁移正常', () {
      final legacy = UnifiedAuthRecord.fromJson(<String, dynamic>{
        'account': '2024000001',
        'last_active_auth_utc': base.toIso8601String(),
        'my_session_saved': true,
      });
      expect(legacy.lastUserAuthUtc, isNull);
      expect(legacy.lastAutoRefreshUtc, isNull);
      expect(legacy.lastAutoRefreshOkUtc, isNull);
      expect(legacy.autoRefreshCycle, isNull);
      expect(
        evaluateAutoRefresh(
          legacy,
          nowUtc: base.add(const Duration(hours: 120)),
        ),
        AutoRefreshDecision.due,
      );
    });
  });

  group('autoRefreshIfDue 核心流程与三大验收场景', () {
    test('场景 A：连续成功 5 / 10 / 15 / 20 天滚动周期，不触发提醒也不暂停', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      var refreshCalls = 0;
      var reminderReschedules = 0;
      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          refreshCalls++;
        },
        onRefreshSuccess: () async {
          reminderReschedules++;
        },
      );
      final reminder = AuthReminderService(
        auth: auth,
        bridge: ScheduleWidgetBridge(channel: bridgeChannel),
      );
      reminder.clock = () => nowUtc;
      reminder.deliverOverride = (t, b, p) async {
        delivered.add((t, b, p));
      };
      addTearDown(reminder.dispose);

      for (var cycle = 1; cycle <= 4; cycle++) {
        // 未满 120h 不触发
        nowUtc = start.add(Duration(hours: 120 * cycle - 1));
        final early = await auth.autoRefreshIfDue();
        expect(early.status, AutoRefreshStatus.skipped);
        expect(early.decision, AutoRefreshDecision.tooEarly);
        expect(await reminder.check(), AuthCheckResult.ok);

        // 满 120h 触发并重置
        nowUtc = start.add(Duration(hours: 120 * cycle));
        final ok = await auth.autoRefreshIfDue();
        expect(ok.status, AutoRefreshStatus.refreshed);
        expect(ok.completedAtUtc, nowUtc);
        final updated = auth.loadRecord();
        expect(updated.lastActiveAuthUtc, nowUtc);
        expect(updated.lastAutoRefreshOkUtc, nowUtc);
        expect(updated.lastUserAuthUtc, start);
        expect(updated.autoRefreshCycle, isNull);
        expect(updated.nextReauthUtc, nowUtc.add(const Duration(hours: 168)));
        expect(UnifiedAuthService.reauthRequired(nowUtc: nowUtc), isFalse);
        expect(await reminder.check(), AuthCheckResult.ok);
      }

      expect(refreshCalls, 4);
      expect(reminderReschedules, 4);
      expect(delivered, isEmpty);
      expect(authDeepLinkSignal.value, isNull);
    });

    test('场景 B：首次失败不改原周期与原会话，同周期不重试，6 / 6.5 / 7 天自然走完', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      seedSessionStore('2024000001');
      var refreshCalls = 0;

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          refreshCalls++;
          throw LoginError(kindMaintenance, 'server busy');
        },
      );
      final reminder = AuthReminderService(
        auth: auth,
        bridge: ScheduleWidgetBridge(channel: bridgeChannel),
      );
      reminder.clock = () => nowUtc;
      reminder.deliverOverride = (t, b, p) async {
        delivered.add((t, b, p));
      };
      addTearDown(reminder.dispose);
      await reminder.onLoginSuccess();

      // 第 5 天失败
      nowUtc = start.add(const Duration(hours: 120));
      final fail = await auth.autoRefreshIfDue();
      expect(fail.status, AutoRefreshStatus.failed);
      expect(fail.errorKind, kindMaintenance);
      expect(auth.loadRecord().lastActiveAuthUtc, start);
      expect(
        auth.loadRecord().nextReauthUtc,
        start.add(const Duration(hours: 168)),
      );
      expect(auth.loadRecord().autoRefreshCycle, start.toIso8601String());
      expect(SessionStore.load()?['username'], '2024000001');

      // 同周期重复调用不重试
      final skip1 = await auth.autoRefreshIfDue();
      final skip2 = await auth.autoRefreshIfDue();
      expect(skip1.decision, AutoRefreshDecision.alreadyTried);
      expect(skip2.decision, AutoRefreshDecision.alreadyTried);
      expect(refreshCalls, 1);

      // 第 6 天第一次提醒
      nowUtc = start.add(const Duration(hours: 144));
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered.length, 1);

      // 第 6.5 天第二次提醒
      nowUtc = start.add(const Duration(hours: 156));
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered.length, 2);

      // 第 7 天到期流程
      nowUtc = start.add(const Duration(hours: 168));
      expect(await reminder.check(), AuthCheckResult.due);
      expect(UnifiedAuthService.reauthRequired(nowUtc: nowUtc), isTrue);
      expect(authDeepLinkSignal.value?.route, 'reauth');
    });

    test('场景 C：第 5 天成功重置，第 10 天失败，第 11 / 11.5 / 12 天走原有提醒与到期流程', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      var attempt = 0;

      late UnifiedAuthService auth;
      late AuthReminderService reminder;
      auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          attempt++;
          if (attempt == 2) {
            throw LoginError(kindCaptchaRequired, 'need captcha');
          }
        },
        onRefreshSuccess: () => reminder.onLoginSuccess(),
      );
      reminder = AuthReminderService(
        auth: auth,
        bridge: ScheduleWidgetBridge(channel: bridgeChannel),
      );
      reminder.clock = () => nowUtc;
      reminder.deliverOverride = (t, b, p) async {
        delivered.add((t, b, p));
      };
      addTearDown(reminder.dispose);
      await reminder.onLoginSuccess();

      // 第 5 天成功重置
      final day5 = start.add(const Duration(hours: 120));
      nowUtc = day5;
      final ok = await auth.autoRefreshIfDue();
      expect(ok.status, AutoRefreshStatus.refreshed);
      expect(auth.loadRecord().lastActiveAuthUtc, day5);
      expect(bridgeCalls, isNotEmpty);

      // 第 10 天失败（距 day5 正好 120h）
      final day10 = day5.add(const Duration(hours: 120));
      nowUtc = day10;
      final fail = await auth.autoRefreshIfDue();
      expect(fail.status, AutoRefreshStatus.interactionRequired);
      expect(auth.loadRecord().lastActiveAuthUtc, day5);

      // 第 11 天第一次提醒（距 day5 144h）
      nowUtc = day5.add(const Duration(hours: 144));
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered.length, 1);

      // 第 11.5 天第二次提醒（距 day5 156h）
      nowUtc = day5.add(const Duration(hours: 156));
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered.length, 2);

      // 第 12 天到期（距 day5 168h）
      nowUtc = day5.add(const Duration(hours: 168));
      expect(await reminder.check(), AuthCheckResult.due);
      expect(UnifiedAuthService.reauthRequired(nowUtc: nowUtc), isTrue);
    });
  });

  group('并发、离线补偿、重启恢复与边界保护', () {
    test('重启后新实例仍保留本周期失败记录，切换新周期后允许再试', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      nowUtc = start.add(const Duration(hours: 120));

      var calls = 0;
      final instance1 = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          calls++;
          throw LoginError(kindSsoFailed, 'sso failed');
        },
      );
      expect(
        (await instance1.autoRefreshIfDue()).status,
        AutoRefreshStatus.interactionRequired,
      );
      expect(calls, 1);

      // 模拟重启后的新实例
      final instance2 = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          calls++;
        },
      );
      final skipped = await instance2.autoRefreshIfDue();
      expect(skipped.status, AutoRefreshStatus.skipped);
      expect(skipped.decision, AutoRefreshDecision.alreadyTried);
      expect(calls, 1);

      // 新认证周期允许再试
      final nextBase = start.add(const Duration(hours: 200));
      instance2.saveRecord(
        instance2.loadRecord().copyWith(lastActiveAuthUtc: nextBase),
      );
      nowUtc = nextBase.add(const Duration(hours: 120));
      expect(
        (await instance2.autoRefreshIfDue()).status,
        AutoRefreshStatus.refreshed,
      );
      expect(calls, 2);
    });

    test('单实例并发与多实例并发均不重复执行刷新', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      nowUtc = start.add(const Duration(hours: 120));

      final gate = Completer<void>();
      var calls = 0;
      Future<void> handler(String user, {String? expectedCycleId}) async {
        calls++;
        await gate.future;
      }

      final a = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: handler,
      );
      final b = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: handler,
      );

      final futures = <Future<AutoRefreshResult>>[
        a.autoRefreshIfDue(),
        a.autoRefreshIfDue(),
        a.autoRefreshIfDue(),
        b.autoRefreshIfDue(),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();
      final results = await Future.wait(futures);

      expect(calls, 1);
      expect(
        results.where((r) => r.status == AutoRefreshStatus.refreshed).length,
        3,
      );
      expect(
        results
            .where(
              (r) =>
                  r.status == AutoRefreshStatus.skipped &&
                  (r.reason == 'locked' ||
                      r.decision == AutoRefreshDecision.alreadyTried),
            )
            .length,
        1,
      );
    });

    test('明确离线时不消耗本周期刷新机会，恢复在线后于 130h 补偿成功', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      var online = false;
      var calls = 0;

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          calls++;
          if (!online) throw const SocketException('network unreachable');
        },
      );

      nowUtc = start.add(const Duration(hours: 120));
      final offlineRes = await auth.autoRefreshIfDue();
      expect(offlineRes.status, AutoRefreshStatus.offline);
      expect(auth.loadRecord().autoRefreshCycle, isNull);
      expect(auth.loadRecord().lastActiveAuthUtc, start);

      online = true;
      nowUtc = start.add(const Duration(hours: 130));
      final recovered = await auth.autoRefreshIfDue();
      expect(recovered.status, AutoRefreshStatus.refreshed);
      expect(auth.loadRecord().lastActiveAuthUtc, nowUtc);
      expect(calls, 2);
    });

    test('主平台成功 + 辅助平台失败仍重置全局周期；主平台失败不因辅助平台而重置', () async {
      final start = nowUtc;
      seedAccount(
        lastActiveAuthUtc: start,
        careerEnabled: true,
        vSessionSaved: true,
      );
      var vCalls = 0;
      var myShouldFail = false;

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          if (myShouldFail) throw LoginError(kindBadCredentials, 'bad pwd');
        },
        refreshVHandler: (record) async {
          vCalls++;
          return myShouldFail;
        },
      );

      nowUtc = start.add(const Duration(hours: 120));
      final partial = await auth.autoRefreshIfDue();
      expect(partial.status, AutoRefreshStatus.refreshed);
      expect(partial.vRefreshed, isFalse);
      expect(vCalls, 1);
      final afterPartial = auth.loadRecord().lastActiveAuthUtc!;
      expect(afterPartial, nowUtc);

      myShouldFail = true;
      nowUtc = afterPartial.add(const Duration(hours: 120));
      final failed = await auth.autoRefreshIfDue();
      expect(failed.status, AutoRefreshStatus.interactionRequired);
      expect(auth.loadRecord().lastActiveAuthUtc, afterPartial);
      expect(vCalls, 1);
    });

    test('刷新期间退出或切换账号不会发生状态污染', () async {
      final start = nowUtc;
      seedAccount(account: '2024000001', lastActiveAuthUtc: start);
      nowUtc = start.add(const Duration(hours: 120));
      final gate = Completer<void>();

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) => gate.future,
      );

      final flight = auth.autoRefreshIfDue();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // 刷新期间用户切换账号
      seedAccount(
        account: '2024000002',
        lastActiveAuthUtc: nowUtc.add(const Duration(minutes: 1)),
      );
      gate.complete();

      final result = await flight;
      expect(result.status, AutoRefreshStatus.skipped);
      expect(result.reason, 'state_changed');
      expect(auth.loadRecord().account, '2024000002');
      expect(
        auth.loadRecord().lastActiveAuthUtc,
        nowUtc.add(const Duration(minutes: 1)),
      );
    });

    test('通知排程失败不会破坏已成功的认证记录', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      nowUtc = start.add(const Duration(hours: 120));

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {},
        onRefreshSuccess: () async {
          throw Exception('notification plugin unavailable');
        },
      );

      final res = await auth.autoRefreshIfDue();
      expect(res.status, AutoRefreshStatus.refreshed);
      expect(auth.loadRecord().lastActiveAuthUtc, nowUtc);
      expect(auth.loadRecord().lastAutoRefreshOkUtc, nowUtc);
    });

    test('缺少凭据时返回 interactionRequired 且不消耗本周期尝试机会', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      nowUtc = start.add(const Duration(hours: 120));

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => false,
        refreshMyHandler: (user, {expectedCycleId}) async {
          fail('should not invoke refresh without credential');
        },
      );

      final res = await auth.autoRefreshIfDue();
      expect(res.status, AutoRefreshStatus.interactionRequired);
      expect(res.reason, 'no_credential');
      expect(auth.loadRecord().autoRefreshCycle, isNull);
      expect(auth.loadRecord().lastActiveAuthUtc, start);
    });

    test('网络超时与结果未知的 network 错误不清除周期标记，同周期不重试', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      nowUtc = start.add(const Duration(hours: 120));
      var calls = 0;

      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          calls++;
          throw TimeoutException('request timed out after send');
        },
      );

      final timeoutRes = await auth.autoRefreshIfDue();
      expect(timeoutRes.status, AutoRefreshStatus.failed);
      expect(timeoutRes.errorKind, 'timeout');
      expect(auth.loadRecord().autoRefreshCycle, start.toIso8601String());
      expect(auth.loadRecord().lastActiveAuthUtc, start);

      final retryRes = await auth.autoRefreshIfDue();
      expect(retryRes.status, AutoRefreshStatus.skipped);
      expect(retryRes.decision, AutoRefreshDecision.alreadyTried);
      expect(calls, 1);

      // 另一周期测试 HTTP 429 限流型 kindNetwork 也不按离线重试
      final base2 = start.add(const Duration(hours: 200));
      seedAccount(lastActiveAuthUtc: base2);
      nowUtc = base2.add(const Duration(hours: 120));
      var calls2 = 0;
      final auth2 = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) async {
          calls2++;
          throw LoginError(kindNetwork, 'CAS 静默续期请求过于频繁 (HTTP 429)');
        },
      );
      final rateLimitRes = await auth2.autoRefreshIfDue();
      expect(rateLimitRes.status, AutoRefreshStatus.failed);
      expect(auth2.loadRecord().autoRefreshCycle, base2.toIso8601String());
      expect(calls2, 1);
    });

    test('第六天提醒 check() 会等待进行中的主动刷新，刷新成功则不弹出旧周期提醒', () async {
      final start = nowUtc;
      seedAccount(lastActiveAuthUtc: start);
      // 模拟用户第 6 天才恢复运行
      nowUtc = start.add(const Duration(hours: 144));
      final gate = Completer<void>();

      late AuthReminderService reminder;
      final auth = UnifiedAuthService(
        clock: () => nowUtc,
        hasCredentialHandler: () => true,
        refreshMyHandler: (user, {expectedCycleId}) => gate.future,
        onRefreshSuccess: () => reminder.onLoginSuccess(),
      );
      reminder = AuthReminderService(
        auth: auth,
        bridge: ScheduleWidgetBridge(channel: bridgeChannel),
      );
      reminder.clock = () => nowUtc;
      reminder.deliverOverride = (t, b, p) async {
        delivered.add((t, b, p));
      };
      addTearDown(reminder.dispose);

      // 同时发起主动刷新与提醒检查
      final refreshFuture = auth.autoRefreshIfDue();
      final checkFuture = reminder.check();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      gate.complete();

      final refreshRes = await refreshFuture;
      final checkRes = await checkFuture;
      expect(refreshRes.status, AutoRefreshStatus.refreshed);
      expect(checkRes, AuthCheckResult.ok);
      expect(delivered, isEmpty);
      expect(auth.loadRecord().lastActiveAuthUtc, nowUtc);
    });

    test('跨进程锁过期被接管后，旧持有者释放不会误删新锁', () async {
      final auth = UnifiedAuthService(clock: () => nowUtc);
      final lockFile = File(
        CacheStorage.getDataFilePath('auth_auto_refresh.lock'),
      );

      final token1 = auth.tryAcquireAutoRefreshLockForTest();
      expect(token1, isNotNull);
      expect(lockFile.existsSync(), isTrue);

      // 未过期时其他持有者无法获取
      expect(auth.tryAcquireAutoRefreshLockForTest(), isNull);

      // 模拟锁文件超过 2 分钟过期，被第二个持有者接管
      lockFile.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 5)),
      );
      final token2 = auth.tryAcquireAutoRefreshLockForTest();
      expect(token2, isNotNull);
      expect(token2, isNot(equals(token1)));

      // 旧持有者结束并尝试释放锁：不得误删 token2 的锁
      auth.releaseAutoRefreshLockForTest(token1!);
      expect(lockFile.existsSync(), isTrue);
      expect(lockFile.readAsStringSync().trim(), token2);

      // 新持有者释放后锁文件被正确删除
      auth.releaseAutoRefreshLockForTest(token2!);
      expect(lockFile.existsSync(), isFalse);
    });
  });
}
