/// 统一日程协调器：串行化快照刷新、到期提醒调度、登出清理、桌面端前台定时轮询与深链分发。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../../core/logger/app_logger.dart';
import '../../storage/cache_storage.dart';
import 'schedule_reminder_service.dart';
import 'schedule_widget_bridge.dart';
import 'unified_schedule_service.dart';

typedef ScheduleDeepLinkHandler =
    FutureOr<void> Function(Map<String, dynamic> payload);

/// 统一日程协调器（进程内单例）。
class ScheduleCoordinator {
  ScheduleCoordinator._();

  static final ScheduleCoordinator instance = ScheduleCoordinator._();

  static final AppLogger _log = AppLogger('backend.schedule.coordinator');
  static const Duration _foregroundPollInterval = Duration(seconds: 60);

  final UnifiedScheduleService _unifiedService = UnifiedScheduleService();
  final ScheduleReminderService _reminderService = ScheduleReminderService();

  Future<void> _serial = Future<void>.value();
  Timer? _foregroundTimer;
  ScheduleDeepLinkHandler? _deepLinkHandler;
  bool _deepLinkChannelBound = false;

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serial = _serial.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// 报名、退报和个人活动刷新共用串行队列，不让通知故障影响报名结果。
  void onEnrollmentChanged(String account) {
    if (account.isEmpty || account != CacheStorage.activeAccount) return;
    unawaited(
      syncAll(account: account).catchError((Object e) {
        _log.warning('报名后更新日程失败: ${e.runtimeType}');
      }),
    );
  }

  /// 刷新本地统一日程快照，并立即对账及投递到期提醒。
  Future<void> syncAll({
    bool syncSucceeded = true,
    String? account,
    String? semesterId,
  }) {
    return _enqueue(() async {
      final explicit = (account ?? '').trim();
      if (explicit.isNotEmpty && explicit != CacheStorage.activeAccount) return;
      final resolved = explicit.isNotEmpty
          ? explicit
          : (CacheStorage.activeAccount ?? '').trim();
      final targetAccount = resolved.isEmpty ? null : resolved;
      final snapshot = await _unifiedService.refreshFromLocalStorage(
        account: targetAccount,
        semesterId: semesterId,
      );
      if (targetAccount != CacheStorage.activeAccount) return;
      await _reminderService.reconcileAndCheck(
        account: targetAccount,
        items: snapshot.items,
        syncSucceeded: syncSucceeded,
      );
    });
  }

  /// 仅刷新小组件快照（例如主题变化时），绝不触发提醒重算或网络同步。
  Future<void> syncSnapshotOnly({String? account, String? semesterId}) {
    return _enqueue(() async {
      final explicit = (account ?? '').trim();
      final resolved = explicit.isNotEmpty
          ? explicit
          : (CacheStorage.activeAccount ?? '').trim();
      final targetAccount = resolved.isEmpty ? null : resolved;
      await _unifiedService.refreshFromLocalStorage(
        account: targetAccount,
        semesterId: semesterId,
      );
    });
  }

  /// 退出登录或清空数据时，立即重置小组件快照并取消旧账号所有待发提醒。
  Future<void> onLogout(String? oldAccount) {
    return _enqueue(() async {
      await _unifiedService.clearOnLogout();
      await _reminderService.cancelPendingForAccount(oldAccount);
    });
  }

  /// 启动桌面端或 iOS 前景的轻量级 60 秒日程提醒对账轮询。
  void startForegroundReminderTimer() {
    if (!(Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isLinux ||
        Platform.isIOS)) {
      return;
    }
    if (_foregroundTimer != null) return;
    _foregroundTimer = Timer.periodic(_foregroundPollInterval, (_) {
      unawaited(_onForegroundTimerTick());
    });
  }

  /// 停止桌面端前景/托盘提醒轮询。
  void stopForegroundReminderTimer() {
    _foregroundTimer?.cancel();
    _foregroundTimer = null;
  }

  Future<void> _onForegroundTimerTick() async {
    if (!CacheStorage.hasActiveAccount) return;
    try {
      await syncAll(syncSucceeded: true);
    } catch (e) {
      _log.warning('桌面端定时对账日程提醒失败: ${e.runtimeType}');
    }
  }

  /// 绑定小组件深链通道，并检查冷启动初始深链。
  Future<void> initDeepLinks(ScheduleDeepLinkHandler handler) async {
    _deepLinkHandler = handler;
    if (!_deepLinkChannelBound) {
      _deepLinkChannelBound = true;
      ScheduleWidgetBridge.defaultChannel.setMethodCallHandler((call) async {
        if (call.method != 'onDeepLink') return null;
        final args = call.arguments;
        if (args is Map) {
          await _dispatchDeepLink(Map<String, dynamic>.from(args));
        }
        return null;
      });
    }

    try {
      final initial = await ScheduleWidgetBridge.defaultChannel
          .invokeMethod<dynamic>('getInitialDeepLink');
      if (initial is Map && initial.isNotEmpty) {
        await _dispatchDeepLink(Map<String, dynamic>.from(initial));
      }
    } on MissingPluginException {
      // 无头后台 Isolate 或测试环境下忽略未注册插件。
    } on PlatformException catch (e) {
      _log.warning('读取初始日程深链失败: ${e.code}');
    }
  }

  Future<void> _dispatchDeepLink(Map<String, dynamic> payload) async {
    final handler = _deepLinkHandler;
    if (handler == null) return;
    try {
      await handler(payload);
    } catch (e, st) {
      _log.error('处理日程深链失败: $e', e, st);
    }
  }
}
