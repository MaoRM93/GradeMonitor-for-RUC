import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/service/activities/activity_demo_data.dart';
import '../backend/service/activities/activity_models.dart';
import '../backend/service/activities/activity_background_monitor.dart';
import '../backend/service/activities/activity_filter.dart';
import '../backend/service/activities/activity_monitor.dart';
import '../backend/service/activities/activity_service.dart';
import '../backend/service/activities/activity_store.dart';
import '../backend/service/activities/activity_transport.dart';
import '../backend/service/timetable/timetable_schedule.dart';
import '../backend/service/timetable/timetable_time.dart';
import '../backend/storage/app_prefs_storage.dart';
import '../backend/storage/cache_storage.dart';
import '../backend/service/schedule/schedule_coordinator.dart';
import '../backend/storage/settings_storage.dart';
import '../core/service/feature_gate_service.dart';
import 'settings_provider.dart';
import 'timetable_provider.dart';

const String flag1107ActivitiesMonitor = 'Flag-1107';
const String flag1108ActivityPoints = 'Flag-1108';
const String flag1105Activities = 'Flag-1105';
const String flag1109QrRecognition = 'Flag-1109';
const String flag1111ScheduleConflict = 'Flag-1111';

/// 全局生产活动服务：接入学务中心官方 HTTPS 传输层（含 CAS 静默会话换取）、
/// 按当前登录账号隔离本地缓存，并实时联动课表与自定义日程做冲突检测。
/// 构造阶段不主动发起网络请求；仅在显式 refresh/fetch 时访问官方域名。
final activityServiceProvider = Provider<ActivityService>((ref) {
  final settingsAccount = ref.watch(settingsProvider.select((s) => s.username.trim()));
  final account = settingsAccount.isNotEmpty
      ? settingsAccount
      : (SettingsStorage.publicSettings()['username'] ?? '').toString().trim();

  bool? checkConflict(SchoolActivity activity) {
    if (!FeatureGateService.instance.isEnabled(flag1111ScheduleConflict)) {
      return null;
    }
    final startUtc = activity.startTime;
    if (startUtc == null) return null;
    final endUtc = activity.endTime ?? startUtc.add(const Duration(hours: 2));
    if (!endUtc.isAfter(startUtc)) return null;
    final wallStart = beijingWallClock(startUtc);
    final wallEnd = beijingWallClock(endUtc);
    final commute = AppPrefsStorage.readInt(
      AppPrefsStorage.timetableCommuteMinutes,
      fallback: 0,
    );
    final tt = ref.read(timetableControllerProvider);
    final result = conflicts(
      tt.snapshot,
      wallStart,
      wallEnd,
      commuteMinutes: commute,
    );
    if (!result.scheduleKnown) return null;
    if (result.hasConflict == true) return true;

    // 同时检查已添加的自定义日程是否冲突（左闭右开 + 通勤缓冲）。
    final pad = Duration(minutes: commute < 0 ? 0 : commute);
    final startMin = wallStart.subtract(pad);
    final endMax = wallEnd.add(pad);
    for (final custom in tt.customItems) {
      for (final occ in custom.occurrences(weekStartDate: tt.snapshot?.weekStartDate)) {
        if (occ.end.isAfter(startMin) && occ.start.isBefore(endMax)) {
          return true;
        }
      }
    }
    return false;
  }

  final service = ActivityService(
    transport: XwzxLiveTransport(account: account),
    account: account,
    conflictChecker: checkConflict,
  );
  ref.onDispose(service.close);
  return service;
});

class ActivityState {
  final List<SchoolActivity> activities;
  final List<MyActivityItem> myItems;
  final ActivityScoreSummary scores;
  final ActivitySubscription subscription;
  final ActivityFilter filter;
  final String? selectedAid;
  final ActivityMonitorState? monitorState;
  final double? personalGoal;
  final List<ActivityMonitorEvent> events;
  final bool loading;
  final bool refreshing;
  final String? error;
  final String? warning;
  final DateTime? lastRefreshAt;
  final bool offline;
  final int totalCount;
  final bool partial;

  const ActivityState({
    this.activities = const <SchoolActivity>[],
    this.myItems = const <MyActivityItem>[],
    this.scores = const ActivityScoreSummary(),
    this.subscription = const ActivitySubscription(),
    this.filter = ActivityFilter.empty,
    this.selectedAid,
    this.monitorState,
    this.personalGoal,
    this.events = const <ActivityMonitorEvent>[],
    this.loading = false,
    this.refreshing = false,
    this.error,
    this.warning,
    this.lastRefreshAt,
    this.offline = true,
    this.totalCount = 0,
    this.partial = false,
  });

  SchoolActivity? get selectedActivity {
    final aid = selectedAid;
    if (aid == null) return null;
    for (final a in activities) {
      if (a.aid == aid) return a;
    }
    return null;
  }

  bool get hasData => activities.isNotEmpty || myItems.isNotEmpty || scores.loaded;

  ActivityState copyWith({
    List<SchoolActivity>? activities,
    List<MyActivityItem>? myItems,
    ActivityScoreSummary? scores,
    ActivitySubscription? subscription,
    ActivityFilter? filter,
    String? selectedAid,
    bool clearSelected = false,
    ActivityMonitorState? monitorState,
    double? personalGoal,
    bool clearGoal = false,
    List<ActivityMonitorEvent>? events,
    bool? loading,
    bool? refreshing,
    String? error,
    bool clearError = false,
    String? warning,
    bool clearWarning = false,
    DateTime? lastRefreshAt,
    bool? offline,
    int? totalCount,
    bool? partial,
  }) {
    return ActivityState(
      activities: activities ?? this.activities,
      myItems: myItems ?? this.myItems,
      scores: scores ?? this.scores,
      subscription: subscription ?? this.subscription,
      filter: filter ?? this.filter,
      selectedAid: clearSelected ? null : (selectedAid ?? this.selectedAid),
      monitorState: monitorState ?? this.monitorState,
      personalGoal: clearGoal ? null : (personalGoal ?? this.personalGoal),
      events: events ?? this.events,
      loading: loading ?? this.loading,
      refreshing: refreshing ?? this.refreshing,
      error: clearError ? null : (error ?? this.error),
      warning: clearWarning ? null : (warning ?? this.warning),
      lastRefreshAt: lastRefreshAt ?? this.lastRefreshAt,
      offline: offline ?? this.offline,
      totalCount: totalCount ?? this.totalCount,
      partial: partial ?? this.partial,
    );
  }
}

/// 活动控制器：读取本地缓存 / 订阅；所有网络访问经 ActivityService，绝不自动刷新。
class ActivityController extends StateNotifier<ActivityState> {
  ActivityController({required this.service, bool Function(String flag)? gateEnabled})
      : _gateEnabled = gateEnabled ?? ((_) => true),
        super(const ActivityState()) {
    _listenable = _ControllerListenable(this);
    _loadLocal();
  }

  /// 当前使用的服务；离线无缓存时页面可通过 [adoptDemoData] 切换到只读演示服务（仅内存）。
  ActivityService service;
  final bool Function(String flag) _gateEnabled;
  late final _ControllerListenable _listenable;
  bool _disposed = false;

  /// 公开只读状态，供 UI 构建层访问。
  ActivityState get current => super.state;

  /// 供 AnimatedBuilder 等 Listenable 场景使用。
  Listenable get listenable => _listenable;

  bool get monitorEnabled => _gateEnabled(flag1107ActivitiesMonitor);
  bool get pointsEnabled => _gateEnabled(flag1108ActivityPoints);

  void _loadLocal() {
    try {
      final cache = service.readCache();
      final sub = service.readSubscription();
      final mstate = service.readMonitorState();
      final goal = service.readPersonalGoal();
      state = state.copyWith(
        activities: cache.activities,
        myItems: cache.myActivities,
        scores: ActivityScoreSummary(entries: cache.scoreEntries, totalAwarded: cache.totalScore, loaded: !cache.isEmpty),
        subscription: sub,
        filter: sub.filter,
        monitorState: mstate,
        personalGoal: goal,
        offline: service.isOffline,
      );
    } catch (_) {}
  }

  /// 已离线且无任何本地数据时由页面调用：把状态切换到只读演示数据（仅内存，不发请求不写盘）。
  /// 只允许在 [service] 为离线服务且当前状态为空时生效。
  void adoptDemoData(ActivityService demo) {
    if (!service.isOffline || state.hasData) return;
    service = demo;
    state = state.copyWith(
      activities: demo.useDemoData ? ActivityDemoData.activities() : const <SchoolActivity>[],
      myItems: demo.useDemoData ? ActivityDemoData.myActivities() : const <MyActivityItem>[],
      scores: demo.useDemoData
          ? ActivityScoreSummary(entries: ActivityDemoData.scores(), loaded: true)
          : const ActivityScoreSummary(),
      offline: demo.isOffline,
      loading: false,
    );
  }

  int _nextPage = 2;
  bool _moreAvailable = false;
  bool get canLoadMore => _moreAvailable && !service.isOffline;

  Future<void> loadMore({bool preloadListPosters = false}) async {
    if (state.refreshing || !canLoadMore) return;
    state = state.copyWith(refreshing: true, clearWarning: true);
    try {
      service.resetBudget();
      final page = await service.fetchActivityList(page: _nextPage);
      if (_disposed) return;
      final known = state.activities.map((a) => a.aid).toSet();
      final additions = page.items.where((a) => known.add(a.aid)).toList();
      if (preloadListPosters) unawaited(service.preloadPosters(additions));
      final merged = _applyLocalFlags([...state.activities, ...additions]);
      _moreAvailable = additions.isNotEmpty && page.items.length >= 12 &&
          merged.length < page.count;
      _nextPage++;
      _persist(activities: merged);
      state = state.copyWith(activities: merged, totalCount: page.count, refreshing: false);
    } catch (_) {
      if (!_disposed) {
        state = state.copyWith(refreshing: false, warning: '加载更多失败');
      }
    }
  }

  Future<void> refresh({bool preloadListPosters = false}) async {
    if (state.refreshing) return;
    state = state.copyWith(refreshing: true, clearError: true, clearWarning: true);
    try {
      final result = await service.refreshAll(preloadListPosters: preloadListPosters);
      if (_disposed) return;
      _nextPage = 2;
      _moreAvailable = result.activities.length >= 12 &&
          result.activities.length < result.totalCount;
      final merged = _applyLocalFlags(result.activities);
      _pruneExpiredWaitlist(merged, result.myActivities, isPartial: result.partial);
      final nextSub = _syncJoined(state.subscription, result.myActivities, merged);
      _persist(activities: merged, myItems: result.myActivities, scores: result.scores, sub: nextSub);
      state = state.copyWith(
        refreshing: false,
        activities: merged,
        myItems: result.myActivities,
        scores: result.scores,
        subscription: nextSub,
        lastRefreshAt: result.at,
        totalCount: result.totalCount,
        partial: result.partial,
        warning: result.warning,
        offline: service.isOffline,
      );
    } catch (e) {
      if (_disposed) return;
      state = state.copyWith(refreshing: false, error: e.toString().replaceFirst('ActivityServiceException(', '').replaceAll(')', ''));
    }
  }

  List<SchoolActivity> _applyLocalFlags(List<SchoolActivity> list) {
    final rem = state.subscription.reminderAids;
    return list.map((a) {
      final reminders = <ActivityReminderKind>{...a.reminders};
      if (rem.contains(a.aid)) reminders.add(ActivityReminderKind.remainderReminder);
      return a.copyWith(
        reminders: reminders,
      );
    }).toList(growable: false);
  }

  ActivitySubscription _syncJoined(ActivitySubscription sub, List<MyActivityItem> mine, List<SchoolActivity> acts) {
    final joined = <String>{...sub.joinedAids};
    for (final m in mine) {
      if (!m.signedIn) joined.add(m.aid);
    }
    for (final a in acts) {
      if (a.registered) joined.add(a.aid);
    }
    return ActivitySubscription(reminderAids: sub.reminderAids, joinedAids: joined, filter: sub.filter);
  }

  void _persist({List<SchoolActivity>? activities, List<MyActivityItem>? myItems, ActivityScoreSummary? scores, ActivitySubscription? sub}) {
    try {
      if (activities != null) {
        service.writeCache(ActivityCachedData(
          activities: activities,
          myActivities: myItems ?? state.myItems,
          scoreEntries: (scores ?? state.scores).entries,
          totalScore: (scores ?? state.scores).totalAwarded,
          savedAt: service.clock(),
        ));
      }
      if (sub != null) service.writeSubscription(sub);
      final account = CacheStorage.activeAccount;
      if (activities != null && account != null && !service.store.inMemory &&
          service.store.accountKey == activityAccountKey(account) &&
          service.store.baseDir == CacheStorage.getDataDir()) {
        ScheduleCoordinator.instance.onEnrollmentChanged(account);
      }
    } catch (_) {}
  }

  void select(String? aid) {
    if (_disposed) return;
    state = aid == null ? state.copyWith(clearSelected: true) : state.copyWith(selectedAid: aid);
  }

  Future<void> selectAndLoad(String aid) async {
    select(aid);
    if (service.isOffline) return;
    try {
      final current = state.selectedActivity;
      final updated = await service.refreshOne(aid, fallback: current);
      if (updated != null && !_disposed) _upsert(updated);
    } catch (_) {}
  }

  void _upsert(SchoolActivity a) {
    final list = [...state.activities];
    final i = list.indexWhere((e) => e.aid == a.aid);
    if (i >= 0) {
      list[i] = a;
    } else {
      list.insert(0, a);
    }
    _persist(activities: list);
    state = state.copyWith(activities: list);
  }

  void setFilter(ActivityFilter filter) {
    state = state.copyWith(filter: filter);
  }

  void saveSubscription() {
    final sub = _withFilter(state.subscription, state.filter);
    _persist(sub: sub);
    state = state.copyWith(subscription: sub);
  }

  ActivitySubscription _withFilter(ActivitySubscription sub, ActivityFilter filter) => ActivitySubscription(
        reminderAids: sub.reminderAids,
        joinedAids: sub.joinedAids,
        filter: filter,
        newLectureEnabled: sub.newLectureEnabled,
      );

  void setNewLectureSubscription({required bool enabled, ActivityFilter? filter}) {
    final sub = ActivitySubscription(
      reminderAids: state.subscription.reminderAids,
      joinedAids: state.subscription.joinedAids,
      filter: filter ?? state.subscription.filter,
      newLectureEnabled: enabled,
    );
    _persist(sub: sub);
    state = state.copyWith(subscription: sub);
  }

  static int _waitlistSeq = 0;

  Map<String, WaitlistEntry> get waitlistItems =>
      service.store.readBackgroundState().waitlistItems;

  /// 自动清理已开始或已确认报名的活动候补，释放候补名额。
  /// 分页列表未包含某候补活动时不得直接删除，避免误删后续页或网络异常时的候补。
  void _pruneExpiredWaitlist(
    List<SchoolActivity> activities,
    List<MyActivityItem> myItems, {
    required bool isPartial,
  }) {
    final bg = service.store.readBackgroundState();
    if (bg.waitlistItems.isEmpty) return;
    final now = service.clock();
    final byAid = <String, SchoolActivity>{
      for (final a in activities) a.aid: a,
    };
    final confirmedMyAids = <String>{
      for (final m in myItems)
        if (isConfirmedMyActivityStatus(m.statusName)) m.aid,
    };
    final toRemove = <String, WaitlistEntry>{};

    for (final entry in bg.waitlistItems.entries) {
      final aid = entry.key;
      final activity = byAid[aid];
      if (!isPartial && confirmedMyAids.contains(aid)) {
        toRemove[aid] = entry.value;
      } else if (activity != null) {
        final start = activity.startTime;
        if (start != null && !start.isAfter(now)) {
          toRemove[aid] = entry.value;
        }
      }
    }

    if (toRemove.isNotEmpty) {
      service.store.updateBackgroundState((latestBg) {
        final next = Map<String, WaitlistEntry>.from(latestBg.waitlistItems);
        var removedAny = false;
        for (final entry in toRemove.entries) {
          final current = next[entry.key];
          if (current != null &&
              current.entryId == entry.value.entryId &&
              current.addedAt == entry.value.addedAt) {
            next.remove(entry.key);
            removedAny = true;
          }
        }
        return removedAny ? latestBg.copyWith(waitlistItems: next) : latestBg;
      });
    }
  }

  void pruneWaitlistForTest({
    required List<SchoolActivity> activities,
    required List<MyActivityItem> myItems,
    required bool isPartial,
  }) =>
      _pruneExpiredWaitlist(activities, myItems, isPartial: isPartial);

  bool isWaitlistOn(String aid) => waitlistItems.containsKey(aid);

  bool addWaitlist(SchoolActivity activity) {
    var added = false;
    service.store.updateBackgroundState((bg) {
      if (bg.waitlistItems.containsKey(activity.aid)) {
        added = true;
        return bg;
      }
      if (bg.waitlistItems.length >= ActivityBackgroundState.maxWaitlistCount) {
        return bg;
      }
      final addedAt = service.clock().toUtc();
      final next = Map<String, WaitlistEntry>.from(bg.waitlistItems);
      next[activity.aid] = WaitlistEntry(
        aid: activity.aid,
        name: activity.name,
        lastState: RegistrationState.full,
        addedAt: addedAt,
        entryId: '${addedAt.microsecondsSinceEpoch}_${++_waitlistSeq}',
      );
      added = true;
      return bg.copyWith(waitlistItems: next);
    });
    if (added) {
      setReminder(activity.aid, enabled: true);
    }
    return added;
  }

  void removeWaitlist(String aid) {
    service.store.updateBackgroundState((bg) {
      if (!bg.waitlistItems.containsKey(aid)) return bg;
      final next = Map<String, WaitlistEntry>.from(bg.waitlistItems)..remove(aid);
      return bg.copyWith(waitlistItems: next);
    });
    if (isReminderOn(aid)) {
      setReminder(aid, enabled: false);
    }
  }

  void setReminder(String aid, {required bool enabled}) {
    final rem = {...state.subscription.reminderAids};
    if (enabled) {
      rem.add(aid);
    } else {
      rem.remove(aid);
    }
    final sub = ActivitySubscription(
      reminderAids: rem,
      joinedAids: state.subscription.joinedAids,
      filter: state.subscription.filter,
      newLectureEnabled: state.subscription.newLectureEnabled,
    );
    _persist(sub: sub);
    final list = state.activities.map((a) {
      if (a.aid != aid) return a;
      final kinds = <ActivityReminderKind>{...a.reminders};
      if (enabled) {
        kinds.add(ActivityReminderKind.remainderReminder);
      } else {
        kinds.remove(ActivityReminderKind.remainderReminder);
      }
      return a.copyWith(reminders: kinds);
    }).toList(growable: false);
    _persist(activities: list);
    state = state.copyWith(subscription: sub, activities: list);
  }

  bool isReminderOn(String aid) => state.subscription.reminderAids.contains(aid);

  Future<ActivityWriteResult> register(SchoolActivity activity) =>
      _changeRegistration(activity, cancel: false);

  Future<ActivityWriteResult> cancel(SchoolActivity activity) =>
      _changeRegistration(activity, cancel: true);

  Future<ActivityWriteResult> _changeRegistration(SchoolActivity activity, {required bool cancel}) async {
    final result = await (cancel ? service.cancel(activity) : service.register(activity));
    if (_disposed || result.info == null || result.info!.state == RegistrationState.unknown) return result;
    final current = state.activities.where((item) => item.aid == activity.aid).firstOrNull ?? activity;
    final updated = service.applyRegistration(current, result.info!);
    _upsert(updated);
    if (result.isSubmitted) {
      final existing = state.myItems.where((item) => item.aid == activity.aid).firstOrNull;
      final mine = state.myItems.where((item) => item.aid != activity.aid).toList();
      final joined = {...state.subscription.joinedAids};
      final reminders = {...state.subscription.reminderAids};
      if (cancel) {
        joined.remove(activity.aid);
      } else {
        joined.add(activity.aid);
        reminders.remove(activity.aid);
        service.store.updateBackgroundState((bg) {
          if (!bg.waitlistItems.containsKey(activity.aid)) return bg;
          final nextWaitlist = Map<String, WaitlistEntry>.from(bg.waitlistItems)
            ..remove(activity.aid);
          return bg.copyWith(waitlistItems: nextWaitlist);
        });
        mine.add(existing ?? MyActivityItem(
          aid: updated.aid, name: updated.name, category: updated.category,
          posterUrl: updated.posterUrl, startTime: updated.startTime, endTime: updated.endTime,
          location: updated.location, statusName: '已报名', partakeScore: updated.partakeScore,
        ));
      }
      final sub = ActivitySubscription(
        reminderAids: reminders,
        joinedAids: joined,
        filter: state.subscription.filter,
        newLectureEnabled: state.subscription.newLectureEnabled,
      );
      _persist(activities: state.activities, myItems: mine, sub: sub);
      state = state.copyWith(myItems: mine, subscription: sub);
    }
    return result;
  }

  Future<List<ActivityMonitorEvent>> runMonitor({DateTime? now}) async {
    if (!monitorEnabled) return const <ActivityMonitorEvent>[];
    final events = await service.runMonitorOnce(now: now);
    if (!_disposed) {
      state = state.copyWith(events: events, monitorState: service.readMonitorState());
    }
    return events;
  }

  void setPersonalGoal(double? goal) {
    service.writePersonalGoal(goal);
    state = goal == null ? state.copyWith(clearGoal: true) : state.copyWith(personalGoal: goal);
  }

  bool? conflictFor(SchoolActivity a) => service.conflictFor(a);
  List<SchoolActivity> get filterOptions => state.activities;

  /// 按当前过滤器（关键词/类别/校区/主办方/最低积分/可报名/有积分/无冲突/开放状态/含已结束）过滤并排序。
  /// 无冲突筛选仅保留明确无冲突（conflictFor == false）的活动；日程未知不视为无冲突。
  List<SchoolActivity> get filteredActivities {
    final f = state.filter;
    final keyword = f.keyword.trim().toLowerCase();
    final iter = state.activities.where((a) {
      if (keyword.isNotEmpty) {
        final hay = '${a.name}\n${a.sponsors}\n${a.category}\n${a.location}\n${a.abstractText}'.toLowerCase();
        if (!hay.contains(keyword)) return false;
      }
      if (f.category != null && f.category!.isNotEmpty && a.category != f.category) return false;
      if (f.campus != null && f.campus!.isNotEmpty && a.campus != f.campus) return false;
      if (f.sponsor != null && f.sponsor!.isNotEmpty && !a.sponsors.contains(f.sponsor!)) return false;
      if (f.minScore != null) {
        final s = a.partakeScore ?? 0;
        if (s < f.minScore!) return false;
      }
      final st = a.effectiveRegistrationState;
      if (f.availableOnly && st != RegistrationState.available) return false;
      if (f.withScore && !a.hasScore) return false;
      if (f.registrationState != null && st != f.registrationState) return false;
      if (f.hasRemainder == true && !(a.hasReliableRemainder && (a.remainder ?? 0) > 0)) return false;
      if (f.hasRemainder == false && a.hasReliableRemainder && (a.remainder ?? 0) > 0) return false;
      if (!activityMatchesTimeScope(a, f.timeScope, service.clock())) return false;
      if (f.conflictFree) {
        final c = service.conflictFor(a);
        if (c != false) return false;
      }
      return true;
    }).toList();

    int cmpDate(DateTime? a, DateTime? b) {
      if (a == null && b == null) return 0;
      if (a == null) return 1;
      if (b == null) return -1;
      return a.compareTo(b);
    }

    switch (f.sort) {
      case ActivitySortOrder.defaultOrder:
        break;
      case ActivitySortOrder.startAsc:
        iter.sort((a, b) => cmpDate(a.startTime, b.startTime));
      case ActivitySortOrder.startDesc:
        iter.sort((a, b) => cmpDate(b.startTime, a.startTime));
      case ActivitySortOrder.deadlineAsc:
        iter.sort((a, b) => cmpDate(a.registrationEnd, b.registrationEnd));
      case ActivitySortOrder.remainderDesc:
        iter.sort((a, b) => (b.hasReliableRemainder ? (b.remainder ?? 0) : -1).compareTo(a.hasReliableRemainder ? (a.remainder ?? 0) : -1));
      case ActivitySortOrder.scoreDesc:
        iter.sort((a, b) => (b.partakeScore ?? -1).compareTo(a.partakeScore ?? -1));
    }
    if (f.sort != ActivitySortOrder.defaultOrder) return iter;
    int group(SchoolActivity activity) {
      if (activity.isEnded) return 2;
      return activity.effectiveRegistrationState == RegistrationState.available ? 0 : 1;
    }
    return [for (final priority in [0, 1, 2]) ...iter.where((a) => group(a) == priority)];
  }
  @override
  void dispose() {
    _disposed = true;
    _listenable.dispose();
    super.dispose();
  }
}

class _ControllerListenable extends ChangeNotifier {
  _ControllerListenable(this._controller) {
    _remove = _controller.addListener((_) => notifyListeners());
  }

  final ActivityController _controller;
  late final void Function() _remove;

  @override
  void dispose() {
    _remove();
    super.dispose();
  }
}

final activityControllerProvider = StateNotifierProvider<ActivityController, ActivityState>((ref) {
  final service = ref.watch(activityServiceProvider);
  return ActivityController(
    service: service,
    gateEnabled: (flag) => FeatureGateService.instance.isEnabled(flag),
  );
});

final activitiesProvider = activityControllerProvider;

/// 严格白名单：仅当官方“我的参与”状态明确为已确认报名/参与时返回 true。
/// 空字符串、待审核、报名失败、未报名、已取消或未知新状态一律返回 false，避免误删候补。
bool isConfirmedMyActivityStatus(String statusName) {
  const confirmed = <String>{
    '已报名',
    '已参加',
    '已签到',
    '报名成功',
    '已通过',
    '审核通过',
    '已发放',
    '待参加',
  };
  return confirmed.contains(statusName.trim());
}
