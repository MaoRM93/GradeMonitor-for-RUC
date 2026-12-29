import 'dart:math';

import 'activity_filter.dart';
import 'activity_models.dart';
import 'activity_service.dart';

/// 候补余位监控条目（每账号最多 2 个）。
class WaitlistEntry {
  final String aid;
  final String name;
  final RegistrationState lastState;
  final DateTime addedAt;
  final String entryId;

  const WaitlistEntry({
    required this.aid,
    required this.name,
    this.lastState = RegistrationState.full,
    required this.addedAt,
    this.entryId = '',
  });

  WaitlistEntry copyWith({
    String? name,
    RegistrationState? lastState,
    String? entryId,
  }) {
    return WaitlistEntry(
      aid: aid,
      name: name ?? this.name,
      lastState: lastState ?? this.lastState,
      addedAt: addedAt,
      entryId: entryId ?? this.entryId,
    );
  }

  Map<String, dynamic> toJson() => {
        'aid': aid,
        'name': name,
        'lastState': lastState.name,
        'addedAt': addedAt.toUtc().toIso8601String(),
        if (entryId.isNotEmpty) 'entryId': entryId,
      };

  static WaitlistEntry? fromJson(Map<String, dynamic> json) {
    final aid = json['aid']?.toString() ?? '';
    if (aid.isEmpty) return null;
    final stateName = json['lastState']?.toString() ?? 'full';
    RegistrationState state = RegistrationState.full;
    for (final s in RegistrationState.values) {
      if (s.name == stateName) {
        state = s;
        break;
      }
    }
    final addedAt = DateTime.tryParse(json['addedAt']?.toString() ?? '')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return WaitlistEntry(
      aid: aid,
      name: json['name']?.toString() ?? '',
      lastState: state,
      addedAt: addedAt,
      entryId: json['entryId']?.toString() ?? '',
    );
  }
}

/// 后台差量轮询与候补监控持久化状态（按账号隔离）。
class ActivityBackgroundState {
  static const int maxWaitlistCount = 2;
  static const int maxDailyNewLectureRounds = 15;

  final bool baselineEstablished;
  final Set<String> knownAids;
  final Set<String> notifiedNewAids;
  final DateTime? nextNewLectureAt;
  final String dailyCountDate;
  final int dailyNewLectureCount;
  final Map<String, WaitlistEntry> waitlistItems;
  final DateTime? nextWaitlistAt;

  const ActivityBackgroundState({
    this.baselineEstablished = false,
    this.knownAids = const <String>{},
    this.notifiedNewAids = const <String>{},
    this.nextNewLectureAt,
    this.dailyCountDate = '',
    this.dailyNewLectureCount = 0,
    this.waitlistItems = const <String, WaitlistEntry>{},
    this.nextWaitlistAt,
  });

  ActivityBackgroundState copyWith({
    bool? baselineEstablished,
    Set<String>? knownAids,
    Set<String>? notifiedNewAids,
    DateTime? nextNewLectureAt,
    bool clearNextNewLectureAt = false,
    String? dailyCountDate,
    int? dailyNewLectureCount,
    Map<String, WaitlistEntry>? waitlistItems,
    DateTime? nextWaitlistAt,
    bool clearNextWaitlistAt = false,
  }) {
    return ActivityBackgroundState(
      baselineEstablished: baselineEstablished ?? this.baselineEstablished,
      knownAids: knownAids ?? this.knownAids,
      notifiedNewAids: notifiedNewAids ?? this.notifiedNewAids,
      nextNewLectureAt:
          clearNextNewLectureAt ? null : (nextNewLectureAt ?? this.nextNewLectureAt),
      dailyCountDate: dailyCountDate ?? this.dailyCountDate,
      dailyNewLectureCount: dailyNewLectureCount ?? this.dailyNewLectureCount,
      waitlistItems: waitlistItems ?? this.waitlistItems,
      nextWaitlistAt:
          clearNextWaitlistAt ? null : (nextWaitlistAt ?? this.nextWaitlistAt),
    );
  }

  Map<String, dynamic> toJson() => {
        'baselineEstablished': baselineEstablished,
        'knownAids': knownAids.toList(),
        'notifiedNewAids': notifiedNewAids.toList(),
        'nextNewLectureAt': nextNewLectureAt?.toUtc().toIso8601String(),
        'dailyCountDate': dailyCountDate,
        'dailyNewLectureCount': dailyNewLectureCount,
        'waitlistItems': {
          for (final e in waitlistItems.entries) e.key: e.value.toJson(),
        },
        'nextWaitlistAt': nextWaitlistAt?.toUtc().toIso8601String(),
      };

  static ActivityBackgroundState fromJson(Map<String, dynamic> json) {
    Set<String> toSet(dynamic v) =>
        v is List ? v.map((e) => e.toString()).where((e) => e.isNotEmpty).toSet() : <String>{};
    final rawWaitlist = json['waitlistItems'];
    final waitlist = <String, WaitlistEntry>{};
    if (rawWaitlist is Map) {
      for (final entry in rawWaitlist.entries) {
        if (entry.value is Map) {
          final parsed = WaitlistEntry.fromJson(Map<String, dynamic>.from(entry.value as Map));
          if (parsed != null) {
            waitlist[parsed.aid] = parsed;
          }
        }
      }
    }
    return ActivityBackgroundState(
      baselineEstablished: json['baselineEstablished'] == true,
      knownAids: toSet(json['knownAids']),
      notifiedNewAids: toSet(json['notifiedNewAids']),
      nextNewLectureAt:
          DateTime.tryParse(json['nextNewLectureAt']?.toString() ?? '')?.toUtc(),
      dailyCountDate: json['dailyCountDate']?.toString() ?? '',
      dailyNewLectureCount: (json['dailyNewLectureCount'] as num?)?.toInt() ?? 0,
      waitlistItems: waitlist,
      nextWaitlistAt:
          DateTime.tryParse(json['nextWaitlistAt']?.toString() ?? '')?.toUtc(),
    );
  }
}

/// 后台通知事件。
class ActivityBgNotification {
  final String kind;
  final String aid;
  final String title;
  final String body;

  const ActivityBgNotification({
    required this.kind,
    required this.aid,
    required this.title,
    required this.body,
  });
}

/// 纯客户端差量轮询与候补余位监控调度器。
class ActivityBackgroundMonitor {
  static const int windowStartMinutes = 8 * 60 + 30; // 08:30
  static const int windowEndMinutes = 18 * 60 + 30; // 18:30
  static const int newLectureBaseMinutes = 45;
  static const int newLectureJitterMinutes = 5; // 40..50 min
  static const int waitlistIntervalMinutes = 30;

  static DateTime toBeijing(DateTime utcOrLocal) =>
      utcOrLocal.toUtc().add(const Duration(hours: 8));

  static DateTime beijingToUtc(DateTime bj) =>
      DateTime.utc(bj.year, bj.month, bj.day, bj.hour, bj.minute, bj.second)
          .subtract(const Duration(hours: 8));

  static String beijingDateKey(DateTime now) {
    final bj = toBeijing(now);
    final m = bj.month.toString().padLeft(2, '0');
    final d = bj.day.toString().padLeft(2, '0');
    return '${bj.year}-$m-$d';
  }

  /// 是否在北京时间 08:30—18:30 监控窗口内。
  static bool isWithinMonitorWindow(DateTime now) {
    final bj = toBeijing(now);
    final mins = bj.hour * 60 + bj.minute;
    return mins >= windowStartMinutes && mins <= windowEndMinutes;
  }

  /// 计算下一个 08:30 + [0..10] 分钟随机偏移的 UTC 时间。
  static DateTime nextWindowStart(DateTime now, {Random? random}) {
    final rng = random ?? Random();
    final bj = toBeijing(now);
    final mins = bj.hour * 60 + bj.minute;
    final offset = rng.nextInt(11); // 0..10 min
    var targetDay = DateTime.utc(bj.year, bj.month, bj.day);
    if (mins > windowEndMinutes) {
      targetDay = targetDay.add(const Duration(days: 1));
    }
    final bjStart = targetDay.add(Duration(minutes: windowStartMinutes + offset));
    return beijingToUtc(bjStart);
  }

  /// 计算下一次新讲座轮询时间（40～50 分钟），若超出 18:30 则顺延至次日 08:30+随机。
  static DateTime computeNextNewLectureAt(DateTime now, {Random? random}) {
    final rng = random ?? Random();
    if (!isWithinMonitorWindow(now)) {
      return nextWindowStart(now, random: rng);
    }
    final delta = newLectureBaseMinutes -
        newLectureJitterMinutes +
        rng.nextInt(newLectureJitterMinutes * 2 + 1); // 40..50
    final candidate = now.toUtc().add(Duration(minutes: delta));
    if (!isWithinMonitorWindow(candidate)) {
      return nextWindowStart(candidate, random: rng);
    }
    return candidate;
  }

  /// 计算下一次候补余位检查时间（30 分钟），若超出 18:30 则顺延至次日 08:30+随机。
  static DateTime computeNextWaitlistAt(DateTime now, {Random? random}) {
    final rng = random ?? Random();
    if (!isWithinMonitorWindow(now)) {
      return nextWindowStart(now, random: rng);
    }
    final candidate = now.toUtc().add(const Duration(minutes: waitlistIntervalMinutes));
    if (!isWithinMonitorWindow(candidate)) {
      return nextWindowStart(candidate, random: rng);
    }
    return candidate;
  }

  /// 执行一轮新讲座差量轮询（常规仅 1 次 `/v2/getlist`）。
  static Future<({ActivityBackgroundState state, List<ActivityBgNotification> notifications})>
      pollNewLectures({
    required ActivityService service,
    required ActivityBackgroundState state,
    required ActivitySubscription subscription,
    DateTime? now,
    Random? random,
    bool forceManual = false,
  }) async {
    final currentNow = (now ?? service.clock()).toUtc();
    if (!subscription.newLectureEnabled && !forceManual) {
      return (state: state, notifications: const <ActivityBgNotification>[]);
    }
    if (!forceManual && !isWithinMonitorWindow(currentNow)) {
      return (state: state, notifications: const <ActivityBgNotification>[]);
    }
    if (!forceManual &&
        state.nextNewLectureAt != null &&
        currentNow.isBefore(state.nextNewLectureAt!)) {
      return (state: state, notifications: const <ActivityBgNotification>[]);
    }

    final today = beijingDateKey(currentNow);
    final dailyCount = state.dailyCountDate == today ? state.dailyNewLectureCount : 0;
    if (!forceManual && dailyCount >= ActivityBackgroundState.maxDailyNewLectureRounds) {
      return (
        state: state.copyWith(
          dailyCountDate: today,
          dailyNewLectureCount: dailyCount,
          nextNewLectureAt: nextWindowStart(currentNow, random: random),
        ),
        notifications: const <ActivityBgNotification>[],
      );
    }

    final page1 = await service.fetchActivityList(page: 1);
    final nextAt = computeNextNewLectureAt(currentNow, random: random);
    final updatedCount = forceManual ? dailyCount : dailyCount + 1;

    if (!state.baselineEstablished) {
      final known = <String>{...state.knownAids, for (final a in page1.items) a.aid};
      return (
        state: state.copyWith(
          baselineEstablished: true,
          knownAids: known,
          dailyCountDate: today,
          dailyNewLectureCount: updatedCount,
          nextNewLectureAt: nextAt,
        ),
        notifications: const <ActivityBgNotification>[],
      );
    }

    final newItems = page1.items
        .where((a) => !state.knownAids.contains(a.aid))
        .toList(growable: false);

    if (newItems.isEmpty) {
      return (
        state: state.copyWith(
          dailyCountDate: today,
          dailyNewLectureCount: updatedCount,
          nextNewLectureAt: nextAt,
        ),
        notifications: const <ActivityBgNotification>[],
      );
    }

    final known = <String>{...state.knownAids, for (final a in newItems) a.aid};
    final notified = {...state.notifiedNewAids};
    final notifications = <ActivityBgNotification>[];

    for (final item in newItems) {
      if (notified.contains(item.aid)) continue;
      if (!subscription.filter.isEmpty && !_matchesFilter(item, subscription.filter)) {
        continue;
      }
      notified.add(item.aid);
      final timeStr = item.startTime?.toLocal().toString().substring(0, 16) ?? '待定';
      notifications.add(ActivityBgNotification(
        kind: 'activity_new',
        aid: item.aid,
        title: '发现新讲座：${item.name}',
        body: item.location.isNotEmpty
            ? '$timeStr · ${item.location}'
            : timeStr,
      ));
    }

    return (
      state: state.copyWith(
        knownAids: known,
        notifiedNewAids: notified,
        dailyCountDate: today,
        dailyNewLectureCount: updatedCount,
        nextNewLectureAt: nextAt,
      ),
      notifications: notifications,
    );
  }

  /// 执行一轮候补余位监控（每个候补讲座 1 次 `POST /Regist/Info`）。
  static Future<({ActivityBackgroundState state, List<ActivityBgNotification> notifications})>
      pollWaitlist({
    required ActivityService service,
    required ActivityBackgroundState state,
    DateTime? now,
    Random? random,
  }) async {
    final currentNow = (now ?? service.clock()).toUtc();
    if (state.waitlistItems.isEmpty) {
      return (state: state, notifications: const <ActivityBgNotification>[]);
    }
    if (!isWithinMonitorWindow(currentNow)) {
      return (state: state, notifications: const <ActivityBgNotification>[]);
    }
    if (state.nextWaitlistAt != null && currentNow.isBefore(state.nextWaitlistAt!)) {
      return (state: state, notifications: const <ActivityBgNotification>[]);
    }

    final nextWaitlist = Map<String, WaitlistEntry>.from(state.waitlistItems);
    final notifications = <ActivityBgNotification>[];

    for (final entry in state.waitlistItems.values) {
      try {
        final info = await service.fetchRegistrationInfo(entry.aid, fresh: true);
        final currentState = info.state;
        if (currentState == RegistrationState.registered ||
            currentState == RegistrationState.closed) {
          nextWaitlist.remove(entry.aid);
          continue;
        }
        if (currentState == RegistrationState.unknown) {
          // 未知状态保留原状态
          continue;
        }
        if (entry.lastState == RegistrationState.full &&
            currentState == RegistrationState.available) {
          notifications.add(ActivityBgNotification(
            kind: 'activity_waitlist',
            aid: entry.aid,
            title: '讲座有余位了',
            body: '《${entry.name}》现已开放报名，点击查看详情。',
          ));
          nextWaitlist[entry.aid] = entry.copyWith(lastState: RegistrationState.available);
        } else if (currentState == RegistrationState.full) {
          nextWaitlist[entry.aid] = entry.copyWith(lastState: RegistrationState.full);
        } else if (currentState == RegistrationState.available) {
          nextWaitlist[entry.aid] = entry.copyWith(lastState: RegistrationState.available);
        }
      } catch (_) {
        // 网络错误保留原状态，不移除
      }
    }

    return (
      state: state.copyWith(
        waitlistItems: nextWaitlist,
        nextWaitlistAt: computeNextWaitlistAt(currentNow, random: random),
      ),
      notifications: notifications,
    );
  }

  static bool _matchesFilter(SchoolActivity a, ActivityFilter f) {
    final keyword = f.keyword.trim().toLowerCase();
    if (keyword.isNotEmpty) {
      final hay =
          '${a.name}\n${a.sponsors}\n${a.category}\n${a.location}\n${a.abstractText}'
              .toLowerCase();
      if (!hay.contains(keyword)) return false;
    }
    if (f.category != null && f.category!.isNotEmpty && a.category != f.category) {
      return false;
    }
    if (f.campus != null && f.campus!.isNotEmpty && a.campus != f.campus) {
      return false;
    }
    if (f.sponsor != null && f.sponsor!.isNotEmpty && !a.sponsors.contains(f.sponsor!)) {
      return false;
    }
    if (f.minScore != null && (a.partakeScore ?? 0) < f.minScore!) return false;
    return true;
  }
}
