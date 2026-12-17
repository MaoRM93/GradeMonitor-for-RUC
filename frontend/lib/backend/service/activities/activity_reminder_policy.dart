/// 提醒偏好与降噪封装（纯逻辑，不访问网络）。
import 'activity_filter.dart';
import 'activity_models.dart';
import 'activity_monitor.dart';

/// 提醒偏好：仅对已报名/已开启提醒的活动发通知，可设北京时间静默时段。
class ActivityReminderPolicy {
  const ActivityReminderPolicy({this.onlySubscribed = true, this.quietHours = const []});

  final bool onlySubscribed;
  /// 静默时段（北京时间小时，[start, end)，支持跨午夜），例如 (23, 7)。
  final List<(int start, int end)> quietHours;

  bool isQuiet(DateTime utc) {
    if (quietHours.isEmpty) return false;
    final hour = utc.toUtc().add(const Duration(hours: 8)).hour;
    for (final w in quietHours) {
      if (w.$1 <= w.$2) {
        if (hour >= w.$1 && hour < w.$2) return true;
      } else {
        if (hour >= w.$1 || hour < w.$2) return true;
      }
    }
    return false;
  }

  Set<String> watchedIds(ActivitySubscription sub, List<SchoolActivity> current) {
    final ids = <String>{...sub.reminderAids, ...sub.joinedAids};
    for (final a in current) {
      if (a.isRegistered || a.reminders.isNotEmpty) ids.add(a.aid);
    }
    return ids;
  }
}

/// 监控运行器：组合过滤策略与静默时段。仍只做纯评估，不访问网络或系统通知；
/// 需要持久化时由调用方保存返回的 next。
class ActivityReminderRunner {
  ActivityReminderRunner({ActivityMonitor? monitor, this.policy = const ActivityReminderPolicy()}) : monitor = monitor ?? ActivityMonitor();

  final ActivityMonitor monitor;
  final ActivityReminderPolicy policy;

  ({List<ActivityMonitorEvent> events, ActivityMonitorState next}) run({
    required ActivityMonitorState? previous,
    required List<SchoolActivity> current,
    required ActivitySubscription subscription,
    required DateTime now,
    required DateTime Function() clock,
    List<ActivityScoreEntry>? scores,
  }) {
    final watched = policy.watchedIds(subscription, current);
    final quiet = policy.isQuiet(now);
    final scoped = ActivityMonitor(
      filter: monitor.filter,
      deadlineWindow: monitor.deadlineWindow,
      onNotify: (title, body, aid) {
        if (quiet) return;
        if (policy.onlySubscribed && !watched.contains(aid)) return;
        monitor.onNotify?.call(title, body, aid);
      },
    );
    final result = scoped.evaluateDetailed(previous: previous, current: current, now: now, clock: clock, scores: scores);
    final events = quiet
        ? const <ActivityMonitorEvent>[]
        : result.events.where((e) => !policy.onlySubscribed || watched.contains(e.aid)).toList(growable: false);
    return (events: events, next: result.next);
  }
}
