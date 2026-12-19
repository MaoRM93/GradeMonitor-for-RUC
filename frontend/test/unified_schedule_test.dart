import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/activities/activity_models.dart';
import 'package:grademonitor/backend/service/activities/activity_store.dart';
import 'package:grademonitor/backend/service/career_lectures/career_lecture_models.dart';
import 'package:grademonitor/backend/service/schedule/schedule_widget_bridge.dart';
import 'package:grademonitor/backend/service/schedule/unified_schedule.dart';
import 'package:grademonitor/backend/service/schedule/unified_schedule_service.dart';
import 'package:grademonitor/backend/service/timetable/timetable_models.dart';
import 'package:grademonitor/backend/service/timetable/timetable_time.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('unified_schedule_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.setActiveAccount(null);
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    CacheStorage.setActiveAccount(null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('UnifiedScheduleEngine', () {
    test('expands normal, single/double/non-continuous weeks, explicitDate, makeup, and excludes cancelled', () {
      final week1Monday = wallDateTime(2026, 9, 7, 0, 0); // Monday
      final snapshot = TimetableSnapshot(
        semesterId: '2026-2027-1',
        fetchedAt: DateTime.utc(2026, 9, 1),
        weekStartDate: week1Monday,
        teachingWeekCount: 16,
        courses: [
          TimetableCourse(
            id: 'c-normal',
            kcName: '高等数学',
            weekday: 1,
            startTime: wallDateTime(2026, 9, 7, 8, 0),
            endTime: wallDateTime(2026, 9, 7, 9, 45),
            weeks: const {1, 3, 5}, // non-continuous odd weeks
            campus: '中关村',
            classroom: '明德主楼101',
            teacher: '张老师',
          ),
          TimetableCourse(
            id: 'c-cancelled',
            kcName: '线性代数',
            weekday: 2,
            startTime: wallDateTime(2026, 9, 8, 10, 10),
            endTime: wallDateTime(2026, 9, 8, 11, 55),
            weeks: const {1, 2},
            statusText: '停课',
          ),
          TimetableCourse(
            id: 'c-makeup',
            kcName: '线性代数',
            weekday: 6,
            explicitDate: wallDateTime(2026, 9, 12, 0, 0),
            startTime: wallDateTime(2026, 9, 12, 14, 0),
            endTime: wallDateTime(2026, 9, 12, 15, 45),
            statusText: '补课',
            fromAdjustment: true,
            classroom: '求是楼202',
          ),
          TimetableCourse(
            id: 'c-out-of-term',
            kcName: '考前辅导',
            explicitDate: wallDateTime(2026, 8, 31, 0, 0), // before week 1
            startTime: wallDateTime(2026, 8, 31, 9, 0),
            endTime: wallDateTime(2026, 8, 31, 10, 30),
          ),
        ],
      );

      final items = UnifiedScheduleEngine.buildItems(timetable: snapshot);

      // 3 weeks of 高等数学 + 1 makeup + 1 out-of-term; cancelled excluded
      expect(items.length, 5);
      expect(items.any((e) => e.sourceId == 'c-cancelled'), isFalse);

      final mathItems =
          items.where((e) => e.sourceId == 'c-normal').toList();
      expect(mathItems.map((e) => e.teachingWeek).toList(), [1, 3, 5]);
      expect(mathItems.first.dateIso, '2026-09-07');
      expect(mathItems.first.startTimeText, '08:00');
      expect(mathItems.first.endTimeText, '09:45');
      expect(mathItems.first.location, '中关村 明德主楼101');
      // 2026-09-07 08:00 Beijing = 2026-09-07 00:00 UTC
      expect(
        mathItems.first.startUtcMs,
        DateTime.utc(2026, 9, 7, 0, 0).millisecondsSinceEpoch,
      );

      final makeup = items.firstWhere((e) => e.sourceId == 'c-makeup');
      expect(makeup.isMakeup, isTrue);
      expect(makeup.isAdjusted, isTrue);
      expect(makeup.teachingWeek, 1);
      expect(makeup.dateIso, '2026-09-12');

      // Out-of-term date must have teachingWeek == null (never 0 or negative)
      final outOfTerm = items.firstWhere((e) => e.sourceId == 'c-out-of-term');
      expect(outOfTerm.teachingWeek, isNull);
    });

    test('supports cross-midnight courses and all-day custom items', () {
      final week1Monday = wallDateTime(2026, 9, 7, 0, 0);
      final snapshot = TimetableSnapshot(
        semesterId: '2026-2027-1',
        fetchedAt: DateTime.utc(2026, 9, 1),
        weekStartDate: week1Monday,
        teachingWeekCount: 16,
        courses: [
          TimetableCourse(
            id: 'c-overnight',
            kcName: '天文观测实验',
            weekday: 1,
            startTime: wallDateTime(2026, 9, 7, 23, 0),
            endTime: wallDateTime(2026, 9, 7, 0, 30),
            weeks: const {1},
          ),
        ],
      );

      final custom = [
        CustomScheduleItem(
          id: 'cust-allday',
          title: '校运会',
          start: wallDateTime(2026, 9, 10, 0, 0),
          end: wallDateTime(2026, 9, 10, 23, 59),
          location: '操场',
        ),
        CustomScheduleItem(
          id: 'cust-weekly',
          title: '组会',
          start: wallDateTime(2026, 9, 8, 19, 0),
          end: wallDateTime(2026, 9, 8, 20, 30),
          weeks: const [1, 2],
        ),
      ];

      final items = UnifiedScheduleEngine.buildItems(
        timetable: snapshot,
        customItems: custom,
      );

      final overnight = items.firstWhere((e) => e.sourceId == 'c-overnight');
      expect(overnight.isCrossMidnight, isTrue);
      expect(overnight.startTimeText, '23:00');
      expect(overnight.endTimeText, '00:30');
      expect(
        overnight.endUtcMs - overnight.startUtcMs,
        const Duration(minutes: 90).inMilliseconds,
      );

      final allDay = items.firstWhere((e) => e.sourceId == 'cust-allday');
      expect(allDay.isAllDay, isTrue);
      expect(allDay.teachingWeek, 1);

      final weekly = items.where((e) => e.sourceId == 'cust-weekly').toList();
      expect(weekly.length, 2);
      expect(weekly.map((e) => e.dateIso).toList(), ['2026-09-08', '2026-09-15']);
    });

    test('includes ONLY registered/enrolled activities & career lectures, never unjoined', () {
      final start = DateTime.utc(2026, 9, 9, 6, 0); // 14:00 Beijing
      final end = DateTime.utc(2026, 9, 9, 8, 0);

      final activities = [
        SchoolActivity(
          aid: 'a-joined',
          name: '已报名志愿活动',
          startTime: start,
          endTime: end,
          registered: true,
        ),
        SchoolActivity(
          aid: 'a-enrolled-via-set',
          name: '名单内活动',
          startTime: start,
          endTime: end,
          registered: false,
        ),
        SchoolActivity(
          aid: 'a-bookmarked-only',
          name: '仅收藏未报名活动',
          startTime: start,
          endTime: end,
          registered: false,
          registrationState: RegistrationState.available,
        ),
      ];

      final enrolledLectures = [
        CareerLecture(
          id: 'lec-1',
          title: '秋招求职讲座',
          startTime: start,
          endTime: end,
          location: '就业中心419',
        ),
      ];

      final items = UnifiedScheduleEngine.buildItems(
        activities: activities,
        enrolledActivityIds: const {'a-enrolled-via-set'},
        enrolledCareerLectures: enrolledLectures,
      );

      expect(items.map((e) => e.sourceId).toSet(), {
        'a-joined',
        'a-enrolled-via-set',
        'lec-1',
      });
      expect(items.any((e) => e.sourceId == 'a-bookmarked-only'), isFalse);
    });

    test('deduplicates by source + sourceId + startUtcMs + endUtcMs, never by title alone', () {
      final start = DateTime.utc(2026, 9, 9, 6, 0);
      final end = DateTime.utc(2026, 9, 9, 8, 0);

      final items = UnifiedScheduleEngine.buildItems(
        activities: [
          SchoolActivity(
            aid: 'a-1',
            name: '同名活动',
            startTime: start,
            endTime: end,
            registered: true,
          ),
          // Duplicate of exact same source + sourceId + start/end
          SchoolActivity(
            aid: 'a-1',
            name: '同名活动',
            startTime: start,
            endTime: end,
            registered: true,
          ),
          // Different aid with same title at same time -> MUST be kept
          SchoolActivity(
            aid: 'a-2',
            name: '同名活动',
            startTime: start,
            endTime: end,
            registered: true,
          ),
        ],
        enrolledCareerLectures: [
          // Different source with same title at same time -> MUST be kept
          CareerLecture(
            id: 'a-1',
            title: '同名活动',
            startTime: start,
            endTime: end,
          ),
        ],
      );

      expect(items.length, 3);
    });
  });

  group('UnifiedScheduleService & ScheduleWidgetBridge', () {
    test('persists widget_snapshot.json atomically without sensitive fields and handles logged_out', () async {
      final storage = TimetableStorage(rootDir: p.join(tempDir.path, 'tt'));
      final service = UnifiedScheduleService(
        dataDir: tempDir.path,
        writeMacOsGroupContainer: false,
        clock: () => DateTime.utc(2026, 9, 7, 1, 0),
        timetableStorage: storage,
      );

      final loggedOut = await service.clearOnLogout(
        themeOverride: WidgetThemeConfig.fromAppTheme(
          preset: ThemePreset.rucRed,
          mode: 'light',
        ),
      );
      expect(loggedOut.status, 'logged_out');
      expect(loggedOut.accountHash, 'anonymous');
      expect(loggedOut.items, isEmpty);

      final loaded = service.loadPersistedSnapshot();
      expect(loaded, isNotNull);
      expect(loaded!.schemaVersion, 1);
      expect(loaded.status, 'logged_out');

      // Now build ready snapshot for an account
      const account = '20240001';
      storage.saveSemesters(account, const [
        Semester(id: '2026-2027-1', name: '2026-2027学年第一学期'),
      ]);
      storage.saveEntry(
        account,
        '2026-2027-1',
        TimetableCacheEntry(
          snapshot: TimetableSnapshot(
            semesterId: '2026-2027-1',
            fetchedAt: DateTime.utc(2026, 9, 1),
            weekStartDate: wallDateTime(2026, 9, 7, 0, 0),
            teachingWeekCount: 16,
            courses: [
              TimetableCourse(
                id: 'c1',
                kcName: '数据结构',
                weekday: 1,
                startTime: wallDateTime(2026, 9, 7, 8, 0),
                endTime: wallDateTime(2026, 9, 7, 9, 45),
                weeks: const {1},
              ),
            ],
          ),
        ),
      );

      final ready = await service.refreshFromLocalStorage(
        account: account,
        themeOverride: WidgetThemeConfig.fromAppTheme(
          preset: ThemePreset.glacierBlue,
          mode: 'dark',
        ),
      );
      expect(ready.status, 'ready');
      expect(ready.accountHash, isNot(account));
      expect(ready.items.length, 1);
      expect(ready.theme.preset, 'glacier_blue');
      expect(ready.theme.mode, 'dark');

      final rawJson = File(service.primarySnapshotPath).readAsStringSync();
      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      expect(decoded.containsKey('password'), isFalse);
      expect(decoded.containsKey('cookie'), isFalse);
      expect(decoded.containsKey('token'), isFalse);
      expect(decoded.containsKey('grades'), isFalse);
      expect(rawJson.contains(account), isFalse);
    });

    test('个人讲座报名可跨启动恢复，取消报名后移除，账号互相隔离', () async {
      final store = ActivityLocalStore(baseDir:tempDir.path,account:'account1');
      final start = DateTime.utc(DateTime.now().year + 1, 6, 1, 2);
      final lecture = CareerLecture(id:'l1',title:'职业讲座',startTime:start,location:'教室');
      expect(store.setEnrolledLecture('l1',lecture),isTrue);
      Future<ScheduleWidgetSnapshot> read(String user) =>
        UnifiedScheduleService(dataDir:tempDir.path,writeMacOsGroupContainer:false)
          .refreshFromLocalStorage(account:user,syncBridge:false);
      final item=(await read('account1')).items.single;
      expect(item.kind,ScheduleItemKind.lecture);
      expect(item.startUtcMs,start.millisecondsSinceEpoch,);
      expect(item.location,'教室');
      expect((await read('account2')).items,isEmpty);
      expect(store.setEnrolledLecture('l1',null),isTrue);
      expect((await read('account1')).items,isEmpty);
    });

    test('ScheduleWidgetBridge handles MissingPluginException gracefully', () async {
      final bridge = ScheduleWidgetBridge();
      final snapshot = ScheduleWidgetSnapshot(
        updatedAtUtcMs: 1000,
        accountHash: 'anonymous',
        status: 'logged_out',
        theme: WidgetThemeConfig.fromAppTheme(preset: ThemePreset.rucRed),
      );
      await bridge.syncSnapshot(snapshot);
      await bridge.clearSnapshot();
      await bridge.scheduleNativeReminders(const []);
      await bridge.cancelNativeReminders();
      await bridge.setDesktopWidgetEnabled(true);
      expect(await bridge.isDesktopWidgetEnabled(), isFalse);
    });

    test('refreshFromLocalStorage resolves active cached semester when newer semester is uncached and includes custom items', () async {
      final storage = TimetableStorage(rootDir: p.join(tempDir.path, 'timetable'));
      const account = '20240002';
      // 2026-2027-3 is listed first (newest), but only 2026-2027-1 is cached & active.
      storage.saveSemesters(account, const [
        Semester(id: '2026-2027-3', name: '2026-2027学年国际小学期'),
        Semester(id: '2026-2027-1', name: '2026-2027学年秋季学期'),
      ]);
      storage.saveEntry(
        account,
        '2026-2027-1',
        TimetableCacheEntry(
          snapshot: TimetableSnapshot(
            semesterId: '2026-2027-1',
            fetchedAt: DateTime.utc(2026, 9, 1),
            weekStartDate: wallDateTime(2026, 9, 7, 0, 0),
            teachingWeekCount: 16,
            courses: const [],
          ),
        ),
      );
      storage.upsertCustomItem(
        account,
        CustomScheduleItem(
          id: 'custom-1',
          title: '新建个人日程',
          start: wallDateTime(2026, 12, 18, 19, 0),
          end: wallDateTime(2026, 12, 18, 20, 0),
          location: '图书馆',
          weeks: const [15],
        ),
      );

      final service = UnifiedScheduleService(
        dataDir: tempDir.path,
        writeMacOsGroupContainer: false,
        clock: () => DateTime.utc(2026, 12, 18, 8, 0),
        timetableStorage: storage,
      );

      final snap = await service.refreshFromLocalStorage(account: account);
      expect(snap.status, 'ready');
      expect(snap.semesterId, '2026-2027-1');
      expect(snap.items.length, 1);
      expect(snap.items.first.kind, ScheduleItemKind.custom);
      expect(snap.items.first.title, '新建个人日程');
      expect(snap.items.first.dateIso, '2026-12-18');
      expect(snap.items.first.teachingWeek, 15);
    });
  });
}
