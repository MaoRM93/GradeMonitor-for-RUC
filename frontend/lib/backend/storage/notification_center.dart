/// 本地通知中心历史（按时间倒序保存最近若干条），不写回旧字段，不向网络发送。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'cache_storage.dart';

class NotificationCenterEntry {
  final String id;
  final String type;
  final String title;
  final String message;
  final String at;
  final Map<String, dynamic> payload;
  final bool read;

  const NotificationCenterEntry({
    required this.id,
    required this.type,
    required this.title,
    required this.message,
    required this.at,
    required this.payload,
    required this.read,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'type': type,
        'title': title,
        'message': message,
        'at': at,
        'timestamp': at,
        'payload': payload,
        'read': read,
      };

  static NotificationCenterEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final id = (m['id'] ?? '').toString();
    if (id.isEmpty) return null;
    return NotificationCenterEntry(
      id: id,
      type: (m['type'] ?? 'system').toString(),
      title: (m['title'] ?? '').toString(),
      message: (m['message'] ?? '').toString(),
      at: (m['at'] ?? m['timestamp'] ?? '').toString(),
      payload: m['payload'] is Map
          ? Map<String, dynamic>.from(m['payload'] as Map)
          : const <String, dynamic>{},
      read: m['read'] == true,
    );
  }

  NotificationCenterEntry copyWith({bool? read}) => NotificationCenterEntry(
        id: id,
        type: type,
        title: title,
        message: message,
        at: at,
        payload: payload,
        read: read ?? this.read,
      );
}

/// 通知中心持久化（notification_center.json）。所有写操作同步原子落盘。
class NotificationCenter {
  NotificationCenter._();

  static const String fileName = 'notification_center.json';
  static const int maxEntries = 60;
  static String? debugFilePath;
  static String _resolvePath() {
    final override = debugFilePath;
    if (override != null && override.isNotEmpty) return override;
    final dataDir = CacheStorage.getDataDir();
    return p.join(dataDir, fileName);
  }

  static List<NotificationCenterEntry> load() {
    try {
      final raw = CacheStorage.readTextWithRecovery(
        _resolvePath(),
        validator: (text) {
          try {
            final d = jsonDecode(text);
            return d is Map && d['events'] is List;
          } catch (_) {
            return false;
          }
        },
      );
      if (raw == null) return const <NotificationCenterEntry>[];
      final data = jsonDecode(raw);
      if (data is! Map) return const <NotificationCenterEntry>[];
      final list = data['events'];
      if (list is! List) return const <NotificationCenterEntry>[];
      return [
        for (final rawItem in list)
          if (NotificationCenterEntry.fromJson(rawItem) case final e?) e,
      ];
    } catch (_) {
      return const <NotificationCenterEntry>[];
    }
  }

  static void _save(List<NotificationCenterEntry> entries) {
    CacheStorage.atomicWriteJson(_resolvePath(), <String, dynamic>{
      'version': 1,
      'events': [for (final e in entries.take(maxEntries)) e.toJson()],
    });
  }

  /// 追加一条通知；同一标题同分钟重复的合并覆盖，避免自动监控刷屏。
  static NotificationCenterEntry add({
    required String type,
    required String title,
    required String message,
    Map<String, dynamic> payload = const <String, dynamic>{},
    DateTime? at,
  }) {
    final now = at ?? DateTime.now();
    final iso = now.toIso8601String();
    final list = load().toList();
    final instanceId = type == 'schedule_reminder'
        ? payload['instanceId']?.toString()
        : null;
    final dupIndex = list.indexWhere((e) {
      if (instanceId != null &&
          instanceId.isNotEmpty &&
          e.type == 'schedule_reminder' &&
          e.payload['instanceId']?.toString() == instanceId) {
        return true;
      }
      return e.title == title &&
          e.message == message &&
          e.at.length >= 16 &&
          _sameMinute(e.at, now);
    });
    final id = dupIndex >= 0 ? list[dupIndex].id : 'n-${now.microsecondsSinceEpoch}';
    final entry = NotificationCenterEntry(
      id: id,
      type: type,
      title: title,
      message: message,
      at: iso,
      payload: payload,
      read: false,
    );
    if (dupIndex >= 0) {
      list.removeAt(dupIndex);
    }
    list.insert(0, entry);
    try {
      _save(list);
    } catch (_) {}
    return entry;
  }

  static bool _sameMinute(String iso, DateTime now) {
    try {
      final t = DateTime.parse(iso).toLocal();
      final l = now.toLocal();
      return t.year == l.year && t.month == l.month && t.day == l.day &&
          t.hour == l.hour && t.minute == l.minute;
    } catch (_) {
      return false;
    }
  }

  static void markRead(Iterable<String> ids) {
    final set = ids.toSet();
    if (set.isEmpty) return;
    final list = load().toList();
    var changed = false;
    for (var i = 0; i < list.length; i++) {
      if (set.contains(list[i].id) && !list[i].read) {
        list[i] = list[i].copyWith(read: true);
        changed = true;
      }
    }
    if (!changed) return;
    try {
      _save(list);
    } catch (_) {}
  }

  static void markAllRead() {
    final list = load().toList();
    if (list.every((e) => e.read)) return;
    for (var i = 0; i < list.length; i++) {
      list[i] = list[i].copyWith(read: true);
    }
    try {
      _save(list);
    } catch (_) {}
  }

  static void clear() {
    try {
      final file = File(_resolvePath());
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }
}
