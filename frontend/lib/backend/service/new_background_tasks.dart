/// 新业务后台任务执行器：把课表监控与活动监控封装为 [NewMonitorScheduler] 的 runner。
///
/// - 只使用已登录账号的凭据；仅在对应功能开关开启时执行；
/// - 活动模块保持官方只读查询，原生报名/签到写操作永不在此触发；
/// - 课表新任务与旧成绩/排名监控循环互不影响。
library;

import 'dart:async';

import '../../core/logger/app_logger.dart';
import '../auth/auth_auto_refresh.dart';
import '../auth/login_manager.dart';
import '../auth/unified_auth_service.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/notification_center.dart';
import '../storage/settings_storage.dart';
import '../storage/timetable_storage.dart';
import 'auth_reminder_service.dart';
import 'activities/activity_background_monitor.dart';
import 'activities/activity_service.dart';
import 'activities/activity_transport.dart';
import 'account_lifecycle_service.dart';
import 'forwarder_service.dart';
import 'new_background_scheduler.dart';
import 'notification_service.dart';
import 'schedule/schedule_coordinator.dart';
import 'timetable/exam_schedule_service.dart';
import 'timetable/timetable.dart';
import '../../core/service/feature_gate_service.dart';

/// 新的后台任务集合：构造时读取设置与开关，执行完自动释放网络资源。
class NewBackgroundTasks {
  NewBackgroundTasks._();

  static final AppLogger _log = AppLogger('new-tasks');

  /// 注册到 [NewMonitorScheduler]。
  static void install() {
    NewMonitorScheduler.instance.setRunner(runOnce);
  }

  /// 独立考试日程后台检测入口（不依赖课表页面生命周期）。
  ///
  /// 供统一调度器、应用恢复前台和无头后台任务调用；测试可注入临时课表缓存。
  static Future<Duration?> runExamScheduleTask({
    required String account,
    required String password,
    required DateTime nowWall,
    TimetableStorage? timetableStorage,
  }) async {
    if (!FeatureGatesStorage.gateEnabled(
      FeatureGateService.flag1119ExamScheduleDetect,
    )) {
      return null;
    }
    try {
      final check = await ExamScheduleService.instance.runBackgroundCheck(
        account: account,
        password: password,
        nowWall: nowWall,
        timetableStorage: timetableStorage,
      );
      return check.nextDelay;
    } on ExamDependencyNotInjected {
      rethrow;
    } catch (e) {
      _log.warning('考试日程检测任务执行异常：${e.runtimeType}');
      return const Duration(hours: 1);
    }
  }

  /// 执行一轮所有开启的新任务，返回距离下一轮的延时（null 表示无任务）。
  static Future<Duration?> runOnce() async {
    final settings = SettingsStorage.loadSettings();
    final account = (settings['username'] ?? '').toString().trim();
    final password = (settings['password'] ?? '').toString();
    if (account.isEmpty) return null;
    if ((settings['work_mode'] ?? 'full') == 'view') return null;
    AccountLifecycleService.instance.syncAccountIfUnset(account);
    // 无头后台没有账号生命周期回调兜底：检测开关关闭时立即清掉当前账号
    // 积压的待发考试通知，避免以后重新开启时补发过期通知。
    if (!FeatureGatesStorage.gateEnabled(
      FeatureGateService.flag1119ExamScheduleDetect,
    )) {
      ExamScheduleService.instance.onFlagsChanged();
    }
    final nowWall = beijingWallClock(DateTime.now());

    // 即使缺少可用凭据，也要按节流规则记录考试检测失败，避免每次调度重复尝试/提示。
    if (!TeachingAuth.canQuery(account, password)) {
      return runExamScheduleTask(
        account: account,
        password: password,
        nowWall: nowWall,
      );
    }

    // 统一顺序：先尝试 120 小时主动刷新（若尚未超过 168 小时），
    // 再按最新认证周期检查 6 / 6.5 / 7 天提醒，避免旧周期提醒抢先弹出。
    if (!UnifiedAuthService.reauthRequired()) {
      try {
        final refresh = await UnifiedAuthService.instance.autoRefreshIfDue();
        // 其他实例正在执行主动刷新时，本轮不抢先按旧周期触发提醒。
        if (refresh.status == AutoRefreshStatus.skipped &&
            refresh.reason == 'locked') {
          _log.info('其他实例正在主动刷新，本轮跳过旧周期提醒检查');
          return const Duration(minutes: 5);
        }
      } catch (error) {
        _log.warning('后台主动续期未完成: ${error.runtimeType}');
      }
    }
    try {
      await AuthReminderService.instance.check();
    } catch (error) {
      _log.warning('后台认证提醒检查未完成: ${error.runtimeType}');
    }
    // 七天周期到期：暂停依赖数智人大认证的自动联网任务，只保留本地缓存展示。
    // 提醒由 AuthReminderService 统一去重，后台执行前同样校验一次认证状态。
    if (UnifiedAuthService.reauthRequired()) {
      _log.info('数智需要重新认证，暂停后台任务');
      return null;
    }
    // 每一轮任务开始前先续期两条会话：CAS 复用 CASTGC 票据、微人大用已保存
    // 密码 + 本地验证码识别静默重建。续期本身按时间与频率节流，失败不阻塞任务。
    try {
      await UnifiedAuthService.instance.ensureFresh();
    } catch (error) {
      _log.warning('后台会话续期未完成: ${error.runtimeType}');
    }
    AccountLifecycleService.instance.syncAccountIfUnset(account);
    final sessionEpoch = AccountLifecycleService.instance.sessionEpoch;
    final cacheEpoch = AccountLifecycleService.instance.cacheEpoch;

    bool isContextValid() {
      if (!AccountLifecycleService.instance.isValid(
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
        expectedAccount: account,
      )) {
        return false;
      }
      final latest = SettingsStorage.loadSettings();
      return (latest['username'] ?? '').toString().trim() == account &&
          (latest['work_mode'] ?? 'full') != 'view';
    }

    int? nextMinutes;
    var scheduleSynced = false;
    void take(int minutes) {
      if (minutes <= 0) return;
      nextMinutes = nextMinutes == null
          ? minutes
          : (minutes < nextMinutes! ? minutes : nextMinutes);
    }

    if (FeatureGatesStorage.gateEnabled('Flag-1104')) {
      try {
        final storage = TimetableStorage();
        bool monitorActive() =>
            isContextValid() && FeatureGatesStorage.gateEnabled('Flag-1104');
        final repo = TimetableRepository.live(
          account: account,
          password: password,
        );
        final task = TimetableMonitorTask(
          account: account,
          repository: repo,
          storage: storage,
          isValid: monitorActive,
          onNotify: (title, body, type) {
            if (monitorActive()) _notify(title, body, type);
          },
        );
        final result = await task.trigger();
        if (result.status == 'auth_required') {
          // 会话失效或需要验证码时暂停课表自动轮询，等待用户重新授权恢复，不反复试探。
          _log.warning('课表监控检测到会话失效，暂停自动轮询等待用户恢复');
        } else {
          take(result.nextIntervalMinutes);
          if ((result.status == 'changed' ||
                  result.status == 'unchanged' ||
                  result.status == 'needs_review') &&
              isContextValid()) {
            scheduleSynced = true;
          }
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
        final subscription = service.readSubscription();
        var bgState = service.store.readBackgroundState();
        final nowUtc = DateTime.now().toUtc();

        if (subscription.newLectureEnabled) {
          final res = await ActivityBackgroundMonitor.pollNewLectures(
            service: service,
            state: bgState,
            subscription: subscription,
            now: nowUtc,
          );
          if (!isContextValid()) return null;
          bgState = res.state;
          for (final n in res.notifications) {
            _notify(n.title, n.body, n.kind);
          }
        }

        if (bgState.waitlistItems.isNotEmpty) {
          final res = await ActivityBackgroundMonitor.pollWaitlist(
            service: service,
            state: bgState,
            now: nowUtc,
          );
          if (!isContextValid()) return null;
          bgState = res.state;
          for (final n in res.notifications) {
            _notify(n.title, n.body, n.kind);
          }
        }

        bgState = service.store.updateBackgroundState((latest) {
          final mergedWaitlist = Map<String, WaitlistEntry>.from(latest.waitlistItems);
          for (final entry in bgState.waitlistItems.entries) {
            final current = mergedWaitlist[entry.key];
            if (current != null &&
                current.entryId == entry.value.entryId &&
                current.addedAt == entry.value.addedAt) {
              mergedWaitlist[entry.key] = entry.value;
            }
          }
          return latest.copyWith(
            baselineEstablished: bgState.baselineEstablished,
            knownAids: {...latest.knownAids, ...bgState.knownAids},
            notifiedNewAids: {...latest.notifiedNewAids, ...bgState.notifiedNewAids},
            nextNewLectureAt: bgState.nextNewLectureAt,
            dailyCountDate: bgState.dailyCountDate,
            dailyNewLectureCount: bgState.dailyNewLectureCount,
            waitlistItems: mergedWaitlist,
            nextWaitlistAt: bgState.nextWaitlistAt,
          );
        });

        final candidates = <DateTime>[
          if (subscription.newLectureEnabled &&
              bgState.nextNewLectureAt != null)
            bgState.nextNewLectureAt!,
          if (bgState.waitlistItems.isNotEmpty &&
              bgState.nextWaitlistAt != null)
            bgState.nextWaitlistAt!,
        ];
        if (candidates.isNotEmpty) {
          candidates.sort();
          final diffMins = candidates.first.difference(nowUtc).inMinutes;
          take(diffMins < 5 ? 5 : diffMins);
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

    if (scheduleSynced && isContextValid()) {
      try {
        await ScheduleCoordinator.instance.syncAll(syncSucceeded: true);
      } catch (e) {
        _log.warning('后台同步日程快照与提醒失败：${e.runtimeType}');
      }
    }

    if (isContextValid()) {
      final examDelay = await runExamScheduleTask(
        account: account,
        password: password,
        nowWall: nowWall,
      );
      if (examDelay != null) {
        take(examDelay.inMinutes < 1 ? 1 : examDelay.inMinutes);
      }
    }

    if (nextMinutes == null) return null;
    final settingsNow = SettingsStorage.loadSettings();
    if ((settingsNow['username'] ?? '').toString().trim() != account)
      return null;
    if ((settingsNow['work_mode'] ?? 'full') == 'view') return null;
    if (!FeatureGatesStorage.gateEnabled('Flag-1104') &&
        !FeatureGatesStorage.gateEnabled('Flag-1107') &&
        !FeatureGatesStorage.gateEnabled(
          FeatureGateService.flag1119ExamScheduleDetect,
        )) {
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
