import 'dart:io';
import 'package:grademonitor/core/service/nav_signal.dart';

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
    authDeepLinkSignal.value = null;
    navRequest.value = null;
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

  test('第六天和六天半分别提醒一次，到七天只要求重登', () async {
    expect(await reminder.check(), AuthCheckResult.none);
    seed(age: Duration.zero);
    final start = nowUtc;
    await reminder.onLoginSuccess();
    for (final h in [143, 144, 155, 156, 167, 168]) {
      nowUtc = start.add(Duration(hours: h));
      expect(
        await reminder.check(),
        h == 168
            ? AuthCheckResult.due
            : [144, 156].contains(h)
            ? AuthCheckResult.notified
            : AuthCheckResult.ok,
      );
      await reminder.check();
      expect(
        delivered.length,
        h < 144
            ? 0
            : h < 156
            ? 1
            : 2,
      );
      expect(reminder.hasPendingTimer, h < 168);
      expect(authDeepLinkSignal.value?.route, h < 168 ? null : 'reauth');
    }
    expect(delivered.first.$3, contains('route=reminder'));
  });
  test('取消提醒清理计时器', () async {
    seed(age: Duration.zero);
    await reminder.onLoginSuccess();
    await reminder.cancelAll();
    expect(reminder.hasPendingTimer, isFalse);
    expect(nativeCalls, isNotEmpty);
  });

  test('微单独失效不发送通知，也不改变统一认证到期时间', () async {
    seed(age: const Duration(hours: 2), vSessionSaved: false);
    final previous = auth.loadRecord();
    expect(await reminder.check(), AuthCheckResult.ok);
    expect(delivered, isEmpty);
    expect(auth.loadRecord().nextReauthUtc, previous.nextReauthUtc);
    expect(auth.loadRecord().mySessionSaved, isTrue);
  });
}

/// 构造一个本地时间（测试环境时区），并转成 UTC 交给被测代码。
DateTime _localAt(int hour, {int day = 10}) =>
    DateTime(2026, 3, day, hour, 30).toUtc();
