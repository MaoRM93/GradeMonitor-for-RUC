/// 日程开始前提醒数据模型与文案格式化（无网络与文件 IO 依赖）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'unified_schedule.dart';

/// 提醒投递渠道标识。
class ScheduleReminderChannel {
  ScheduleReminderChannel._();

  static const String local = 'local';
  static const String notificationCenter = 'notificationCenter';
  static const String bark = 'bark';
  static const String meow = 'meow';
  static const String ntfy = 'ntfy';

  static const List<String> all = <String>[
    local,
    notificationCenter,
    bark,
    meow,
    ntfy,
  ];
}

/// 单个渠道的投递状态。
class ChannelDeliveryState {
  final bool sent;
  final int? sentAtUtcMs;
  final int? lastAttemptUtcMs;
  final String? lastError;

  const ChannelDeliveryState({
    this.sent = false,
    this.sentAtUtcMs,
    this.lastAttemptUtcMs,
    this.lastError,
  });

  ChannelDeliveryState copyWith({
    bool? sent,
    int? sentAtUtcMs,
    int? lastAttemptUtcMs,
    String? lastError,
    bool clearError = false,
  }) {
    return ChannelDeliveryState(
      sent: sent ?? this.sent,
      sentAtUtcMs: sentAtUtcMs ?? this.sentAtUtcMs,
      lastAttemptUtcMs: lastAttemptUtcMs ?? this.lastAttemptUtcMs,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'sent': sent,
        if (sentAtUtcMs != null) 'sentAtUtcMs': sentAtUtcMs,
        if (lastAttemptUtcMs != null) 'lastAttemptUtcMs': lastAttemptUtcMs,
        if (lastError != null && lastError!.isNotEmpty) 'lastError': lastError,
      };

  factory ChannelDeliveryState.fromJson(Map<String, dynamic> json) {
    return ChannelDeliveryState(
      sent: json['sent'] == true,
      sentAtUtcMs: (json['sentAtUtcMs'] is num)
          ? (json['sentAtUtcMs'] as num).toInt()
          : null,
      lastAttemptUtcMs: (json['lastAttemptUtcMs'] is num)
          ? (json['lastAttemptUtcMs'] as num).toInt()
          : null,
      lastError: json['lastError']?.toString(),
    );
  }
}

/// 单条日程实例的提醒持久化记录。
class ScheduleReminderRecord {
  static const int notificationIdMin = 30000;
  static const int notificationIdMax = 49999;

  final String instanceId;
  final String accountHash;
  final String source;
  final String sourceId;
  final ScheduleItemKind kind;
  final String title;
  final String location;
  final String teacher;
  final String note;
  final String dateIso;
  final String startTimeText;
  final int startUtcMs;
  final int endUtcMs;
  final int scheduledAtUtcMs;
  final int leadMinutes;
  final int notificationId;
  final bool cancelled;
  final bool expired;
  final Map<String, ChannelDeliveryState> channels;

  const ScheduleReminderRecord({
    required this.instanceId,
    required this.accountHash,
    required this.source,
    required this.sourceId,
    required this.kind,
    required this.title,
    this.location = '',
    this.teacher = '',
    this.note = '',
    required this.dateIso,
    required this.startTimeText,
    required this.startUtcMs,
    required this.endUtcMs,
    required this.scheduledAtUtcMs,
    required this.leadMinutes,
    required this.notificationId,
    this.cancelled = false,
    this.expired = false,
    this.channels = const <String, ChannelDeliveryState>{},
  });

  /// 基于账号哈希 + 来源 + 来源 ID + 日期 + 开始时刻 + 类型生成跨重启稳定的实例 ID（绝不使用 hashCode）。
  static String buildInstanceId({
    required String accountHash,
    required UnifiedScheduleItem item,
  }) {
    final raw =
        '$accountHash|${item.source}|${item.sourceId}|${item.dateIso}|${item.startTimeText}|${item.kind.name}';
    return sha256.convert(utf8.encode(raw)).toString().substring(0, 24);
  }

  /// 从稳定的 [instanceId] 映射出落在 30000..49999 范围内的原生通知 ID。
  static int stableNotificationId(String instanceId) {
    final hex = instanceId.length >= 8 ? instanceId.substring(0, 8) : instanceId;
    final parsed = int.tryParse(hex, radix: 16) ?? 0;
    final span = notificationIdMax - notificationIdMin + 1;
    return notificationIdMin + (parsed.abs() % span);
  }

  static Map<String, ChannelDeliveryState> emptyChannels() =>
      <String, ChannelDeliveryState>{
        for (final ch in ScheduleReminderChannel.all)
          ch: const ChannelDeliveryState(),
      };

  ChannelDeliveryState channelState(String channel) =>
      channels[channel] ?? const ChannelDeliveryState();

  bool isChannelSent(String channel) => channelState(channel).sent;

  ScheduleReminderRecord copyWith({
    String? title,
    String? location,
    String? teacher,
    String? note,
    int? startUtcMs,
    int? endUtcMs,
    int? scheduledAtUtcMs,
    int? leadMinutes,
    bool? cancelled,
    bool? expired,
    Map<String, ChannelDeliveryState>? channels,
  }) {
    return ScheduleReminderRecord(
      instanceId: instanceId,
      accountHash: accountHash,
      source: source,
      sourceId: sourceId,
      kind: kind,
      title: title ?? this.title,
      location: location ?? this.location,
      teacher: teacher ?? this.teacher,
      note: note ?? this.note,
      dateIso: dateIso,
      startTimeText: startTimeText,
      startUtcMs: startUtcMs ?? this.startUtcMs,
      endUtcMs: endUtcMs ?? this.endUtcMs,
      scheduledAtUtcMs: scheduledAtUtcMs ?? this.scheduledAtUtcMs,
      leadMinutes: leadMinutes ?? this.leadMinutes,
      notificationId: notificationId,
      cancelled: cancelled ?? this.cancelled,
      expired: expired ?? this.expired,
      channels: channels ?? this.channels,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'instanceId': instanceId,
        'accountHash': accountHash,
        'source': source,
        'sourceId': sourceId,
        'kind': kind.name,
        'title': title,
        'location': location,
        'teacher': teacher,
        'note': note,
        'dateIso': dateIso,
        'startTimeText': startTimeText,
        'startUtcMs': startUtcMs,
        'endUtcMs': endUtcMs,
        'scheduledAtUtcMs': scheduledAtUtcMs,
        'leadMinutes': leadMinutes,
        'notificationId': notificationId,
        'cancelled': cancelled,
        'expired': expired,
        'channels': <String, dynamic>{
          for (final entry in channels.entries) entry.key: entry.value.toJson(),
        },
      };

  factory ScheduleReminderRecord.fromJson(Map<String, dynamic> json) {
    final instanceId = (json['instanceId'] ?? '').toString();
    final rawChannels = json['channels'];
    final channels = emptyChannels();
    if (rawChannels is Map) {
      for (final ch in ScheduleReminderChannel.all) {
        final raw = rawChannels[ch];
        if (raw is Map) {
          channels[ch] =
              ChannelDeliveryState.fromJson(Map<String, dynamic>.from(raw));
        }
      }
    }
    return ScheduleReminderRecord(
      instanceId: instanceId,
      accountHash: (json['accountHash'] ?? 'anonymous').toString(),
      source: (json['source'] ?? 'custom').toString(),
      sourceId: (json['sourceId'] ?? '').toString(),
      kind: ScheduleItemKind.parse((json['kind'] ?? 'custom').toString()),
      title: (json['title'] ?? '').toString(),
      location: (json['location'] ?? '').toString(),
      teacher: (json['teacher'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      dateIso: (json['dateIso'] ?? '').toString(),
      startTimeText: (json['startTimeText'] ?? '').toString(),
      startUtcMs: (json['startUtcMs'] is num)
          ? (json['startUtcMs'] as num).toInt()
          : 0,
      endUtcMs:
          (json['endUtcMs'] is num) ? (json['endUtcMs'] as num).toInt() : 0,
      scheduledAtUtcMs: (json['scheduledAtUtcMs'] is num)
          ? (json['scheduledAtUtcMs'] as num).toInt()
          : 0,
      leadMinutes: (json['leadMinutes'] is num)
          ? (json['leadMinutes'] as num).toInt()
          : 20,
      notificationId: (json['notificationId'] is num)
          ? (json['notificationId'] as num).toInt()
          : stableNotificationId(instanceId),
      cancelled: json['cancelled'] == true,
      expired: json['expired'] == true,
      channels: channels,
    );
  }
}

/// 账号维度的提醒状态文件根对象（`schedule_reminders_<accountHash>.json`）。
class ScheduleReminderState {
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String accountHash;
  final int updatedAtUtcMs;
  final Map<String, ScheduleReminderRecord> records;
  /// 已由系统接管的实例。不能把排队直接当成已送达，否则会阻止改期。
  final Set<String> nativeIds;

  const ScheduleReminderState({
    this.schemaVersion = currentSchemaVersion,
    required this.accountHash,
    required this.updatedAtUtcMs,
    this.records = const <String, ScheduleReminderRecord>{},
    this.nativeIds = const {},
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'accountHash': accountHash,
        'updatedAtUtcMs': updatedAtUtcMs,
        'nativeIds': nativeIds.toList(),
        'records': <String, dynamic>{
          for (final entry in records.entries) entry.key: entry.value.toJson(),
        },
      };

  factory ScheduleReminderState.fromJson(Map<String, dynamic> json) {
    final rawRecords = json['records'];
    final records = <String, ScheduleReminderRecord>{};
    if (rawRecords is Map) {
      for (final entry in rawRecords.entries) {
        if (entry.value is Map) {
          final rec = ScheduleReminderRecord.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
          if (rec.instanceId.isNotEmpty) {
            records[rec.instanceId] = rec;
          }
        }
      }
    }
    return ScheduleReminderState(
      schemaVersion: (json['schemaVersion'] is num)
          ? (json['schemaVersion'] as num).toInt()
          : currentSchemaVersion,
      accountHash: (json['accountHash'] ?? 'anonymous').toString(),
      updatedAtUtcMs: (json['updatedAtUtcMs'] is num)
          ? (json['updatedAtUtcMs'] as num).toInt()
          : 0,
      nativeIds: (json['nativeIds'] as List?)?.whereType<String>().toSet() ?? {},
      records: records,
    );
  }
}

/// 日程通知只展示日程名和地点，不受成绩通知的简洁模式影响。
class ScheduleReminderCopy {
  final String title;
  final String body;

  const ScheduleReminderCopy(this.title, this.body);

  factory ScheduleReminderCopy.build({
    required String itemTitle,
    required String location,
  }) {
    String line(String value) => value.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
    final name = line(itemTitle);
    final place = line(location);
    return ScheduleReminderCopy(
      '${name.isEmpty ? '日程' : name} 即将开始',
      '地点：${place.isEmpty ? '待定' : place}',
    );
  }
}
