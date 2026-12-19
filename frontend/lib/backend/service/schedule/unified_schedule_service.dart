/// 统一日程聚合服务：读取课表、活动、自定义日程与主题配置，
/// 生成 [ScheduleWidgetSnapshot] 并原子写入本地与 macOS App Group 容器。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/logger/app_logger.dart';
import '../../../core/service/ui_prefs_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../storage/cache_storage.dart';
import '../../storage/timetable_storage.dart';
import '../activities/activity_models.dart';
import '../activities/activity_store.dart';
import '../career_lectures/career_lecture_models.dart';
import '../timetable/timetable_models.dart';
import '../timetable/timetable_time.dart';
import 'schedule_widget_bridge.dart';
import 'unified_schedule.dart';

class UnifiedScheduleService {
  UnifiedScheduleService({
    String? dataDir,
    String? macOsGroupContainerDir,
    bool writeMacOsGroupContainer = true,
    DateTime Function()? clock,
    TimetableStorage? timetableStorage,
    ScheduleWidgetBridge? bridge,
  })  : _dataDirOverride = dataDir,
        _groupContainerDirOverride = macOsGroupContainerDir,
        _writeMacOsGroupContainer = writeMacOsGroupContainer,
        _clock = clock ?? DateTime.now,
        _timetableStorage = timetableStorage ?? const TimetableStorage(),
        _bridge = bridge ?? ScheduleWidgetBridge.instance;

  static final AppLogger _logger = AppLogger('backend.schedule.unified');
  static const String snapshotFileName = 'widget_snapshot.json';
  static const String macOsGroupId = 'group.com.grademonitor.app';

  final String? _dataDirOverride;
  final String? _groupContainerDirOverride;
  final bool _writeMacOsGroupContainer;
  final DateTime Function() _clock;
  final TimetableStorage _timetableStorage;
  final ScheduleWidgetBridge _bridge;

  String get dataDir => _dataDirOverride ?? CacheStorage.getDataDir();

  String get primarySnapshotPath => p.join(dataDir, snapshotFileName);

  String? get macOsGroupSnapshotPath {
    if (!_writeMacOsGroupContainer) return null;
    if (_groupContainerDirOverride != null) {
      return p.join(_groupContainerDirOverride, snapshotFileName);
    }
    if (!Platform.isMacOS) return null;
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
    if (home.isEmpty) return null;
    return p.join(
      home,
      'Library',
      'Group Containers',
      macOsGroupId,
      snapshotFileName,
    );
  }

  WidgetThemeConfig resolveThemeConfig({
    ThemePreset? presetOverride,
    String? modeOverride,
  }) {
    final mode = modeOverride ??
        UiPrefsService.readPref(UiPrefsService.prefThemeMode, fallback: 'system') ??
        'system';
    final preset = presetOverride ??
        AppTheme.presetForId(
          UiPrefsService.readPref(UiPrefsService.prefThemePreset),
        );
    return WidgetThemeConfig.fromAppTheme(preset: preset, mode: mode);
  }

  /// 直接基于已加载的数据构建统一日程快照（无网络请求）。
  ScheduleWidgetSnapshot buildSnapshot({
    required String? account,
    TimetableSnapshot? timetable,
    List<SchoolActivity> activities = const <SchoolActivity>[],
    List<MyActivityItem> myActivities = const <MyActivityItem>[],
    Set<String> enrolledActivityIds = const <String>{},
    List<CareerLecture> enrolledCareerLectures = const <CareerLecture>[],
    List<CustomScheduleItem> customItems = const <CustomScheduleItem>[],
    String? statusOverride,
    WidgetThemeConfig? themeOverride,
  }) {
    final trimmedAccount = (account ?? '').trim();
    final nowUtcMs = _clock().toUtc().millisecondsSinceEpoch;
    final theme = themeOverride ?? resolveThemeConfig();

    if (trimmedAccount.isEmpty) {
      return ScheduleWidgetSnapshot(
        updatedAtUtcMs: nowUtcMs,
        accountHash: 'anonymous',
        semesterId: '',
        weekStartDateIso: null,
        teachingWeekCount: 0,
        status: statusOverride ?? 'logged_out',
        theme: theme,
        items: const <UnifiedScheduleItem>[],
      );
    }

    final accountHash = CacheStorage.accountHash(trimmedAccount);
    final items = UnifiedScheduleEngine.buildItems(
      timetable: timetable,
      activities: activities,
      myActivities: myActivities,
      enrolledActivityIds: enrolledActivityIds,
      enrolledCareerLectures: enrolledCareerLectures,
      customItems: customItems,
    );

    final status = statusOverride ??
        ((timetable == null && items.isEmpty) ? 'unsynced' : 'ready');

    final weekStart = timetable?.weekStartDate;
    return ScheduleWidgetSnapshot(
      updatedAtUtcMs: nowUtcMs,
      accountHash: accountHash,
      semesterId: timetable?.semesterId ?? '',
      weekStartDateIso: weekStart == null ? null : formatYmdDash(weekStart),
      teachingWeekCount: timetable?.teachingWeekCount ?? 0,
      status: status,
      theme: theme,
      items: items,
    );
  }

  /// 从本地缓存聚合当前账号日程，生成快照、落盘并通知小组件桥接。
  Future<ScheduleWidgetSnapshot> refreshFromLocalStorage({
    String? account,
    String? semesterId,
    List<CareerLecture> enrolledCareerLectures = const <CareerLecture>[],
    Set<String> enrolledActivityIds = const <String>{},
    String? statusOverride,
    WidgetThemeConfig? themeOverride,
    bool syncBridge = true,
  }) async {
    final targetAccount = (account ?? CacheStorage.activeAccount ?? '').trim();
    if (targetAccount.isEmpty) {
      final loggedOut = buildSnapshot(
        account: null,
        statusOverride: statusOverride ?? 'logged_out',
        themeOverride: themeOverride,
      );
      await persistSnapshot(loggedOut, syncBridge: syncBridge);
      return loggedOut;
    }

    TimetableSnapshot? timetable;
    final resolvedSemester = _resolveSemesterId(targetAccount, semesterId);
    if (resolvedSemester.isNotEmpty) {
      timetable =
          _timetableStorage.loadEntry(targetAccount, resolvedSemester)?.snapshot;
    }
    final customItems = _timetableStorage.loadCustomItems(targetAccount);

    final activityStore = ActivityLocalStore(
      baseDir: dataDir,
      account: targetAccount,
    );
    final activityCache = activityStore.readCache();

    final snapshot = buildSnapshot(
      account: targetAccount,
      timetable: timetable,
      activities: activityCache.activities,
      myActivities: activityCache.myActivities,
      enrolledActivityIds: enrolledActivityIds,
      enrolledCareerLectures: <String, CareerLecture>{
        for (final lecture in activityStore.readEnrolledLectures()) lecture.id: lecture,
        for (final lecture in enrolledCareerLectures) lecture.id: lecture,
      }.values.toList(),
      customItems: customItems,
      statusOverride: statusOverride,
      themeOverride: themeOverride,
    );

    await persistSnapshot(snapshot, syncBridge: syncBridge);
    return snapshot;
  }

  String _resolveSemesterId(String account, String? preferredSemesterId) {
    final preferred = (preferredSemesterId ?? '').trim();
    if (preferred.isNotEmpty) {
      final entry = _timetableStorage.loadEntry(account, preferred);
      if (entry?.snapshot != null) return preferred;
    }

    final semesters = _timetableStorage.loadSemesters(account);
    final cachedIds = _timetableStorage.cachedSemesterIds(account);
    final candidateIds = <String>[
      if (preferred.isNotEmpty) preferred,
      for (final s in semesters)
        if (s.id.trim().isNotEmpty) s.id.trim(),
      for (final id in cachedIds)
        if (id.trim().isNotEmpty) id.trim(),
    ];

    final seen = <String>{};
    final nowUtc = _clock().toUtc();
    final nowWall = beijingWallClock(nowUtc);
    final y = nowWall.year;
    final m = nowWall.month;
    final currentOrderCandidates = m >= 8
        ? <String>{'$y-${y + 1}-1', '${y - 1}-$y-3', '${y - 1}-$y-2'}
        : m == 7
            ? <String>{'${y - 1}-$y-3', '${y - 1}-$y-2', '${y - 1}-$y-1'}
            : m == 1
                ? <String>{'${y - 1}-$y-1', '${y - 2}-${y - 1}-2'}
                : <String>{'${y - 1}-$y-2', '${y - 1}-$y-1'};

    String? bestId;
    int bestRank = -1;
    DateTime? bestRefresh;

    for (final id in candidateIds) {
      if (!seen.add(id)) continue;
      final entry = _timetableStorage.loadEntry(account, id);
      final snap = entry?.snapshot;
      if (snap == null) continue;

      int rank = 1;
      if (snap.currentWeekAt(nowWall) != null) {
        rank = 5;
      } else if (currentOrderCandidates.contains(id) &&
          (snap.weekStartDate != null || snap.courses.isNotEmpty)) {
        rank = 4;
      } else if (snap.weekStartDate != null && snap.courses.isNotEmpty) {
        rank = 3;
      } else if (snap.weekStartDate != null) {
        rank = 2;
      }

      final refreshAt = entry?.lastRefreshAt ?? snap.fetchedAt;
      if (bestId == null ||
          rank > bestRank ||
          (rank == bestRank &&
              bestRefresh != null &&
              refreshAt.isAfter(bestRefresh))) {
        bestId = id;
        bestRank = rank;
        bestRefresh = refreshAt;
      }
    }

    if (bestId != null) return bestId;
    if (preferred.isNotEmpty) return preferred;
    if (semesters.isNotEmpty) return semesters.first.id;
    if (cachedIds.isNotEmpty) return cachedIds.first;
    return '';
  }

  /// 原子写入 `widget_snapshot.json`（主数据目录 + macOS Group Container）。
  Future<void> persistSnapshot(
    ScheduleWidgetSnapshot snapshot, {
    bool syncBridge = true,
  }) async {
    final payload = snapshot.toJson();
    CacheStorage.atomicWriteJson(primarySnapshotPath, payload);

    final groupPath = macOsGroupSnapshotPath;
    if (groupPath != null) {
      try {
        final parent = Directory(p.dirname(groupPath));
        if (!parent.existsSync()) {
          parent.createSync(recursive: true);
        }
        CacheStorage.atomicWriteJson(groupPath, payload);
      } catch (e) {
        _logger.debug('写入 macOS App Group 快照跳过: $e');
      }
    }

    if (syncBridge) {
      await _bridge.syncSnapshot(snapshot);
    }
  }

  /// 读取已落盘的 `widget_snapshot.json`。
  ScheduleWidgetSnapshot? loadPersistedSnapshot() {
    try {
      final raw = CacheStorage.readTextWithRecovery(
        primarySnapshotPath,
        validator: (text) {
          try {
            final d = jsonDecode(text);
            return d is Map && d['schemaVersion'] != null;
          } catch (_) {
            return false;
          }
        },
      );
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return ScheduleWidgetSnapshot.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  /// 退出登录时重置小组件快照为 logged_out 并通知原生端清除。
  Future<ScheduleWidgetSnapshot> clearOnLogout({
    WidgetThemeConfig? themeOverride,
    bool syncBridge = true,
  }) async {
    final snapshot = buildSnapshot(
      account: null,
      statusOverride: 'logged_out',
      themeOverride: themeOverride,
    );
    await persistSnapshot(snapshot, syncBridge: false);
    if (syncBridge) {
      await _bridge.clearSnapshot();
    }
    return snapshot;
  }
}
