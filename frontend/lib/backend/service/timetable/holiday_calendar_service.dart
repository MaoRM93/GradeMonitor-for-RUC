/// 远端节假日与校历事件配置读取服务。
///
/// 配置文件格式说明见项目根目录 `holiday_calendar_format.md`。
/// 未配置远端地址时仅读取本地缓存，不影响正常课表功能。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../storage/cache_storage.dart';

/// 节假日/调休/校历事件类型。
enum HolidayEntryType {
  /// 法定节假日（休）。
  holiday,

  /// 调休补班（班）。
  workday,

  /// 普通校历事件（如开学、放假、考试周等）。
  event;

  static HolidayEntryType parse(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'holiday' => HolidayEntryType.holiday,
      'workday' => HolidayEntryType.workday,
      _ => HolidayEntryType.event,
    };
  }

  String get defaultBadge => switch (this) {
        HolidayEntryType.holiday => '休',
        HolidayEntryType.workday => '班',
        HolidayEntryType.event => '',
      };
}

/// 单条节假日或校历事件记录。
class HolidayCalendarEntry {
  final String date; // yyyy-MM-dd
  final String name;
  final HolidayEntryType type;
  final String badge;
  final String note;

  const HolidayCalendarEntry({
    required this.date,
    required this.name,
    required this.type,
    this.badge = '',
    this.note = '',
  });

  String get effectiveBadge => badge.isNotEmpty ? badge : type.defaultBadge;

  factory HolidayCalendarEntry.fromJson(Map<String, dynamic> json) {
    final type = HolidayEntryType.parse(json['type']?.toString());
    return HolidayCalendarEntry(
      date: (json['date']?.toString() ?? '').trim(),
      name: (json['name']?.toString() ?? '').trim(),
      type: type,
      badge: (json['badge']?.toString() ?? '').trim(),
      note: (json['note']?.toString() ?? '').trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'date': date,
        'name': name,
        'type': type.name,
        if (badge.isNotEmpty) 'badge': badge,
        if (note.isNotEmpty) 'note': note,
      };
}

/// 节假日配置文件模型。
class HolidayCalendarConfig {
  final int version;
  final String updatedAt;
  final List<HolidayCalendarEntry> entries;

  const HolidayCalendarConfig({
    this.version = 1,
    this.updatedAt = '',
    this.entries = const <HolidayCalendarEntry>[],
  });

  factory HolidayCalendarConfig.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'];
    final list = <HolidayCalendarEntry>[];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is Map) {
          final entry = HolidayCalendarEntry.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          final validDate = RegExp(r'^\d{4}-\d{2}-\d{2}$')
              .hasMatch(entry.date);
          if (validDate && entry.name.isNotEmpty) {
            list.add(entry);
          }
        }
      }
    }
    return HolidayCalendarConfig(
      version: json['version'] is int ? json['version'] as int : 1,
      updatedAt: (json['updated_at']?.toString() ?? '').trim(),
      entries: list,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        if (updatedAt.isNotEmpty) 'updated_at': updatedAt,
        'entries': entries.map((e) => e.toJson()).toList(growable: false),
      };
}

/// 节假日日历服务（单例）。
///
/// 可通过构建参数 `--dart-define=GM_HOLIDAY_CONFIG_URL=https://...`
/// 或运行时调用 [setRemoteUrl] 指定服务器上的配置文件地址。
class HolidayCalendarService {
  HolidayCalendarService._();

  static final HolidayCalendarService instance = HolidayCalendarService._();

  static const String _envRemoteUrl = String.fromEnvironment(
    'GM_HOLIDAY_CONFIG_URL',
  );
  static const String _cacheFileName = 'holiday_calendar.json';

  String _remoteUrl = _envRemoteUrl.trim();
  HolidayCalendarConfig _config = const HolidayCalendarConfig();
  final Map<String, List<HolidayCalendarEntry>> _byDate =
      <String, List<HolidayCalendarEntry>>{};
  bool _cacheLoaded = false;

  /// 数据变更通知，界面可监听以刷新节假日角标。
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  String get remoteUrl => _remoteUrl;
  HolidayCalendarConfig get config => _config;

  void setRemoteUrl(String? url) {
    _remoteUrl = (url ?? '').trim();
  }

  static String formatDateKey(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// 查询某一天的全部节假日/校历事件。
  List<HolidayCalendarEntry> entriesForDate(DateTime date) {
    if (!_cacheLoaded) {
      loadCached(notify: false);
    }
    return _byDate[formatDateKey(date)] ?? const <HolidayCalendarEntry>[];
  }

  /// 查询某一天的首条节假日/校历事件（优先休/班）。
  HolidayCalendarEntry? primaryEntryForDate(DateTime date) {
    final list = entriesForDate(date);
    if (list.isEmpty) return null;
    for (final e in list) {
      if (e.type == HolidayEntryType.holiday ||
          e.type == HolidayEntryType.workday) {
        return e;
      }
    }
    return list.first;
  }

  /// 直接从 JSON 字符串加载（用于测试或手动导入）。
  bool loadFromJsonString(String raw, {bool persist = false}) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return false;
      final parsed = HolidayCalendarConfig.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
      _applyConfig(parsed);
      if (persist) {
        _writeCache(raw);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 读取本地缓存文件。
  void loadCached({bool notify = true}) {
    _cacheLoaded = true;
    try {
      final file = _cacheFile();
      if (file == null || !file.existsSync()) return;
      final raw = file.readAsStringSync();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        _applyConfig(HolidayCalendarConfig.fromJson(decoded), notify: notify);
      }
    } catch (_) {}
  }

  /// 从已配置的服务器 URL 拉取最新节假日配置。
  Future<bool> refresh() async {
    final url = _remoteUrl;
    if (url.isEmpty) return false;
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final body = await _download(client, Uri.parse(url))
          .timeout(const Duration(seconds: 15));
      if (body == null) return false;
      return loadFromJsonString(body, persist: true);
    } catch (_) {
      return false;
    } finally {
      client?.close(force: true);
    }
  }

  Future<String?> _download(HttpClient client, Uri uri) async {
    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final res = await req.close();
    if (res.statusCode < 200 || res.statusCode >= 300) return null;
    return utf8.decodeStream(res);
  }

  void _applyConfig(HolidayCalendarConfig next, {bool notify = true}) {
    _cacheLoaded = true;
    _config = next;
    _byDate.clear();
    for (final entry in next.entries) {
      _byDate.putIfAbsent(entry.date, () => <HolidayCalendarEntry>[]).add(entry);
    }
    if (notify) revision.value++;
  }

  File? _cacheFile() {
    try {
      final dir = CacheStorage.getDataDir();
      if (dir.isEmpty) return null;
      return File('$dir${Platform.pathSeparator}$_cacheFileName');
    } catch (_) {
      return null;
    }
  }

  void _writeCache(String raw) {
    try {
      final file = _cacheFile();
      if (file == null) return;
      file.parent.createSync(recursive: true);
      CacheStorage.atomicWriteText(file.path, raw);
    } catch (_) {}
  }

  @visibleForTesting
  void resetForTest() {
    _config = const HolidayCalendarConfig();
    _byDate.clear();
    _cacheLoaded = false;
    _remoteUrl = '';
    revision.value++;
  }
}
