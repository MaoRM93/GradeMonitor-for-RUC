/// 桌面/系统小组件与原生提醒桥接（MethodChannel: com.grademonitor.app/schedule_widget）。
/// 在无头后台 Isolate 或单元测试环境中优雅忽略 MissingPluginException。
library;

import 'package:flutter/services.dart';

import 'unified_schedule.dart';

class ScheduleWidgetBridge {
  ScheduleWidgetBridge({MethodChannel? channel})
      : _channel = channel ?? defaultChannel;

  static const String channelName = 'com.grademonitor.app/schedule_widget';
  static const MethodChannel defaultChannel = MethodChannel(channelName);
  static final ScheduleWidgetBridge instance = ScheduleWidgetBridge();

  final MethodChannel _channel;

  Future<T?> _invoke<T>(String method, [dynamic arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<String?> requestPin() => _invoke<String>('requestPinWidget');

  /// 同步统一日程快照到原生桌面小组件。
  Future<void> syncSnapshot(ScheduleWidgetSnapshot snapshot) async {
    await _invoke<void>('updateWidgetSnapshot', snapshot.toJson());
  }

  /// 清除原生桌面小组件快照（如退出登录时）。
  Future<void> clearSnapshot() async {
    await _invoke<void>('clearWidgetSnapshot');
  }

  /// 向原生层注册/更新预定时钟提醒列表。
  Future<void> scheduleNativeReminders(
    List<Map<String, dynamic>> reminders,
  ) async {
    await _invoke<void>(
      'scheduleNativeReminders',
      <String, dynamic>{'reminders': reminders},
    );
  }

  /// 取消原生层已注册的所有日程提醒。
  Future<void> cancelNativeReminders() async {
    await _invoke<void>('cancelAllScheduleReminders');
  }

  /// 设置桌面小组件启用状态。
  Future<void> setDesktopWidgetEnabled(bool enabled) async {
    await _invoke<void>(
      'setDesktopWidgetEnabled',
      <String, dynamic>{'enabled': enabled},
    );
  }

  /// 查询桌面小组件是否启用。
  Future<bool> isDesktopWidgetEnabled() async {
    final result = await _invoke<bool>('isDesktopWidgetEnabled');
    return result == true;
  }
}
