import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/new_background_scheduler.dart';
import 'package:grademonitor/backend/service/schedule/schedule_coordinator.dart';
import 'package:grademonitor/core/service/foreground_lifecycle_coordinator.dart';
import 'package:grademonitor/core/service/ios_platform_service.dart';

void main() {
  final scheduler = NewMonitorScheduler.instance;
  final coordinator = ForegroundLifecycleCoordinator.instance;

  setUp(() {
    scheduler.resetForTest();
    scheduler.clearRunner();
    coordinator.resetForTest();
    ForegroundLifecycleCoordinator.debugEnabledOverride = null;
    IosPlatformService.debugEnabledOverride = null;
  });

  tearDown(() async {
    await scheduler.stop();
    scheduler.clearRunner();
    scheduler.resetForTest();
    ScheduleCoordinator.instance.stopForegroundReminderTimer();
    coordinator.resetForTest();
    ForegroundLifecycleCoordinator.debugEnabledOverride = null;
    IosPlatformService.debugEnabledOverride = null;
  });

  test('快速切后台不触发请求，超期返回只补一次，未到期按剩余时间继续', () {
    fakeAsync((async) {
      final clock = async.getClock(DateTime(2026, 1, 1, 12));
      scheduler.debugClockOverride = clock.now;
      var runs = 0;
      scheduler.setRunner(() async {
        runs++;
        return const Duration(minutes: 10);
      }, eligibility: () => true);

      unawaited(scheduler.start());
      async.flushMicrotasks();
      expect(runs, 1);
      expect(scheduler.nextRunAt, clock.now().add(const Duration(minutes: 10)));

      // 未到期快速切后台再回来：不补查，仍等剩余时间。
      async.elapse(const Duration(minutes: 2));
      scheduler.pauseForForeground();
      async.elapse(const Duration(minutes: 1));
      expect(runs, 1);
      scheduler.resumeForForeground();
      async.flushMicrotasks();
      expect(runs, 1);
      expect(scheduler.nextRunAt, clock.now().add(const Duration(minutes: 7)));

      // 锁屏超过多个周期后返回：只补查一次，不顺带追赶多个周期。
      scheduler.pauseForForeground();
      async.elapse(const Duration(minutes: 40));
      expect(runs, 1);
      scheduler.resumeForForeground();
      async.flushMicrotasks();
      expect(runs, 2);
      expect(scheduler.nextRunAt, clock.now().add(const Duration(minutes: 10)));

      async.elapse(const Duration(minutes: 9));
      expect(runs, 2);
      async.elapse(const Duration(minutes: 1));
      async.flushMicrotasks();
      expect(runs, 3);

      // 暂停期间关闭监控：恢复前台也不得自动重启。
      scheduler.pauseForForeground();
      unawaited(scheduler.stop());
      async.flushMicrotasks();
      scheduler.resumeForForeground();
      async.elapse(const Duration(hours: 1));
      expect(runs, 3);
    });
  });

  test('恢复前台时等待在途请求收尾，不重叠发起同类任务', () async {
    final first = Completer<Duration?>();
    var runs = 0;
    var active = 0;
    var maxActive = 0;
    scheduler.setRunner(() async {
      runs++;
      active++;
      if (active > maxActive) maxActive = active;
      try {
        if (runs == 1) return await first.future;
        return const Duration(minutes: 10);
      } finally {
        active--;
      }
    }, eligibility: () => true);

    unawaited(scheduler.start());
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1);
    scheduler.pauseForForeground();
    scheduler.resumeForForeground();
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1, reason: '在途请求未结束前不得发起新请求');

    first.complete(const Duration(minutes: 10));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(runs, 2);
    expect(maxActive, 1);
    await scheduler.stop();
  });

  test('合并并发恢复事件，暂停期间的恢复只补一次尾部刷新', () async {
    ForegroundLifecycleCoordinator.debugEnabledOverride = true;
    IosPlatformService.debugEnabledOverride = false;
    final gate = Completer<void>();
    var calls = 0;
    final first = coordinator.handleState(
      AppLifecycleState.resumed,
      onResume: () async {
        calls++;
        await gate.future;
      },
    );
    final second = coordinator.handleState(
      AppLifecycleState.resumed,
      onResume: () async {
        calls++;
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    gate.complete();
    await Future.wait([first, second]);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    expect(coordinator.isForeground, isTrue);

    await coordinator.handleState(
      AppLifecycleState.inactive,
      onResume: () async {},
    );
    expect(coordinator.isForeground, isFalse);
    await coordinator.handleState(
      AppLifecycleState.resumed,
      onResume: () async {
        calls++;
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(calls, 2);
  });
}
