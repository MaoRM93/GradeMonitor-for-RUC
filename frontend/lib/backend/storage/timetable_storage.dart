/// 课表独立缓存：按账号 hash + 学期隔离，原子写 JSON，不存密码。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'cache_storage.dart';
import '../service/timetable/timetable_models.dart';
import '../service/timetable/timetable_time.dart';

/// 账号 hash（缓存隔离用，复用 [CacheStorage.accountHash]，不暴露明文）。
String timetableAccountHash(String account) => CacheStorage.accountHash(account);

/// 缓存条目：快照 + 监控基线 + 去重状态 + 刷新时间。
class TimetableCacheEntry {
  final TimetableSnapshot? snapshot;

  // 手动刷新只更新展示快照，下一轮监控仍与上次检查结果比较。
  final TimetableSnapshot? monitorBaseline;
  final String pendingRemoval;

  /// 是否已经建立监控基线。
  final bool baselineEstablished;

  /// 基线建立时是否为“已确认空表”。
  final bool baselineWasEmpty;

  /// 已通知的差异指纹（不重复通知）。
  final List<String> notifiedFingerprints;

  /// 上次成功刷新时间（UTC）。
  final DateTime? lastRefreshAt;
  final DateTime? lastCheckedAt;

  /// 出现删课/整表消失时标记需复核；保留旧快照不覆盖。
  final bool needsReview;
  final String reviewReason;

  const TimetableCacheEntry({
    this.snapshot,
    this.monitorBaseline,
    this.pendingRemoval = '',
    this.baselineEstablished = false,
    this.baselineWasEmpty = false,
    this.notifiedFingerprints = const <String>[],
    this.lastRefreshAt,
    this.lastCheckedAt,
    this.needsReview = false,
    this.reviewReason = '',
  });

  TimetableCacheEntry refreshed(TimetableSnapshot fresh, {required bool monitoring}) {
    if (monitoring && baselineEstablished && snapshot != null) {
      return copyWith(
        snapshot: fresh,
        monitorBaseline: monitorBaseline ?? snapshot,
        lastRefreshAt: fresh.fetchedAt,
      );
    }
    return TimetableCacheEntry(
      snapshot: fresh,
      baselineEstablished: fresh.confirmedEmpty || fresh.courses.isNotEmpty,
      baselineWasEmpty: fresh.confirmedEmpty && fresh.courses.isEmpty,
      lastRefreshAt: fresh.fetchedAt,
    );
  }

  TimetableCacheEntry copyWith({
    TimetableSnapshot? snapshot,
    bool clearSnapshot = false,
    TimetableSnapshot? monitorBaseline,
    bool clearMonitorBaseline = false,
    String? pendingRemoval,
    bool? baselineEstablished,
    bool? baselineWasEmpty,
    List<String>? notifiedFingerprints,
    DateTime? lastRefreshAt,
    DateTime? lastCheckedAt,
    bool? needsReview,
    String? reviewReason,
  }) {
    return TimetableCacheEntry(
      monitorBaseline: clearMonitorBaseline ? null : monitorBaseline ?? this.monitorBaseline,
      pendingRemoval: pendingRemoval ?? this.pendingRemoval,
      snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
      baselineEstablished: baselineEstablished ?? this.baselineEstablished,
      baselineWasEmpty: baselineWasEmpty ?? this.baselineWasEmpty,
      notifiedFingerprints: notifiedFingerprints ?? this.notifiedFingerprints,
      lastRefreshAt: lastRefreshAt ?? this.lastRefreshAt,
      lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
      needsReview: needsReview ?? this.needsReview,
      reviewReason: reviewReason ?? this.reviewReason,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'snapshot': snapshot?.toJson(),
        if (monitorBaseline != null) 'monitorBaseline': monitorBaseline!.toJson(),
        if (pendingRemoval.isNotEmpty) 'pendingRemoval': pendingRemoval,
        'baselineEstablished': baselineEstablished,
        'baselineWasEmpty': baselineWasEmpty,
        'notifiedFingerprints': notifiedFingerprints,
        'lastRefreshAt': lastRefreshAt?.toUtc().toIso8601String(),
        'lastCheckedAt': lastCheckedAt?.toUtc().toIso8601String(),
        'needsReview': needsReview,
        'reviewReason': reviewReason,
      };

  factory TimetableCacheEntry.fromJson(Map<String, dynamic> json) {
    TimetableSnapshot? snapshot;
    if (json['snapshot'] is Map) {
      snapshot = TimetableSnapshot.fromJson(Map<String, dynamic>.from(json['snapshot'] as Map));
    }
    DateTime? parseUtc(dynamic raw) {
      if (raw == null) return null;
      return DateTime.tryParse(raw.toString())?.toUtc();
    }
    return TimetableCacheEntry(
      snapshot: snapshot,
      monitorBaseline: json['monitorBaseline'] is Map
          ? TimetableSnapshot.fromJson(Map<String, dynamic>.from(json['monitorBaseline'] as Map))
          : null,
      pendingRemoval: (json['pendingRemoval'] ?? '').toString(),
      baselineEstablished: json['baselineEstablished'] == true,
      baselineWasEmpty: json['baselineWasEmpty'] == true,
      notifiedFingerprints: (json['notifiedFingerprints'] is List)
          ? (json['notifiedFingerprints'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      lastRefreshAt: parseUtc(json['lastRefreshAt']),
      lastCheckedAt: parseUtc(json['lastCheckedAt']),
      needsReview: json['needsReview'] == true,
      reviewReason: (json['reviewReason'] ?? '').toString(),
    );
  }
}

/// 自定义日程条目（独立存储）。
class CustomScheduleItem {
  final String id;
  final String title;
  final DateTime start;
  final DateTime end;
  final String location;
  final String note;

  /// 可选重复规则：'daily' / 'weekly' / 'none'。
  final String? recurrence;

  /// 可选按周次重复列表（1..16）；为空表示仅在 [start] 当天生效。
  final List<int> weeks;

  const CustomScheduleItem({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    this.location = '',
    this.note = '',
    this.recurrence,
    this.weeks = const <int>[],
  });

  /// 把自定义日程按 [weeks] 展开为各个实例；未选周次时返回单条 [start]..[end]。
  List<({DateTime start, DateTime end})> occurrences({DateTime? weekStartDate}) {
    if (weeks.isEmpty) {
      return <({DateTime start, DateTime end})>[(start: start, end: end)];
    }
    final baseMonday = weekStartDate != null
        ? wallDate(weekStartDate)
        : addDays(wallDate(start), -(start.weekday - 1));
    final duration = end.isAfter(start) ? end.difference(start) : const Duration(hours: 1);
    final sorted = weeks.where((w) => w >= 1).toSet().toList()..sort();
    if (sorted.isEmpty) {
      return <({DateTime start, DateTime end})>[(start: start, end: end)];
    }
    return <({DateTime start, DateTime end})>[
      for (final w in sorted)
        () {
          final day = addDays(baseMonday, (w - 1) * 7 + (start.weekday - 1));
          final s = wallDateTime(day.year, day.month, day.day, start.hour, start.minute);
          return (start: s, end: s.add(duration));
        }(),
    ];
  }

  CustomScheduleItem copyWith({
    String? id,
    String? title,
    DateTime? start,
    DateTime? end,
    String? location,
    String? note,
    String? recurrence,
    List<int>? weeks,
  }) =>
      CustomScheduleItem(
        id: id ?? this.id,
        title: title ?? this.title,
        start: start ?? this.start,
        end: end ?? this.end,
        location: location ?? this.location,
        note: note ?? this.note,
        recurrence: recurrence ?? this.recurrence,
        weeks: weeks ?? this.weeks,
      );

  static String _formatWallIso(DateTime wall) {
    final sec = wall.second.toString().padLeft(2, '0');
    return '${formatYmdDash(wall)}T${formatHm(wall)}:$sec';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        // 以无时区墙上时钟 ISO 保存，避免 parseBeijingDateTime 见 Z 后再次 +8 小时偏移。
        'start': _formatWallIso(start),
        'end': _formatWallIso(end),
        'location': location,
        'note': note,
        'recurrence': recurrence,
        if (weeks.isNotEmpty) 'weeks': weeks,
      };

  factory CustomScheduleItem.fromJson(Map<String, dynamic> json) {
    final s = parseBeijingDateTime(json['start']) ?? wallDateTime(1970, 1, 1, 0, 0);
    final e = parseBeijingDateTime(json['end']) ?? s.add(const Duration(hours: 1));
    final rawWeeks = json['weeks'];
    final parsedWeeks = rawWeeks is List
        ? (rawWeeks
            .map((w) => int.tryParse(w.toString()))
            .whereType<int>()
            .where((w) => w >= 1 && w <= 30)
            .toSet()
            .toList()
          ..sort())
        : const <int>[];
    return CustomScheduleItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      start: s,
      end: e,
      location: (json['location'] ?? '').toString(),
      note: (json['note'] ?? '').toString(),
      recurrence: json['recurrence']?.toString(),
      weeks: parsedWeeks,
    );
  }
}

/// 课表存储。
class TimetableStorage {
  final String? rootDir;

  const TimetableStorage({this.rootDir});

  String get _baseDir =>
      rootDir ?? p.join(CacheStorage.getDataDir(), 'timetable');

  Directory _ensureDir() {
    final dir = Directory(_baseDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  String _safeSemester(String semesterId) {
    final cleaned = semesterId.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return cleaned.isEmpty ? '_unspecified' : cleaned;
  }

  File _entryFile(String account, String semesterId) {
    final hash = timetableAccountHash(account);
    return File(p.join(_baseDir, '${hash}_${_safeSemester(semesterId)}.json'));
  }

  File _customFile(String account) {
    final hash = timetableAccountHash(account);
    return File(p.join(_baseDir, '${hash}_custom.json'));
  }

  File _semestersFile(String account) {
    final hash = timetableAccountHash(account);
    return File(p.join(_baseDir, '${hash}_semesters.json'));
  }

  /// 读缓存条目；文件不存在或损坏返回 null（支持备份恢复）。
  TimetableCacheEntry? loadEntry(String account, String semesterId) {
    try {
      final file = _entryFile(account, semesterId);
      final raw = CacheStorage.readTextWithRecovery(
        file.path,
        validator: (text) {
          try {
            return jsonDecode(text) is Map;
          } catch (_) {
            return false;
          }
        },
      );
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return TimetableCacheEntry.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  /// 保存缓存条目（临时文件 + rename 原子替换）。
  void saveEntry(String account, String semesterId, TimetableCacheEntry entry) {
    final file = _entryFile(account, semesterId);
    _atomicWrite(file, entry.toJson());
  }

  /// 删除某账号某学期缓存。
  void deleteEntry(String account, String semesterId) {
    final file = _entryFile(account, semesterId);
    if (file.existsSync()) file.deleteSync();
  }

  /// 列出该账号已缓存的所有学期 id。
  List<String> cachedSemesterIds(String account) {
    final hash = timetableAccountHash(account);
    final dir = Directory(_baseDir);
    if (!dir.existsSync()) return const <String>[];
    final ids = <String>[];
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!name.startsWith('${hash}_')) continue;
      if (name.endsWith('_custom.json') || name.endsWith('_semesters.json')) continue;
      if (!name.endsWith('.json')) continue;
      final rest = name.substring(hash.length + 1, name.length - 5);
      if (rest.isNotEmpty) ids.add(rest);
    }
    return ids;
  }

  /// 学期列表缓存。
  void saveSemesters(String account, List<Semester> semesters) {
    final file = _semestersFile(account);
    _atomicWrite(file, <String, dynamic>{
      'semesters': semesters.map((s) => s.toJson()).toList(),
    });
  }

  List<Semester> loadSemesters(String account) {
    try {
      final file = _semestersFile(account);
      final raw = CacheStorage.readTextWithRecovery(
        file.path,
        validator: (text) {
          try {
            final d = jsonDecode(text);
            return d is Map && d['semesters'] is List;
          } catch (_) {
            return false;
          }
        },
      );
      if (raw == null) return const <Semester>[];
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['semesters'] is! List) return const <Semester>[];
      return (decoded['semesters'] as List)
          .whereType<Map>()
          .map((e) => Semester.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const <Semester>[];
    }
  }

  /// 自定义日程（支持备份恢复，防止写入中断丢失用户手工日程）。
  List<CustomScheduleItem> loadCustomItems(String account) {
    try {
      final file = _customFile(account);
      final raw = CacheStorage.readTextWithRecovery(
        file.path,
        validator: (text) {
          try {
            return jsonDecode(text) is List;
          } catch (_) {
            return false;
          }
        },
      );
      if (raw == null) return <CustomScheduleItem>[];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <CustomScheduleItem>[];
      return decoded
          .whereType<Map>()
          .map((e) => CustomScheduleItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const <CustomScheduleItem>[];
    }
  }

  void saveCustomItems(String account, List<CustomScheduleItem> items) {
    final file = _customFile(account);
    _atomicWrite(file, items.map((e) => e.toJson()).toList());
  }

  void upsertCustomItem(String account, CustomScheduleItem item) {
    final items = loadCustomItems(account);
    final idx = items.indexWhere((e) => e.id == item.id);
    if (idx >= 0) {
      items[idx] = item;
    } else {
      items.add(item);
    }
    saveCustomItems(account, items);
  }

  void deleteCustomItem(String account, String id) {
    final items = loadCustomItems(account)..removeWhere((e) => e.id == id);
    saveCustomItems(account, items);
  }

  void _atomicWrite(File file, Object? data) {
    _ensureDir();
    CacheStorage.atomicWriteJson(file.path, data);
  }
}
