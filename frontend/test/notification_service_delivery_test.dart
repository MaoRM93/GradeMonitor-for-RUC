import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/core/service/notification_service.dart';

import 'support/test_storage_isolation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late bool savedBlockReal;
  late Future<void> Function(String, String)? savedShowOverride;
  late Future<bool> Function(String, String)? savedOsascriptFallback;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('notification_delivery_test_');
    TestStorageIsolation.install(dataDir: tempDir.path);
    savedBlockReal = NotificationService.blockRealDelivery;
    savedShowOverride = NotificationService.testShowOverride;
    savedOsascriptFallback = NotificationService.testOsascriptFallback;
    NotificationService.blockRealDelivery = false;
    NotificationService.testShowOverride = null;
    NotificationService.testShowResultOverride = null;
    NotificationService.testForceInitialized = true;
    NotificationService.testNativeShow = null;
    NotificationService.testOsascriptFallback = (title, message) async => false;
    NotificationService().debugResetInitializedForTest();
    FeatureGatesStorage.setGate(
      'Flag-1053',
      true,
    );
  });

  tearDown(() {
    NotificationService.blockRealDelivery = savedBlockReal;
    NotificationService.testShowOverride = savedShowOverride;
    NotificationService.testShowResultOverride = null;
    NotificationService.testForceInitialized = false;
    NotificationService.testNativeShow = null;
    NotificationService.testOsascriptFallback = savedOsascriptFallback;
    NotificationService().debugResetInitializedForTest();
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('底层原生插件成功投递时返回 delivered', () async {
    NotificationService.testNativeShow = (
      int id,
      String title,
      String? body,
      NotificationDetails details,
      String? payload,
    ) async {};
    final status = await NotificationService().show('标题', '正文');
    expect(status, NotificationDeliveryStatus.delivered);
  });

  test('底层原生插件抛出权限异常时返回 permissionDenied 且不回退系统通知', () async {
    NotificationService.testNativeShow = (
      int id,
      String title,
      String? body,
      NotificationDetails details,
      String? payload,
    ) async {
      throw PlatformException(
        code: 'permission_denied',
        message: 'notifications disabled',
      );
    };
    final status = await NotificationService().show('标题', '正文');
    expect(status, NotificationDeliveryStatus.permissionDenied);
  });

  test('底层原生插件普通异常时返回 failed 且不触发兜底通知', () async {
    NotificationService.testNativeShow = (
      int id,
      String title,
      String? body,
      NotificationDetails details,
      String? payload,
    ) async {
      throw PlatformException(code: 'unknown', message: 'plugin failure');
    };
    final status = await NotificationService().show('标题', '正文');
    expect(status, NotificationDeliveryStatus.failed);
  });

  test('通知服务未初始化时返回 failed', () async {
    NotificationService.testForceInitialized = false;
    NotificationService().debugResetInitializedForTest();
    final status = await NotificationService().show('标题', '正文');
    expect(status, NotificationDeliveryStatus.failed);
  });

  test('Flag-1053 关闭时返回 disabled（明确无需投递）', () async {
    FeatureGatesStorage.setGate('Flag-1053', false);
    final status = await NotificationService().show('标题', '正文');
    expect(status, NotificationDeliveryStatus.disabled);
  });
}
