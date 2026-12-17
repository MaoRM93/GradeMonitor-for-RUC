/// 预计进度与模拟成绩的独立存储。
///
/// 与正式成绩缓存（local_grades.json）、ui_prefs.json、通知状态完全隔离：
/// 每个账号一份独立 JSON 文件，位于数据目录下，使用临时文件 + rename 原子写。
library;

import 'dart:convert';
import 'dart:io';

import '../../storage/cache_storage.dart';
import 'planning_snapshot.dart';

/// 单账号的在修/模拟覆盖数据。
class PlanningOverlay {
  PlanningOverlay({List<InProgressCourse> courses = const <InProgressCourse>[]})
      : _courses = List<InProgressCourse>.of(courses);

  final List<InProgressCourse> _courses;

  List<InProgressCourse> get courses => List<InProgressCourse>.unmodifiable(_courses);

  bool get isEmpty => _courses.isEmpty;
  bool get isNotEmpty => _courses.isNotEmpty;
  int get length => _courses.length;

  InProgressCourse? byKth(String kth) {
    for (final c in _courses) {
      if (c.kth == kth) return c;
    }
    return null;
  }

  /// 新增或替换（以 kth 为主键）。返回新的不可变列表。
  PlanningOverlay upsert(InProgressCourse course) {
    final next = <InProgressCourse>[];
    var replaced = false;
    for (final c in _courses) {
      if (c.kth == course.kth) {
        next.add(course);
        replaced = true;
      } else {
        next.add(c);
      }
    }
    if (!replaced) next.add(course);
    return PlanningOverlay(courses: next);
  }

  PlanningOverlay remove(String kth) =>
      PlanningOverlay(courses: _courses.where((c) => c.kth != kth).toList());

  PlanningOverlay update(String kth, InProgressCourse Function(InProgressCourse) f) {
    final course = byKth(kth);
    if (course == null) return this;
    return upsert(f(course));
  }

  /// 清空手动关联但保留自动匹配结果。
  PlanningOverlay clearManualLink(String kth) =>
      update(kth, (c) => c.copyWith(manualRequirementId: null));

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': 1,
        'courses': _courses.map((c) => c.toJson()).toList(),
      };

  static PlanningOverlay fromJson(Object? raw) {
    if (raw is! Map) return PlanningOverlay();
    final list = raw['courses'];
    if (list is! List) return PlanningOverlay();
    final out = <InProgressCourse>[];
    final seen = <String>{};
    for (final item in list) {
      final c = InProgressCourse.fromJson(item);
      if (c == null) continue;
      if (seen.add(c.kth)) {
        out.add(c);
      } else {
        final idx = out.indexWhere((e) => e.kth == c.kth);
        out[idx] = c;
      }
    }
    return PlanningOverlay(courses: out);
  }
}

/// 按账号隔离的独立 JSON 存储。
///
/// - 目录可注入（测试用临时目录），默认 [CacheStorage.getDataDir]；
/// - 账号为空时使用 'guest' 文件，避免读到其他账号的数据；
/// - 文件名对账号做稳定哈希，不暴露账号原文；
/// - 写入使用同目录临时文件 + rename 原子替换。
class PlanningOverlayStore {
  PlanningOverlayStore({String? directory, required String account})
      : directory = directory ?? CacheStorage.getDataDir(),
        account = account.trim();

  /// 从应用设置账号构造。
  factory PlanningOverlayStore.forAccount(String account, {String? directory}) =>
      PlanningOverlayStore(directory: directory, account: account);

  final String directory;
  final String account;

  static const String _prefix = 'planning_overlay_';

  /// 稳定 FNV-1a 64 位哈希（十六进制），用于文件名隔离账号。
  static String accountKey(String account) {
    final normalized = account.trim();
    final seed = normalized.isEmpty ? 'guest' : normalized;
    var hash = 0xcbf29ce484222325;
    for (final code in utf8.encode(seed)) {
      hash ^= code;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash.toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }

  String get filePath {
    final sep = Platform.isWindows ? '\\' : '/';
    final dir = directory.endsWith('/') || directory.endsWith('\\')
        ? directory.substring(0, directory.length - 1)
        : directory;
    return '$dir$sep$_prefix${accountKey(account)}.json';
  }

  /// 同步读取；文件不存在、损坏或格式不符时返回空覆盖。
  PlanningOverlay load() {
    try {
      final file = File(filePath);
      if (!file.existsSync()) return PlanningOverlay();
      final raw = file.readAsStringSync();
      if (raw.trim().isEmpty) return PlanningOverlay();
      return PlanningOverlay.fromJson(jsonDecode(raw));
    } catch (_) {
      return PlanningOverlay();
    }
  }

  /// 原子写入：同目录临时文件写入并 flush，再替换目标文件。
  /// 不触碰 local_grades.json 等正式缓存。
  Future<void> save(PlanningOverlay overlay) async {
    await writeAsync(overlay);
  }

  Future<void> writeAsync(PlanningOverlay overlay) async {
    final dir = Directory(directory);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final target = filePath;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmp = File('$target.$pid.$stamp.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(overlay.toJson());
    try {
      final raf = tmp.openSync(mode: FileMode.writeOnly);
      try {
        raf.writeFromSync(utf8.encode(encoded));
        raf.flushSync();
      } finally {
        raf.closeSync();
      }
      try {
        tmp.renameSync(target);
      } on FileSystemException {
        final existing = File(target);
        if (existing.existsSync()) existing.deleteSync();
        tmp.renameSync(target);
      }
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  /// 同步写入（供需要立即落盘的简单场景使用）。
  void saveSync(PlanningOverlay overlay) {
    final dir = Directory(directory);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final target = filePath;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmp = File('$target.$pid.$stamp.tmp');
    final encoded = const JsonEncoder.withIndent('  ').convert(overlay.toJson());
    try {
      final raf = tmp.openSync(mode: FileMode.writeOnly);
      try {
        raf.writeFromSync(utf8.encode(encoded));
        raf.flushSync();
      } finally {
        raf.closeSync();
      }
      try {
        tmp.renameSync(target);
      } on FileSystemException {
        final existing = File(target);
        if (existing.existsSync()) existing.deleteSync();
        tmp.renameSync(target);
      }
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }
}
