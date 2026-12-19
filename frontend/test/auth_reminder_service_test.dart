import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/unified_auth_service.dart';
import 'package:grademonitor/backend/service/auth_reminder_service.dart';
import 'package:grademonitor/backend/service/schedule/schedule_widget_bridge.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';

/// 统一重新登录提醒的调度与去重测试。
///
/// 时钟与投递都被注入：不依赖真实时间，也不真正弹系统通知。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(ScheduleWidgetBridge.channelName);
  final List<MethodCall> nativeCalls = <MethodCall>[];

  late Directory tempDir;
  late UnifiedAuthService auth;
  late AuthReminderService reminder;
  late List<(String, String, String)> delivered;
  late DateTime nowUtc;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_auth_reminder_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    nativeCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          nativeCalls.add(call);
          return true;
        });
    auth = UnifiedAuthService();
    reminder = AuthReminderService(
      auth: auth,
      bridge: ScheduleWidgetBridge(channel: channel),
    );
    delivered = <(String, String, String)>[];
    reminder.deliverOverride =
        (String title, String body, String payload) async {
          delivered.add((title, body, payload));
        };
    reminder.clock = () => nowUtc;
    nowUtc = _localAt(10);
  });

  tearDown(() {
    reminder.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void seed({required Duration age, bool vSessionSaved = false}) {
    auth.saveRecord(
      UnifiedAuthRecord(
        account: '2024000001',
        lastActiveAuthUtc: nowUtc.subtract(age),
        mySessionSaved: true,
        vSessionSaved: vSessionSaved,
      ),
    );
  }

  group('到期判定与投递', () {
    test('没有认证记录时不提醒', () async {
      expect(await reminder.check(), AuthCheckResult.none);
      expect(delivered, isEmpty);
      expect(reminder.hasPendingTimer, isFalse);
    });

    test('未到 144 小时不提醒，但登记了到期定时器', () async {
      seed(age: const Duration(hours: 100));
      expect(await reminder.check(), AuthCheckResult.ok);
      expect(delivered, isEmpty);
      expect(reminder.hasPendingTimer, isTrue);
    });

    test('到期且处于白天时投递一次，文案与深链符合产品要求', () async {
      seed(age: const Duration(hours: 144));
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered, hasLength(1));
      final (title, body, payload) = delivered.single;
      expect(title, '校园账号需要重新登录');
      expect(body, contains('成绩、排名、课表及讲座'));
      expect(payload, 'grademonitor://auth?route=reauth');
      expect(reminder.notifiedThisSession, isTrue);
    });

    test('同一认证周期内重复校验不再投递', () async {
      seed(age: const Duration(hours: 150));
      await reminder.check();
      await reminder.check();
      expect(delivered, hasLength(1));
      expect(await reminder.check(), AuthCheckResult.due);
    });

    test('allowNotify 为 false 时只判定到期，不投递（后台静默检查）', () async {
      seed(age: const Duration(hours: 144));
      expect(await reminder.check(allowNotify: false), AuthCheckResult.due);
      expect(delivered, isEmpty);
      expect(reminder.notifiedThisSession, isFalse);
    });
  });

  group('夜间与每日去重', () {
    test('首次到期不因夜间推迟，次日夜间不重复打扰', () async {
      nowUtc = _localAt(3);
      seed(age: const Duration(hours: 144));
      expect(await reminder.check(), AuthCheckResult.notified);
      nowUtc = nowUtc.add(const Duration(days: 1));
      expect(await reminder.check(), AuthCheckResult.due);
      expect(delivered, hasLength(1));
    });

    test('同一天内不足 24 小时不重复提醒', () async {
      seed(age: const Duration(hours: 144));
      await reminder.check();
      nowUtc = _localAt(20);
      expect(await reminder.check(), AuthCheckResult.due);
      expect(delivered, hasLength(1));
    });

    test('用户一直未处理时，次日白天再提醒一次', () async {
      seed(age: const Duration(hours: 144));
      await reminder.check();
      nowUtc = _localAt(10, day: 11);
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered, hasLength(2));
      // 第三次仍要再等 24 小时。
      expect(await reminder.check(), AuthCheckResult.due);
      expect(delivered, hasLength(2));
    });

    test('重新认证进入新周期后可以再次提醒', () async {
      seed(age: const Duration(hours: 144));
      await reminder.check();
      expect(delivered, hasLength(1));
      // 用户完成重新认证：周期重置。
      seed(age: Duration.zero);
      await reminder.onLoginSuccess();
      expect(await reminder.check(), AuthCheckResult.ok);
      // 新周期再次到期（当天白天）可以立刻提醒，不受上一周期去重影响。
      seed(age: const Duration(hours: 145));
      expect(await reminder.check(), AuthCheckResult.notified);
      expect(delivered, hasLength(2));
    });
  });

  group('取消与生命周期', () {
    test('onLoginSuccess 清空本会话标记并取消系统认证提醒', () async {
      seed(age: const Duration(hours: 144));
      await reminder.check();
      expect(reminder.notifiedThisSession, isTrue);
      nativeCalls.clear();
      seed(age: Duration.zero);
      await reminder.onLoginSuccess();
      expect(reminder.notifiedThisSession, isFalse);
      expect(
        nativeCalls.map((MethodCall c) => c.method),
        contains('cancelAuthNotifications'),
      );
    });

    test('cancelAll 取消定时器与系统提醒（退出登录 / 切换账号）', () async {
      seed(age: const Duration(hours: 10));
      await reminder.check();
      expect(reminder.hasPendingTimer, isTrue);
      nativeCalls.clear();
      await reminder.cancelAll();
      expect(reminder.hasPendingTimer, isFalse);
      expect(reminder.notifiedThisSession, isFalse);
      expect(
        nativeCalls.map((MethodCall c) => c.method),
        contains('cancelAuthNotifications'),
      );
    });

    test('刚提醒过就不再登记定时器，等下一次生命周期校验', () async {
      seed(age: const Duration(hours: 144));
      await reminder.check();
      expect(delivered, hasLength(1));
      expect(reminder.hasPendingTimer, isFalse);
    });

    test('新周期开始时登记指向 144 小时后的定时器', () async {
      seed(age: Duration.zero);
      expect(await reminder.check(), AuthCheckResult.ok);
      expect(reminder.hasPendingTimer, isTrue);
    });
  });

  group('微人大单独失效提醒', () {
    test('当天只提醒一次，文案指向微人大重新验证', () async {
      seed(age: const Duration(hours: 2), vSessionSaved: true);
      await reminder.notifyVSessionExpired(account: '2024000001');
      await reminder.notifyVSessionExpired(account: '2024000001');
      expect(delivered, hasLength(1));
      final (title, body, payload) = delivered.single;
      expect(title, '微人大登录已失效');
      expect(body, contains('职业实践'));
      expect(payload, contains('platform=v'));
    });

    test('次日可以再次提醒', () async {
      seed(age: const Duration(hours: 2), vSessionSaved: true);
      await reminder.notifyVSessionExpired(account: '2024000001');
      nowUtc = _localAt(10, day: 11);
      await reminder.notifyVSessionExpired(account: '2024000001');
      expect(delivered, hasLength(2));
    });
  });
}

/// 构造一个本地时间（测试环境时区），并转成 UTC 交给被测代码。
DateTime _localAt(int hour, {int day = 10}) =>
    DateTime(2026, 3, day, hour, 30).toUtc();
