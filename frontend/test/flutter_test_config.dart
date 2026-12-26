import 'dart:async';

import 'package:grademonitor/backend/service/timetable/exam_schedule_service.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/core/service/notification_service.dart';

/// 全局测试启动钩子：
/// - 默认禁止任何测试访问正式系统安全存储；
/// - 默认禁止任何测试回退生产考试网络传输/真实系统通知。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  CredentialsStorage.blockRealStorage = true;
  NotificationService.blockRealDelivery = true;
  NotificationService.testShowOverride = (title, message) async {};
  NotificationService.testOsascriptFallback = (title, message) async => false;
  ExamScheduleService.blockProductionTransport = true;
  ExamScheduleService.blockProductionNotifier = true;
  await testMain();
}
