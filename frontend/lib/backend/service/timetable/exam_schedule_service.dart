/// 教务系统期末考试日程检测与缓存服务。
///
/// 规则：
/// - 仅真实教学周第 14、15、16 周自动检测；
/// - 尚未取得有效数据前：北京时间 08:30–19:30 每 50 分钟最多检测一次；
/// - 已取得有效数据后：每 72 小时最多检测一次；
/// - 检测失败、空结果、解析异常、认证失败、缺少凭据均计入节流，不删除旧数据；
/// - 缓存按账号 + 学期隔离持久化，读写使用项目原子写/备份恢复设施；
/// - 通知由本服务发送并持久化待发送状态，不依赖课表页面生命周期；
/// - 考试只保留可信开始时间，不保存或推算结束时间。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:grademonitor/backend/auth/login_manager.dart';
import 'package:grademonitor/backend/service/grade_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/backend/storage/timetable_storage.dart';
import 'package:grademonitor/backend/service/timetable/timetable_models.dart';
import 'package:grademonitor/backend/service/timetable/timetable_time.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/notification_service.dart';

final AppLogger _logger = AppLogger('backend.service.timetable.exam_schedule');

enum ExamFetchStatus { ok, empty, failed, skipped }

typedef ExamNotifyCallback = Future<void> Function(String title, String body);

/// 测试环境中禁止自动回退到生产传输/通知时抛出的明确错误。
class ExamDependencyNotInjected extends StateError {
  ExamDependencyNotInjected(super.message);
}

class ExamApiException implements Exception {
  final String message;
  final String code;
  final bool authFailure;

  const ExamApiException(
    this.message, {
    this.code = '',
    this.authFailure = false,
  });

  @override
  String toString() => 'ExamApiException($code): $message';
}

/// 可注入传输层抽象（便于离线测试）。
abstract class ExamTransport {
  Future<Map<String, dynamic>> post(
    String url,
    Map<String, dynamic> body,
    HttpSession session,
  );
}

typedef ExamFetchFn = Future<Map<String, dynamic>> Function(
  String url,
  Map<String, dynamic> body,
  HttpSession session,
);

class ExamFetchTransport implements ExamTransport {
  final ExamFetchFn fetch;

  const ExamFetchTransport(this.fetch);

  @override
  Future<Map<String, dynamic>> post(
    String url,
    Map<String, dynamic> body,
    HttpSession session,
  ) =>
      fetch(url, body, session);
}

/// 真实传输实现：复用 `TeachingAuth.query` + `HttpSession.post`。
///
/// `TeachingAuth.query` 自己创建并关闭实际认证会话；传入的 [session] 仅作为
/// 接口兼容占位，不会被关闭或复用为登录态，避免误关共享认证会话。
class ExamRemoteTransport implements ExamTransport {
  final String account;
  final String password;
  final Duration timeout;

  const ExamRemoteTransport({
    required this.account,
    required this.password,
    this.timeout = const Duration(seconds: 20),
  });

  @override
  Future<Map<String, dynamic>> post(
    String url,
    Map<String, dynamic> body,
    HttpSession session,
  ) {
    return TeachingAuth.query(
      account,
      password,
      (authorizedSession) => _postWithSession(authorizedSession, url, body),
      GradeService.isAuthFailure,
    );
  }

  Future<Map<String, dynamic>> _postWithSession(
    HttpSession session,
    String url,
    Map<String, dynamic> body,
  ) async {
    final jwt = session.getCookieDict(domain: GradeService.jwDomain)['token'];
    if (jwt == null || jwt.isEmpty) {
      throw const SessionExpiredException(
        'Missing JWT token in session cookies.',
      );
    }
    final headers = <String, String>{
      'Accept': 'application/json, text/plain, */*',
      'Authorization': 'Bearer $jwt',
      'token': jwt,
      'userRoleCode': 'student',
      'app': 'PCWEB',
      'locale': 'zh_CN',
      'x-requested-with': 'XMLHttpRequest',
      'referer': 'https://jw.ruc.edu.cn/Njw2017/index.html',
    };
    try {
      final response = await session.post(
        url,
        jsonBody: body,
        headers: headers,
        timeout: timeout,
      );
      if (response.statusCode == 401) {
        throw const ExamApiException(
          'HTTP 401',
          code: 'http_401',
          authFailure: true,
        );
      }
      if (response.statusCode == 429) {
        throw const ExamApiException('请求过于频繁，请稍后再试', code: 'http_429');
      }
      if (!response.ok) {
        throw ExamApiException(
          'HTTP ${response.statusCode}',
          code: 'http_${response.statusCode}',
        );
      }
      final dynamic decoded;
      try {
        decoded = jsonDecode(response.text);
      } catch (_) {
        throw const ExamApiException('响应不是合法 JSON', code: 'bad_json');
      }
      if (decoded is! Map) {
        throw const ExamApiException('响应结构异常', code: 'bad_shape');
      }
      final map = Map<String, dynamic>.from(decoded);
      final errorCode = (map['errorCode'] ?? '').toString();
      final errorMessage = (map['errorMessage'] ?? '').toString();
      if (GradeService.isAuthFailure(errorCode) ||
          GradeService.isAuthFailure(errorMessage)) {
        throw ExamApiException(
          'HTTP 401',
          code: errorCode.isNotEmpty ? errorCode : 'auth_failed',
          authFailure: true,
        );
      }
      return map;
    } on ExamApiException {
      rethrow;
    } on SessionExpiredException {
      rethrow;
    } on TimeoutException {
      throw const ExamApiException('请求超时', code: 'timeout');
    } on SocketException {
      throw const ExamApiException('网络不可用', code: 'offline');
    } on IOException {
      throw const ExamApiException('网络异常', code: 'offline');
    }
  }
}

class ExamScheduleItem {
  final String id;
  final String courseCode;
  final String classNo;
  final String courseName;
  final String examName;
  final DateTime start;
  final String location;
  final String teacher;
  final String sessionName;
  final String semesterId;
  final bool hasConflict;
  final String seatNo;
  final String ticketNo;

  const ExamScheduleItem({
    required this.id,
    this.courseCode = '',
    this.classNo = '',
    required this.courseName,
    required this.examName,
    required this.start,
    required this.location,
    required this.teacher,
    required this.sessionName,
    required this.semesterId,
    this.hasConflict = false,
    this.seatNo = '',
    this.ticketNo = '',
  });

  /// 课程身份：优先课程编号 + 课堂号，缺失时退回记录 ID / 课程名。
  String get identityKey {
    if (courseCode.isNotEmpty || classNo.isNotEmpty) {
      return '$courseCode|$classNo';
    }
    if (id.isNotEmpty) return id;
    return courseName;
  }

  String get startTimeText {
    final y = start.year.toString().padLeft(4, '0');
    final m = start.month.toString().padLeft(2, '0');
    final d = start.day.toString().padLeft(2, '0');
    final hh = start.hour.toString().padLeft(2, '0');
    final mm = start.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  /// 变更匹配键：包含课程身份、开始时间、场次与地点，避免同课程多场考试互相覆盖；
  /// 不包含排考记录 ID，因此单纯 ID 变化不会触发误报。
  String get matchKey =>
      '$identityKey|$startTimeText|$sessionName|$location';

  /// 完整业务内容签名（不含排考记录 ID），用于“完全重复记录”去重。
  String get contentSignature => [
        identityKey,
        startTimeText,
        courseName,
        examName,
        location,
        teacher,
        sessionName,
        semesterId,
        hasConflict ? '1' : '0',
        seatNo,
        ticketNo,
      ].join('|');

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'courseCode': courseCode,
        'classNo': classNo,
        'courseName': courseName,
        'examName': examName,
        'start': start.toIso8601String(),
        'location': location,
        'teacher': teacher,
        'sessionName': sessionName,
        'semesterId': semesterId,
        'hasConflict': hasConflict,
        'seatNo': seatNo,
        'ticketNo': ticketNo,
      };

  static ExamScheduleItem? fromJson(Map<String, dynamic> json) {
    final startRaw = json['start']?.toString() ?? '';
    final start = DateTime.tryParse(startRaw);
    if (start == null) return null;
    return ExamScheduleItem(
      id: (json['id']?.toString() ?? '').trim(),
      courseCode: (json['courseCode']?.toString() ?? '').trim(),
      classNo: (json['classNo']?.toString() ?? '').trim(),
      courseName: (json['courseName']?.toString() ?? '').trim(),
      examName: (json['examName']?.toString() ?? '').trim(),
      start: start,
      location: (json['location']?.toString() ?? '').trim(),
      teacher: (json['teacher']?.toString() ?? '').trim(),
      sessionName: (json['sessionName']?.toString() ?? '').trim(),
      semesterId: (json['semesterId']?.toString() ?? '').trim(),
      hasConflict: json['hasConflict'] == true,
      seatNo: (json['seatNo']?.toString() ?? '').trim(),
      ticketNo: (json['ticketNo']?.toString() ?? '').trim(),
    );
  }
}

class ExamFetchResult {
  final ExamFetchStatus status;
  final List<ExamScheduleItem> items;
  final String? errorMessage;
  final String? notifyTitle;
  final String? notifyBody;

  const ExamFetchResult({
    required this.status,
    this.items = const <ExamScheduleItem>[],
    this.errorMessage,
    this.notifyTitle,
    this.notifyBody,
  });
}

class ExamFailureNotice {
  final int seq;
  final String message;

  const ExamFailureNotice({required this.seq, required this.message});
}

class ExamBackgroundCheckResult {
  final ExamFetchResult result;
  final Duration? nextDelay;
  final bool calendarAvailable;

  const ExamBackgroundCheckResult({
    required this.result,
    required this.nextDelay,
    required this.calendarAvailable,
  });
}

class ExamBackgroundContext {
  final String semesterId;
  final DateTime weekStartDate;
  final int actualWeek;

  const ExamBackgroundContext({
    required this.semesterId,
    required this.weekStartDate,
    required this.actualWeek,
  });
}

class _PendingNotification {
  final String id;
  final String title;
  final String body;
  final DateTime createdAt;
  final String? dateIso;

  const _PendingNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    this.dateIso,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'body': body,
        'dateIso': dateIso,
        'createdAt': createdAt.toIso8601String(),
      };

  static _PendingNotification? fromJson(Map<String, dynamic> json) {
    final title = (json['title']?.toString() ?? '').trim();
    final body = (json['body']?.toString() ?? '').trim();
    if (title.isEmpty || body.isEmpty) return null;
    final createdAt =
        DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
    final id = (json['id']?.toString() ?? '').trim();
    return _PendingNotification(
      id: id.isNotEmpty ? id : '$title|$body|${createdAt.toIso8601String()}',
      title: title,
      body: body,
      createdAt: createdAt,
      dateIso: json['dateIso'] as String?,
    );
  }
}

class _SemesterExamCache {
  final String semesterId;
  DateTime? lastFetchAt;
  bool hasData;
  List<ExamScheduleItem> items;
  List<_PendingNotification> pending;
  String? lastError;

  _SemesterExamCache({
    required this.semesterId,
    this.lastFetchAt,
    this.hasData = false,
    this.items = const <ExamScheduleItem>[],
    List<_PendingNotification>? pending,
    this.lastError,
  }) : pending = pending ?? <_PendingNotification>[];

  Map<String, dynamic> toJson() => <String, dynamic>{
        'semesterId': semesterId,
        'lastFetchAt': lastFetchAt?.toIso8601String(),
        'hasData': hasData,
        'items': items.map((e) => e.toJson()).toList(growable: false),
        'pendingNotifications':
            pending.map((e) => e.toJson()).toList(growable: false),
        if (lastError != null) 'lastError': lastError,
      };

  static _SemesterExamCache fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final list = <ExamScheduleItem>[];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is Map) {
          final parsed = ExamScheduleItem.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed != null) list.add(parsed);
        }
      }
    }
    final pending = <_PendingNotification>[];
    final rawPending = json['pendingNotifications'];
    if (rawPending is List) {
      for (final item in rawPending) {
        if (item is Map) {
          final parsed = _PendingNotification.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed != null) pending.add(parsed);
        }
      }
    }
    final lastFetchAt = DateTime.tryParse(json['lastFetchAt']?.toString() ?? '');
    return _SemesterExamCache(
      semesterId: (json['semesterId']?.toString() ?? '').trim(),
      lastFetchAt: lastFetchAt,
      hasData: json['hasData'] == true || list.isNotEmpty,
      items: list,
      pending: pending,
      lastError: (json['lastError']?.toString() ?? '').trim().isEmpty
          ? null
          : json['lastError'].toString(),
    );
  }
}

class _ExamProcessLock {
  final String path;
  final String ownerId;

  const _ExamProcessLock(this.path, this.ownerId);
}

class _ExamRequestToken {
  final int id;
  final int epoch;
  final String account;
  final String semesterId;
  bool cancelled = false;

  _ExamRequestToken({
    required this.id,
    required this.epoch,
    required this.account,
    required this.semesterId,
  });
}

class ExamScheduleService {
  ExamScheduleService._();

  static final ExamScheduleService instance = ExamScheduleService._();

  static const String _baseUrl =
      'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/ksgl_xsdksapck';
  static const String batchEndpoint =
      '$_baseUrl/findKwglPkcsszlb?resourceCode=XSMH0604&apiCode=jw.xsd.xsdInfo.controller.KsapckController.findKwglPkcsszlb';
  static const String scheduleEndpoint =
      '$_baseUrl/findXsksapNew?resourceCode=XSMH0604&apiCode=jw.xsd.xsdInfo.controller.KsapckController.findXsksapNew';
  static const String _cacheFileName = 'exam_schedule_cache.json';
  static const String _lockFileName = 'exam_schedule.lock';

  static const Set<int> autoFetchWeeks = <int>{14, 15, 16};
  static const int _windowStartMinutes = 8 * 60 + 30; // 08:30
  static const int _windowEndMinutes = 19 * 60 + 30; // 19:30
  static const Duration _emptyRetryInterval = Duration(minutes: 50);
  static const Duration _filledRefreshInterval = Duration(days: 3);
  static const Duration _overallTimeout = Duration(seconds: 30);
  static const Duration _notifyTimeout = Duration(seconds: 8);
  static const Duration _pausedCheckDelay = Duration(hours: 6);

  /// 测试环境由 `flutter_test_config.dart` 置为 true：
  /// 未注入依赖时必须抛出 [ExamDependencyNotInjected]，绝不访问生产网络/通知。
  static bool blockProductionTransport = false;
  static bool blockProductionNotifier = false;

  /// 按 `accountHash` 隔离的内存缓存。
  final Map<String, Map<String, _SemesterExamCache>> _cachesByAccount =
      <String, Map<String, _SemesterExamCache>>{};
  final Map<String, String> _accountsByKey = <String, String>{};
  final Map<String, DateTime?> _cacheMtimeByKey = <String, DateTime?>{};
  final Set<String> _loadedAccounts = <String>{};

  /// 进程内最近一次检测尝试时间；即使磁盘写入失败，也能在当前进程保守节流。
  final Map<String, DateTime> _memoryAttempts = <String, DateTime>{};

  /// 最近一次磁盘写入失败的账号缓存键；恢复写盘前保留内存状态避免丢待发通知。
  final Set<String> _dirtyAccounts = <String>{};

  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final ValueNotifier<ExamFailureNotice?> failureNotice =
      ValueNotifier<ExamFailureNotice?>(null);
  int? _activeRequestId;
  int _requestSeq = 0;
  int _failureSeq = 0;
  int _pendingSeq = 0;
  int _epoch = 0;
  int _lockSeq = 0;

  @visibleForTesting
  ExamTransport? testTransport;

  @visibleForTesting
  ExamNotifyCallback? testNotifier;

  /// 可返回明确投递结果的模拟通知实现（不抛出异常时也可模拟权限关闭/失败）。
  @visibleForTesting
  Future<NotificationDeliveryStatus> Function(String title, String body)?
      testNotifierWithResult;

  /// 获取跨进程锁之后、重读磁盘复核资格之前调用，用于测试并发竞态。
  @visibleForTesting
  Future<void> Function()? testAfterLockAcquired;

  @visibleForTesting
  bool Function(String flagKey)? testFlagChecker;

  @visibleForTesting
  String? Function()? testCredentialLoader;

  @visibleForTesting
  Duration? testOverallTimeout;

  @visibleForTesting
  Duration? testNotifyTimeout;

  @visibleForTesting
  void resetForTest() {
    _cachesByAccount.clear();
    _accountsByKey.clear();
    _cacheMtimeByKey.clear();
    _loadedAccounts.clear();
    _memoryAttempts.clear();
    _dirtyAccounts.clear();
    _activeRequestId = null;
    _requestSeq = 0;
    _failureSeq = 0;
    _pendingSeq = 0;
    _epoch++;
    _lockSeq = 0;
    testTransport = null;
    testNotifier = null;
    testNotifierWithResult = null;
    testAfterLockAcquired = null;
    testFlagChecker = null;
    testCredentialLoader = null;
    testOverallTimeout = null;
    testNotifyTimeout = null;
    failureNotice.value = null;
    revision.value = 0;
  }

  /// 仅清空内存缓存，保留磁盘文件（模拟应用重启后重新从磁盘读取）。
  @visibleForTesting
  void clearMemoryCacheForTest() {
    _cachesByAccount.clear();
    _accountsByKey.clear();
    _cacheMtimeByKey.clear();
    _loadedAccounts.clear();
    _memoryAttempts.clear();
    _dirtyAccounts.clear();
    _activeRequestId = null;
  }

  /// 退出登录、切换账号或清理缓存时调用，使在途请求与旧待发通知失效。
  void onAccountChanged({String? previousAccount}) {
    _epoch++;
    final account = (previousAccount ?? '').trim();
    if (account.isNotEmpty) {
      _dropPendingNotificationsForAccount(account);
    }
    revision.value++;
  }

  /// 功能开关变更后调用：关闭检测时使在途请求与待发通知失效。
  void onFlagsChanged() {
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      _epoch++;
      final active = (CacheStorage.activeAccount ?? '').trim();
      if (active.isNotEmpty) {
        _dropPendingNotificationsForAccount(active);
      }
    }
    revision.value++;
  }

  bool _isFlagEnabled(String flagKey) {
    final checker = testFlagChecker;
    if (checker != null) return checker(flagKey);
    try {
      return FeatureGatesStorage.gateEnabled(flagKey);
    } catch (_) {
      return false;
    }
  }

  String _resolveAccount(String? account) {
    final trimmed = (account ?? CacheStorage.activeAccount ?? '').trim();
    return trimmed;
  }

  String _accountKey(String account) => CacheStorage.accountHash(account);

  bool _isActiveAccount(String account) {
    final active = (CacheStorage.activeAccount ?? '').trim();
    if (active.isEmpty) return false;
    return _accountKey(active) == _accountKey(account);
  }

  bool _isCacheMapText(String raw) {
    try {
      return jsonDecode(raw) is Map;
    } catch (_) {
      return false;
    }
  }

  String? _cacheFilePath(String account) {
    try {
      return CacheStorage.getAccountFilePath(_cacheFileName, account: account);
    } catch (e) {
      _logger.warning('Failed to resolve exam cache path: ${e.runtimeType}');
      return null;
    }
  }

  DateTime? _fileMtime(String? path) {
    if (path == null) return null;
    try {
      final file = File(path);
      return file.existsSync() ? file.lastModifiedSync() : null;
    } catch (_) {
      return null;
    }
  }

  Map<String, _SemesterExamCache> _loadAccountCache(
    String account, {
    bool force = false,
  }) {
    final key = _accountKey(account);
    final path = _cacheFilePath(account);
    final mtime = _fileMtime(path);
    final existing = _cachesByAccount[key];
    if (!force &&
        existing != null &&
        _loadedAccounts.contains(key) &&
        _cacheMtimeByKey[key] == mtime) {
      return existing;
    }

    final map = <String, _SemesterExamCache>{};
    if (path != null) {
      try {
        final raw = CacheStorage.readTextWithRecovery(
          path,
          validator: _isCacheMapText,
        );
        if (raw != null && raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            for (final entry in decoded.entries) {
              if (entry.value is! Map) continue;
              final cache = _SemesterExamCache.fromJson(
                (entry.value as Map).map((k, v) => MapEntry(k.toString(), v)),
              );
              if (cache.semesterId.isNotEmpty) {
                map[cache.semesterId] = cache;
              }
            }
          } else {
            _logger.warning('Exam cache file format invalid; ignoring.');
          }
        }
      } catch (e) {
        _logger.warning('Failed to read exam schedule cache: ${e.runtimeType}');
      }
    }
    _cachesByAccount[key] = map;
    _accountsByKey[key] = account;
    _loadedAccounts.add(key);
    _cacheMtimeByKey[key] = mtime;
    return map;
  }

  bool _saveAccountCache(
    String account,
    Map<String, _SemesterExamCache> accountMap,
  ) {
    final key = _accountKey(account);
    _cachesByAccount[key] = accountMap;
    _accountsByKey[key] = account;
    _loadedAccounts.add(key);
    final path = _cacheFilePath(account);
    if (path == null) {
      _cacheMtimeByKey[key] = null;
      return false;
    }
    try {
      final payload = <String, dynamic>{
        for (final entry in accountMap.entries) entry.key: entry.value.toJson(),
      };
      CacheStorage.atomicWriteJson(path, payload);
      _cacheMtimeByKey[key] = _fileMtime(path);
      _dirtyAccounts.remove(key);
      return true;
    } catch (e) {
      // 保留内存中的有效结果，当前进程不重复请求；磁盘旧副本待下次写入恢复。
      // 返回 false 让调用方在持久化失败时采取保守策略（例如暂不投递通知）。
      _cacheMtimeByKey[key] = _fileMtime(path);
      _dirtyAccounts.add(key);
      _logger.warning('Failed to save exam schedule cache: ${e.runtimeType}');
      return false;
    }
  }

  void _dropPendingNotificationsForAccount(String account) {
    final resolved = account.trim();
    if (resolved.isEmpty) return;
    try {
      final map = _loadAccountCache(resolved, force: true);
      var changed = false;
      for (final cache in map.values) {
        if (cache.pending.isNotEmpty) {
          cache.pending.clear();
          changed = true;
        }
      }
      if (changed) {
        _saveAccountCache(resolved, map);
      }
    } catch (e) {
      _logger.warning('Failed to drop pending exam notifications: ${e.runtimeType}');
    }
  }

  // 缓考可能登记在上学期，展示按考试日期而非批次所属学期匹配。
  List<ExamScheduleItem> itemsForWeek(DateTime? monday, {required String account}) {
    if (account.isEmpty || monday == null) return const [];
    final end = monday.add(const Duration(days: 7));
    return [
      for (final cache in _loadAccountCache(account).values)
        for (final item in cache.items)
          if (!item.start.isBefore(monday) && item.start.isBefore(end)) item,
    ];
  }

  List<ExamScheduleItem> itemsForSemester(
    String semesterId, {
    String? account,
  }) {
    final resolvedAccount = _resolveAccount(account);
    if (resolvedAccount.isEmpty || semesterId.isEmpty) {
      return const <ExamScheduleItem>[];
    }
    final map = _loadAccountCache(resolvedAccount);
    final items = map[semesterId]?.items ?? const <ExamScheduleItem>[];
    return List<ExamScheduleItem>.unmodifiable(items);
  }

  int pendingNotificationCountForTest({
    String semesterId = '',
    String? account,
  }) {
    final resolvedAccount = _resolveAccount(account);
    if (resolvedAccount.isEmpty) return 0;
    final map = _loadAccountCache(resolvedAccount);
    if (semesterId.isNotEmpty) {
      return map[semesterId]?.pending.length ?? 0;
    }
    return map.values.fold<int>(0, (sum, c) => sum + c.pending.length);
  }

  /// 根据真实校历（周一日期）和当前北京时间计算实际教学周；缺失时返回 null。
  static int? computeActualTeachingWeek({
    required DateTime? startMonday,
    required DateTime nowWall,
  }) {
    if (startMonday == null) return null;
    final today = DateTime.utc(nowWall.year, nowWall.month, nowWall.day);
    final start = DateTime.utc(
      startMonday.year,
      startMonday.month,
      startMonday.day,
    );
    final diffDays = today.difference(start).inDays;
    if (diffDays < 0) return 0;
    return (diffDays ~/ 7) + 1;
  }

  bool shouldAutoFetch({
    required int? currentWeek,
    required DateTime nowWall,
    required String semesterId,
    String? account,
  }) {
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      return false;
    }
    if (currentWeek == null || !autoFetchWeeks.contains(currentWeek)) {
      return false;
    }
    final resolvedAccount = _resolveAccount(account);
    if (resolvedAccount.isEmpty || semesterId.isEmpty) return false;
    final map = _loadAccountCache(resolvedAccount);
    final cache = map[semesterId];
    final lastFetch = _effectiveLastFetchAt(resolvedAccount, semesterId, cache);
    if (cache != null && cache.hasData) {
      if (lastFetch == null) return true;
      return nowWall.difference(lastFetch) >= _filledRefreshInterval;
    }
    final minutes = nowWall.hour * 60 + nowWall.minute;
    if (minutes < _windowStartMinutes || minutes > _windowEndMinutes) {
      return false;
    }
    if (lastFetch == null) return true;
    return nowWall.difference(lastFetch) >= _emptyRetryInterval;
  }

  DateTime? _effectiveLastFetchAt(
    String account,
    String semesterId,
    _SemesterExamCache? cache,
  ) {
    final disk = cache?.lastFetchAt;
    final mem = _memoryAttempts['${_accountKey(account)}|$semesterId'];
    if (disk == null) return mem;
    if (mem == null) return disk;
    return mem.isAfter(disk) ? mem : disk;
  }

  /// 按节流与周次规则自动检查并拉取考试日程。
  Future<ExamFetchResult> maybeAutoFetch({
    required String semesterId,
    required int? currentWeek,
    required DateTime nowWall,
    String? account,
    String? password,
    ExamTransport? transport,
  }) async {
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }
    final resolvedAccount = _resolveAccount(account);
    if (_activeRequestId != null || semesterId.isEmpty || resolvedAccount.isEmpty) {
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }
    if (!_isActiveAccount(resolvedAccount)) {
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }
    if (!shouldAutoFetch(
      currentWeek: currentWeek,
      nowWall: nowWall,
      semesterId: semesterId,
      account: resolvedAccount,
    )) {
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }

    final requestId = ++_requestSeq;
    _activeRequestId = requestId;
    final token = _ExamRequestToken(
      id: requestId,
      epoch: _epoch,
      account: resolvedAccount,
      semesterId: semesterId,
    );
    final processLock = _tryAcquireProcessLock(resolvedAccount);
    if (processLock == null) {
      if (_activeRequestId == requestId) _activeRequestId = null;
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }
    final overall = testOverallTimeout ?? _overallTimeout;
    HttpSession? session;
    try {
      final afterLock = testAfterLockAcquired;
      if (afterLock != null) {
        await afterLock();
      }
      // 获取跨进程锁后必须重新读取磁盘状态并复核全部资格，避免前后台/跨进程
      // 在锁外同时通过预检后重复请求，突破 50 分钟 / 72 小时节流。
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      if (!_dirtyAccounts.contains(_accountKey(resolvedAccount))) {
        _loadAccountCache(resolvedAccount, force: true);
      }
      if (!shouldAutoFetch(
        currentWeek: currentWeek,
        nowWall: nowWall,
        semesterId: semesterId,
        account: resolvedAccount,
      )) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      // 请求发出前先持久化本次检测时间，避免进程在响应返回前被终止后重启立即重复请求。
      _recordAttempt(resolvedAccount, semesterId, nowWall);
      ExamTransport? effectiveTransport = transport ?? testTransport;
      if (effectiveTransport == null) {
        var pwd = (password ?? '').trim().isEmpty ? '' : password!;
        if (pwd.isEmpty) {
          final loader = testCredentialLoader;
          pwd = loader != null
              ? (loader() ?? '')
              : (CredentialsStorage.loadPassword() ?? '');
        }
        if (pwd.isEmpty) {
          if (_isTokenStale(token)) {
            return const ExamFetchResult(status: ExamFetchStatus.skipped);
          }
          return _recordFailure(
            resolvedAccount,
            semesterId,
            nowWall,
            '缺少登录凭据',
          );
        }
        if (blockProductionTransport) {
          throw ExamDependencyNotInjected(
            'ExamTransport 未注入：测试环境禁止回退生产传输',
          );
        }
        effectiveTransport = ExamRemoteTransport(
          account: resolvedAccount,
          password: pwd,
        );
      }

      session = HttpSession();
      final fetchResult = await _performFetch(
        token: token,
        nowWall: nowWall,
        transport: effectiveTransport,
        session: session,
      ).timeout(overall);
      // 通知投递不属于网络请求阶段：独立超时并保留失败重试，绝不把已成功的
      // 考试拉取误报为“请求超时”。
      if (fetchResult.status == ExamFetchStatus.ok &&
          !_isTokenStale(token) &&
          !_dirtyAccounts.contains(_accountKey(resolvedAccount))) {
        final accountMap = _loadAccountCache(resolvedAccount);
        final cache = accountMap[semesterId];
        if (cache != null && cache.pending.isNotEmpty) {
          await _deliverPendingLocked(
            resolvedAccount,
            accountMap,
            token: token,
            semesterId: semesterId,
          );
        }
      }
      return fetchResult;
    } on TimeoutException {
      final contextStale = _isContextStale(token);
      token.cancelled = true;
      if (contextStale) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      return _recordFailure(resolvedAccount, semesterId, nowWall, '请求超时');
    } on ExamApiException catch (e) {
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      return _recordFailure(
        resolvedAccount,
        semesterId,
        nowWall,
        _friendlyErrorMessage(e),
      );
    } on LoginError catch (e) {
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      final msg = e.userMessage.trim().isEmpty ? '登录状态异常' : e.userMessage;
      return _recordFailure(resolvedAccount, semesterId, nowWall, msg);
    } on SessionExpiredException {
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      return _recordFailure(
        resolvedAccount,
        semesterId,
        nowWall,
        '登录状态已失效，请重新登录',
      );
    } on FormatException catch (e) {
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      return _recordFailure(
        resolvedAccount,
        semesterId,
        nowWall,
        '解析失败：${e.message}',
      );
    } catch (e) {
      if (e is ExamDependencyNotInjected) rethrow;
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      return _recordFailure(
        resolvedAccount,
        semesterId,
        nowWall,
        '网络或解析异常（${e.runtimeType}）',
      );
    } finally {
      if (_activeRequestId == requestId) _activeRequestId = null;
      _releaseProcessLock(processLock);
      try {
        session?.close();
      } catch (_) {}
    }
  }

  /// 重试持久化待发送通知；不发起任何教务网络请求。
  ///
  /// 生产入口传入当前真实学期与教学周，只投递该学期在第 14–16 周产生的待发通知，
  /// 避免寒暑假、第 17 周或新学期错误补发过期考试通知。
  Future<void> flushPendingNotifications({
    String? account,
    String? semesterId,
    int? currentWeek,
  }) async {
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      return;
    }
    if (semesterId != null &&
        currentWeek != null &&
        !autoFetchWeeks.contains(currentWeek)) {
      return;
    }
    final resolvedAccount = _resolveAccount(account);
    if (resolvedAccount.isEmpty || _activeRequestId != null) return;
    if (!_isActiveAccount(resolvedAccount)) return;
    final lock = _tryAcquireProcessLock(resolvedAccount);
    if (lock == null) return;
    try {
      final map = _dirtyAccounts.contains(_accountKey(resolvedAccount))
          ? _loadAccountCache(resolvedAccount)
          : _loadAccountCache(resolvedAccount, force: true);
      await _deliverPendingLocked(
        resolvedAccount,
        map,
        token: null,
        semesterId: semesterId,
      );
    } finally {
      _releaseProcessLock(lock);
    }
  }

  bool _isContextStale(_ExamRequestToken token) {
    if (_epoch != token.epoch) return true;
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      return true;
    }
    if (!_isActiveAccount(token.account)) return true;
    return false;
  }

  bool _isTokenStale(_ExamRequestToken token) =>
      token.cancelled || _isContextStale(token);

  String _friendlyErrorMessage(ExamApiException e) {
    if (e.authFailure) return '登录状态已失效，请重新登录';
    if (e.code == 'timeout') return '请求超时';
    if (e.code == 'offline') {
      return e.message.trim().isEmpty ? '网络异常' : e.message;
    }
    if (e.code == 'bad_json' || e.code == 'bad_shape') {
      return e.message.trim().isEmpty ? '响应结构异常' : e.message;
    }
    return e.message.trim().isEmpty ? '请求失败' : e.message;
  }

  String _nextLockOwnerId() =>
      '$pid-${DateTime.now().microsecondsSinceEpoch}-${++_lockSeq}';

  String _readLockContent(File file) {
    try {
      return file.readAsStringSync().trim();
    } catch (_) {
      return '';
    }
  }

  _ExamProcessLock? _tryAcquireProcessLock(String account) {
    try {
      final path = CacheStorage.getAccountFilePath(
        _lockFileName,
        account: account,
      );
      final file = File(path);
      file.parent.createSync(recursive: true);
      final ownerId = _nextLockOwnerId();

      bool tryCreate() {
        try {
          // O_CREAT|O_EXCL：跨进程与跨 isolate 只有一个能原子创建成功。
          file.createSync(exclusive: true);
        } on FileSystemException {
          return false;
        }
        try {
          file.writeAsStringSync(ownerId, flush: true);
          return true;
        } catch (_) {
          try {
            if (file.existsSync()) file.deleteSync();
          } catch (_) {}
          return false;
        }
      }

      if (tryCreate()) {
        return _ExamProcessLock(path, ownerId);
      }

      // 锁文件异常过期（远大于单次 30 秒总超时）时才接管，避免崩溃残留永久锁死。
      // 通过原子重命名接管旧锁，绝不直接删除文件；释放时还会校验所有者标识。
      try {
        if (!file.existsSync()) {
          return tryCreate() ? _ExamProcessLock(path, ownerId) : null;
        }
        final age = DateTime.now().difference(file.lastModifiedSync());
        if (age <= const Duration(minutes: 10)) return null;
        final oldContent = _readLockContent(file);
        final stalePath = '$path.stale.$ownerId';
        try {
          file.renameSync(stalePath);
        } catch (_) {
          return null;
        }
        final moved = File(stalePath);
        final movedContent = _readLockContent(moved);
        if (oldContent != movedContent) {
          // 重命名期间原本的旧锁已被替换：尝试还原，放弃本次接管以防误删新锁。
          try {
            if (!file.existsSync() && moved.existsSync()) {
              moved.renameSync(path);
            } else if (moved.existsSync()) {
              moved.deleteSync();
            }
          } catch (_) {}
          return null;
        }
        try {
          if (moved.existsSync()) moved.deleteSync();
        } catch (_) {}
      } catch (_) {
        return null;
      }
      if (tryCreate()) {
        return _ExamProcessLock(path, ownerId);
      }
      return null;
    } catch (e) {
      _logger.warning('Exam schedule process lock unavailable: ${e.runtimeType}');
      return null;
    }
  }

  void _releaseProcessLock(_ExamProcessLock? lock) {
    if (lock == null) return;
    try {
      final file = File(lock.path);
      if (!file.existsSync()) return;
      // 仅释放自己持有的锁；旧进程恢复后不得删除其他进程接管的新锁。
      if (_readLockContent(file) != lock.ownerId) return;
      file.deleteSync();
    } catch (_) {}
  }

  @visibleForTesting
  Object? debugAcquireProcessLock(String account) =>
      _tryAcquireProcessLock(account);

  @visibleForTesting
  void debugReleaseProcessLock(Object? lock) {
    if (lock is _ExamProcessLock) {
      _releaseProcessLock(lock);
    }
  }

  Future<NotificationDeliveryStatus> Function(String, String)
      _resolveNotifier(String payload) {
    final resultInjected = testNotifierWithResult;
    if (resultInjected != null) return resultInjected;
    final injected = testNotifier;
    if (injected != null) {
      return (title, body) async {
        await injected(title, body);
        return NotificationDeliveryStatus.delivered;
      };
    }
    if (blockProductionNotifier) {
      throw ExamDependencyNotInjected(
        'ExamNotifyCallback 未注入：测试环境禁止发送真实系统通知',
      );
    }
    return (title, body) => NotificationService().show(
      title, body, kind: 'schedule_reminder', payload: payload,
    );
  }

  Future<ExamFetchResult> _performFetch({
    required _ExamRequestToken token,
    required DateTime nowWall,
    required ExamTransport transport,
    required HttpSession session,
  }) async {
    final account = token.account;
    final semesterId = token.semesterId;
    final batchBody = <String, dynamic>{
      'iscontrol': '-1',
      'page': <String, dynamic>{
        'pageIndex': 0,
        'pageSize': 0,
        'orderBy': '[{"field":"jczy013id","sortType":"desc"}]',
        'conditions':
            'QZDATASOFTJddJJVIJY29uZGl0aW9uR3JvdXAlMjIlM0ElNUIlN0IlMjJsaW5rJTIyJTNBJTIyYW5kJTIyJTJDJTIyY29uZGl0aW9uJTIyJTNBJTVCJTVEJTdEyTTECTTE',
      },
    };
    final batchJson =
        await transport.post(batchEndpoint, batchBody, session);
    if (_isTokenStale(token)) {
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }
    if (batchJson['errorCode']?.toString() != 'success') {
      final msg = batchJson['errorMessage']?.toString().trim();
      return _recordFailure(
        account,
        semesterId,
        nowWall,
        (msg != null && msg.isNotEmpty) ? msg : '获取考试批次失败',
      );
    }

    final batchIds = findFinalBatchIds(batchJson, semesterId);
    if (batchIds.isEmpty) {
      return _recordEmpty(account, semesterId, nowWall);
    }

    final merged = <ExamScheduleItem>[];
    final seenSignatures = <String>{};
    for (final batchId in batchIds) {
      final schedJson = await transport.post(
        scheduleEndpoint,
        <String, dynamic>{
          'jczy013id': semesterId,
          'kwgl001id': batchId,
          'kcbh': '',
        },
        session,
      );
      if (_isTokenStale(token)) {
        return const ExamFetchResult(status: ExamFetchStatus.skipped);
      }
      if (schedJson['errorCode']?.toString() != 'success') {
        final msg = schedJson['errorMessage']?.toString().trim();
        return _recordFailure(
          account,
          semesterId,
          nowWall,
          (msg != null && msg.isNotEmpty) ? msg : '获取考试日程失败',
        );
      }
      final parsed = parseExamScheduleResponse(
        schedJson,
        expectedSemesterId: semesterId,
      );
      for (final item in parsed) {
        if (seenSignatures.add(item.contentSignature)) {
          merged.add(item);
        }
      }
    }
    merged.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      return a.courseName.compareTo(b.courseName);
    });

    if (merged.isEmpty) {
      return _recordEmpty(account, semesterId, nowWall);
    }
    if (_isTokenStale(token)) {
      return const ExamFetchResult(status: ExamFetchStatus.skipped);
    }

    final accountMap = _loadAccountCache(account);
    final cache = accountMap.putIfAbsent(
      semesterId,
      () => _SemesterExamCache(semesterId: semesterId),
    );
    final prevHadData = cache.hasData;
    final prevItems = List<ExamScheduleItem>.from(cache.items);
    cache.lastFetchAt = nowWall;
    cache.hasData = true;
    cache.items = merged;
    cache.lastError = null;

    final diff = buildNotification(
      hadPreviousData: prevHadData,
      previousItems: prevItems,
      nextItems: merged,
    );
    if (diff != null) {
      // 优先定位到新增或变更后的场次。仅删除时使用原考试日期。
      final oldSignatures = prevItems.map((e) => e.contentSignature).toSet();
      final newSignatures = merged.map((e) => e.contentSignature).toSet();
      final dates = merged.where((e) => !oldSignatures.contains(e.contentSignature))
          .map((e) => e.start).toList();
      if (dates.isEmpty) {
        dates.addAll(prevItems.where((e) => !newSignatures.contains(e.contentSignature))
            .map((e) => e.start));
      }
      dates.sort();
      cache.pending.add(
        _PendingNotification(
          dateIso: dates.firstOrNull?.toIso8601String().split('T').first,
          id: '${nowWall.microsecondsSinceEpoch}-${++_pendingSeq}',
          title: diff.title,
          body: diff.body,
          createdAt: nowWall,
        ),
      );
    }
    _saveAccountCache(account, accountMap);

    if (!_isTokenStale(token)) {
      revision.value++;
    }
    return ExamFetchResult(
      status: ExamFetchStatus.ok,
      items: List<ExamScheduleItem>.unmodifiable(merged),
      notifyTitle: diff?.title,
      notifyBody: diff?.body,
    );
  }

  Future<void> _deliverPendingLocked(
    String account,
    Map<String, _SemesterExamCache> accountMap, {
    required _ExamRequestToken? token,
    String? semesterId,
  }) async {
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      return;
    }
    if (!_isActiveAccount(account)) return;
    if (token != null && _isTokenStale(token)) return;
    // 投递前确认待发队列已持久化；写入失败则保守暂缓投递。
    if (semesterId != null) {
      var droppedStale = false;
      for (final entry in accountMap.entries) {
        if (entry.key != semesterId && entry.value.pending.isNotEmpty) {
          entry.value.pending.clear();
          droppedStale = true;
        }
      }
      if (droppedStale) {
        _saveAccountCache(account, accountMap);
      }
    }
    final targetCaches = semesterId == null
        ? accountMap.values.toList(growable: false)
        : <_SemesterExamCache>[
            if (accountMap[semesterId] != null) accountMap[semesterId]!,
          ];
    final hasPending = targetCaches.any((c) => c.pending.isNotEmpty);
    if (!hasPending) return;
    if (!_saveAccountCache(account, accountMap)) return;

    for (final cache in targetCaches) {
      while (cache.pending.isNotEmpty) {
        if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
          return;
        }
        if (!_isActiveAccount(account)) return;
        if (token != null && _isTokenStale(token)) return;
        final pending = cache.pending.first;
        final pendingId = pending.id;
        final notifier = _resolveNotifier(jsonEncode({
          'route': 'exam',
          'id': cache.semesterId,
          'dateIso': pending.dateIso ?? cache.items.firstOrNull?.start.toIso8601String(),
          'accountHash': _accountKey(account),
        }));
        NotificationDeliveryStatus status;
        try {
          status = await notifier(pending.title, pending.body).timeout(
            testNotifyTimeout ?? _notifyTimeout,
            onTimeout: () {
              _logger.warning('Exam schedule notification delivery timed out');
              return NotificationDeliveryStatus.failed;
            },
          );
        } catch (e) {
          _logger.warning(
            'Failed to deliver exam schedule notification: ${e.runtimeType}',
          );
          return;
        }
        // 等待通知期间可能发生退出登录、切号、关闭检测开关或请求超时，
        // 返回后必须重新校验全部上下文，禁止按旧数组位置修改缓存。
        if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
          return;
        }
        if (!_isActiveAccount(account)) return;
        if (token != null && _isTokenStale(token)) return;
        final terminal = status == NotificationDeliveryStatus.delivered ||
            status == NotificationDeliveryStatus.disabled ||
            status == NotificationDeliveryStatus.skipped;
        if (!terminal) {
          // 投递失败或权限未开启：保留待发送记录，等待下次重试（不重新请求教务）。
          return;
        }
        final idx = cache.pending.indexWhere((p) => p.id == pendingId);
        if (idx >= 0) {
          cache.pending.removeAt(idx);
          _saveAccountCache(account, accountMap);
        } else {
          // 队列已被外部清空/替换：不再按位置删除，直接结束本轮。
          return;
        }
      }
    }
  }

  /// 记录一次检测尝试时间（在真正发出网络请求前调用），保证进程异常终止后
  /// 重启仍受 50 分钟 / 72 小时节流限制。
  void _recordAttempt(String account, String semesterId, DateTime nowWall) {
    _memoryAttempts['${_accountKey(account)}|$semesterId'] = nowWall;
    final accountMap = _loadAccountCache(account);
    final cache = accountMap.putIfAbsent(
      semesterId,
      () => _SemesterExamCache(semesterId: semesterId),
    );
    cache.lastFetchAt = nowWall;
    _saveAccountCache(account, accountMap);
  }

  ExamFetchResult _recordFailure(
    String account,
    String semesterId,
    DateTime nowWall,
    String reason,
  ) {
    final accountMap = _loadAccountCache(account);
    final cache = accountMap.putIfAbsent(
      semesterId,
      () => _SemesterExamCache(semesterId: semesterId),
    );
    cache.lastFetchAt = nowWall;
    cache.lastError = reason;
    _saveAccountCache(account, accountMap);
    _logger.warning('Exam schedule fetch failed: $reason');
    failureNotice.value = ExamFailureNotice(
      seq: ++_failureSeq,
      message: '考试日程获取失败：$reason',
    );
    return ExamFetchResult(
      status: ExamFetchStatus.failed,
      errorMessage: '考试日程获取失败：$reason',
    );
  }

  ExamFetchResult _recordEmpty(
    String account,
    String semesterId,
    DateTime nowWall,
  ) {
    final accountMap = _loadAccountCache(account);
    final cache = accountMap.putIfAbsent(
      semesterId,
      () => _SemesterExamCache(semesterId: semesterId),
    );
    cache.lastFetchAt = nowWall;
    cache.lastError = null;
    _saveAccountCache(account, accountMap);
    return const ExamFetchResult(status: ExamFetchStatus.empty);
  }

  /// 对比前后考试日程，生成固定标题的通知内容：
  /// - 首次获得非空数据：标题「考试日程已出」，内容为课程名列表（顿号分隔）
  /// - 后续有新增/删除/字段变更：标题「考试安排有变更」，内容为变动课程名列表（顿号分隔）
  static ({String title, String body})? buildNotification({
    required bool hadPreviousData,
    required List<ExamScheduleItem> previousItems,
    required List<ExamScheduleItem> nextItems,
  }) {
    if (nextItems.isEmpty && !hadPreviousData) return null;
    if (!hadPreviousData) {
      final names = <String>{};
      for (final e in nextItems) {
        final name = e.courseName.trim();
        if (name.isNotEmpty) names.add(name);
      }
      if (names.isEmpty) return null;
      return (title: '考试日程已出', body: names.join('、'));
    }

    final prevByKey = <String, List<ExamScheduleItem>>{};
    for (final e in previousItems) {
      prevByKey.putIfAbsent(e.matchKey, () => <ExamScheduleItem>[]).add(e);
    }
    final nextByKey = <String, List<ExamScheduleItem>>{};
    for (final e in nextItems) {
      nextByKey.putIfAbsent(e.matchKey, () => <ExamScheduleItem>[]).add(e);
    }
    final changedNames = <String>{};

    void markChanged(ExamScheduleItem? next, ExamScheduleItem? prev) {
      final name = (next?.courseName ?? prev?.courseName ?? '').trim();
      if (name.isNotEmpty) changedNames.add(name);
    }

    for (final entry in nextByKey.entries) {
      final prevList = prevByKey[entry.key];
      final nextList = entry.value;
      if (prevList == null) {
        for (final item in nextList) {
          markChanged(item, null);
        }
        continue;
      }
      final prevSigs = prevList.map((e) => e.contentSignature).toList()..sort();
      final nextSigs = nextList.map((e) => e.contentSignature).toList()..sort();
      if (prevSigs.length != nextSigs.length ||
          !List.generate(
            prevSigs.length,
            (i) => prevSigs[i] == nextSigs[i],
          ).every((same) => same)) {
        for (final item in nextList) {
          markChanged(item, null);
        }
      }
    }
    for (final entry in prevByKey.entries) {
      if (!nextByKey.containsKey(entry.key)) {
        for (final item in entry.value) {
          markChanged(null, item);
        }
      }
    }
    if (changedNames.isEmpty) return null;
    return (title: '考试安排有变更', body: changedNames.join('、'));
  }

  /// 筛选当前学期的期末和缓考批次 ID：
  /// 排除补考、重修、清考、期中、模拟、练习等批次。
  static List<String> findFinalBatchIds(
    Map<String, dynamic> json,
    String semesterId,
  ) {
    if (!json.containsKey('data')) {
      throw const FormatException('考试批次响应缺少 data');
    }
    final data = json['data'];
    if (data == null) return const <String>[];
    if (data is! Map) {
      throw const FormatException('考试批次响应 data 结构异常');
    }
    if (!data.containsKey('items')) {
      throw const FormatException('考试批次响应缺少 items');
    }
    final items = data['items'];
    if (items == null) return const <String>[];
    if (items is! List) {
      throw const FormatException('考试批次响应 items 结构异常');
    }
    final finals = <String>[];
    final seen = <String>{};
    for (final raw in items) {
      if (raw is! Map) {
        throw const FormatException('考试批次条目结构异常');
      }
      if (raw['jczy013id']?.toString() != semesterId) continue;
      final id = raw['id']?.toString().trim() ?? '';
      final label =
          '${raw['kslb_name']?.toString() ?? ''} ${raw['ksmc_name']?.toString() ?? ''}';
      if (!_isTargetFinalExamLabel(label)) continue;
      if (id.isEmpty) {
        throw const FormatException('期末考试批次缺少 id');
      }
      if (seen.add(id)) {
        finals.add(id);
      }
    }
    return finals;
  }

  static bool _isTargetFinalExamLabel(String label) {
    if (!label.contains('期末') && !label.contains('缓考')) return false;
    const excluded = <String>[
      '补考',
      '重修',
      '清考',
      '期中',
      '模拟',
      '练习',
      '重考',
    ];
    for (final word in excluded) {
      if (label.contains(word)) return false;
    }
    return true;
  }

  static final RegExp _strictDateTimePattern =
      RegExp(r'^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?$');
  static final RegExp _strictDatePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  static DateTime _parseStrictExamDateTime(String raw) {
    final match = _strictDateTimePattern.firstMatch(raw.trim());
    if (match == null) {
      throw const FormatException('考试开始时间格式异常');
    }
    final y = int.parse(match.group(1)!);
    final mo = int.parse(match.group(2)!);
    final d = int.parse(match.group(3)!);
    final h = int.parse(match.group(4)!);
    final mi = int.parse(match.group(5)!);
    final s = match.group(6) == null ? 0 : int.parse(match.group(6)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 59) {
      throw const FormatException('考试开始时间非法');
    }
    final dt = DateTime.utc(y, mo, d, h, mi, s);
    if (dt.year != y ||
        dt.month != mo ||
        dt.day != d ||
        dt.hour != h ||
        dt.minute != mi ||
        dt.second != s) {
      throw const FormatException('考试开始时间非法');
    }
    return dt;
  }

  static DateTime _parseStrictDate(String raw) {
    final match = _strictDatePattern.firstMatch(raw.trim());
    if (match == null) {
      throw const FormatException('考试日期格式异常');
    }
    final y = int.parse(match.group(1)!);
    final mo = int.parse(match.group(2)!);
    final d = int.parse(match.group(3)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) {
      throw const FormatException('考试日期非法');
    }
    final dt = DateTime.utc(y, mo, d);
    if (dt.year != y || dt.month != mo || dt.day != d) {
      throw const FormatException('考试日期非法');
    }
    return dt;
  }

  /// 解析 `findXsksapNew` 响应 JSON。
  ///
  /// 严格区分合法空数据与结构/时间/学期异常：异常时抛出 [FormatException]。
  static List<ExamScheduleItem> parseExamScheduleResponse(
    Map<String, dynamic> json, {
    String? expectedSemesterId,
  }) {
    if (!json.containsKey('data')) {
      throw const FormatException('考试日程响应缺少 data');
    }
    final data = json['data'];
    if (data == null) return const <ExamScheduleItem>[];
    if (data is! List) {
      throw const FormatException('考试日程响应 data 不是数组');
    }
    final seenSignatures = <String>{};
    final result = <ExamScheduleItem>[];
    for (final row in data) {
      if (row is! Map) {
        throw const FormatException('考试日程行结构异常');
      }
      for (var d = 1; d <= 7; d++) {
        final rawDay = row['xq$d'];
        if (rawDay == null || rawDay == '') continue;
        if (rawDay is! List) {
          throw FormatException('考试日程 xq$d 结构异常');
        }
        for (final raw in rawDay) {
          if (raw is! Map) {
            throw FormatException('考试日程 xq$d 条目结构异常');
          }
          final id = (raw['id']?.toString() ?? '').trim();
          final courseName = (raw['kc_name']?.toString() ?? '').trim();
          final startRaw = (raw['kskssj']?.toString() ?? '').trim();
          if (startRaw.isEmpty) {
            throw const FormatException('考试记录缺少开始时间');
          }
          final start = _parseStrictExamDateTime(startRaw);
          if (courseName.isEmpty) {
            throw const FormatException('考试记录缺少课程名称');
          }
          final dateRaw = (raw['ksrq']?.toString() ?? '').trim();
          if (dateRaw.isNotEmpty) {
            final examDate = _parseStrictDate(dateRaw);
            if (examDate.year != start.year ||
                examDate.month != start.month ||
                examDate.day != start.day) {
              throw const FormatException('考试日期与开始时间不一致');
            }
          }
          final recordSemester = (raw['jczy013id']?.toString() ?? '').trim();
          final expected = (expectedSemesterId ?? '').trim();
          if (expected.isNotEmpty) {
            if (recordSemester.isEmpty) {
              throw const FormatException('考试记录缺少所属学期');
            }
            if (recordSemester != expected) {
              throw const FormatException('考试记录所属学期不匹配');
            }
          }
          final courseCode = (raw['kcbh']?.toString() ?? '').trim();
          final classNo = (raw['kth']?.toString() ?? '').trim();
          final item = ExamScheduleItem(
            id: id.isNotEmpty ? id : '$courseName|$startRaw',
            courseCode: courseCode,
            classNo: classNo,
            courseName: courseName,
            examName: (raw['ksmc_name']?.toString() ?? '考试').trim(),
            start: start,
            location: (raw['kcmc_name']?.toString() ?? '').trim(),
            teacher: (raw['skls_name']?.toString() ?? '').trim(),
            sessionName: (raw['ksccmc_name']?.toString() ?? '').trim(),
            semesterId: recordSemester.isNotEmpty ? recordSemester : expected,
            hasConflict: raw['sfct']?.toString() == '1',
            seatNo: (raw['zwh']?.toString() ?? '').trim(),
            ticketNo: (raw['zkzh']?.toString() ?? '').trim(),
          );
          if (seenSignatures.add(item.contentSignature)) {
            result.add(item);
          }
        }
      }
    }
    result.sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      return a.courseName.compareTo(b.courseName);
    });
    return result;
  }

  /// 从当前账号已缓存的课表快照解析真实当前学期校历（不访问网络）。
  ExamBackgroundContext? resolveCachedSemesterContext(
    String account,
    DateTime nowWall, {
    TimetableStorage? timetableStorage,
  }) {
    final storage = timetableStorage ?? const TimetableStorage();
    List<String> cachedIds;
    try {
      cachedIds = storage.cachedSemesterIds(account);
    } catch (_) {
      cachedIds = const <String>[];
    }
    if (cachedIds.isEmpty) return null;
    final candidates = _semesterCandidatesForWallDate(nowWall);
    final ordered = <String>[
      ...candidates.where(cachedIds.contains),
      ...cachedIds.where((id) => !candidates.contains(id)),
    ];
    ExamBackgroundContext? fallback;
    final wallNow = wallDate(nowWall);
    for (final id in ordered) {
      TimetableSnapshot? snap;
      try {
        snap = storage.loadEntry(account, id)?.snapshot;
      } catch (_) {
        snap = null;
      }
      if (snap == null) continue;
      final ws = snap.weekStartDate;
      if (ws == null || snap.teachingWeekCount <= 0) continue;
      final currentWeek = snap.currentWeekAt(wallNow);
      if (currentWeek == null) continue;
      final actualWeek = computeActualTeachingWeek(
        startMonday: ws,
        nowWall: nowWall,
      );
      if (actualWeek == null || actualWeek < 1) continue;
      final sid = snap.semesterId.isNotEmpty ? snap.semesterId : id;
      final ctx = ExamBackgroundContext(
        semesterId: sid,
        weekStartDate: ws,
        actualWeek: actualWeek,
      );
      if (candidates.contains(id) || candidates.contains(sid)) return ctx;
      fallback ??= ctx;
    }
    return fallback;
  }

  static List<String> _semesterCandidatesForWallDate(DateTime wall) {
    final y = wall.year;
    final m = wall.month;
    if (m >= 8) {
      return <String>[
        '$y-${y + 1}-1',
        '${y - 1}-$y-3',
        '${y - 1}-$y-2',
      ];
    }
    if (m == 7) {
      return <String>[
        '${y - 1}-$y-3',
        '${y - 1}-$y-2',
        '${y - 1}-$y-1',
      ];
    }
    if (m == 1) {
      return <String>['${y - 1}-$y-1', '${y - 2}-${y - 1}-2'];
    }
    return <String>['${y - 1}-$y-2', '${y - 1}-$y-1'];
  }

  /// 后台统一调度入口：不依赖课表 UI，自行解析当前学期校历并执行检测/通知重试。
  Future<ExamBackgroundCheckResult> runBackgroundCheck({
    required String account,
    required String password,
    required DateTime nowWall,
    TimetableStorage? timetableStorage,
  }) async {
    if (!_isFlagEnabled(FeatureGateServiceFlags.flag1119ExamScheduleDetect)) {
      return const ExamBackgroundCheckResult(
        result: ExamFetchResult(status: ExamFetchStatus.skipped),
        nextDelay: null,
        calendarAvailable: false,
      );
    }
    final resolvedAccount = _resolveAccount(account);
    if (resolvedAccount.isEmpty) {
      return const ExamBackgroundCheckResult(
        result: ExamFetchResult(status: ExamFetchStatus.skipped),
        nextDelay: null,
        calendarAvailable: false,
      );
    }
    // 先依据真实校历校验当前学期与教学周，只有处于第 14–16 周时才重试该学期的
    // 历史待发送通知，避免寒暑假、第 17 周或新学期补发过期考试通知。
    final ctx = resolveCachedSemesterContext(
      resolvedAccount,
      nowWall,
      timetableStorage: timetableStorage,
    );
    if (ctx == null) {
      return const ExamBackgroundCheckResult(
        result: ExamFetchResult(status: ExamFetchStatus.skipped),
        nextDelay: _pausedCheckDelay,
        calendarAvailable: false,
      );
    }
    if (!autoFetchWeeks.contains(ctx.actualWeek)) {
      return const ExamBackgroundCheckResult(
        result: ExamFetchResult(status: ExamFetchStatus.skipped),
        nextDelay: _pausedCheckDelay,
        calendarAvailable: true,
      );
    }
    await flushPendingNotifications(
      account: resolvedAccount,
      semesterId: ctx.semesterId,
      currentWeek: ctx.actualWeek,
    );
    final result = await maybeAutoFetch(
      semesterId: ctx.semesterId,
      currentWeek: ctx.actualWeek,
      nowWall: nowWall,
      account: resolvedAccount,
      password: password,
    );
    final delay = _computeNextDelay(
      resolvedAccount,
      ctx.semesterId,
      nowWall,
    );
    return ExamBackgroundCheckResult(
      result: result,
      nextDelay: delay,
      calendarAvailable: true,
    );
  }

  Duration _computeNextDelay(
    String account,
    String semesterId,
    DateTime nowWall,
  ) {
    final map = _loadAccountCache(account);
    final cache = map[semesterId];
    final lastFetch = _effectiveLastFetchAt(account, semesterId, cache);
    DateTime next;
    if (cache != null && cache.hasData) {
      final last = lastFetch;
      next = last == null ? nowWall : last.add(_filledRefreshInterval);
    } else {
      final last = lastFetch;
      var earliest = last == null ? nowWall : last.add(_emptyRetryInterval);
      if (earliest.isBefore(nowWall)) earliest = nowWall;
      next = _adjustToAllowedWindow(earliest);
    }
    if (!next.isAfter(nowWall)) return const Duration(minutes: 1);
    return next.difference(nowWall);
  }

  static DateTime _adjustToAllowedWindow(DateTime t) {
    final minutes = t.hour * 60 + t.minute;
    if (minutes < _windowStartMinutes) {
      return DateTime.utc(t.year, t.month, t.day, 8, 30);
    }
    if (minutes > _windowEndMinutes) {
      final next =
          DateTime.utc(t.year, t.month, t.day).add(const Duration(days: 1));
      return DateTime.utc(next.year, next.month, next.day, 8, 30);
    }
    return t;
  }
}

/// 常量别名，避免服务层直接依赖前端 FeatureGateService 实例。
class FeatureGateServiceFlags {
  static const String flag1119ExamScheduleDetect = 'Flag-1119';
  static const String flag1120ExamScheduleDisplay = 'Flag-1120';
}
