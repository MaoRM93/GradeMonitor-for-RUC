/// 日程开始前提醒引擎：
/// - 基于可注入时钟与北京时间墙上/UTC 时刻调度
/// - 按账号哈希持久化至 `schedule_reminders_<accountHash>.json`
/// - 按渠道（local / notificationCenter / bark / meow / ntfy）独立追踪投递与重试
/// - 支持仅查看模式、近开始一次性补发、已开始不补发、账号切换/登出即刻撤回
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/logger/app_logger.dart';
import '../../../core/service/notification_service.dart';
import '../../storage/cache_storage.dart';
import '../../storage/notification_center.dart';
import '../../storage/settings_storage.dart';
import '../forwarder_service.dart';
import 'schedule_reminder_models.dart';
import 'schedule_widget_bridge.dart';
import 'unified_schedule.dart';

typedef ReminderClock = DateTime Function();

typedef LocalReminderSender = Future<bool> Function({
  required String title,
  required String message,
  required int notificationId,
  required String payload,
});

typedef LocalReminderCanceller = Future<void> Function(int notificationId);

typedef ForwarderReminderSender = Future<Map<String, bool>> Function({
  required String title,
  required String message,
  required String ntfyMessage,
  required Set<String> channels,
});

typedef NotificationCenterRecorder = void Function({
  required String title,
  required String message,
  required Map<String, dynamic> payload,
  required DateTime at,
});

class ScheduleReminderService {
  ScheduleReminderService({
    ReminderClock? clock,
    String? dataDir,
    ScheduleWidgetBridge? bridge,
    Map<String, dynamic> Function()? settingsLoader,
    LocalReminderSender? localSender,
    LocalReminderCanceller? localCanceller,
    ForwarderReminderSender? forwarderSender,
    Set<String> Function()? enabledForwarderChannels,
    NotificationCenterRecorder? notificationCenterRecorder,
  })  : _clock = clock ?? DateTime.now,
        _dataDirOverride = dataDir,
        _bridge = bridge ?? ScheduleWidgetBridge.instance,
        _settingsLoader = settingsLoader ?? SettingsStorage.loadSettings,
        _localSender = localSender ?? _defaultLocalSender,
        _localCanceller = localCanceller ?? _defaultLocalCanceller,
        _forwarderSender = forwarderSender ?? _defaultForwarderSender,
        _enabledForwarderChannels =
            enabledForwarderChannels ?? ForwarderService.enabledConfiguredChannels,
        _notificationCenterRecorder =
            notificationCenterRecorder ?? _defaultNotificationCenterRecorder;

  static final AppLogger _logger = AppLogger('backend.schedule.reminder');

  final ReminderClock _clock;
  final String? _dataDirOverride;
  final ScheduleWidgetBridge _bridge;
  final Map<String, dynamic> Function() _settingsLoader;
  final LocalReminderSender _localSender;
  final LocalReminderCanceller _localCanceller;
  final ForwarderReminderSender _forwarderSender;
  final Set<String> Function() _enabledForwarderChannels;
  final NotificationCenterRecorder _notificationCenterRecorder;

  String get dataDir => _dataDirOverride ?? CacheStorage.getDataDir();

  String stateFilePath(String accountHash) =>
      p.join(dataDir, 'schedule_reminders_$accountHash.json');

  static Future<bool> _defaultLocalSender({
    required String title,
    required String message,
    required int notificationId,
    required String payload,
  }) async {
    await NotificationService().show(
      title,
      message,
      kind: 'schedule_reminder',
      notificationId: notificationId,
      payload: payload,
    );
    return true;
  }

  static Future<void> _defaultLocalCanceller(int notificationId) async {
    await NotificationService().cancel(notificationId);
  }

  static Future<Map<String, bool>> _defaultForwarderSender({
    required String title,
    required String message,
    required String ntfyMessage,
    required Set<String> channels,
  }) {
    return ForwarderService.sendWithResult(
      title,
      message,
      ntfyMessage: ntfyMessage,
      category: '日程',
      onlyChannels: channels,
    );
  }

  static void _defaultNotificationCenterRecorder({
    required String title,
    required String message,
    required Map<String, dynamic> payload,
    required DateTime at,
  }) {
    NotificationCenter.add(
      type: 'schedule_reminder',
      title: title,
      message: message,
      payload: payload,
      at: at,
    );
  }

  /// 读取指定账号的提醒持久化状态。
  ScheduleReminderState loadState(String accountHash) {
    final path = stateFilePath(accountHash);
    try {
      final raw = CacheStorage.readTextWithRecovery(
        path,
        validator: (text) {
          try {
            final d = jsonDecode(text);
            return d is Map && d['records'] is Map;
          } catch (_) {
            return false;
          }
        },
      );
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return ScheduleReminderState.fromJson(
            Map<String, dynamic>.from(decoded),
          );
        }
      }
    } catch (e) {
      _logger.warning('读取提醒状态失败，按空状态处理: $e');
    }
    return ScheduleReminderState(
      accountHash: accountHash,
      updatedAtUtcMs: _clock().toUtc().millisecondsSinceEpoch,
    );
  }

  void saveState(ScheduleReminderState state) {
    final dir = Directory(dataDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    CacheStorage.atomicWriteJson(stateFilePath(state.accountHash), state.toJson());
  }

  static int _parseLeadMinutes(dynamic raw) {
    final v = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}') ?? 20;
    return v.clamp(0, 1440);
  }

  static bool _isKindEnabled(
    ScheduleItemKind kind,
    Map<String, dynamic> settings,
  ) {
    return switch (kind) {
      ScheduleItemKind.course =>
        settings['schedule_reminder_course_enabled'] != false,
      ScheduleItemKind.lecture =>
        settings['schedule_reminder_lecture_enabled'] != false,
      ScheduleItemKind.custom =>
        settings['schedule_reminder_custom_enabled'] != false,
      ScheduleItemKind.activity =>
        settings['schedule_reminder_activity_enabled'] != false,
    };
  }

  /// 同步日程并立即检查/投递到期提醒，返回最新状态。
  ///
  /// - [syncSucceeded] 为 false 时（瞬时网络失败或空同步），绝不取消既有有效提醒。
  /// - 已开始或已结束的日程绝不补发。
  /// - 仅标题/地点/备注变化时，更新待发记录但不重复投递已成功渠道。
  Future<ScheduleReminderState> reconcileAndCheck({
    required String? account,
    required List<UnifiedScheduleItem> items,
    bool syncSucceeded = true,
  }) async {
    final trimmedAccount = (account ?? '').trim();
    if (trimmedAccount.isEmpty) {
      await _bridge.cancelNativeReminders();
      return ScheduleReminderState(
        accountHash: 'anonymous',
        updatedAtUtcMs: _clock().toUtc().millisecondsSinceEpoch,
      );
    }

    final accountHash = CacheStorage.accountHash(trimmedAccount);
    final nowUtcMs = _clock().toUtc().millisecondsSinceEpoch;
    final state = loadState(accountHash);
    final records = Map<String, ScheduleReminderRecord>.from(state.records);
    final settings = _settingsLoader();

    final enabled = settings['schedule_reminder_enabled'] != false;
    final leadMinutes =
        _parseLeadMinutes(settings['schedule_reminder_lead_minutes']);
    final viewOnly = (settings['work_mode'] ?? 'full').toString() == 'view';

    if (!enabled) {
      for (final entry in records.entries.toList()) {
        final rec = entry.value;
        if (!rec.cancelled && !rec.expired && rec.startUtcMs > nowUtcMs) {
          await _localCanceller(rec.notificationId);
        }
      }
      await _bridge.cancelNativeReminders();
      final nextState = ScheduleReminderState(
        accountHash: accountHash,
        updatedAtUtcMs: nowUtcMs,
        records: records,
      );
      saveState(nextState);
      return nextState;
    }

    final activeInstanceIds = <String>{};
    final nativeIds = {...state.nativeIds};

    for (final item in items) {
      if (!_isKindEnabled(item.kind, settings)) continue;

      final instanceId = ScheduleReminderRecord.buildInstanceId(
        accountHash: accountHash,
        item: item,
      );
      activeInstanceIds.add(instanceId);

      final remindAtUtcMs = item.startUtcMs - leadMinutes * 60 * 1000;
      final existing = records[instanceId];

      if (existing == null) {
        if (nowUtcMs >= item.startUtcMs) {
          // 已开始或已结束，不补发也不创建待发提醒
          continue;
        }
        records[instanceId] = ScheduleReminderRecord(
          instanceId: instanceId,
          accountHash: accountHash,
          source: item.source,
          sourceId: item.sourceId,
          kind: item.kind,
          title: item.title,
          location: item.location,
          teacher: item.teacher,
          note: item.note,
          dateIso: item.dateIso,
          startTimeText: item.startTimeText,
          startUtcMs: item.startUtcMs,
          endUtcMs: item.endUtcMs,
          scheduledAtUtcMs: remindAtUtcMs,
          leadMinutes: leadMinutes,
          notificationId:
              ScheduleReminderRecord.stableNotificationId(instanceId),
          channels: ScheduleReminderRecord.emptyChannels(),
        );
      } else {
        final timingChanged =
            (remindAtUtcMs != existing.scheduledAtUtcMs ||
                    leadMinutes != existing.leadMinutes) &&
                item.startUtcMs > nowUtcMs;

        if (timingChanged) {
          nativeIds.remove(instanceId);
          records[instanceId] = existing.copyWith(
            title: item.title,
            location: item.location,
            teacher: item.teacher,
            note: item.note,
            startUtcMs: item.startUtcMs,
            endUtcMs: item.endUtcMs,
            scheduledAtUtcMs: remindAtUtcMs,
            leadMinutes: leadMinutes,
            cancelled: false,
            expired: false,
            channels: remindAtUtcMs > nowUtcMs
                ? ScheduleReminderRecord.emptyChannels()
                : existing.channels,
          );
        } else {
          // 仅更新元数据；保留既有渠道投递状态，不重发已发送渠道
          records[instanceId] = existing.copyWith(
            title: item.title,
            location: item.location,
            teacher: item.teacher,
            note: item.note,
            cancelled: existing.cancelled && item.startUtcMs > nowUtcMs
                ? false
                : existing.cancelled,
          );
        }
      }
    }

    // 仅在同步明确成功时，才撤回已从日程中移除的未来提醒
    if (syncSucceeded) {
      for (final entry in records.entries.toList()) {
        final rec = entry.value;
        if (!activeInstanceIds.contains(entry.key) &&
            !rec.cancelled &&
            !rec.expired &&
            rec.startUtcMs > nowUtcMs) {
          records[entry.key] = rec.copyWith(cancelled: true);
          await _localCanceller(rec.notificationId);
        }
      }
    }

    // 逐条检查过期与到期投递
    for (final entry in records.entries.toList()) {
      var rec = entry.value;
      if (rec.cancelled || rec.expired || !_isKindEnabled(rec.kind, settings)) continue;

      if (nowUtcMs >= rec.startUtcMs) {
        records[entry.key] = rec.copyWith(expired: true);
        continue;
      }

      if (nowUtcMs >= rec.scheduledAtUtcMs && nowUtcMs < rec.startUtcMs) {
        if (viewOnly) {
          continue;
        }
        rec = await _dispatchRecord(
          rec,
          nowUtcMs: nowUtcMs,
          nativeScheduled: nativeIds.contains(rec.instanceId),
        );
        records[entry.key] = rec;
      }
    }

    // 清理 30 天前已结束的旧记录，避免状态文件无限膨胀
    final pruneBeforeMs =
        nowUtcMs - const Duration(days: 30).inMilliseconds;
    records.removeWhere((_, rec) => rec.endUtcMs < pruneBeforeMs);

    // 同步未来待发提醒到原生桥接
    final pendingNative = <Map<String, dynamic>>[];
    if (!viewOnly) {
      for (final rec in records.values) {
        if (rec.cancelled || rec.expired || !_isKindEnabled(rec.kind, settings)) continue;
        if (rec.scheduledAtUtcMs > nowUtcMs &&
            !rec.isChannelSent(ScheduleReminderChannel.local)) {
          final copy = ScheduleReminderCopy.build(
            itemTitle: rec.title,
            location: rec.location,
          );
          pendingNative.add(<String, dynamic>{
            'id': rec.instanceId,
            'instanceId': rec.instanceId,
            'notificationId': rec.notificationId,
            'title': copy.title,
            'body': copy.body,
            'scheduledAtUtcMs': rec.scheduledAtUtcMs,
            'triggerAtUtcMs': rec.scheduledAtUtcMs,
            'startUtcMs': rec.startUtcMs,
            'route': rec.kind.name,
            'eventId': rec.sourceId,
            'dateIso': rec.dateIso,
            'payload': 'schedule:${rec.instanceId}',
          });
        }
      }
    }
    pendingNative.sort((a, b) {
      final byTime = (a['scheduledAtUtcMs'] as int).compareTo(b['scheduledAtUtcMs'] as int);
      return byTime != 0 ? byTime : (a['id'] as String).compareTo(b['id'] as String);
    });
    final accepted = await _bridge.scheduleNativeReminders(pendingNative);

    final nextState = ScheduleReminderState(
      nativeIds: accepted ?? nativeIds.intersection(pendingNative.map((e) => e['id'] as String).toSet()),
      accountHash: accountHash,
      updatedAtUtcMs: nowUtcMs,
      records: records,
    );
    saveState(nextState);
    return nextState;
  }

  Future<ScheduleReminderRecord> _dispatchRecord(
    ScheduleReminderRecord rec, {
    required int nowUtcMs,
    required bool nativeScheduled,
  }) async {
    final copy = ScheduleReminderCopy.build(
            itemTitle: rec.title,
            location: rec.location,
          );

    final nextChannels = Map<String, ChannelDeliveryState>.from(rec.channels);
    final payloadMap = <String, dynamic>{
      'instanceId': rec.instanceId,
      'source': rec.source,
      'sourceId': rec.sourceId,
      'kind': rec.kind.name,
      'dateIso': rec.dateIso,
      'startTimeText': rec.startTimeText,
      'startUtcMs': rec.startUtcMs,
    };

    // 1. 本机系统通知
    if (!rec.isChannelSent(ScheduleReminderChannel.local)) {
      try {
        // 已排入系统队列的事件到点由原生端负责，轮询只补发没有排入的事件。
        final handledBySystem = nativeScheduled &&
            (!Platform.isAndroid || !await _bridge.claimPendingReminder(rec.instanceId, rec.scheduledAtUtcMs));
        final ok = handledBySystem || await _localSender(
          title: copy.title,
          message: copy.body,
          notificationId: rec.notificationId,
          payload: 'schedule:${rec.instanceId}',
        );
        nextChannels[ScheduleReminderChannel.local] = ChannelDeliveryState(
          sent: ok,
          sentAtUtcMs: ok ? nowUtcMs : null,
          lastAttemptUtcMs: nowUtcMs,
          lastError: ok ? null : 'local_send_false',
        );
      } catch (e) {
        nextChannels[ScheduleReminderChannel.local] = ChannelDeliveryState(
          sent: false,
          lastAttemptUtcMs: nowUtcMs,
          lastError: e.toString(),
        );
      }
    }

    // 2. 应用内通知中心
    if (!rec.isChannelSent(ScheduleReminderChannel.notificationCenter)) {
      try {
        _notificationCenterRecorder(
          title: copy.title,
          message: copy.body,
          payload: payloadMap,
          at: DateTime.fromMillisecondsSinceEpoch(nowUtcMs, isUtc: true),
        );
        nextChannels[ScheduleReminderChannel.notificationCenter] =
            ChannelDeliveryState(
          sent: true,
          sentAtUtcMs: nowUtcMs,
          lastAttemptUtcMs: nowUtcMs,
        );
      } catch (e) {
        nextChannels[ScheduleReminderChannel.notificationCenter] =
            ChannelDeliveryState(
          sent: false,
          lastAttemptUtcMs: nowUtcMs,
          lastError: e.toString(),
        );
      }
    }

    // 3. 移动端转发（仅向尚未成功的已配置渠道投递）
    final configured = _enabledForwarderChannels();
    final pendingForwarders = configured
        .where((ch) => !(nextChannels[ch]?.sent ?? false))
        .toSet();
    if (pendingForwarders.isNotEmpty) {
      try {
        final results = await _forwarderSender(
          title: copy.title,
          message: copy.body,
          ntfyMessage: copy.body,
          channels: pendingForwarders,
        );
        for (final ch in pendingForwarders) {
          final ok = results[ch] == true;
          nextChannels[ch] = ChannelDeliveryState(
            sent: ok,
            sentAtUtcMs: ok ? nowUtcMs : null,
            lastAttemptUtcMs: nowUtcMs,
            lastError: ok ? null : 'forward_failed',
          );
        }
      } catch (e) {
        for (final ch in pendingForwarders) {
          nextChannels[ch] = ChannelDeliveryState(
            sent: false,
            lastAttemptUtcMs: nowUtcMs,
            lastError: e.toString(),
          );
        }
      }
    }

    return rec.copyWith(channels: nextChannels);
  }

  /// 登出或切换账号时立即取消旧账号所有待发送提醒。
  Future<void> cancelPendingForAccount(String? account) async {
    final trimmed = (account ?? '').trim();
    if (trimmed.isEmpty) {
      await _bridge.cancelNativeReminders();
      return;
    }
    final accountHash = CacheStorage.accountHash(trimmed);
    final nowUtcMs = _clock().toUtc().millisecondsSinceEpoch;
    final state = loadState(accountHash);
    final records = Map<String, ScheduleReminderRecord>.from(state.records);
    var changed = false;

    for (final entry in records.entries.toList()) {
      final rec = entry.value;
      if (!rec.cancelled && !rec.expired) {
        records[entry.key] = rec.copyWith(cancelled: true);
        await _localCanceller(rec.notificationId);
        changed = true;
      }
    }

    if (changed) {
      saveState(
        ScheduleReminderState(
          accountHash: accountHash,
          updatedAtUtcMs: nowUtcMs,
          records: records,
        ),
      );
    }
    await _bridge.cancelNativeReminders();
  }
}
