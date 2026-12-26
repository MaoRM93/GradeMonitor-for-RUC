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

  /// 认证提醒（校园账号需要重新登录）通知的 kind 标记，与 macOS 原生
  /// `ScheduleWidgetChannel.authReauthKind` 保持一致。
  static const String authReauthKind = 'auth_reauth';

  /// 认证提醒深链：点击通知后引导 Dart 弹出重新登录，不会自动提交登录。
  static const String authReauthDeepLink = 'grademonitor://auth?route=reauth';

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
  Future<Set<String>?> scheduleNativeReminders(
    List<Map<String, dynamic>> reminders,
  ) async {
    final accepted = await _invoke<dynamic>(
      'scheduleNativeReminders',
      <String, dynamic>{'reminders': reminders},
    );
    if (accepted is List) return accepted.whereType<String>().toSet();
    // Windows 原生调度器按时间和 ID 排序，保留最近 48 条。
    if (accepted == true) {
      return reminders.take(48).map((e) => e['instanceId'] as String).toSet();
    }
    if (accepted == null) return null;
    return <String>{};
  }

  /// Android 非精确闹钟尚未触发时，由当前对账接管到期投递。
  Future<bool> claimPendingReminder(String id, int trigger) async =>
      await _invoke<bool>('claimPendingReminder', {'id': id, 'trigger': trigger}) == true;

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

  /// 仅关闭当前会话的桌面小组件窗口（不改动已保存的启用状态）。
  Future<void> hideDesktopWidget() async {
    await _invoke<void>('hideDesktopWidget');
  }

  /// 将桌面小组件交给独立的小组件宿主进程，使主程序退出后仍保留小组件。
  Future<bool> detachWidgetToStandalone() async {
    final result = await _invoke<bool>('detachWidgetToStandalone');
    return result == true;
  }

  /// 立即投递一条系统通知（Windows 走托盘气泡，macOS 走 UNUserNotificationCenter）。
  Future<void> showSystemNotification({
    required String title,
    required String body,
    String? payload,
    String? id,
    bool authReauth = false,
  }) async {
    await tryShowSystemNotification(
      title: title,
      body: body,
      payload: payload,
      id: id,
      authReauth: authReauth,
    );
  }

  /// 与 [showSystemNotification] 相同，但返回原生层是否确认投递成功。
  /// 无原生实现（后台 Isolate / 单测 / 未注册插件）时返回 false，
  /// 供调用方决定是否退回 PowerShell Toast 等兜底方案。
  Future<bool> tryShowSystemNotification({
    required String title,
    required String body,
    String? payload,
    String? id,
    bool authReauth = false,
  }) async {
    final result = await _invoke<bool>(
      'showSystemNotification',
      <String, dynamic>{
        'title': title,
        'body': body,
        'payload': ?payload,
        'id': ?id,
        'kind': authReauth ? authReauthKind : 'system',
      },
    );
    return result == true;
  }

  /// 取消全部认证提醒通知（macOS 需要按 identifier 前缀删除）。
  Future<void> cancelAuthNotifications() async {
    await _invoke<void>('cancelAuthNotifications');
  }
}
