import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/service/schedule/schedule_reminder_models.dart';
import 'package:grademonitor/backend/service/schedule/schedule_reminder_service.dart';
import 'package:grademonitor/backend/service/schedule/schedule_widget_bridge.dart';
import 'package:grademonitor/backend/service/schedule/unified_schedule.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/notification_center.dart';
import 'package:grademonitor/core/service/notification_service.dart';
import 'package:path/path.dart' as p;

UnifiedScheduleItem _makeItem({
  String source = 'timetable',
  String sourceId = 'c1',
  ScheduleItemKind kind = ScheduleItemKind.course,
  String title = '高等数学',
  String location = '明德主楼101',
  required DateTime startUtc,
  DateTime? endUtc,
}) {
  final end = endUtc ?? startUtc.add(const Duration(minutes: 90));
  final bStart = startUtc.toUtc().add(const Duration(hours: 8));
  final bEnd = end.toUtc().add(const Duration(hours: 8));
  String two(int v) => v.toString().padLeft(2, '0');
  final dateIso = '${bStart.year}-${two(bStart.month)}-${two(bStart.day)}';
  final startText = '${two(bStart.hour)}:${two(bStart.minute)}';
  final endText = '${two(bEnd.hour)}:${two(bEnd.minute)}';
  return UnifiedScheduleItem(
    id: '$source:$sourceId:$startText',
    sourceId: sourceId,
    source: source,
    kind: kind,
    title: title,
    location: location,
    dateIso: dateIso,
    teachingWeek: 1,
    weekday: bStart.weekday,
    startTimeText: startText,
    endTimeText: endText,
    startUtcMs: startUtc.millisecondsSinceEpoch,
    endUtcMs: end.millisecondsSinceEpoch,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('schedule_reminder_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    NotificationCenter.debugFilePath = p.join(tempDir.path, 'nc.json');
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    NotificationCenter.debugFilePath = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('日程通知只显示名称和地点，空地点显示待定', () {
    final copy = ScheduleReminderCopy.build(itemTitle: ' 夜间观测 ', location: '天文台');
    expect(copy.title, '夜间观测 即将开始');
    expect(copy.body, '地点：天文台');
    expect(ScheduleReminderCopy.build(itemTitle: '秋招讲座', location: '').body, '地点：待定');
  });

  test('四类日程默认提前20分钟交给原生端，重启后不重复投递', () async {
    final settings = SettingsStorage.defaultSettings..['notify_mode']='简洁';
    expect(settings['schedule_reminder_enabled'], isTrue);
    expect(settings['schedule_reminder_lead_minutes'], 20);
    var now = DateTime.utc(2027,1,1,1);
    final start = now.add(const Duration(hours: 1));
    final items = [
      for(final kind in ScheduleItemKind.values)
        _makeItem(kind:kind, source:kind.name, title:kind.name, startUtc:start),
    ];
    var pending = <Map>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ScheduleWidgetBridge.defaultChannel, (call) async {
      if(call.method == 'scheduleNativeReminders'){
        pending = (call.arguments['reminders'] as List).cast<Map>();
        return pending.map((e)=>e['instanceId']).toList();
      }
      if(call.method == 'cancelAllScheduleReminders') pending=[];
      return null;
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(ScheduleWidgetBridge.defaultChannel,null));
    final local = <String>[];
    ScheduleReminderService service()=> ScheduleReminderService(
      clock:()=>now, dataDir:tempDir.path,settingsLoader:()=>settings,
      enabledForwarderChannels:()=>{},
      localSender:({required title,required message,required notificationId,required payload})async{
        local.add('$title|$message');
        return true;
      },
      localCanceller:(_)async{},
      notificationCenterRecorder:({required title,required message,required payload,required at}){},
    );
    Future<void> sync() async {
      await service().reconcileAndCheck(account:'a',items:items);
    }
    await sync();
    expect(pending,hasLength(4));
    for(final row in pending){
      expect(row['title'],'${row['route']} 即将开始');
      expect(row['body'],'地点：明德主楼101');
      expect(row['triggerAtUtcMs'],start.subtract(const Duration(minutes:20)).millisecondsSinceEpoch);
    }
    settings['schedule_reminder_activity_enabled']=false;
    await sync();
    expect(pending.map((e)=>e['route']),unorderedEquals(['course','lecture','custom']));
    now=start.subtract(const Duration(minutes:20));
    await sync();
    expect(local,isEmpty);
    expect(pending,isEmpty);
    settings['schedule_reminder_enabled']=false;
    await sync();
    expect(pending,isEmpty);
  });

  test('提前时间改长后已进入提醒窗口，立即补发一次', () async {
    var lead=5;
    final now=DateTime.utc(2027,1,1);
    final local=<String>[];
    final service=ScheduleReminderService(clock:()=>now,dataDir:tempDir.path,
      settingsLoader:()=>{'schedule_reminder_lead_minutes':lead},
      enabledForwarderChannels:()=>{},
      localSender:({required title,required message,required notificationId,required payload})async{
        local.add('$title|$message');
        return true;
      },
      notificationCenterRecorder:({required title,required message,required payload,required at}){},
    );
    final item=_makeItem(startUtc:now.add(const Duration(minutes:15)));
    await service.reconcileAndCheck(account:'a',items:[item]);
    expect(local,isEmpty);
    lead=20;
    await service.reconcileAndCheck(account:'a',items:[item]);
    await service.reconcileAndCheck(account:'a',items:[item]);
    expect(local,['高等数学 即将开始|地点：明德主楼101']);
  });

  group('ScheduleReminderService', () {
    test('supports leadMinutes 0..1440, near-start immediate send, and never backfills started items', () async {
      // 2026-09-07 07:50 Beijing = 2026-09-06 23:50 UTC
      var now = DateTime.utc(2026, 9, 6, 23, 50);
      final localSent = <({String title, String message, int id})>[];
      final ncSent = <String>[];

      final service = ScheduleReminderService(
        clock: () => now,
        dataDir: tempDir.path,
        bridge: ScheduleWidgetBridge(),
        settingsLoader: () => {
          'schedule_reminder_enabled': true,
          'schedule_reminder_lead_minutes': 20,
          'schedule_reminder_course_enabled': true,
          'schedule_reminder_lecture_enabled': true,
          'schedule_reminder_custom_enabled': true,
          'notify_mode': '详细',
          'work_mode': 'full',
        },
        localSender: ({
          required String title,
          required String message,
          required int notificationId,
          required String payload,
        }) async {
          localSent.add((title: title, message: message, id: notificationId));
          return true;
        },
        localCanceller: (_) async {},
        enabledForwarderChannels: () => const <String>{},
        notificationCenterRecorder: ({
          required String title,
          required String message,
          required Map<String, dynamic> payload,
          required DateTime at,
        }) {
          ncSent.add('$title|$message');
        },
      );

      // Item 1: starts at 08:00 Beijing (10 min away -> within 20m lead -> near-start!)
      final nearStart = _makeItem(
        sourceId: 'near',
        title: '高数',
        startUtc: DateTime.utc(2026, 9, 7, 0, 0),
      );
      // Item 2: started at 07:30 Beijing (already started -> must NOT backfill!)
      final alreadyStarted = _makeItem(
        sourceId: 'past',
        title: '早读',
        startUtc: DateTime.utc(2026, 9, 6, 23, 30),
      );

      final state = await service.reconcileAndCheck(
        account: '20240001',
        items: [nearStart, alreadyStarted],
      );

      expect(localSent.length, 1);
      expect(localSent.first.id, greaterThanOrEqualTo(NotificationService.scheduleNotificationIdMin));
      expect(localSent.first.id, lessThanOrEqualTo(NotificationService.scheduleNotificationIdMax));
      expect(ncSent.length, 1);
      expect(state.records.length, 1);

      // Re-running at 07:55 Beijing does not duplicate
      now = DateTime.utc(2026, 9, 6, 23, 55);
      await service.reconcileAndCheck(
        account: '20240001',
        items: [nearStart],
      );
      expect(localSent.length, 1);
    });

    test('retries only failed forwarder channels without re-sending succeeded ones', () async {
      var now = DateTime.utc(2026, 9, 6, 23, 45); // 07:45 Beijing
      var localCount = 0;
      var ncCount = 0;
      final attemptedForwarders = <Set<String>>[];
      var barkShouldSucceed = false;

      final service = ScheduleReminderService(
        clock: () => now,
        dataDir: tempDir.path,
        bridge: ScheduleWidgetBridge(),
        settingsLoader: () => {
          'schedule_reminder_enabled': true,
          'schedule_reminder_lead_minutes': 20,
          'notify_mode': '详细',
          'work_mode': 'full',
        },
        localSender: ({
          required String title,
          required String message,
          required int notificationId,
          required String payload,
        }) async {
          localCount++;
          return true;
        },
        localCanceller: (_) async {},
        enabledForwarderChannels: () => const {'bark', 'meow'},
        forwarderSender: ({
          required String title,
          required String message,
          required String ntfyMessage,
          required Set<String> channels,
        }) async {
          attemptedForwarders.add(channels);
          return {
            if (channels.contains('bark')) 'bark': barkShouldSucceed,
            if (channels.contains('meow')) 'meow': true,
          };
        },
        notificationCenterRecorder: ({
          required String title,
          required String message,
          required Map<String, dynamic> payload,
          required DateTime at,
        }) {
          ncCount++;
        },
      );

      final item = _makeItem(
        sourceId: 'retry-item',
        startUtc: DateTime.utc(2026, 9, 7, 0, 0), // 08:00 Beijing
      );

      // Tick 1: local, nc, meow succeed; bark fails
      await service.reconcileAndCheck(account: '20240001', items: [item]);
      expect(localCount, 1);
      expect(ncCount, 1);
      expect(attemptedForwarders.last, {'bark', 'meow'});

      // Tick 2: bark succeeds now; ONLY bark is retried!
      barkShouldSucceed = true;
      now = DateTime.utc(2026, 9, 6, 23, 50);
      await service.reconcileAndCheck(account: '20240001', items: [item]);
      expect(localCount, 1);
      expect(ncCount, 1);
      expect(attemptedForwarders.last, {'bark'});
    });

    test('respects view-only mode, metadata update without resend, rescheduling, transient sync failure, and account isolation', () async {
      var now = DateTime.utc(2026, 9, 6, 23, 0); // 07:00 Beijing
      var workMode = 'view';
      var leadMinutes = 20;
      var localCount = 0;
      final cancelledIds = <int>[];

      final service = ScheduleReminderService(
        clock: () => now,
        dataDir: tempDir.path,
        bridge: ScheduleWidgetBridge(),
        settingsLoader: () => {
          'schedule_reminder_enabled': true,
          'schedule_reminder_lead_minutes': leadMinutes,
          'notify_mode': '详细',
          'work_mode': workMode,
        },
        localSender: ({
          required String title,
          required String message,
          required int notificationId,
          required String payload,
        }) async {
          localCount++;
          return true;
        },
        localCanceller: (id) async {
          cancelledIds.add(id);
        },
        enabledForwarderChannels: () => const <String>{},
        notificationCenterRecorder: ({
          required String title,
          required String message,
          required Map<String, dynamic> payload,
          required DateTime at,
        }) {},
      );

      final item = _makeItem(
        sourceId: 'c1',
        title: '数据结构',
        location: '101',
        startUtc: DateTime.utc(2026, 9, 7, 0, 0), // 08:00 Beijing
      );

      // Move to 07:45 Beijing in view-only mode -> must NOT deliver
      now = DateTime.utc(2026, 9, 6, 23, 45);
      await service.reconcileAndCheck(account: 'accA', items: [item]);
      expect(localCount, 0);

      // Switch to full mode -> delivers once
      workMode = 'full';
      await service.reconcileAndCheck(account: 'accA', items: [item]);
      expect(localCount, 1);

      // Update location only -> updates record without re-sending
      final updatedMeta = _makeItem(
        sourceId: 'c1',
        title: '数据结构',
        location: '202',
        startUtc: DateTime.utc(2026, 9, 7, 0, 0),
      );
      final afterMeta = await service.reconcileAndCheck(
        account: 'accA',
        items: [updatedMeta],
      );
      expect(localCount, 1);
      expect(afterMeta.records.values.first.location, '202');

      // Reschedule leadMinutes to 5m (07:55 Beijing, which is in the future from 07:45)
      leadMinutes = 5;
      final rescheduled = await service.reconcileAndCheck(
        account: 'accA',
        items: [updatedMeta],
      );
      expect(rescheduled.records.values.first.isChannelSent('local'), isFalse);

      // Transient failed empty sync does NOT cancel valid reminder
      final afterFail = await service.reconcileAndCheck(
        account: 'accA',
        items: const [],
        syncSucceeded: false,
      );
      expect(afterFail.records.values.first.cancelled, isFalse);
      expect(cancelledIds, isEmpty);

      // Account B is isolated from Account A
      final accBState = await service.reconcileAndCheck(
        account: 'accB',
        items: const [],
      );
      expect(accBState.records, isEmpty);

      // Logout / switch cancels Account A pending reminders immediately
      await service.cancelPendingForAccount('accA');
      expect(cancelledIds.length, 1);
      final accAAfterLogout = service.loadState(CacheStorage.accountHash('accA'));
      expect(accAAfterLogout.records.values.first.cancelled, isTrue);
    });
  });
}
