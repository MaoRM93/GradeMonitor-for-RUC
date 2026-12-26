/// 课表展示状态与 Provider（Riverpod）。页面不直接拼学校请求。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/auth/login_manager.dart';
import '../backend/service/schedule/schedule_coordinator.dart';
import '../backend/service/timetable/timetable.dart';
import '../backend/storage/app_prefs_storage.dart';
import '../backend/storage/cache_storage.dart';
import '../backend/storage/feature_gates_storage.dart';
import '../backend/storage/settings_storage.dart';
import '../backend/storage/timetable_storage.dart';
import '../core/service/feature_gate_service.dart';
import '../core/service/ui_prefs_service.dart';
import '../core/utils/semester_order.dart';

/// 单个学期是否允许出现在学期选择列表中：排除 2020 年及以前的学期，
/// 并按开关决定是否隐藏“寒/暑”空学期。国际小学期名称不含“寒/暑”，不受影响。
bool isTimetableSemesterVisible(Semester s) {
  final filterEnabled = FeatureGateService.instance.isEnabled(
    FeatureGateService.flag1116HideVacationSemesters,
  );
  final showVacation = !filterEnabled ||
      AppPrefsStorage.readBool(
        AppPrefsStorage.timetableShowVacationSemesters,
        fallback: false,
      );
  final parsed = SemesterOrder.parse(s.id, fallbackText: s.name);
  if (parsed.year >= 0 && parsed.year <= 2020) return false;
  if (!showVacation && s.isVacationSemester) return false;
  return true;
}

/// 根据设置过滤学期列表：排除 2020 年及以前的学期，并默认隐藏“寒/暑”学期。
List<Semester> visibleTimetableSemesters(List<Semester> all) =>
    all.where(isTimetableSemesterVisible).toList(growable: false);

extension TimetableSemesterDates on TimetableSnapshot {
  // 普通课程的 startTime 仅携带钟点，实际上课日期由周次和星期共同确定。
  DateTime? get firstCourseMonday {
    DateTime? first;
    for (final course in courses) {
      if (course.isCancelled) continue;
      final weeks = course.weeks.where((w) => w > 0);
      final week = weeks.isEmpty ? 1 : weeks.reduce((a, b) => a < b ? a : b);
      final date = course.dateInWeek(week, weekStartDate);
      if (date != null && (first == null || date.isBefore(first))) first = date;
    }
    return first == null ? null : addDays(first, 1 - first.weekday);
  }

  int get firstCourseWeek {
    final base = weekStartDate;
    final start = firstCourseMonday;
    return base == null || start == null ? 1 : weekNumberForDate(start, base);
  }
}

/// 视图模式。
enum TimetableViewMode { week, day }

/// 计算周视图可见的星期（1..7）。
///
/// [WeekendDisplay.always] 七天全显示；[WeekendDisplay.never] 只显示周一到周五；
/// [WeekendDisplay.auto] 周六、周日分开判断：当天有课（含调停课）或有可见叠加日程时才显示。
List<int> visibleWeekdaysFor({
  required TimetableSnapshot snapshot,
  required int week,
  required WeekendDisplay display,
  required DateTime nowWall,
  bool showNonCurrentWeek = false,
  List<TimetableOverlayItem> overlays = const <TimetableOverlayItem>[],
}) {
  if (display == WeekendDisplay.always) {
    return const <int>[1, 2, 3, 4, 5, 6, 7];
  }
  if (display == WeekendDisplay.never) {
    return const <int>[1, 2, 3, 4, 5];
  }
  final today = wallDate(nowWall);
  final monday = snapshot.mondayOfWeek(week) ??
      addDays(addDays(today, -(today.weekday - 1)), (week - 1) * 7);
  bool weekendHasContent(int weekday) {
    final date = addDays(monday, weekday - 1);
    for (final c in snapshot.courses) {
      if (c.isCancelled) continue;
      if (c.explicitDate != null) {
        if (sameWallDate(wallDate(c.explicitDate!), date)) return true;
        continue;
      }
      if (c.weekday != weekday) continue;
      if (isCourseInWeek(c, week)) return true;
      if (showNonCurrentWeek) return true;
    }
    for (final o in overlays) {
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      if (!date.isBefore(sd) && !date.isAfter(ed)) return true;
    }
    return false;
  }

  final days = <int>[1, 2, 3, 4, 5];
  if (weekendHasContent(6)) days.add(6);
  if (weekendHasContent(7)) days.add(7);
  return days;
}

/// 周末显示策略。
enum WeekendDisplay {
  /// 始终显示周六、周日。
  always,

  /// 无课时隐藏（默认）：周末有课、有讲座或有自定义日程才显示。
  auto,

  /// 始终隐藏。
  never;

  static WeekendDisplay parse(String? raw) {
    return switch ((raw ?? '').trim()) {
      'always' => WeekendDisplay.always,
      'never' => WeekendDisplay.never,
      _ => WeekendDisplay.auto,
    };
  }

  String get prefValue => name;

  String get label => switch (this) {
        WeekendDisplay.always => '始终显示',
        WeekendDisplay.auto => '无课时隐藏',
        WeekendDisplay.never => '始终隐藏',
      };
}

/// 叠加到课表的条目（已报名讲座 / 自定义日程统一结构）。
class TimetableOverlayItem {
  final String id;
  final String title;
  final DateTime start;
  final DateTime end;
  final String location;
  final String note;
  final String kind;
  final List<int> weeks;
  final DateTime? sourceStart;
  final DateTime? sourceEnd;
  final bool hideEndTime;

  /// 仅用于表格/日视图占位高度的纯布局时长，不代表真实结束时间，
  /// 不得参与时间比较或冲突判断。
  final int? layoutMinutes;

  const TimetableOverlayItem({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    this.location = '',
    this.note = '',
    this.kind = 'activity',
    this.weeks = const <int>[],
    this.sourceStart,
    this.sourceEnd,
    this.hideEndTime = false,
    this.layoutMinutes,
  });

  bool get isCustom => kind == 'custom';

  /// 仅用于布局定位的占位结束时间；无布局时长时退回真实 end。
  DateTime get layoutEnd => layoutMinutes != null
      ? start.add(Duration(minutes: layoutMinutes!))
      : end;

  IcsOverlayEvent toIcs() => IcsOverlayEvent(
        uid: id,
        title: title,
        start: start,
        end: end,
        location: location,
        note: note,
      );

  CustomScheduleItem toCustomItem() => CustomScheduleItem(
        id: id,
        title: title,
        start: sourceStart ?? start,
        end: sourceEnd ?? end,
        location: location,
        note: note,
        weeks: weeks,
      );

  /// 将单条自定义日程按周次展开为课表叠加项。
  static List<TimetableOverlayItem> expandCustom(
    CustomScheduleItem item, {
    DateTime? weekStartDate,
  }) {
    return <TimetableOverlayItem>[
      for (final occ in item.occurrences(weekStartDate: weekStartDate))
        TimetableOverlayItem(
          id: item.id,
          title: item.title,
          start: occ.start,
          end: occ.end,
          location: item.location,
          note: item.note,
          kind: 'custom',
          weeks: item.weeks,
          sourceStart: item.start,
          sourceEnd: item.end,
        ),
    ];
  }
}

/// 课表状态。
class TimetableState {
  final String account;
  final List<Semester> semesters;
  final String? selectedSemesterId;
  final TimetableSnapshot? snapshot;
  final bool initialized;
  final bool refreshing;
  final bool loadingSemesters;
  final String? error;
  // 排课仍用教务原始周次，展示从首次实际开课起算，跳过第 0 周。
  final int selectedWeek;
  int get displayWeek {
    final relative = selectedWeek - (snapshot?.firstCourseWeek ?? 1);
    return relative >= 0 ? relative + 1 : relative;
  }
  final int todayRequestId;
  final TimetableViewMode viewMode;
  final WeekendDisplay weekendDisplay;
  final bool showNonCurrentWeek;
  final bool showLectures;
  final bool needsReview;
  final DateTime? lastRefreshAt;
  final List<CustomScheduleItem> customItems;
  final List<TimetableOverlayItem> overlays;
  final DateTime Function() clock;

  TimetableState({
    this.account = '',
    this.semesters = const <Semester>[],
    this.selectedSemesterId,
    this.snapshot,
    this.initialized = false,
    this.refreshing = false,
    this.loadingSemesters = false,
    this.error,
    this.selectedWeek = 1,
    this.todayRequestId = 0,
    this.viewMode = TimetableViewMode.week,
    this.weekendDisplay = WeekendDisplay.auto,
    this.showNonCurrentWeek = false,
    this.showLectures = true,
    this.needsReview = false,
    this.lastRefreshAt,
    this.customItems = const <CustomScheduleItem>[],
    this.overlays = const <TimetableOverlayItem>[],
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  bool get hasData => snapshot != null;
  bool get isConfirmedEmpty => snapshot?.confirmedEmpty == true && (snapshot?.courses.isEmpty ?? true);
  int get teachingWeekCount => snapshot?.teachingWeekCount ?? 0;
  int? get currentWeek => snapshot?.currentWeekAt(beijingWallClock(clock())) ?? (snapshot?.weekStartDate != null ? weekNumberForDate(beijingWallClock(clock()), snapshot!.weekStartDate!) : null);

  /// 叠加日程按当前日期过滤（用于日/周视图）。
  List<TimetableOverlayItem> overlaysOn(DateTime date) {
    final d = wallDate(date);
    bool matches(TimetableOverlayItem o) {
      if (o.kind != 'exam' && !o.isCustom && !showLectures) {
        return false;
      }
      final sd = wallDate(o.start);
      final ed = wallDate(o.end);
      return !d.isBefore(sd) && !d.isAfter(ed);
    }
    return overlays.where(matches).toList();
  }

  TimetableState copyWith({
    String? account,
    List<Semester>? semesters,
    String? selectedSemesterId,
    bool clearSelectedSemester = false,
    TimetableSnapshot? snapshot,
    bool clearSnapshot = false,
    bool? initialized,
    bool? refreshing,
    bool? loadingSemesters,
    String? error,
    bool clearError = false,
    int? selectedWeek,
    int? todayRequestId,
    TimetableViewMode? viewMode,
    WeekendDisplay? weekendDisplay,
    bool? showNonCurrentWeek,
    bool? showLectures,
    bool? needsReview,
    DateTime? lastRefreshAt,
    List<CustomScheduleItem>? customItems,
    List<TimetableOverlayItem>? overlays,
  }) {
    return TimetableState(
      account: account ?? this.account,
      semesters: semesters ?? this.semesters,
      selectedSemesterId: clearSelectedSemester ? null : (selectedSemesterId ?? this.selectedSemesterId),
      snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
      initialized: initialized ?? this.initialized,
      refreshing: refreshing ?? this.refreshing,
      loadingSemesters: loadingSemesters ?? this.loadingSemesters,
      error: clearError ? null : (error ?? this.error),
      selectedWeek: selectedWeek ?? this.selectedWeek,
      todayRequestId: todayRequestId ?? this.todayRequestId,
      viewMode: viewMode ?? this.viewMode,
      weekendDisplay: weekendDisplay ?? this.weekendDisplay,
      showNonCurrentWeek: showNonCurrentWeek ?? this.showNonCurrentWeek,
      showLectures: showLectures ?? this.showLectures,
      needsReview: needsReview ?? this.needsReview,
      lastRefreshAt: lastRefreshAt ?? this.lastRefreshAt,
      customItems: customItems ?? this.customItems,
      overlays: overlays ?? this.overlays,
      clock: clock,
    );
  }
}

/// 课表控制器。
class TimetableController extends StateNotifier<TimetableState> {
  final TimetableStorage storage;
  TimetableRepository? repository;

  /// 可选：外部（如 activities provider）提供叠加讲座条目。
  List<TimetableOverlayItem> Function()? overlayLoader;

  /// 可选：写入视图模式偏好；默认 UiPrefsService。
  Future<void> Function(String key, String value)? prefWriter;
  String? Function(String key, {String? fallback})? prefReader;

  static const String prefViewMode = 'timetable_view_mode';
  static const String prefWeekendDisplay = 'timetable_weekend_display';

  /// 旧版布尔偏好键，仅用于迁移。
  static const String prefShowWeekendLegacy = 'timetable_show_weekend';
  static const String prefShowNonCurrent = 'timetable_show_non_current';
  static const String prefShowLectures = 'timetable_show_lectures';

  TimetableController({
    TimetableStorage? storage,
    this.repository,
    DateTime Function()? clock,
    this.overlayLoader,
  })  : storage = storage ?? const TimetableStorage(),
        super(TimetableState(
          clock: clock,
          viewMode: _defaultViewMode(),
          weekendDisplay: _defaultWeekendDisplay(),
          showNonCurrentWeek: _readBool(prefShowNonCurrent, fallback: false),
          showLectures: _readBool(prefShowLectures, fallback: true),
        ));

  static bool _isMobileDefault() => Platform.isAndroid || Platform.isIOS;

  static TimetableViewMode _defaultViewMode() {
    final saved = _readPref(prefViewMode);
    if (saved == 'day') return TimetableViewMode.day;
    if (saved == 'week') return TimetableViewMode.week;
    return _isMobileDefault() ? TimetableViewMode.day : TimetableViewMode.week;
  }

  /// 读取周末显示策略；旧布尔键迁移：true → auto，false → never。
  static WeekendDisplay _defaultWeekendDisplay() {
    try {
      final saved = _readPref(prefWeekendDisplay);
      if (saved != null && saved.trim().isNotEmpty) {
        return WeekendDisplay.parse(saved);
      }
      final legacy = _readPref(prefShowWeekendLegacy);
      if (legacy != null && legacy.trim().isNotEmpty) {
        final migrated =
            legacy.trim() == 'true' ? WeekendDisplay.auto : WeekendDisplay.never;
        unawaited(UiPrefsService.writePref(
          prefWeekendDisplay,
          migrated.prefValue,
        ));
        return migrated;
      }
    } catch (_) {}
    return WeekendDisplay.auto;
  }

  static String? _readPref(String key) {
    try {
      return UiPrefsService.readPref(key);
    } catch (_) {
      return null;
    }
  }

  static bool _readBool(String key, {required bool fallback}) {
    try {
      return UiPrefsService.readBoolPref(key, fallback: fallback);
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _writePref(String key, String value) async {
    final writer = prefWriter;
    if (writer != null) {
      await writer(key, value);
      return;
    }
    try {
      await UiPrefsService.writePref(key, value);
    } catch (_) {}
  }

  /// 初始化：加载该账号缓存（不触发任何真实请求）。
  Future<void> initialize({String? account}) async {
    final user = (account ?? state.account).trim();
    if (user.isEmpty) {
      state = state.copyWith(
        account: '',
        initialized: true,
        semesters: const <Semester>[],
        clearSelectedSemester: true,
        clearSnapshot: true,
        customItems: const <CustomScheduleItem>[],
        overlays: const <TimetableOverlayItem>[],
        needsReview: false,
        clearError: true,
      );
      return;
    }
    _loadStarts(user);
    final semesters = _mergeSemesters(storage.loadSemesters(user), user);
    final cachedIds = storage.cachedSemesterIds(user);
    String? selected = state.account == user ? state.selectedSemesterId : null;
    TimetableCacheEntry? entry;
    if (selected != null) entry = storage.loadEntry(user, selected);
    if (entry == null) {
      // 优先最近刷新的缓存学期。
      for (final sid in cachedIds) {
        final candidate = storage.loadEntry(user, sid);
        final candSnap = candidate?.snapshot;
        if (candSnap == null) continue;
        final candSemester = Semester(
          id: sid,
          name: candSnap.semesterName.isNotEmpty
              ? candSnap.semesterName
              : sid,
        );
        if (!isTimetableSemesterVisible(candSemester)) continue;
        final epoch = DateTime.fromMillisecondsSinceEpoch(0);
        final candTime = candidate?.lastRefreshAt ?? epoch;
        final entryTime = entry?.lastRefreshAt ?? epoch;
        if (entry == null || candTime.isAfter(entryTime)) {
          entry = candidate;
          selected = sid;
        }
      }
    }
    final today = beijingWallClock(state.clock());
    final current = _termAt(today);
    if (current != null && (state.account != user || state.selectedSemesterId == null)) {
      selected = current.key;
      entry = storage.loadEntry(user, current.key);
    }
    final snapshot = entry?.snapshot;
    final custom = storage.loadCustomItems(user);
    final week = _resolveWeek(snapshot);
    final overlays = _loadOverlays(custom, weekStartDate: snapshot?.weekStartDate);
    state = state.copyWith(
      account: user,
      semesters: _mergeSemesters(semesters, user, snapshot: snapshot, cachedIds: cachedIds),
      selectedSemesterId: selected ?? snapshot?.semesterId,
      snapshot: snapshot,
      clearSnapshot: snapshot == null,
      initialized: true,
      selectedWeek: week,
      needsReview: entry?.needsReview ?? false,
      lastRefreshAt: entry?.lastRefreshAt ?? snapshot?.fetchedAt,
      customItems: custom,
      overlays: overlays,
      clearError: true,
    );
    _triggerScheduleSync();
  }

  /// 切换账号：立即丢弃旧内存状态与旧凭据仓库，绝不串页。
  Future<void> switchAccount(String? account) async {
    final user = (account ?? '').trim();
    if (user == state.account && state.initialized) return;
    repository = null;
    state = TimetableState(
      clock: state.clock,
      viewMode: state.viewMode,
      weekendDisplay: state.weekendDisplay,
      showNonCurrentWeek: state.showNonCurrentWeek,
      showLectures: state.showLectures,
    );
    await initialize(account: user);
  }

  List<Semester> _mergeSemesters(
    List<Semester> source,
    String account, {
    TimetableSnapshot? snapshot,
    List<String> cachedIds = const <String>[],
  }) {
    final out = <Semester>[];
    final seen = <String>{};
    void add(Semester s) {
      if (s.id.isEmpty || seen.contains(s.id)) return;
      seen.add(s.id);
      out.add(s);
    }
    for (final s in source) {
      add(s);
    }
    if (snapshot != null && snapshot.semesterId.isNotEmpty) {
      add(Semester(id: snapshot.semesterId, name: snapshot.semesterName.isNotEmpty ? snapshot.semesterName : snapshot.semesterId));
    }
    for (final sid in cachedIds) {
      final e = storage.loadEntry(account, sid);
      final snap = e?.snapshot;
      if (snap != null) {
        add(Semester(id: sid, name: snap.semesterName.isNotEmpty ? snap.semesterName : sid));
      }
    }
    out.sort((a, b) => SemesterOrder.comparePairDesc(a.id, a.name, b.id, b.name));
    return out;
  }

  // 仅在课表缓存变化时重建，翻周不反复读取各学期的磁盘文件。
  final _starts = <String, DateTime>{};

  void _loadStarts(String account) {
    _starts.clear();
    for (final id in storage.cachedSemesterIds(account)) {
      final snap = storage.loadEntry(account, id)?.snapshot;
      if (snap == null || snap.weekStartDate == null) continue;
      final term = Semester(id: id, name: snap.semesterName);
      if (term.isVacationSemester || !isTimetableSemesterVisible(term)) continue;
      final start = snap.firstCourseMonday;
      if (start != null) _starts[id] = start;
    }
  }

  MapEntry<String, DateTime>? _termAt(DateTime day) {
    MapEntry<String, DateTime>? latest;
    for (final term in _starts.entries) {
      if (term.value.isAfter(day)) continue;
      if (latest == null || term.value.isAfter(latest.value)) latest = term;
    }
    return latest;
  }

  int _lastWeek(TimetableSnapshot snap) {
    final base = snap.weekStartDate;
    if (base == null) return 52;
    final start = _starts[snap.semesterId] ?? base;
    final next = _starts.values.where((d) => d.isAfter(start)).toList()..sort();
    if (next.isEmpty) return 52;
    return weekNumberForDate(next.first, base) - 1;
  }

  int _resolveWeek(TimetableSnapshot? snapshot) {
    if (snapshot?.weekStartDate == null) return 1;
    final snap = snapshot!;
    final week = weekNumberForDate(beijingWallClock(state.clock()), snap.weekStartDate!);
    final first = snap.firstCourseWeek;
    if (week < first - 2) return first;
    final last = _lastWeek(snap);
    return week > last ? last : week;
  }

  List<TimetableOverlayItem> _expandCustomItems(
    List<CustomScheduleItem> customs, {
    DateTime? weekStartDate,
  }) {
    return <TimetableOverlayItem>[
      for (final c in customs)
        ...TimetableOverlayItem.expandCustom(c, weekStartDate: weekStartDate),
    ];
  }

  List<TimetableOverlayItem> _loadOverlays(
    List<CustomScheduleItem> customs, {
    DateTime? weekStartDate,
  }) {
    final out = _expandCustomItems(customs, weekStartDate: weekStartDate);
    final loader = overlayLoader;
    if (loader != null) {
      try {
        for (final o in loader()) {
          if (!out.any((e) => e.id == o.id)) out.add(o);
        }
      } catch (_) {}
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }

  /// 刷新叠加层（例如活动 provider 变化后调用）。
  void refreshOverlays({List<TimetableOverlayItem>? extras}) {
    final customs = _expandCustomItems(
      state.customItems,
      weekStartDate: state.snapshot?.weekStartDate,
    );
    final all = <TimetableOverlayItem>[...customs];
    if (extras != null) {
      for (final o in extras) {
        if (!all.any((e) => e.id == o.id)) all.add(o);
      }
    } else if (overlayLoader != null) {
      try {
        for (final o in overlayLoader!()) {
          if (!all.any((e) => e.id == o.id)) all.add(o);
        }
      } catch (_) {}
    }
    all.sort((a, b) => a.start.compareTo(b.start));
    state = state.copyWith(overlays: all);
  }

  /// 选择学期：读离线缓存，不请求网络。
  void selectSemester(String semesterId) {
    if (semesterId.isEmpty) return;
    _loadStarts(state.account);
    final entry = storage.loadEntry(state.account, semesterId);
    final snapshot = entry?.snapshot;
    state = state.copyWith(
      selectedSemesterId: semesterId,
      snapshot: snapshot,
      clearSnapshot: snapshot == null,
      selectedWeek: _resolveWeek(snapshot),
      needsReview: entry?.needsReview ?? false,
      lastRefreshAt: entry?.lastRefreshAt ?? snapshot?.fetchedAt,
      clearError: true,
    );
    refreshOverlays();
  }

  /// 注入真实仓库（登录后由上层调用）。
  void configureRepository(TimetableRepository? repo) {
    repository = repo;
  }

  /// 手动刷新（唯一会触发学校请求的入口；无仓库时不会访问网络）。
  Future<void> refresh({String? semesterId}) async {
    final repo = repository;
    if (repo == null) {
      state = state.copyWith(error: '未登录');
      return;
    }
    if (state.refreshing) return;
    final user = state.account;
    if (user.isEmpty) {
      state = state.copyWith(error: '未登录');
      return;
    }
    final targetSemester = semesterId ?? state.selectedSemesterId;
    state = state.copyWith(refreshing: true, clearError: true);
    try {
      // 学期列表（失败不阻塞课表）。
      var semesters = state.semesters;
      try {
        final remote = await repo.fetchSemesters();
        if (remote.isNotEmpty) {
          semesters = remote;
          storage.saveSemesters(user, remote);
        }
      } on TimetableApiException catch (e) {
        if (e.authFailure || semesters.isEmpty || e.code == 'http_429') rethrow;
      }
      // 刷新期间账号变化则丢弃结果。
      if (user != state.account) {
        state = state.copyWith(refreshing: false);
        return;
      }
      var selected = (targetSemester != null && targetSemester.isNotEmpty)
          ? targetSemester
          : _pickCurrentSemesterId(semesters, state.clock());
      if (selected == null || selected.isEmpty) {
        throw const TimetableApiException('未取得学期列表', code: 'empty');
      }
      final semName = semesters.where((s) => s.id == selected).map((s) => s.name).firstOrNull ?? selected;
      final snapshot = await repo.fetchSnapshot(selected, semesterName: semName);
      if (user != state.account) {
        state = state.copyWith(refreshing: false);
        return;
      }
      if (!snapshot.confirmedEmpty && snapshot.courses.isEmpty) {
        throw const TimetableApiException('课表数据格式异常', code: 'bad_schedule');
      }
      final prevEntry = storage.loadEntry(user, selected);
      final entry = (prevEntry ?? const TimetableCacheEntry()).refreshed(
        snapshot,
        monitoring: FeatureGatesStorage.gateEnabled('Flag-1104'),
      );
      storage.saveEntry(user, selected, entry);
      _loadStarts(user);
      if (user != state.account) {
        state = state.copyWith(refreshing: false);
        return;
      }
      state = state.copyWith(
        semesters: _mergeSemesters(semesters, user, snapshot: snapshot),
        selectedSemesterId: selected,
        snapshot: snapshot,
        refreshing: false,
        selectedWeek: _resolveWeek(snapshot),
        lastRefreshAt: snapshot.fetchedAt,
        needsReview: entry.needsReview,
        clearError: true,
      );
      _triggerScheduleSync();
    } on TimetableApiException catch (e) {
      if (user != state.account) return;
      state = state.copyWith(refreshing: false, error: e.message);
    } on LoginError catch (e) {
      if (user != state.account) return;
      state = state.copyWith(
        refreshing: false,
        error: e.userMessage.isNotEmpty ? e.userMessage : '请先重新登录',
      );
    } catch (_) {
      if (user != state.account) return;
      state = state.copyWith(refreshing: false, error: '刷新失败');
    }
  }

  List<String> _defaultSemesterCandidatesForDate(DateTime utcNow) {
    final wall = beijingWallClock(utcNow);
    final y = wall.year;
    final m = wall.month;
    if (m >= 8) return <String>['$y-${y + 1}-1', '${y - 1}-$y-3', '${y - 1}-$y-2'];
    if (m == 7) return <String>['${y - 1}-$y-3', '${y - 1}-$y-2', '${y - 1}-$y-1'];
    if (m == 1) return <String>['${y - 1}-$y-1', '${y - 2}-${y - 1}-2'];
    return <String>['${y - 1}-$y-2', '${y - 1}-$y-1'];
  }

  String? _pickCurrentSemesterId(List<Semester> semesters, DateTime utcNow) {
    if (semesters.isEmpty) return null;
    final filtered = visibleTimetableSemesters(semesters);
    if (filtered.isEmpty) return null;
    final candidates = _defaultSemesterCandidatesForDate(utcNow);
    for (final c in candidates) {
      for (final s in filtered) {
        if (s.id == c) return s.id;
      }
    }
    return filtered.first.id;
  }

  int _semesterOrderKey(String id) => SemesterOrder.orderKey(id);

  /// 获取“当天所在学期”的课表；若当天所在学期无课，则自动回退到“前一个非寒暑假学期”的课表。
  ///
  /// 优先读取内存与本地缓存；若目标学期尚未缓存且仓库已配置，则尝试拉取并落盘一次。
  Future<TimetableSnapshot?> loadCurrentOrPreviousSemesterSnapshot({
    TimetableRepository? fallbackRepository,
  }) async {
    final user = state.account.trim();
    if (user.isNotEmpty && !state.initialized) {
      await initialize(account: user);
    }
    final activeUser = state.account.trim();
    final repo = repository ?? fallbackRepository;
    var semesters = state.semesters;
    if (semesters.isEmpty && repo != null && activeUser.isNotEmpty) {
      try {
        final remote = await repo.fetchSemesters();
        if (remote.isNotEmpty) {
          semesters = _mergeSemesters(remote, activeUser);
          storage.saveSemesters(activeUser, remote);
        }
      } catch (_) {}
    }

    final nonVacation = semesters.where((s) => !s.isVacationSemester).toList()
      ..sort((a, b) => SemesterOrder.comparePairDesc(a.id, a.name, b.id, b.name));
    final dateCandidates = _defaultSemesterCandidatesForDate(state.clock());
    final currentId = dateCandidates.first;
    final idx = nonVacation.indexWhere((s) => s.id == currentId);
    final String? prevId;
    if (idx >= 0 && idx + 1 < nonVacation.length) {
      prevId = nonVacation[idx + 1].id;
    } else if (idx < 0 && nonVacation.isNotEmpty) {
      final curKey = _semesterOrderKey(currentId);
      final older = nonVacation.where((s) => _semesterOrderKey(s.id) < curKey).toList();
      prevId = older.isNotEmpty ? older.first.id : dateCandidates[1];
    } else {
      prevId = dateCandidates[1];
    }

    Future<TimetableSnapshot?> trySemester(String sid) async {
      if (sid.isEmpty) return null;
      if (state.snapshot?.semesterId == sid && state.snapshot!.courses.isNotEmpty) {
        return state.snapshot;
      }
      if (activeUser.isNotEmpty) {
        final entry = storage.loadEntry(activeUser, sid);
        final cached = entry?.snapshot;
        if (cached != null) {
          return cached.courses.isNotEmpty ? cached : null;
        }
      }
      if (repo == null || activeUser.isEmpty) return null;
      try {
        final semName = semesters
                .where((s) => s.id == sid)
                .map((s) => s.name)
                .firstOrNull ??
            sid;
        final fetched = await repo.fetchSnapshot(sid, semesterName: semName);
        final prevEntry = storage.loadEntry(activeUser, sid);
        final saved = (prevEntry ?? const TimetableCacheEntry()).refreshed(
          fetched,
          monitoring: FeatureGatesStorage.gateEnabled('Flag-1104'),
        );
        storage.saveEntry(activeUser, sid, saved);
        return fetched.courses.isNotEmpty ? fetched : null;
      } catch (_) {
        return null;
      }
    }

    final currentSnap = await trySemester(currentId);
    if (currentSnap != null) return currentSnap;
    if (prevId != currentId) {
      final prevSnap = await trySemester(prevId);
      if (prevSnap != null) return prevSnap;
    }
    if (state.snapshot != null && state.snapshot!.courses.isNotEmpty) {
      return state.snapshot;
    }
    return null;
  }

  void selectWeek(int week) {
    final snap = state.snapshot;
    final target = snap?.mondayOfWeek(week);
    if (snap == null || target == null) {
      state = state.copyWith(selectedWeek: week.clamp(1, 52));
      return;
    }
    final last = _lastWeek(snap);
    if (week > last) {
      final next = _termAt(target);
      if (next != null && next.key != snap.semesterId &&
          next.value.isAfter(snap.firstCourseMonday ?? snap.weekStartDate!)) {
        selectSemester(next.key);
        final base = state.snapshot?.weekStartDate;
        if (base != null) {
          state = state.copyWith(selectedWeek: weekNumberForDate(target, base));
        }
        return;
      }
    }
    state = state.copyWith(selectedWeek: week > last ? last : week);
  }

  void selectExamDate(DateTime date, String? semesterId) {
    final candidates = <String>{
      if (semesterId != null && semesterId.isNotEmpty) semesterId,
      if (state.snapshot != null) state.snapshot!.semesterId,
      ...storage.cachedSemesterIds(state.account),
    };
    String? chosen;
    int? chosenWeek;
    for (final id in candidates) {
      final snap = state.snapshot?.semesterId == id
          ? state.snapshot
          : storage.loadEntry(state.account, id)?.snapshot;
      final start = snap?.weekStartDate;
      if (snap == null || start == null ||
          !isTimetableSemesterVisible(Semester(id: id, name: snap.semesterName))) continue;
      final week = weekNumberForDate(date, start);
      chosen ??= id;
      chosenWeek ??= week;
      // 上学期批次的缓考可安排在新学期正式开课前。
      final relative = week - snap.firstCourseWeek;
      if (relative == -1 || relative == -2) {
        chosen = id;
        chosenWeek = week;
        break;
      }
    }
    if (chosen == null || chosenWeek == null) return;
    if (state.snapshot?.semesterId != chosen) selectSemester(chosen);
    selectWeek(chosenWeek);
  }

  void previousWeek() => selectWeek(state.selectedWeek - 1);
  void nextWeek() => selectWeek(state.selectedWeek + 1);

  void goToday() {
    final nowWall = beijingWallClock(state.clock());
    final nextRequestId = state.todayRequestId + 1;
    final currentSnap = state.snapshot;
    if (state.account.isNotEmpty) {
      _loadStarts(state.account);
      final term = _termAt(nowWall);
      if (term != null) {
        if (term.key != state.selectedSemesterId) selectSemester(term.key);
        state = state.copyWith(
          selectedWeek: _resolveWeek(state.snapshot),
          todayRequestId: nextRequestId,
        );
        return;
      }
    }

    // 若当前学期周历包含今天，直接跳回今天所在周与日；否则尝试切回包含今天的已缓存学期。
    if (currentSnap != null && currentSnap.currentWeekAt(nowWall) != null) {
      state = state.copyWith(
        selectedWeek: _resolveWeek(currentSnap),
        todayRequestId: nextRequestId,
      );
      return;
    }

    final user = state.account.trim();
    if (user.isNotEmpty) {
      final candidateIds = <String>{
        for (final s in state.semesters) s.id,
        ...storage.cachedSemesterIds(user),
      };
      for (final sid in candidateIds) {
        if (sid == state.selectedSemesterId) continue;
        final entry = storage.loadEntry(user, sid);
        final snap = entry?.snapshot;
        if (snap != null && snap.currentWeekAt(nowWall) != null) {
          state = state.copyWith(
            selectedSemesterId: sid,
            snapshot: snap,
            selectedWeek: _resolveWeek(snap),
            todayRequestId: nextRequestId,
            needsReview: entry?.needsReview ?? false,
            lastRefreshAt: entry?.lastRefreshAt ?? snap.fetchedAt,
            clearError: true,
          );
          refreshOverlays();
          return;
        }
      }

      final currentSemId = _pickCurrentSemesterId(state.semesters, state.clock());
      if (currentSemId != null && currentSemId != state.selectedSemesterId) {
        final entry = storage.loadEntry(user, currentSemId);
        final snap = entry?.snapshot;
        if (snap != null) {
          state = state.copyWith(
            selectedSemesterId: currentSemId,
            snapshot: snap,
            selectedWeek: _resolveWeek(snap),
            todayRequestId: nextRequestId,
            needsReview: entry?.needsReview ?? false,
            lastRefreshAt: entry?.lastRefreshAt ?? snap.fetchedAt,
            clearError: true,
          );
          refreshOverlays();
          return;
        }
      }
    }

    state = state.copyWith(
      selectedWeek: _resolveWeek(currentSnap),
      todayRequestId: nextRequestId,
    );
  }

  void setViewMode(TimetableViewMode mode) {
    if (state.viewMode == mode) return;
    state = state.copyWith(viewMode: mode);
    _writePref(prefViewMode, mode == TimetableViewMode.week ? 'week' : 'day');
  }

  void setWeekendDisplay(WeekendDisplay value) {
    if (state.weekendDisplay == value) return;
    state = state.copyWith(weekendDisplay: value);
    _writePref(prefWeekendDisplay, value.prefValue);
  }

  /// 在"始终显示 / 无课时隐藏 / 始终隐藏"之间循环切换。
  void cycleWeekendDisplay() {
    setWeekendDisplay(switch (state.weekendDisplay) {
      WeekendDisplay.always => WeekendDisplay.auto,
      WeekendDisplay.auto => WeekendDisplay.never,
      WeekendDisplay.never => WeekendDisplay.always,
    });
  }

  void toggleNonCurrentWeek() {
    final v = !state.showNonCurrentWeek;
    state = state.copyWith(showNonCurrentWeek: v);
    _writePref(prefShowNonCurrent, v ? 'true' : 'false');
  }

  void toggleLectures() {
    final v = !state.showLectures;
    state = state.copyWith(showLectures: v);
    _writePref(prefShowLectures, v ? 'true' : 'false');
    refreshOverlays();
  }

  // ---------------- 自定义日程 ----------------
  void addCustomItem({
    required String title,
    required DateTime start,
    required DateTime end,
    String location = '',
    String note = '',
    List<int> weeks = const <int>[],
  }) {
    final item = CustomScheduleItem(
      id: 'custom-${state.clock().microsecondsSinceEpoch}',
      title: title,
      start: start,
      end: end,
      location: location,
      note: note,
      weeks: weeks,
    );
    saveCustomItem(item);
  }

  void saveCustomItem(CustomScheduleItem item) {
    final items = [...state.customItems];
    final idx = items.indexWhere((e) => e.id == item.id);
    if (idx >= 0) {
      items[idx] = item;
    } else {
      items.add(item);
    }
    items.sort((a, b) => a.start.compareTo(b.start));
    state = state.copyWith(customItems: items);
    storage.upsertCustomItem(state.account, item);
    refreshOverlays();
    _triggerScheduleSync();
  }

  void deleteCustomItem(String id) {
    final items = state.customItems.where((e) => e.id != id).toList();
    state = state.copyWith(customItems: items);
    storage.deleteCustomItem(state.account, id);
    refreshOverlays();
    _triggerScheduleSync();
  }

  void _triggerScheduleSync() {
    if (storage.rootDir != null && CacheStorage.testDataDirOverride == null) {
      return;
    }
    final account = state.account.trim().isNotEmpty
        ? state.account.trim()
        : (CacheStorage.activeAccount ?? '').trim();
    unawaited(
      ScheduleCoordinator.instance
          .syncAll(
            account: account.isEmpty ? null : account,
            semesterId: state.selectedSemesterId,
          )
          .catchError((Object _) {}),
    );
  }

  void clearError() {
    if (state.error != null) state = state.copyWith(clearError: true);
  }
}

/// 默认存储 provider（测试可 override）。
final timetableStorageProvider = Provider<TimetableStorage>((ref) {
  return const TimetableStorage();
});

/// 已报名讲座等外部叠加数据；activities 模块完成后由上层 override。
/// 元素应仅包含已报名且未退报的活动。
final timetableOverlaysProvider = Provider<List<TimetableOverlayItem>>((ref) {
  return const <TimetableOverlayItem>[];
});

/// 课表控制器 provider。
final timetableControllerProvider =
    StateNotifierProvider<TimetableController, TimetableState>((ref) {
  final storage = ref.watch(timetableStorageProvider);
  final controller = TimetableController(storage: storage);
  controller.overlayLoader = () => ref.read(timetableOverlaysProvider);
  String user = '';
  try {
    user = (SettingsStorage.publicSettings()['username'] ?? '').toString();
  } catch (_) {
    user = '';
  }
  // 初始化异步读缓存（本地文件，无网络）。
  controller.initialize(account: user);
  return controller;
});
