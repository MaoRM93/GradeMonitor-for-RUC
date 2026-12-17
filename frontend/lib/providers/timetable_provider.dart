/// 课表展示状态与 Provider（Riverpod）。页面不直接拼学校请求。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/auth/login_manager.dart';
import '../backend/service/timetable/timetable.dart';
import '../backend/storage/app_prefs_storage.dart';
import '../backend/storage/settings_storage.dart';
import '../backend/storage/timetable_storage.dart';
import '../core/service/feature_gate_service.dart';
import '../core/service/ui_prefs_service.dart';

/// 根据设置过滤学期列表：默认排除名称含“寒/暑”的空学期。
List<Semester> visibleTimetableSemesters(List<Semester> all) {
  final filterEnabled = FeatureGateService.instance.isEnabled(
    FeatureGateService.flag1116HideVacationSemesters,
  );
  final showVacation = !filterEnabled ||
      AppPrefsStorage.readBool(
        AppPrefsStorage.timetableShowVacationSemesters,
        fallback: false,
      );
  if (showVacation) return all;
  return all.where((s) => !s.isVacationSemester).toList(growable: false);
}

/// 视图模式。
enum TimetableViewMode { week, day }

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
  });

  bool get isCustom => kind == 'custom';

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
  final int selectedWeek;
  final TimetableViewMode viewMode;
  final bool showWeekend;
  final bool showNonCurrentWeek;
  final bool showLectures;
  final bool showCustom;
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
    this.viewMode = TimetableViewMode.week,
    this.showWeekend = true,
    this.showNonCurrentWeek = false,
    this.showLectures = true,
    this.showCustom = true,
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
      if (o.isCustom && !showCustom) return false;
      if (!o.isCustom && !showLectures) return false;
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
    TimetableViewMode? viewMode,
    bool? showWeekend,
    bool? showNonCurrentWeek,
    bool? showLectures,
    bool? showCustom,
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
      viewMode: viewMode ?? this.viewMode,
      showWeekend: showWeekend ?? this.showWeekend,
      showNonCurrentWeek: showNonCurrentWeek ?? this.showNonCurrentWeek,
      showLectures: showLectures ?? this.showLectures,
      showCustom: showCustom ?? this.showCustom,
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
  static const String prefShowWeekend = 'timetable_show_weekend';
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
          showWeekend: _readBool(prefShowWeekend, fallback: true),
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
    final semesters = _mergeSemesters(storage.loadSemesters(user), user);
    final cachedIds = storage.cachedSemesterIds(user);
    String? selected = state.account == user ? state.selectedSemesterId : null;
    TimetableCacheEntry? entry;
    if (selected != null) entry = storage.loadEntry(user, selected);
    if (entry == null) {
      // 优先最近刷新的缓存学期。
      for (final sid in cachedIds) {
        final candidate = storage.loadEntry(user, sid);
        if (candidate?.snapshot == null) continue;
        final epoch = DateTime.fromMillisecondsSinceEpoch(0);
        final candTime = candidate?.lastRefreshAt ?? epoch;
        final entryTime = entry?.lastRefreshAt ?? epoch;
        if (entry == null || candTime.isAfter(entryTime)) {
          entry = candidate;
          selected = sid;
        }
      }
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
  }

  /// 切换账号：立即丢弃旧内存状态与旧凭据仓库，绝不串页。
  Future<void> switchAccount(String? account) async {
    final user = (account ?? '').trim();
    if (user == state.account && state.initialized) return;
    repository = null;
    state = TimetableState(
      clock: state.clock,
      viewMode: state.viewMode,
      showWeekend: state.showWeekend,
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
    return out;
  }

  int _resolveWeek(TimetableSnapshot? snapshot) {
    if (snapshot == null) return 1;
    final cur = snapshot.currentWeekAt(beijingWallClock(state.clock()));
    if (cur != null) return cur;
    if (snapshot.weekStartDate != null) {
      final w = weekNumberForDate(beijingWallClock(state.clock()), snapshot.weekStartDate!);
      if (w >= 1) return w;
    }
    return 1;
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
      final baselineEstablished =
          (prevEntry?.baselineEstablished ?? false) ||
          snapshot.confirmedEmpty ||
          snapshot.courses.isNotEmpty;
      final baselineWasEmpty =
          (prevEntry?.baselineWasEmpty ?? (snapshot.confirmedEmpty && prevEntry?.snapshot == null)) &&
          snapshot.courses.isEmpty;
      final entry = (prevEntry ?? TimetableCacheEntry()).copyWith(
        snapshot: snapshot,
        baselineEstablished: baselineEstablished,
        baselineWasEmpty: baselineWasEmpty,
        lastRefreshAt: snapshot.fetchedAt,
        lastCheckedAt: state.clock().toUtc(),
        needsReview: false,
        reviewReason: '',
      );
      storage.saveEntry(user, selected, entry);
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
        needsReview: false,
        clearError: true,
      );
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
    if (m >= 8) return <String>['$y-${y + 1}-1', '${y - 1}-$y-2'];
    if (m == 1) return <String>['${y - 1}-$y-1', '${y - 2}-${y - 1}-2'];
    return <String>['${y - 1}-$y-2', '${y - 1}-$y-1'];
  }

  String? _pickCurrentSemesterId(List<Semester> semesters, DateTime utcNow) {
    if (semesters.isEmpty) return null;
    final filtered = visibleTimetableSemesters(semesters);
    final pool = filtered.isNotEmpty ? filtered : semesters;
    final candidates = _defaultSemesterCandidatesForDate(utcNow);
    for (final c in candidates) {
      for (final s in pool) {
        if (s.id == c) return s.id;
      }
    }
    return pool.first.id;
  }

  int _semesterOrderKey(String id) {
    final m = RegExp(r'^(\d{4})-(\d{4})-(\d+)$').firstMatch(id.trim());
    if (m == null) return -1;
    final y1 = int.tryParse(m.group(1)!) ?? 0;
    final term = int.tryParse(m.group(3)!) ?? 0;
    return y1 * 100 + term;
  }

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
      ..sort((a, b) => _semesterOrderKey(b.id).compareTo(_semesterOrderKey(a.id)));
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
        final saved = (prevEntry ?? TimetableCacheEntry()).copyWith(
          snapshot: fetched,
          baselineEstablished: true,
          baselineWasEmpty: fetched.confirmedEmpty && fetched.courses.isEmpty,
          lastRefreshAt: fetched.fetchedAt,
          lastCheckedAt: state.clock().toUtc(),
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

  int get _maxWeek {
    final count = state.snapshot?.teachingWeekCount ?? 0;
    return count > 0 ? count : 52;
  }

  void selectWeek(int week) {
    final w = week < 1 ? 1 : (week > _maxWeek ? _maxWeek : week);
    state = state.copyWith(selectedWeek: w);
  }

  void previousWeek() => selectWeek(state.selectedWeek - 1);
  void nextWeek() => selectWeek(state.selectedWeek + 1);

  void goToday() {
    state = state.copyWith(selectedWeek: _resolveWeek(state.snapshot));
  }

  void setViewMode(TimetableViewMode mode) {
    if (state.viewMode == mode) return;
    state = state.copyWith(viewMode: mode);
    _writePref(prefViewMode, mode == TimetableViewMode.week ? 'week' : 'day');
  }

  void toggleWeekend() {
    final v = !state.showWeekend;
    state = state.copyWith(showWeekend: v);
    _writePref(prefShowWeekend, v ? 'true' : 'false');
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

  void toggleCustom() {
    state = state.copyWith(showCustom: !state.showCustom);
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
  }

  void deleteCustomItem(String id) {
    final items = state.customItems.where((e) => e.id != id).toList();
    state = state.copyWith(customItems: items);
    storage.deleteCustomItem(state.account, id);
    refreshOverlays();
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
