/// iOS 前后台生命周期统一协调器。
///
/// 只管理移动端前台约束：inactive/hidden/paused/detached 暂停自动请求与定时器，
/// resumed 时合并并发恢复事件，等待安全存储，再执行认证刷新/提醒，最后让各自调度器
/// 按“已到期最多补一次、未到期按剩余时间”恢复。桌面与 Android 不走此协调器。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;

import '../../backend/service/monitor_service.dart';
import '../../backend/service/new_background_scheduler.dart';
import '../../backend/service/schedule/schedule_coordinator.dart';
import 'ios_platform_service.dart';

class ForegroundLifecycleCoordinator {
  ForegroundLifecycleCoordinator._();

  static final ForegroundLifecycleCoordinator instance =
      ForegroundLifecycleCoordinator._();

  @visibleForTesting
  static bool? debugEnabledOverride;

  /// 测试可覆写 Keychain 解锁后重试间隔，避免单测长时间等待。
  @visibleForTesting
  static Duration Function(int attempt)? debugRetryDelayOverride;

  static const int _maxSecureRetries = 3;

  bool get enabled => debugEnabledOverride ?? Platform.isIOS;

  Future<void>? _task;
  Timer? _retryTimer;
  int _lifecycleEpoch = 0;
  int _secureRetryCount = 0;
  bool _foreground = false;
  bool _resumeRequested = false;

  bool get isForeground => _foreground;

  @visibleForTesting
  int get lifecycleEpoch => _lifecycleEpoch;

  /// 喂入系统生命周期事件；仅 iOS 生效。
  Future<void> handleState(
    AppLifecycleState state, {
    required Future<void> Function() onResume,
  }) {
    if (!enabled) return Future<void>.value();
    if (state == AppLifecycleState.resumed) {
      return _requestResume(onResume);
    }
    _pause();
    return Future<void>.value();
  }

  void _cancelRetryTimer() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _pause() {
    final changed = _foreground;
    _lifecycleEpoch++;
    _foreground = false;
    _resumeRequested = false;
    _secureRetryCount = 0;
    _cancelRetryTimer();
    MonitorService.instance.pauseForForeground();
    NewMonitorScheduler.instance.pauseForForeground();
    ScheduleCoordinator.instance.stopForegroundReminderTimer();
    if (changed) {
      debugPrint('[ForegroundLifecycle] 已暂停前台自动请求与定时器');
    }
  }

  Future<void> _requestResume(Future<void> Function() onResume) {
    _cancelRetryTimer();
    if (!_foreground) {
      _lifecycleEpoch++;
      _foreground = true;
      _resumeRequested = true;
      _secureRetryCount = 0;
    }
    final active = _task;
    if (active != null) return active;
    late final Future<void> task;
    task = _run(onResume).whenComplete(() {
      if (identical(_task, task)) _task = null;
    });
    _task = task;
    return task;
  }

  void _scheduleSecureRetry(
    int epoch,
    Future<void> Function() onResume,
  ) {
    if (!_foreground || epoch != _lifecycleEpoch) return;
    if (_secureRetryCount >= _maxSecureRetries) {
      debugPrint('[ForegroundLifecycle] Keychain 预加载重试已达上限，等待下次恢复前台');
      return;
    }
    final attempt = _secureRetryCount++;
    final delay = debugRetryDelayOverride != null
        ? debugRetryDelayOverride!(attempt)
        : Duration(seconds: 2 << attempt);
    _cancelRetryTimer();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      if (!_foreground || epoch != _lifecycleEpoch) return;
      _resumeRequested = true;
      if (_task == null) {
        late final Future<void> task;
        task = _run(onResume).whenComplete(() {
          if (identical(_task, task)) _task = null;
        });
        _task = task;
      }
    });
  }

  Future<void> _run(Future<void> Function() onResume) async {
    while (_resumeRequested) {
      final epoch = _lifecycleEpoch;
      _resumeRequested = false;
      if (!_foreground || epoch != _lifecycleEpoch) return;
      if (IosPlatformService.instance.isSupported) {
        // 设备解锁后若上次预加载失败，此处重试；失败时不放任自动请求启动，
        // 并按受控退避自动重试。
        final ready = await IosPlatformService.instance.ensureSecureLoaded();
        if (!_foreground || epoch != _lifecycleEpoch) continue;
        if (!ready) {
          _scheduleSecureRetry(epoch, onResume);
          return;
        }
        _secureRetryCount = 0;
      }
      if (!_foreground || epoch != _lifecycleEpoch) continue;
      try {
        await onResume();
      } catch (e) {
        debugPrint('[ForegroundLifecycle] 恢复前台任务失败: ${e.runtimeType}');
      }
      if (!_foreground || epoch != _lifecycleEpoch) continue;
      MonitorService.instance.resumeForForeground();
      NewMonitorScheduler.instance.resumeForForeground();
      ScheduleCoordinator.instance.startForegroundReminderTimer();
    }
  }

  @visibleForTesting
  void resetForTest() {
    _cancelRetryTimer();
    _task = null;
    _lifecycleEpoch = 0;
    _secureRetryCount = 0;
    _foreground = false;
    _resumeRequested = false;
  }
}
