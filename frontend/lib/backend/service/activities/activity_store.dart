import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../storage/cache_storage.dart';
import '../career_lectures/career_lecture_models.dart';
import 'activity_background_monitor.dart';
import 'activity_filter.dart';
import 'activity_monitor.dart';
import 'activity_models.dart';

/// 账号名单向哈希作为本地活动缓存 key；不存密码、不落明文账号。
String activityAccountKey(String? account) {
  final normalized = (account ?? '').trim().toLowerCase();
  if (normalized.isEmpty) return 'anonymous';
  return sha256.convert(utf8.encode('grademonitor.activity:$normalized')).toString();
}

/// 活动本地缓存数据（解耦文件 IO，方便测试）。
class ActivityCachedData {
  final List<SchoolActivity> activities;
  final List<ActivityScoreEntry> scoreEntries;
  final double? totalScore;
  final List<MyActivityItem> myActivities;
  final DateTime? savedAt;
  const ActivityCachedData({
    this.activities = const <SchoolActivity>[],
    this.scoreEntries = const <ActivityScoreEntry>[],
    this.totalScore,
    this.myActivities = const <MyActivityItem>[],
    this.savedAt,
  });

  bool get isEmpty =>
      activities.isEmpty &&
      scoreEntries.isEmpty &&
      myActivities.isEmpty &&
      totalScore == null;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'savedAt': savedAt?.toIso8601String(),
    'activities': activities.map((e) => e.toJson()).toList(),
    'scoreEntries': scoreEntries.map((e) => e.toJson()).toList(),
    'totalScore': totalScore,
    'myActivities': myActivities.map((e) => e.toJson()).toList(),
  };

  static ActivityCachedData fromJson(Map<String, dynamic> json) {
    final acts = <SchoolActivity>[];
    final rawActs = json['activities'];
    if (rawActs is List) {
      for (final row in rawActs) {
        if (row is Map) {
          final a = SchoolActivity.fromCacheJson(Map<String, dynamic>.from(row));
          if (a.aid.isNotEmpty) acts.add(a);
        }
      }
    }
    final entries = <ActivityScoreEntry>[];
    final rawScores = json['scoreEntries'];
    if (rawScores is List) {
      for (final row in rawScores) {
        if (row is Map) entries.add(ActivityScoreEntry.fromJson(Map<String, dynamic>.from(row)));
      }
    }
    final mine = <MyActivityItem>[];
    final rawMine = json['myActivities'];
    if (rawMine is List) {
      for (final row in rawMine) {
        if (row is Map) mine.add(MyActivityItem.fromJson(Map<String, dynamic>.from(row)));
      }
    }
    final rawTotal = json['totalScore'];
    final savedRaw = json['savedAt']?.toString();
    return ActivityCachedData(
      activities: acts,
      scoreEntries: entries,
      totalScore: rawTotal is num ? rawTotal.toDouble() : double.tryParse(rawTotal?.toString() ?? ''),
      myActivities: mine,
      savedAt: savedRaw == null ? null : DateTime.tryParse(savedRaw)?.toUtc(),
    );
  }
}

/// 某账号的内置活动本地存储：缓存 / 订阅 / 监控状态三份 JSON，按账号哈希隔离。
/// 文件写入只在本地进行；不访问网络。
class ActivityLocalStore {
  ActivityLocalStore({String? baseDir, String account = '', this.inMemory = false})
      : _baseDir = baseDir,
        accountKey = activityAccountKey(account);

  final String? _baseDir;
  /// true 时所有读写只在内存中空转（演示模式使用，不落盘）。
  final bool inMemory;
  final String accountKey;
  String? _resolvedBase;

  String get baseDir => _resolvedBase ??= (_baseDir ?? CacheStorage.getDataDir());

  String get cachePath => p.join(baseDir, 'activity_${accountKey}_cache.json');
  String get subscriptionPath => p.join(baseDir, 'activity_${accountKey}_subscription.json');
  String get monitorPath => p.join(baseDir, 'activity_${accountKey}_monitor.json');
  String get bgMonitorPath => p.join(baseDir, 'activity_${accountKey}_bg_monitor.json');
  String get goalPath => p.join(baseDir, 'activity_${accountKey}_goal.json');

  Map<String, dynamic>? _readJson(String path) {
    if (inMemory) return null;
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      final raw = file.readAsStringSync();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (_) {
      // 损坏的缓存按无缓存处理，不影响页面启动。
      return null;
    }
  }

  void _writeJson(String path, Map<String, dynamic> data) {
    if (inMemory) return;
    try {
      CacheStorage.atomicWriteJson(path, data);
    } catch (_) {
      // 本地写失败不阻断 UI。
    }
  }

  // 职业讲座列表是公开数据，只有个人详情能确认报名。只保留排程所需的字段。
  String get _lecturesPath => p.join(baseDir, 'activity_${accountKey}_lectures.json');

  List<CareerLecture> readEnrolledLectures() {
    final rows = _readJson(_lecturesPath) ?? const {};
    return [
      for (final entry in rows.entries)
        if (entry.value is Map)
          CareerLecture(
            id: entry.key,
            title: '${entry.value['title'] ?? ''}',
            location: '${entry.value['location'] ?? ''}',
            startTime: DateTime.tryParse('${entry.value['start'] ?? ''}'),
            endTime: DateTime.tryParse('${entry.value['end'] ?? ''}'),
          ),
    ];
  }

  bool setEnrolledLecture(String id, CareerLecture? lecture) {
    if (inMemory || id.isEmpty) return false;
    final rows = _readJson(_lecturesPath) ?? <String, dynamic>{};
    final start = lecture?.startTime;
    if (lecture == null || (start != null && !start.isAfter(DateTime.now()))) {
      if (rows.remove(id) == null) return false;
    } else {
      if (start == null) return false;
      final row = {
        'title': lecture.title,
        'location': lecture.location,
        'start': start.toUtc().toIso8601String(),
        'end': lecture.endTime?.toUtc().toIso8601String(),
      };
      if (jsonEncode(rows[id]) == jsonEncode(row)) return false;
      rows[id] = row;
    }
    _writeJson(_lecturesPath, rows);
    return true;
  }

  ActivityCachedData readCache() {
    final json = _readJson(cachePath);
    if (json == null) return const ActivityCachedData();
    return ActivityCachedData.fromJson(json);
  }

  void writeCache(ActivityCachedData data) => _writeJson(cachePath, data.toJson());

  ActivitySubscription readSubscription() {
    final json = _readJson(subscriptionPath);
    if (json == null) return const ActivitySubscription();
    return ActivitySubscription.fromJson(json);
  }

  void writeSubscription(ActivitySubscription subscription) =>
      _writeJson(subscriptionPath, subscription.toJson());

  ActivityMonitorState? readMonitorState() {
    final json = _readJson(monitorPath);
    if (json == null) return null;
    return ActivityMonitorState.fromJson(json);
  }

  void writeMonitorState(ActivityMonitorState state) =>
      _writeJson(monitorPath, state.toJson());

  double? readPersonalGoal() {
    final json = _readJson(goalPath);
    final raw = json?['goal'];
    return raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');
  }

  void writePersonalGoal(double? goal) => _writeJson(goalPath, {'goal': goal});

  ActivityBackgroundState readBackgroundState() {
    final json = _readJson(bgMonitorPath);
    if (json == null) return const ActivityBackgroundState();
    return ActivityBackgroundState.fromJson(json);
  }

  void writeBackgroundState(ActivityBackgroundState state) =>
      _writeJson(bgMonitorPath, state.toJson());

  /// 跨 Isolate 安全的后台状态事务更新：在文件排他锁内重读、合并并原子落盘。
  ActivityBackgroundState updateBackgroundState(
    ActivityBackgroundState Function(ActivityBackgroundState current) updater,
  ) {
    if (inMemory) {
      return updater(const ActivityBackgroundState());
    }
    RandomAccessFile? lockRaf;
    try {
      final lockFile = File('$bgMonitorPath.lock');
      lockFile.parent.createSync(recursive: true);
      lockRaf = lockFile.openSync(mode: FileMode.write);
      lockRaf.lockSync(FileLock.exclusive);
      final current = readBackgroundState();
      final next = updater(current);
      writeBackgroundState(next);
      return next;
    } catch (_) {
      final current = readBackgroundState();
      final next = updater(current);
      writeBackgroundState(next);
      return next;
    } finally {
      try {
        lockRaf?.unlockSync();
      } catch (_) {}
      try {
        lockRaf?.closeSync();
      } catch (_) {}
    }
  }

  void clearAll() {
    if (inMemory) return;
    for (final path in [cachePath, subscriptionPath, monitorPath, bgMonitorPath, goalPath]) {
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }
}
