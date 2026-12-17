/// 新业务后台任务执行器：把课表监控与活动监控封装为 [NewMonitorScheduler] 的 runner。
///
/// - 只使用已登录账号的凭据；仅在对应功能开关开启时执行；
/// - 活动模块保持官方只读查询，原生报名/签到写操作永不在此触发；
/// - 课表新任务与旧成绩/排名监控循环互不影响。
library;

import 'dart:async';

import '../../core/logger/app_logger.dart';
import '../auth/login_manager.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/notification_center.dart';
import '../storage/settings_storage.dart';
import '../storage/timetable_storage.dart';
import 'activities/activity_service.dart';
import 'activities/activity_store.dart';
import 'activities/activity_transport.dart';
import 'forwarder_service.dart';
import 'new_background_scheduler.dart';
import 'notification_service.dart';
import 'timetable/timetable.dart';

/// 新的后台任务集合：构造时读取设置与开关，执行完自动释放网络资源。
class NewBackgroundTasks {
  NewBackgroundTasks._();

  static final AppLogger _log = AppLogger('new-tasks');

  /// 注册到 [NewMonitorScheduler]。
  static void install() {
    NewMonitorScheduler.instance.setRunner(runOnce);
  }

  /// 执行一轮所有开启的新任务，返回距离下一轮的延时（null 表示无任务）。
  static Future<Duration?> runOnce() async {
    final settings = SettingsStorage.loadSettings();
    final account = (settings['username'] ?? '').toString().trim();
    final password = (settings['password'] ?? '').toString();
    if (account.isEmpty || !TeachingAuth.canQuery(account, password)) {
      return null;
    }
    if ((settings['work_mode'] ?? 'full') == 'view') return null;

    int? nextMinutes;
    void take(int minutes) {
      if (minutes <= 0) return;
      nextMinutes = nextMinutes == null
          ? minutes
          : (minutes < nextMinutes! ? minutes : nextMinutes);
    }

    if (FeatureGatesStorage.gateEnabled('Flag-1104')) {
      try {
        final storage = TimetableStorage();
        final cachedSemesters = storage.loadSemesters(account);
        final resolvedSemester =
            cachedSemesters.isNotEmpty ? cachedSemesters.first.id : null;
        final repo = TimetableRepository.live(
          account: account,
          password: password,
        );
        final task = TimetableMonitorTask(
          account: account,
          repository: repo,
          storage: storage,
          semesterId: resolvedSemester,
          onNotify: (title, body, type) => _notify(title, body, type),
        );
        final result = await task.trigger();
        if (result.status == 'auth_required') {
          // 会话失效或需要验证码时暂停课表自动轮询，等待用户重新授权恢复，不反复试探。
          _log.warning('课表监控检测到会话失效，暂停自动轮询等待用户恢复');
        } else {
          take(result.nextIntervalMinutes);
        }
      } catch (e) {
        _log.warning('课表监控任务执行异常：${e.runtimeType}');
        take(60);
      }
    }

    if (FeatureGatesStorage.gateEnabled('Flag-1107')) {
      final service = ActivityService(
        transport: XwzxLiveTransport(account: account),
        account: account,
      );
      try {
        // 仅当用户有订阅/提醒/已报活动时，才刷新官方只读数据并评估提醒。
        final subscription = service.readSubscription();
        final hasInterest = subscription.reminderAids.isNotEmpty ||
            subscription.joinedAids.isNotEmpty ||
            !subscription.filter.isEmpty;
        if (hasInterest) {
          try {
            final refreshed = await service.refreshAll(
              maxPages: 1,
              maxDetailFetches: 6,
              includeMy: true,
              includeScores: true,
            );
            service.writeCache(
              ActivityCachedData(
                activities: refreshed.activities,
                myActivities: refreshed.myActivities,
                scoreEntries: refreshed.scores.entries,
                totalScore: refreshed.scores.totalAwarded,
                savedAt: refreshed.at,
              ),
            );
          } catch (e) {
            _log.warning('活动监控拉取线上数据失败，回退本地评估：${e.runtimeType}');
          }
          final events = await service.runMonitorOnce(
            subscription: subscription,
            now: DateTime.now(),
          );
          for (final event in events) {
            _notify(event.title, event.body, 'activity');
          }
          take(10);
        }
      } catch (e) {
        _log.warning('活动监控任务执行异常：${e.runtimeType}');
        take(30);
      } finally {
        try {
          service.close();
        } catch (_) {}
      }
    }

    if (nextMinutes == null) return null;
    final settingsNow = SettingsStorage.loadSettings();
    if ((settingsNow['username'] ?? '').toString().trim() != account) return null;
    if ((settingsNow['work_mode'] ?? 'full') == 'view') return null;
    if (!FeatureGatesStorage.gateEnabled('Flag-1104') &&
        !FeatureGatesStorage.gateEnabled('Flag-1107')) {
      return null;
    }
    return Duration(minutes: nextMinutes!);
  }

  /// 通过统一事件钩子投递系统通知与转发器；遵守隐私模式与 Flag-1053 闸门。
  static void _notify(String title, String body, String kind) {
    if (title.isEmpty) return;
    final rawKind = kind.isEmpty ? 'activity' : kind;
    final normalized = rawKind.startsWith('timetable') ? 'timetable' : rawKind;
    final settings = SettingsStorage.publicSettings();
    final isSimple = (settings['notify_mode'] ?? '详细').toString() == '简洁';
    final displayTitle = isSimple
        ? (normalized == 'timetable' ? '您有课表更新' : '您有活动动态更新')
        : title;
    final displayBody = isSimple ? '' : body;

    try {
      NotificationCenter.add(
        type: normalized,
        title: displayTitle,
        message: displayBody,
        payload: <String, dynamic>{'raw_kind': rawKind},
      );
    } catch (_) {}

    try {
      ForwarderService.send(displayTitle, displayBody);
    } catch (_) {}

    if (!FeatureGatesStorage.gateEnabled('Flag-1053')) return;
    final emitter = BackendNotificationService.onEmitEvent;
    if (emitter == null) return;
    try {
      emitter(<String, dynamic>{
        'type': 'show_notification',
        'title': displayTitle,
        'message': displayBody,
        'kind': normalized,
      });
    } catch (_) {}
  }
}
