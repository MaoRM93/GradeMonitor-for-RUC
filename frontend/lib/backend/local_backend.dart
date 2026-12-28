import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';

import '../core/logger/app_logger.dart';
import '../core/service/feature_gate_service.dart';
import '../providers/grades_provider.dart';
import '../views/scheme/scheme_core.dart';
import 'auth/cas_login.dart';
import 'auth/jw_login.dart';
import 'auth/login_manager.dart';
import 'service/account_lifecycle_service.dart';
import 'service/unified_auth_api.dart';
import 'service/curriculum_service.dart';
import 'service/data_cleanup_service.dart';
import 'service/developer_auth_service.dart';
import 'service/forwarder_service.dart';
import 'service/grade_service.dart';
import 'service/mirror_publisher.dart';
import 'service/monitor_service.dart';
import 'service/new_background_scheduler.dart';
import 'service/new_background_tasks.dart';
import 'service/notification_scheduler.dart';
import 'service/notification_service.dart';
import 'service/rank_service.dart';
import 'service/timetable/exam_schedule_service.dart';
import 'service/timetable/holiday_calendar_service.dart';
import 'storage/cache_storage.dart';
import 'storage/feature_gates_storage.dart';
import 'storage/flags_storage.dart';
import 'storage/notification_center.dart';
import 'storage/remote_gates_storage.dart';
import 'storage/settings_storage.dart';
import 'storage/signing_keys_storage.dart';
import 'storage/telemetry_channel.dart';
import 'utils/http_session.dart';
import 'utils/startup_util.dart';

/// 进程内 API 异常（映射到原 FastAPI HTTPException 语义）
class LocalApiException implements Exception {
  LocalApiException(this.statusCode, this.detail);

  final int statusCode;
  final Object detail;

  @override
  String toString() => 'LocalApiException($statusCode, $detail)';
}

/// 进程内 API 响应
class LocalApiResponse {
  const LocalApiResponse(this.statusCode, this.body);

  final int statusCode;
  final Map<String, dynamic> body;
}

class _CaptchaSessionEntry {
  _CaptchaSessionEntry({
    required this.session,
    required this.mode,
    required this.createdAt,
  });

  final HttpSession session;
  final String mode;
  final DateTime createdAt;
}

/// 纯 Dart 进程内后端（完整替代原 Python FastAPI + uvicorn 进程）
///
/// 零本地监听端口、零子进程拉起开销、全异步非阻塞 I/O。
class LocalBackend {
  LocalBackend._();

  static final LocalBackend instance = LocalBackend._();

  final AppLogger _log = AppLogger('local_backend');
  final StreamController<Map<String, dynamic>> _eventController =
      StreamController<Map<String, dynamic>>.broadcast();

  Stream<Map<String, dynamic>> get events => _eventController.stream;

  bool _started = false;
  bool get isStarted => _started;

  Timer? _gateRefreshTimer;

  // 内存缓存（启动/登录后从当前账号独立 JSON 初始化，查询后同步更新）
  Map<String, dynamic> _gradesCache = <String, dynamic>{};
  Map<String, dynamic>? _rankCache;

  // 核心排名独立内存缓存与并发去重（与普通排名完全隔离，不落盘、不触发通知）
  String? _coreRankCacheKey;
  Map<String, dynamic>? _coreRankCacheData;
  final Map<String, Future<Map<String, dynamic>>> _inFlightCoreRank =
      <String, Future<Map<String, dynamic>>>{};

  /// 手动刷新在途合并：同一账号、同一会话版本只保留一个在途请求。
  final Map<String, Future<Map<String, dynamic>>> _manualQueryInFlight =
      <String, Future<Map<String, dynamic>>>{};

  void _clearInMemoryAcademicCache() {
    _gradesCache = <String, dynamic>{};
    _rankCache = null;
    _coreRankCacheKey = null;
    _coreRankCacheData = null;
    _inFlightCoreRank.clear();
  }

  // 验证码会话池（与取码时的 HttpSession 绑定，TTL 180s）
  final Map<String, _CaptchaSessionEntry> _captchaSessions =
      <String, _CaptchaSessionEntry>{};
  static const Duration _captchaTtl = Duration(seconds: 180);

  static const String _devRepo = 'MaoRM93/GradeMonitor-for-RUC';

  // 受保护 Flag，不允许通过开发者面板、本地 API 或远程控制指令修改
  static const Set<String> _lockedGateIds = <String>{
    'Flag-1051',
    'Flag-1042',
    'Flag-1070',
    'Flag-1071',
    'Flag-1085',
    'Flag-1084',
    'Flag-1063',
    'Flag-1066',
    'Flag-1060',
    'Flag-1074',
    'Flag-1001',
  };

  /// 启动进程内后端（毫秒级初始化）
  Future<void> start() async {
    if (_started) return;
    _started = true;

    final settings = SettingsStorage.loadSettings();
    AccountLifecycleService.instance.syncFromSettings(settings);
    CacheStorage.cleanupStaleTempFiles(CacheStorage.getDataDir());
    _initCache();

    // 绑定通知事件与监控服务回调
    BackendNotificationService.onEmitEvent = _emitEvent;
    MonitorService.instance.setCacheCallbacks(
      onGradesUpdated: _updateGradesCache,
      onRankUpdated: _updateRankCache,
      onRefreshCache: _refreshCacheFromDisk,
    );
    MonitorService.instance.onEvent = _emitEvent;

    _log.info('==================================================');
    _log.info('GradeMonitor Dart 进程内后端已启动');
    _log.info('数据目录: ${CacheStorage.getDataDir()}');
    _log.info('==================================================');

    // 自动启动监控
    if (settings['auto_monitor_enabled'] == true ||
        settings['rank_monitor_enabled'] == true) {
      try {
        await MonitorService.instance.start();
        _log.info('自动启动监控（auto_monitor_enabled=True）');
      } catch (e) {
        _log.warning('自动启动监控失败: $e');
      }
    }

    // 新业务（课表/活动监控）共用可取消调度器，与旧成绩排名循环独立。
    try {
      NewBackgroundTasks.install();
      await NewMonitorScheduler.instance.start();
      _log.info('新业务后台调度已按需启动');
    } catch (e) {
      _log.warning('新业务后台调度启动失败: ${e.runtimeType}');
    }

    // 立即异步拉取一次远程开关，并每小时刷新一次
    unawaited(_refreshRemoteGatesOnce());
    _gateRefreshTimer?.cancel();
    _gateRefreshTimer = Timer.periodic(
      const Duration(hours: 1),
      (_) => unawaited(_refreshRemoteGatesOnce()),
    );
    _log.info('远程功能开关拉取循环已启动（每小时一次）');

    // 若构建时配置了节假日远端地址，启动后异步拉取一次并写入本地缓存。
    unawaited(HolidayCalendarService.instance.refresh());
  }

  /// 停止进程内后端并释放资源
  Future<void> stop() async {
    if (!_started) return;
    AccountLifecycleService.instance.bumpSessionEpoch();
    _gateRefreshTimer?.cancel();
    _gateRefreshTimer = null;
    try {
      await NewMonitorScheduler.instance.stop();
      NewMonitorScheduler.instance.clearRunner();
    } catch (e) {
      _log.warning('停止新业务后台调度失败: ${e.runtimeType}');
    }
    await MonitorService.instance.stop();
    await CurriculumService.closeTempServer();
    _purgeCaptchaSessions(forceAll: true);
    _started = false;
    _log.info('GradeMonitor Dart 进程内后端已停止');
  }

  /// 供测试重置内存状态
  void resetForTest() {
    AccountLifecycleService.instance.bumpSessionEpoch();
    AccountLifecycleService.instance.syncFromSettings();
    _clearInMemoryAcademicCache();
    _purgeCaptchaSessions(forceAll: true);
    _initCache();
  }

  void _emitEvent(Map<String, dynamic> event) {
    if (!_eventController.isClosed) {
      _eventController.add(event);
    }
  }

  void _initCache() {
    if (!AccountLifecycleService.instance.hasActiveAccount) {
      _clearInMemoryAcademicCache();
      _log.info('内存缓存初始化: 当前未登录，保持空缓存');
      return;
    }
    _gradesCache = CacheStorage.loadLocalGrades();
    _rankCache = CacheStorage.loadLocalRank();
    _log.info(
      '内存缓存初始化: ${_gradesCache.length} 门课程, '
      'rank=${_rankCache != null ? "有" : "无"}',
    );
  }

  void _updateGradesCache(Map<String, dynamic> newData) {
    if (!AccountLifecycleService.instance.hasActiveAccount) return;
    _gradesCache = Map<String, dynamic>.from(newData);
    CacheStorage.saveLocalGrades(_gradesCache);
  }

  void _updateRankCache(Map<String, dynamic> newData) {
    if (!AccountLifecycleService.instance.hasActiveAccount) return;
    _rankCache = Map<String, dynamic>.from(newData);
    CacheStorage.saveLocalRank(_rankCache!);
  }

  void _refreshCacheFromDisk() {
    if (!AccountLifecycleService.instance.hasActiveAccount) {
      _clearInMemoryAcademicCache();
      return;
    }
    _gradesCache = CacheStorage.loadLocalGrades();
    _rankCache = CacheStorage.loadLocalRank();
  }

  Future<void> _refreshRemoteGatesOnce() async {
    try {
      final result = await RemoteGatesStorage.refresh();
      if (result['applied'] == true) {
        _log.info('远程功能开关已应用：rev=${result['rev']}');
        _syncFeatureGateDependents();
        unawaited(NewMonitorScheduler.instance.reschedule());
      }
    } catch (e) {
      _log.warning('远程功能开关拉取失败: $e');
    }
  }

  /// 将本地/远程开关变化立即同步给前端监听者与考试日程服务。
  void _syncFeatureGateDependents() {
    try {
      FeatureGateService.instance.applyLocal(
        FeatureGatesStorage.effectiveGates(),
      );
    } catch (_) {}
    try {
      ExamScheduleService.instance.onFlagsChanged();
    } catch (_) {}
  }

  // ---------- 门控与开发者鉴权 ----------

  bool _gateClosed(String gid) => !FeatureGatesStorage.gateEnabled(gid);

  void _requireGate(String gid, String feature) {
    if (_gateClosed(gid)) {
      _log.info('功能组 $gid（$feature）已关闭，拒绝请求');
      throw LocalApiException(403, '$feature当前不可用');
    }
  }

  void _rejectLockedGates(Iterable<String> gates) {
    final locked = gates.where(_lockedGateIds.contains).toSet().toList()
      ..sort();
    if (locked.isNotEmpty) {
      throw LocalApiException(400, '受保护 Flag 不允许修改：${locked.join(', ')}');
    }
  }

  Future<void> _requireDeveloper() async {
    if (await DeveloperAuthService.isAuthenticated()) {
      return;
    }
    throw LocalApiException(403, '开发者选项尚未解锁');
  }

  // ---------- 统一路由分发 ----------

  Future<LocalApiResponse> dispatch({
    required String method,
    required String path,
    Map<String, dynamic>? queryParameters,
    dynamic data,
  }) async {
    final sw = Stopwatch()..start();
    final normalizedMethod = method.toUpperCase();
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final body = _asJsonMap(data);
    final query = queryParameters ?? const <String, dynamic>{};

    _log.debug('--> $normalizedMethod $normalizedPath');
    try {
      final result = await _route(
        normalizedMethod,
        normalizedPath,
        query,
        body,
      );
      _log.debug(
        '<-- $normalizedMethod $normalizedPath ${result.statusCode} '
        '(${sw.elapsedMilliseconds}ms)',
      );
      return result;
    } on LocalApiException catch (e) {
      _log.debug(
        '<-- $normalizedMethod $normalizedPath ${e.statusCode} '
        '(${sw.elapsedMilliseconds}ms)',
      );
      return LocalApiResponse(e.statusCode, <String, dynamic>{
        'detail': e.detail,
      });
    } on UnifiedApiException catch (e) {
      _log.debug(
        '<-- $normalizedMethod $normalizedPath ${e.statusCode} '
        '(${sw.elapsedMilliseconds}ms)',
      );
      return LocalApiResponse(e.statusCode, <String, dynamic>{
        'detail': e.detail,
      });
    } on CurriculumException catch (e) {
      return LocalApiResponse(e.statusCode, <String, dynamic>{
        'detail': e.detail,
      });
    } on DeveloperAuthError catch (e) {
      return LocalApiResponse(e.statusCode, <String, dynamic>{
        'detail': e.message,
      });
    } catch (e, stack) {
      _log.error(
        '<-- $normalizedMethod $normalizedPath 500 (${sw.elapsedMilliseconds}ms): $e',
        e,
        stack,
      );
      return LocalApiResponse(500, <String, dynamic>{'detail': e.toString()});
    }
  }

  Map<String, dynamic> _asJsonMap(dynamic data) {
    if (data == null) return <String, dynamic>{};
    if (data is Map<String, dynamic>) return data;
    if (data is Map) {
      return data.map((k, v) => MapEntry(k.toString(), v));
    }
    if (data is String && data.trim().isNotEmpty) {
      final decoded = jsonDecode(data);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v));
      }
    }
    return <String, dynamic>{};
  }

  Future<LocalApiResponse> _route(
    String method,
    String path,
    Map<String, dynamic> query,
    Map<String, dynamic> body,
  ) async {
    // 健康检查
    if (method == 'GET' && path == '/') {
      return const LocalApiResponse(200, <String, dynamic>{
        'status': 'ok',
        'service': 'GradeMonitor Dart Backend',
      });
    }

    // ---- Auth ----
    if (method == 'POST' && path == '/api/login/captcha') {
      return LocalApiResponse(200, await _handleLoginCaptcha(body));
    }
    if (method == 'GET' && path == '/api/login/modes') {
      return LocalApiResponse(200, _handleLoginModes());
    }
    if (method == 'GET' && path == '/api/session/status') {
      return LocalApiResponse(200, await _handleSessionStatus());
    }
    if (method == 'POST' && path == '/api/login') {
      return LocalApiResponse(200, await _handleLogin(body));
    }
    if (method == 'POST' && path == '/api/logout') {
      return LocalApiResponse(200, await _handleLogout());
    }

    // ---- 统一认证（数智人大 + 微人大 双平台） ----
    if (method == 'GET' && path == '/api/auth/unified/status') {
      return LocalApiResponse(200, await _handleUnifiedStatus());
    }
    if (method == 'POST' && path == '/api/auth/unified/captcha') {
      return LocalApiResponse(200, await _handleUnifiedCaptcha(body));
    }
    if (method == 'POST' && path == '/api/auth/unified/login') {
      return LocalApiResponse(200, await _handleUnifiedLogin(body));
    }
    if (method == 'POST' && path == '/api/auth/unified/reauth') {
      return LocalApiResponse(200, await _handleUnifiedReauth(body));
    }
    if (method == 'POST' && path == '/api/auth/unified/platform') {
      return LocalApiResponse(200, await _handleUnifiedPlatform(body));
    }
    if (method == 'POST' && path == '/api/auth/unified/credentials') {
      return LocalApiResponse(200, await _handleUnifiedCredentials());
    }
    if (method == 'GET' && path == '/api/auth/unified/reminder') {
      return LocalApiResponse(200, await _handleAuthReminderCheck());
    }

    // ---- 职业实践（职业规划平台原生报名 / 退报） ----
    if (method == 'GET' && path == '/api/career/practice/detail') {
      return LocalApiResponse(200, await _handleCareerDetail(query));
    }
    if (method == 'GET' && path == '/api/career/practice/enroll-record') {
      return LocalApiResponse(200, await _handleCareerEnrollRecord(query));
    }
    if (method == 'GET' && path == '/api/career/practice/profile') {
      return LocalApiResponse(200, await _handleCareerProfile());
    }
    if (method == 'POST' && path == '/api/career/practice/enroll') {
      return LocalApiResponse(200, await _handleCareerEnroll(body));
    }
    if (method == 'POST' && path == '/api/career/practice/remove') {
      return LocalApiResponse(200, await _handleCareerRemove(body));
    }
    if (method == 'GET' && path == '/api/career/practice/status') {
      return LocalApiResponse(200, await _handleCareerStatus());
    }

    // ---- Data ----
    if (method == 'GET' && path == '/api/grades') {
      return LocalApiResponse(200, _handleGetGrades());
    }
    if (method == 'GET' && path == '/api/grades/latest-change') {
      return LocalApiResponse(200, _handleGetLatestChange());
    }
    if (method == 'GET' && path == '/api/rank') {
      if (query['scope'] == 'core') {
        return LocalApiResponse(200, await _handleGetCoreRank());
      }
      return LocalApiResponse(200, _handleGetRank());
    }

    // ---- Settings ----
    if (method == 'GET' && path == '/api/settings') {
      return LocalApiResponse(200, SettingsStorage.publicSettings());
    }
    if (method == 'POST' && path == '/api/settings') {
      return LocalApiResponse(200, await _handleUpdateSettings(body));
    }

    // ---- Notification & Forwarders ----
    if (method == 'GET' && path == '/api/notification/forwarders') {
      _requireGate('Flag-1030', '通知转发');
      return LocalApiResponse(200, ForwarderService.clientConfig());
    }
    if (method == 'POST' && path == '/api/notification/forwarders') {
      _requireGate('Flag-1030', '通知转发');
      return LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'forwarders': ForwarderService.saveConfig(body),
      });
    }
    final forwarderTestMatch = RegExp(
      r'^/api/notification/forwarders/([^/]+)/test$',
    ).firstMatch(path);
    if (method == 'POST' && forwarderTestMatch != null) {
      _requireGate('Flag-1033', '通道测试');
      final channel = Uri.decodeComponent(forwarderTestMatch.group(1)!);
      return LocalApiResponse(
        200,
        await ForwarderService.testForwarder(channel),
      );
    }
    if (method == 'POST' && path == '/api/notification/test') {
      _requireGate('Flag-1053', '通知');
      BackendNotificationService.sendTestNotification();
      return const LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'message': '测试通知已发送',
      });
    }
    if (method == 'GET' && path == '/api/notification/preview') {
      _requireGate('Flag-1053', '通知');
      final mode = query['mode']?.toString() ?? '详细';
      final preview = BackendNotificationService.sendNotificationPreview(
        mode == '简洁',
      );
      return LocalApiResponse(200, <String, dynamic>{'preview': preview});
    }

    // ---- Curriculum ----
    if (method == 'POST' && path == '/api/curriculum/open') {
      _requireGate('Flag-1075', '培养方案查看器');
      final gradeArg = body['grade']?.toString();
      final grade = await CurriculumService.openCurriculum(
        grade: gradeArg,
        top: body['top'] == true,
      );
      return LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'grade': grade,
        'message': '已在浏览器中打开 $grade 级培养方案',
      });
    }

    // ---- Developer & Feature Gates ----
    if (method == 'GET' && path == '/api/developer/status') {
      return LocalApiResponse(200, await DeveloperAuthService.sessionPayload());
    }
    if (method == 'POST' && path == '/api/developer/login') {
      final result = await DeveloperAuthService.verifyAndStore(
        body['mng_id']?.toString() ?? '',
        body['account']?.toString() ?? '',
        body['token']?.toString() ?? '',
      );
      return LocalApiResponse(200, result);
    }
    if (method == 'POST' && path == '/api/developer/logout') {
      await _requireDeveloper();
      DeveloperAuthService.logout();
      return const LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'message': '已退出开发者模式',
      });
    }
    if (method == 'GET' && path == '/api/developer/flags') {
      return LocalApiResponse(200, <String, dynamic>{
        'flags': FlagsStorage.loadFlags(),
      });
    }
    if (method == 'POST' && path == '/api/developer/flags') {
      await _requireDeveloper();
      final name = body['name']?.toString() ?? '';
      if (!FlagsStorage.defaultFlags.containsKey(name)) {
        throw LocalApiException(400, '未知的开关名');
      }
      final value = body['value'] == true;
      return LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'flags': FlagsStorage.setFlag(name, value),
      });
    }
    if (method == 'GET' && path == '/api/features') {
      return LocalApiResponse(200, FeatureGatesStorage.describeGates());
    }
    if (method == 'POST' && path == '/api/developer/features') {
      return LocalApiResponse(200, await _handleDeveloperSetFeatures(body));
    }
    if (method == 'POST' && path == '/api/features/set') {
      return LocalApiResponse(200, await _handleLocalSetFeatures(body));
    }
    if (method == 'GET' && path == '/api/notifications') {
      final limit = int.tryParse((query['limit'] ?? '30').toString()) ?? 30;
      final type = (query['type'] ?? '').toString();
      var events = NotificationCenter.load();
      if (type.isNotEmpty) {
        events = events.where((e) => e.type == type).toList();
      }
      return LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'events': [for (final e in events.take(limit.clamp(1, 60))) e.toJson()],
      });
    }
    if (method == 'POST' && path == '/api/notifications/read') {
      final raw = body['ids'];
      if (body['all'] == true) {
        NotificationCenter.markAllRead();
      } else if (raw is List) {
        NotificationCenter.markRead(raw.map((e) => e.toString()));
      }
      return LocalApiResponse(200, <String, dynamic>{'success': true});
    }
    if (method == 'POST' && path == '/api/developer/gates/publish') {
      return LocalApiResponse(200, await _handleDeveloperPublishGates(body));
    }
    if (method == 'GET' && path == '/api/developer/mirror-token') {
      await _requireDeveloper();
      return LocalApiResponse(200, <String, dynamic>{
        'configured': MirrorPublisher.loadToken().isNotEmpty,
        'enabled': RemoteChannelConfig.hasPublisher,
      });
    }
    if (method == 'POST' && path == '/api/developer/mirror-token') {
      await _requireDeveloper();
      final token = (body['token']?.toString() ?? '').trim();
      final ok = MirrorPublisher.saveToken(token);
      if (!ok) {
        throw LocalApiException(500, '保存扩展发布令牌失败');
      }
      return LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'configured': MirrorPublisher.loadToken().isNotEmpty,
        'message': token.isEmpty ? '已清除扩展发布令牌' : '已保存扩展发布令牌',
      });
    }
    if (method == 'POST' && path == '/api/developer/notices/publish') {
      return LocalApiResponse(200, await _handleDeveloperPublishNotice(body));
    }
    if (method == 'GET' && path == '/api/developer/notices') {
      return LocalApiResponse(200, <String, dynamic>{
        'records': await _mergeOnlineNoticeRecords(),
      });
    }
    final recallMatch = RegExp(
      r'^/api/developer/notices/([^/]+)/recall$',
    ).firstMatch(path);
    if (method == 'POST' && recallMatch != null) {
      final recordId = Uri.decodeComponent(recallMatch.group(1)!);
      return LocalApiResponse(
        200,
        await _handleDeveloperRecallNotice(recordId, body),
      );
    }

    // ---- Monitor ----
    if (method == 'GET' && path == '/api/monitor/status') {
      _requireGate('Flag-1001', '监控');
      return LocalApiResponse(200, MonitorService.instance.getStatus());
    }
    if (method == 'POST' && path == '/api/monitor/start') {
      _requireGate('Flag-1001', '监控');
      await MonitorService.instance.start();
      return const LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'message': '监控已启动',
      });
    }
    if (method == 'POST' && path == '/api/monitor/stop') {
      _requireGate('Flag-1001', '监控');
      await MonitorService.instance.stop();
      return const LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'message': '监控已停止',
      });
    }
    if (method == 'POST' && path == '/api/monitor/restart') {
      _requireGate('Flag-1001', '监控');
      await MonitorService.instance.restart();
      return const LocalApiResponse(200, <String, dynamic>{
        'success': true,
        'message': '监控已重启',
      });
    }

    // ---- Welcome ----
    if (method == 'GET' && path == '/api/welcome/status') {
      final settings = SettingsStorage.loadSettings();
      return LocalApiResponse(200, <String, dynamic>{
        'welcome_completed': settings['welcome_completed'] == true,
        'show_welcome_always': settings['show_welcome_always'] == true,
        'has_credentials': (settings['username']?.toString() ?? '').isNotEmpty,
      });
    }
    if (method == 'POST' && path == '/api/welcome/complete') {
      final current = SettingsStorage.loadSettings();
      current['welcome_completed'] = true;
      current.remove('password');
      SettingsStorage.saveSettings(current);
      return const LocalApiResponse(200, <String, dynamic>{'success': true});
    }

    // ---- Dev Tools ----
    if (method == 'POST' && path == '/api/dev/query-once') {
      return LocalApiResponse(200, await _handleQueryOnce());
    }
    if (method == 'POST' && path == '/api/dev/clear-cache') {
      return LocalApiResponse(200, _handleClearCache());
    }
    if (method == 'POST' && path == '/api/dev/clear-all-data') {
      return LocalApiResponse(200, await _handleClearAllData());
    }
    if (method == 'GET' && path == '/api/dev/open-log-dir') {
      return LocalApiResponse(200, await _handleOpenLogDir());
    }
    if (method == 'GET' && path == '/api/dev/data-dir') {
      final dir = CacheStorage.getDataDir();
      return LocalApiResponse(200, <String, dynamic>{
        'path': dir,
        'exists': Directory(dir).existsSync(),
      });
    }

    throw LocalApiException(404, '未找到接口: $method $path');
  }

  // ---------- Auth 处理 ----------

  void _purgeCaptchaSessions({bool forceAll = false}) {
    final now = DateTime.now();
    final expired = _captchaSessions.entries
        .where(
          (e) => forceAll || now.difference(e.value.createdAt) > _captchaTtl,
        )
        .map((e) => e.key)
        .toList();
    for (final key in expired) {
      final entry = _captchaSessions.remove(key);
      try {
        entry?.session.close();
      } catch (_) {}
    }
  }

  HttpSession? _popCaptchaSession(String captchaId, String mode) {
    _purgeCaptchaSessions();
    final entry = _captchaSessions.remove(captchaId);
    if (entry != null && entry.mode != mode) {
      entry.session.close();
      return null;
    }
    return entry?.session;
  }

  String _randomHex(int bytesLen) {
    final rng = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < bytesLen; i++) {
      sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  Future<Map<String, dynamic>> _handleLoginCaptcha(
    Map<String, dynamic> body,
  ) async {
    _requireGate('Flag-1085', '验证码');
    final mode = LoginManager.normalizeMode(body['mode']?.toString());
    _purgeCaptchaSessions();

    HttpSession session;
    Uint8List raw;
    try {
      if (mode == 'cas') {
        session = CasLogin.newSession();
        final result = await CasLogin.fetchCaptcha(session);
        raw = result.$1;
      } else {
        session = JwLogin.newSession();
        raw = await JwLogin.fetchCaptcha(session);
      }
    } catch (e) {
      _log.error('获取验证码失败 (mode=$mode): $e');
      throw LocalApiException(500, '获取验证码失败: $e');
    }

    final captchaId = _randomHex(16);
    _captchaSessions[captchaId] = _CaptchaSessionEntry(
      session: session,
      mode: mode,
      createdAt: DateTime.now(),
    );
    _log.info('已下发验证码 (mode=$mode)');
    return <String, dynamic>{
      'captcha_id': captchaId,
      'mode': mode,
      'image': 'data:image/jpeg;base64,${base64Encode(raw)}',
      'width': 60,
      'height': 20,
    };
  }

  Map<String, dynamic> _handleLoginModes() {
    const modeGates = <String, String>{
      'jw': 'Flag-1080',
      'cas': 'Flag-1081',
      'vruc': 'Flag-1082',
    };
    final disabled = modeGates.entries
        .where((e) => _gateClosed(e.value))
        .map((e) => e.key)
        .toSet();

    final allModes = <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'cas',
        'name': 'CAS 统一身份验证',
        'description': '',
        'needs_captcha': true,
        'recommended': true,
      },
      <String, dynamic>{
        'id': 'jw',
        'name': '教务系统',
        'description': '',
        'needs_captcha': false,
        'recommended': false,
      },
      <String, dynamic>{
        'id': 'vruc',
        'name': '传统登录',
        'description': '',
        'needs_captcha': false,
        'recommended': false,
      },
    ];
    final modes = allModes.where((m) => !disabled.contains(m['id'])).toList();

    var defaultMode = 'cas';
    if (disabled.contains(defaultMode)) {
      defaultMode = modes.isNotEmpty ? modes.first['id'] as String : 'jw';
    }
    return <String, dynamic>{'default': defaultMode, 'modes': modes};
  }

  Future<Map<String, dynamic>> _handleSessionStatus() async {
    _requireGate('Flag-1083', '会话恢复');
    final settings = SettingsStorage.loadSettings();
    final user = settings['username']?.toString() ?? '';
    await TeachingAuth.restoreStatus(
      user,
      settings['password']?.toString() ?? '',
    );
    return {
      'available': TeachingAuth.state.value == AuthState.authenticated,
      'state': TeachingAuth.state.value.name,
      'login_mode': settings['login_mode'],
    };
  }

  Future<Map<String, dynamic>> _handleLogin(Map<String, dynamic> body) async {
    final username = body['username']?.toString() ?? '';
    final password = body['password']?.toString() ?? '';
    final mode = LoginManager.normalizeMode(body['mode']?.toString());
    final captcha = body['captcha']?.toString() ?? '';
    final captchaId = body['captcha_id']?.toString() ?? '';

    const gateMap = <String, String>{
      'jw': 'Flag-1080',
      'cas': 'Flag-1081',
      'vruc': 'Flag-1082',
    };
    _requireGate(gateMap[mode] ?? 'Flag-1080', '该登录方式');

    HttpSession? session;
    if (captchaId.isNotEmpty) {
      session = _popCaptchaSession(captchaId, mode);
      if (session == null) {
        _log.warning('验证码已过期或不存在，重新建立会话');
      }
    }
    session ??= mode == 'cas' ? CasLogin.newSession() : JwLogin.newSession();

    try {
      final actual = await TeachingAuth.signIn(
        session,
        username,
        password,
        mode,
        captcha,
        body['remember_me'] == true,
      );
      _log.info('教务登录成功（方式=$actual）');
      AccountLifecycleService.instance.onLoginSuccess(
        username,
        clearInMemoryCache: _clearInMemoryAcademicCache,
        reloadAccountCache: _initCache,
      );
      try {
        await NewMonitorScheduler.instance.reschedule();
      } catch (e) {
        _log.warning('登录后重排新业务任务失败: ${e.runtimeType}');
      }
      return <String, dynamic>{
        'success': true,
        'message': '登录成功',
        'mode': actual,
        'captcha_required': false,
      };
    } on LoginError catch (e) {
      _log.error('教务登录失败 [${e.kind}]');
      throw LocalApiException(401, <String, dynamic>{
        'kind': e.kind,
        'message': e.userMessage,
        'detail': e.userMessage,
        'captcha_required':
            e.kind == LoginError.kindCaptchaRequired ||
            e.kind == LoginError.kindCaptchaInvalid,
        'mode': mode,
      });
    } catch (e) {
      _log.error('教务登录失败: ${e.runtimeType}');
      throw LocalApiException(401, '登录未完成，请稍后重试');
    } finally {
      try {
        session.close();
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> _handleLogout() async {
    final result = await AccountLifecycleService.instance.logout(
      stopMonitors: () async {
        if (MonitorService.instance.isRunning) {
          await MonitorService.instance.stop();
          _log.info('退出登录：监控已停止');
        }
        await NewMonitorScheduler.instance.stop();
      },
      clearInMemoryCache: _clearInMemoryAcademicCache,
      purgeCaptchaSessions: () => _purgeCaptchaSessions(forceAll: true),
    );
    return <String, dynamic>{
      'success': result.success,
      'message': result.message,
      if (result.failedSteps.isNotEmpty) 'failed': result.failedSteps,
      'settings': result.settings,
    };
  }

  // ---------- 统一认证 / 职业实践（委托给 unified_auth_api） ----------

  UnifiedAuthApi get _unifiedApi => UnifiedAuthApi(
    clearInMemoryCache: _clearInMemoryAcademicCache,
    reloadAccountCache: _initCache,
  );

  Future<Map<String, dynamic>> _handleUnifiedStatus() => _unifiedApi.status();

  Future<Map<String, dynamic>> _handleUnifiedCaptcha(
    Map<String, dynamic> body,
  ) => _unifiedApi.captcha(body);

  Future<Map<String, dynamic>> _handleUnifiedLogin(Map<String, dynamic> body) =>
      _unifiedApi.login(body);

  Future<Map<String, dynamic>> _handleUnifiedReauth(
    Map<String, dynamic> body,
  ) => _unifiedApi.reauth(body);

  Future<Map<String, dynamic>> _handleUnifiedPlatform(
    Map<String, dynamic> body,
  ) => _unifiedApi.platform(body);

  Future<Map<String, dynamic>> _handleUnifiedCredentials() =>
      _unifiedApi.clearCredentials();

  Future<Map<String, dynamic>> _handleAuthReminderCheck() =>
      _unifiedApi.reminderCheck();

  Future<Map<String, dynamic>> _handleCareerDetail(
    Map<String, dynamic> query,
  ) => _unifiedApi.careerDetail(query);

  Future<Map<String, dynamic>> _handleCareerEnrollRecord(
    Map<String, dynamic> query,
  ) => _unifiedApi.careerEnrollRecord(query);

  Future<Map<String, dynamic>> _handleCareerProfile() =>
      _unifiedApi.careerProfile();

  Future<Map<String, dynamic>> _handleCareerEnroll(Map<String, dynamic> body) =>
      _unifiedApi.careerEnroll(body);

  Future<Map<String, dynamic>> _handleCareerRemove(Map<String, dynamic> body) =>
      _unifiedApi.careerRemove(body);

  Future<Map<String, dynamic>> _handleCareerStatus() =>
      _unifiedApi.careerStatus();

  // ---------- Data 处理 ----------

  Map<String, dynamic> _handleGetGrades() {
    _requireGate('Flag-1070', '成绩数据');
    if (!AccountLifecycleService.instance.hasActiveAccount ||
        _gradesCache.isEmpty) {
      return const <String, dynamic>{'data': <dynamic>[], 'message': '暂无成绩数据'};
    }
    final courseList = _gradesCache.values.toList();
    return <String, dynamic>{
      'data': courseList,
      'errorCode': 'success',
      'errorMessage': null,
    };
  }

  Map<String, dynamic> _handleGetLatestChange() {
    _requireGate('Flag-1072', '最新动态');
    if (!AccountLifecycleService.instance.hasActiveAccount) {
      return const <String, dynamic>{'success': true, 'change': null};
    }
    return <String, dynamic>{
      'success': true,
      'change': CacheStorage.loadRecentChange(),
    };
  }

  Map<String, dynamic> _handleGetRank() {
    _requireGate('Flag-1071', '排名数据');
    if (!AccountLifecycleService.instance.hasActiveAccount ||
        _rankCache == null ||
        _rankCache!.isEmpty) {
      return const <String, dynamic>{'data': null, 'message': '暂无排名数据'};
    }
    return <String, dynamic>{'data': _rankCache};
  }

  String _computeCoreGradesDigest(List<Map<String, dynamic>> rawGrades) {
    final entries = <String>[
      for (final row in rawGrades)
        '${row['kth'] ?? ''}|${row['kcbh'] ?? ''}|${row['jczy010id'] ?? ''}|'
            '${row['kclbname'] ?? ''}|${row['zcjname1'] ?? ''}|'
            '${row['xf'] ?? ''}|${row['jd'] ?? ''}',
    ]..sort();
    return crypto.sha256
        .convert(utf8.encode(entries.join('\n')))
        .toString()
        .substring(0, 24);
  }

  /// 核心绩排名查询（独立于普通排名缓存与监控通知）。
  ///
  /// - 仅在用户主动切换至「核心绩课程」范围时按需调用。
  /// - 严格复用 `CoreGpaUtil.isValidForCalc` 生成 `jczy010id` 排除集合。
  /// - 任一课程缺少 `jczy010id` 或存在计入/排除冲突，或官方统计口径与本地不一致时，
  ///   明确返回 `verified: false`，绝不回退普通排名或提交空排除列表。
  Future<Map<String, dynamic>> _handleGetCoreRank() async {
    _requireGate('Flag-1071', '排名数据');
    final lifecycle = AccountLifecycleService.instance;
    final settings = SettingsStorage.loadSettings();
    final username = settings['username']?.toString() ?? '';
    final password = settings['password']?.toString() ?? '';
    if (!lifecycle.hasActiveAccount ||
        !TeachingAuth.canQuery(username, password)) {
      throw LocalApiException(401, '请先登录');
    }

    final rawGrades = _gradesCache.values
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList(growable: false);
    if (rawGrades.isEmpty) {
      return const <String, dynamic>{
        'data': null,
        'verified': false,
        'reason': '暂无成绩数据',
      };
    }

    final courses = rawGrades
        .map((row) => GradeCourse.fromJson(row))
        .toList(growable: false);
    final localCore = CoreGpaUtil.analyze(courses);
    if (localCore.courses.isEmpty || localCore.gpa == null) {
      return const <String, dynamic>{
        'data': null,
        'verified': false,
        'reason': '暂无有效核心课程',
      };
    }

    final accountHash = CacheStorage.accountHash(username);
    final cachedSemesters =
        CacheStorage.loadRankSemesters(account: username)?.semesters ??
        const <String>[];
    final gradesDigest = _computeCoreGradesDigest(rawGrades);
    final cacheKey = crypto.sha256
        .convert(
          utf8.encode(
            '$accountHash|${CoreGpaUtil.coreRuleVersion}|'
            '${cachedSemesters.join(",")}|$gradesDigest',
          ),
        )
        .toString();

    if (_coreRankCacheKey == cacheKey && _coreRankCacheData != null) {
      return _coreRankCacheData!;
    }

    final existing = _inFlightCoreRank[cacheKey];
    if (existing != null) {
      return existing;
    }

    final epoch = lifecycle.sessionEpoch;
    final cacheEpoch = lifecycle.cacheEpoch;

    final future = () async {
      final result = await RankService(username, password).fetchLatestCoreRank(
        rawGrades: rawGrades,
        isIncluded: (row) =>
            CoreGpaUtil.isValidForCalc(GradeCourse.fromJson(row)),
      );
      if (!_started ||
          !lifecycle.isValid(
            sessionEpoch: epoch,
            cacheEpoch: cacheEpoch,
            expectedAccount: username,
          )) {
        throw LocalApiException(409, '账号状态已变更');
      }

      if (!result.exclusion.canQuery) {
        _log.warning('核心排名排除列表无法安全生成: ${result.exclusion.errorReason}');
        return <String, dynamic>{
          'data': null,
          'verified': false,
          'reason': '暂时无法核对核心排名',
          'detail': result.exclusion.errorReason,
        };
      }

      final data = result.rank;

      final verification = RankService.verifyCoreRankStats(
        data,
        expectedCount: localCore.courses.length,
        expectedSumXf: localCore.sumXf,
        expectedSumJd: localCore.sumJd,
        expectedGpa: localCore.gpa,
      );
      if (!verification.verified) {
        _log.warning('核心排名统计口径校验未通过: ${verification.mismatchReason}');
        return <String, dynamic>{
          'data': null,
          'verified': false,
          'reason': '暂时无法核对核心排名',
          'detail': verification.mismatchReason,
        };
      }

      final payload = <String, dynamic>{'data': data, 'verified': true};
      // 仅在仍处于同一账号/会话/缓存版本时写入核心排名独立缓存。
      if (_started &&
          lifecycle.isValid(
            sessionEpoch: epoch,
            cacheEpoch: cacheEpoch,
            expectedAccount: username,
          )) {
        _coreRankCacheKey = cacheKey;
        _coreRankCacheData = payload;
      }
      return payload;
    }();

    _inFlightCoreRank[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightCoreRank[cacheKey], future)) {
        _inFlightCoreRank.remove(cacheKey);
      }
    }
  }

  // ---------- Settings 处理 ----------

  Future<Map<String, dynamic>> _handleUpdateSettings(
    Map<String, dynamic> body,
  ) async {
    const allowedKeys = <String>{
      'username',
      'password',
      'remember_me',
      'login_mode',
      'notify_mode',
      'start_time',
      'end_time',
      'interval_seconds',
      'auto_start',
      'auto_monitor_enabled',
      'rank_monitor_enabled',
      'show_menubar_icon',
      'no_auto_query',
      'work_mode',
      'hide_unknown_courses',
      'welcome_completed',
      'show_welcome_always',
    };

    final current = SettingsStorage.loadSettings();
    final changed = <String, dynamic>{};
    body.forEach((key, value) {
      if (allowedKeys.contains(key) && value != null) {
        changed[key] = value;
      }
    });

    if (changed.containsKey('interval_seconds')) {
      final interval = (changed['interval_seconds'] as num).toInt();
      if (interval < 60 || interval > 86400) {
        throw LocalApiException(400, '轮询间隔必须在 60 至 86400 秒之间');
      }
      changed['interval_seconds'] = interval;
    }

    if (changed.containsKey('work_mode')) {
      final mode = changed['work_mode'].toString();
      if (mode != 'full' && mode != 'view') {
        throw LocalApiException(400, '工作模式只能是 full 或 view');
      }
      changed['work_mode'] = mode;
      if (mode == 'view') {
        current['auto_monitor_enabled'] = false;
        current['rank_monitor_enabled'] = false;
      }
    }

    // 普通设置保存不得覆盖登录凭据。
    for (final key in ['username', 'password', 'remember_me', 'login_mode']) {
      changed.remove(key);
    }
    current.remove('password');
    current.addAll(changed);
    SettingsStorage.saveSettings(current);
    _log.info('设置已更新: ${changed.keys.toList()}');

    if (changed.containsKey('auto_start')) {
      try {
        await StartupUtil.syncAutoStart(current['auto_start'] == true);
        _log.info('开机自启动: ${current['auto_start'] == true ? "已启用" : "已禁用"}');
      } catch (e) {
        _log.warning('开机自启动设置失败: $e');
      }
    }

    if (Platform.isAndroid &&
        (changed.containsKey('interval_seconds') ||
            changed.containsKey('start_time') ||
            changed.containsKey('end_time') ||
            changed.containsKey('auto_monitor_enabled') ||
            changed.containsKey('rank_monitor_enabled') ||
            changed.containsKey('work_mode'))) {
      await MonitorService.instance.refreshAndroidBackgroundState();
    }

    // 工作模式、时间窗等变更后重排新业务后台任务。
    try {
      await NewMonitorScheduler.instance.reschedule();
    } catch (e) {
      _log.warning('设置变更后重排后台任务失败: ${e.runtimeType}');
    }

    return <String, dynamic>{
      'success': true,
      'settings': SettingsStorage.publicSettings(),
    };
  }

  // ---------- Developer Features & Gates & Notices ----------

  /// 设置页可调整的本地业务模块开关：仅允许 1103–1118，不涉及远程闸门。
  static const Set<String> _localBusinessGateIds = <String>{
    'Flag-1103',
    'Flag-1104',
    'Flag-1105',
    'Flag-1107',
    'Flag-1108',
    'Flag-1109',
    'Flag-1110',
    'Flag-1111',
    'Flag-1112',
    'Flag-1113',
    'Flag-1114',
    'Flag-1115',
    'Flag-1116',
    'Flag-1117',
    'Flag-1118',
  };

  Future<Map<String, dynamic>> _handleLocalSetFeatures(
    Map<String, dynamic> body,
  ) async {
    final rawGates = body['gates'];
    if (rawGates is! Map) {
      throw LocalApiException(400, '缺少功能开关数据');
    }
    final gates = <String, bool>{};
    rawGates.forEach((k, v) {
      final key = k.toString();
      if (!_localBusinessGateIds.contains(key)) {
        throw LocalApiException(403, '仅支持本地业务开关');
      }
      if (v is! bool) {
        throw LocalApiException(400, '开关值必须为布尔值');
      }
      gates[key] = v;
    });
    if (gates.isEmpty) {
      throw LocalApiException(400, '缺少功能开关数据');
    }
    final current = FeatureGatesStorage.loadGates();
    gates.forEach((key, value) {
      current[key] = value;
    });
    final saved = FeatureGatesStorage.saveGates(current);
    _log.info('本地业务功能开关已更新: ${gates.keys.toList()}');
    _syncFeatureGateDependents();
    try {
      await NewMonitorScheduler.instance.reschedule();
    } catch (e) {
      _log.warning('开关变更后重排后台任务失败: ${e.runtimeType}');
    }
    return <String, dynamic>{'success': true, 'gates': saved};
  }

  Future<Map<String, dynamic>> _handleDeveloperSetFeatures(
    Map<String, dynamic> body,
  ) async {
    await _requireDeveloper();

    final rawGates = body['gates'];
    if (rawGates is Map) {
      final gates = <String, bool>{};
      rawGates.forEach((k, v) {
        gates[k.toString()] = v == true;
      });
      final unknown =
          gates.keys
              .where(
                (gid) => !FeatureGatesStorage.defaultGates.containsKey(gid),
              )
              .toList()
            ..sort();
      if (unknown.isNotEmpty) {
        throw LocalApiException(400, '未知的功能组编号：${unknown.join(', ')}');
      }
      _rejectLockedGates(gates.keys);
      final current = FeatureGatesStorage.loadGates();
      current.addAll(gates);
      final saved = FeatureGatesStorage.saveGates(current);
      _syncFeatureGateDependents();
      unawaited(NewMonitorScheduler.instance.reschedule());
      return <String, dynamic>{'success': true, 'gates': saved};
    }

    final id = body['id']?.toString() ?? '';
    final value = body['value'] == true;
    if (!FeatureGatesStorage.defaultGates.containsKey(id)) {
      throw LocalApiException(400, '未知的功能组编号');
    }
    _rejectLockedGates(<String>[id]);
    final saved = FeatureGatesStorage.setGate(id, value);
    _syncFeatureGateDependents();
    unawaited(NewMonitorScheduler.instance.reschedule());
    return <String, dynamic>{'success': true, 'gates': saved};
  }

  Future<Map<String, dynamic>> _handleDeveloperPublishGates(
    Map<String, dynamic> body,
  ) async {
    await _requireDeveloper();

    final rawGates = body['gates'];
    final reqGates = <String, bool>{};
    if (rawGates is Map) {
      rawGates.forEach((k, v) {
        reqGates[k.toString()] = v == true;
      });
    }

    final unknown =
        reqGates.keys
            .where((gid) => !FeatureGatesStorage.defaultGates.containsKey(gid))
            .toList()
          ..sort();
    if (unknown.isNotEmpty) {
      throw LocalApiException(400, '未知的功能组编号：${unknown.join(', ')}');
    }
    _rejectLockedGates(reqGates.keys);

    final current = RemoteGatesStorage.loadRemote();
    final currentRev = (current['rev'] as int?) ?? 0;
    final reqRev = (body['rev'] is num) ? (body['rev'] as num).toInt() : 0;
    final rev = reqRev > 0 ? reqRev : currentRev + 1;
    if (rev <= currentRev) {
      throw LocalApiException(400, 'rev 必须大于已应用的 $currentRev');
    }

    final publishedGates = reqGates.isEmpty
        ? <String, bool>{}
        : Map<String, bool>.from(
            (current['gates'] as Map?)?.map(
                  (k, v) => MapEntry(k.toString(), v == true),
                ) ??
                <String, bool>{},
          );
    publishedGates.addAll(reqGates);

    final issuedAt = (body['issued_at']?.toString().trim().isNotEmpty ?? false)
        ? body['issued_at'].toString().trim()
        : '${DateTime.now().toUtc().toIso8601String().split('.').first}Z';

    String block;
    try {
      final privateKey = await SigningKeysStorage.controlPrivateKey();
      block = await RemoteGatesStorage.buildSignedBlock(
        gates: publishedGates,
        rev: rev,
        privateKey: privateKey,
        issuedAt: issuedAt,
      );
    } on FileSystemException catch (e) {
      throw LocalApiException(503, e.message);
    } catch (e) {
      _log.error('签发远程开关失败: $e');
      throw LocalApiException(500, '签发失败：$e');
    }

    final push = body['push'] != false;
    if (!push) {
      return <String, dynamic>{
        'success': true,
        'rev': rev,
        'block': block,
        'pushed': false,
      };
    }

    final reqToken = (body['github_token']?.toString() ?? '').trim();
    final ghToken = reqToken.isNotEmpty
        ? reqToken
        : DeveloperAuthService.developerToken();
    final mirrorToken = MirrorPublisher.loadToken(
      body['mirror_token']?.toString(),
    );
    final (usePrimary, useGithub) = _resolvePublishTargets(
      body,
      ghToken: ghToken,
      mirrorToken: mirrorToken,
    );

    if (usePrimary) {
      try {
        final currentSnap = await TelemetryChannel.fetchTelemetry(force: true);
        final snapshot = TelemetrySnapshot(
          updatedAt:
              '${DateTime.now().toUtc().toIso8601String().split('.').first}Z',
          gatesBlock: block,
          notices: currentSnap?.notices ?? const <TelemetryNotice>[],
        );
        final encrypted = await TelemetryChannel.encryptActiveSnapshot(
          snapshot,
        );
        if (encrypted == null) {
          throw const MirrorPublishException('当前构建未启用加密发布通道');
        }
        await MirrorPublisher.pushTelemetry(
          token: mirrorToken,
          encryptedPayload: encrypted,
        );
      } catch (e) {
        throw LocalApiException(502, '主通道发布失败：$e');
      }
    }

    final tag = '${RemoteGatesStorage.tagPrefix}$rev';
    if (useGithub) {
      final payload = <String, dynamic>{
        'tag_name': tag,
        'name': '功能开关 rev $rev',
        'body': block,
        'draft': false,
        'prerelease': true,
      };
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
          validateStatus: (_) => true,
          headers: <String, String>{
            'Accept': 'application/vnd.github+json',
            'Authorization': 'Bearer $ghToken',
          },
        ),
      );

      final base = 'https://api.github.com/repos/$_devRepo/releases';
      try {
        final existing = await dio.get('$base/tags/$tag');
        final Response<dynamic> response;
        if (existing.statusCode == 200 && existing.data is Map) {
          final id = (existing.data as Map)['id'];
          response = await dio.patch('$base/$id', data: payload);
        } else {
          response = await dio.post(base, data: payload);
        }
        final status = response.statusCode ?? 500;
        if (status < 200 || status >= 300) {
          throw LocalApiException(502, '发布失败：$status');
        }
      } on LocalApiException {
        rethrow;
      } catch (e) {
        throw LocalApiException(502, '发布失败：$e');
      } finally {
        dio.close();
      }
    }

    RemoteGatesStorage.saveRemote(rev, publishedGates);
    _syncFeatureGateDependents();
    unawaited(NewMonitorScheduler.instance.reschedule());
    return <String, dynamic>{
      'success': true,
      'rev': rev,
      'tag': tag,
      'block': block,
      'pushed': true,
      'message': '已下发功能开关 rev $rev',
    };
  }

  String get _noticeRecordsFile =>
      CacheStorage.getDataFilePath('developer_notification_records.json');

  List<Map<String, dynamic>> _loadNoticeRecords() {
    try {
      final file = File(_noticeRecordsFile);
      if (!file.existsSync()) return <Map<String, dynamic>>[];
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! List) return <Map<String, dynamic>>[];
      return decoded
          .whereType<Map>()
          .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      return <Map<String, dynamic>>[];
    }
  }

  void _saveNoticeRecords(List<Map<String, dynamic>> records) {
    CacheStorage.atomicWriteJson(
      _noticeRecordsFile,
      records.take(100).toList(),
    );
  }

  void _appendNoticeRecord(Map<String, dynamic> record) {
    final records = _loadNoticeRecords();
    records.insert(0, record);
    _saveNoticeRecords(records);
  }

  String _noticeTime([Object? value]) {
    DateTime parsed;
    try {
      final raw = (value?.toString() ?? '').trim();
      parsed = raw.isNotEmpty
          ? DateTime.parse(raw).toUtc()
          : DateTime.now().toUtc();
    } catch (_) {
      parsed = DateTime.now().toUtc();
    }
    final cst = parsed.add(const Duration(hours: 8));
    String two(int n) => n.toString().padLeft(2, '0');
    return '${cst.year}-${two(cst.month)}-${two(cst.day)} '
        '${two(cst.hour)}:${two(cst.minute)}:${two(cst.second)}';
  }

  String? _noticeTypeFromTag(String tag) {
    if (tag == 'developer-alert') return 'Important (BL)';
    if (tag == 'service-suspension') return 'Disable (RE)';
    if (tag.startsWith('114.')) return 'Default_Notice';
    return null;
  }

  String _noticeBodyFromRelease(Object? body) {
    return (body?.toString() ?? '').split('\n\n```text\n').first.trim();
  }

  Future<List<Map<String, dynamic>>> _mergeOnlineNoticeRecords() async {
    final records = _loadNoticeRecords();
    final byRelease = <String, Map<String, dynamic>>{};
    final byTag = <String, Map<String, dynamic>>{};
    for (final item in records) {
      if (item['release_id'] != null) {
        byRelease[item['release_id'].toString()] = item;
      }
      final tag = item['tag']?.toString() ?? '';
      if (tag.isNotEmpty && item['status'] != '已撤回') {
        byTag[tag] = item;
      }
    }

    final primarySnap = await TelemetryChannel.fetchTelemetry(force: true);
    var changed = false;
    if (primarySnap != null) {
      for (final item in primarySnap.notices) {
        final noticeType = _noticeTypeFromTag(item.tag);
        if (noticeType == null) continue;
        var record = byTag[item.tag];
        if (record == null) {
          record = <String, dynamic>{
            'id': _randomHex(16),
            'type': noticeType,
            'time': _noticeTime(primarySnap.updatedAt),
            'status': '已发送',
            'title': noticeType == 'Default_Notice' ? item.title : '',
            'body': _noticeBodyFromRelease(item.body),
            'tag': item.tag,
            'release_id': null,
          };
          records.insert(0, record);
          byTag[item.tag] = record;
          changed = true;
        } else if (record['status'] != '已撤回' && record['status'] != '已发送') {
          record['status'] = '已发送';
          changed = true;
        }
      }
    }

    var releases = <dynamic>[];
    if (FeatureGatesStorage.gateEnabled('Flag-1068')) {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
          validateStatus: (_) => true,
          headers: const <String, String>{
            'Accept': 'application/vnd.github+json',
          },
        ),
      );
      try {
        final resp = await dio.get(
          'https://api.github.com/repos/$_devRepo/releases?per_page=100',
        );
        if ((resp.statusCode ?? 0) >= 200 &&
            (resp.statusCode ?? 0) < 300 &&
            resp.data is List) {
          releases = resp.data as List<dynamic>;
        }
      } catch (_) {
        releases = <dynamic>[];
      } finally {
        dio.close();
      }
    }

    for (final raw in releases) {
      if (raw is! Map) continue;
      final tag = raw['tag_name']?.toString() ?? '';
      final noticeType = _noticeTypeFromTag(tag);
      if (noticeType == null) continue;
      final releaseId = raw['id'];
      var record = byRelease[releaseId?.toString()] ?? byTag[tag];
      if (record == null) {
        record = <String, dynamic>{
          'id': _randomHex(16),
          'type': noticeType,
          'time': _noticeTime(raw['published_at'] ?? raw['created_at']),
          'status': '已发送',
          'title': noticeType == 'Default_Notice'
              ? (raw['name']?.toString() ?? '')
              : '',
          'body': _noticeBodyFromRelease(raw['body']),
          'tag': tag,
          'release_id': releaseId,
        };
        records.insert(0, record);
        byRelease[releaseId.toString()] = record;
        byTag[tag] = record;
        changed = true;
      } else if (record['status'] != '已撤回') {
        if (record['release_id'] != releaseId || record['status'] != '已发送') {
          record['release_id'] = releaseId;
          record['status'] = '已发送';
          changed = true;
        }
      }
      final normalized = _noticeTime(record['time']);
      if (record['time'] != normalized) {
        record['time'] = normalized;
        changed = true;
      }
    }
    if (changed) {
      _saveNoticeRecords(records);
    }
    return records;
  }

  Future<String> _buildNoticeBlock(String kind, String tag, String body) async {
    final digest = crypto.sha256.convert(utf8.encode(body.trim())).toString();
    final payload = 'gm-notice-v1\nkind=$kind\ntag=$tag\nsha256=$digest\n';
    final keyPair = await SigningKeysStorage.releasePrivateKey();
    final sig = await Ed25519().sign(utf8.encode(payload), keyPair: keyPair);
    final sigB64 = base64Encode(sig.bytes);
    return '```text\n${payload}sig=$sigB64\n```';
  }

  Future<Map<String, dynamic>> _handleDeveloperPublishNotice(
    Map<String, dynamic> body,
  ) async {
    await _requireDeveloper();
    final channel = (body['channel']?.toString() ?? '').trim();
    final content = (body['body']?.toString() ?? '').trim();
    var title = (body['title']?.toString() ?? '').trim();

    final mapping = <String, (String, String)>{
      'Default_Notice': (
        'broadcast',
        '114.${DateTime.now().millisecondsSinceEpoch}',
      ),
      'Important (BL)': ('blue', 'developer-alert'),
      'Disable (RE)': ('red', 'service-suspension'),
    };
    final entry = mapping[channel];
    if (entry == null) {
      throw LocalApiException(400, '未知通知渠道');
    }
    if (content.isEmpty) {
      throw LocalApiException(400, '正文不能为空');
    }
    if (channel != 'Default_Notice') {
      title = '';
    } else if (title.isEmpty) {
      throw LocalApiException(400, '默认广播需要填写标题');
    }

    final (kind, tag) = entry;
    final sigBlock = await _buildNoticeBlock(kind, tag, content);
    final fullBody = '$content\n\n$sigBlock';

    final ghToken = DeveloperAuthService.developerToken();
    final mirrorToken = MirrorPublisher.loadToken(
      body['mirror_token']?.toString(),
    );
    final (usePrimary, useGithub) = _resolvePublishTargets(
      body,
      ghToken: ghToken,
      mirrorToken: mirrorToken,
    );

    final record = <String, dynamic>{
      'id': _randomHex(16),
      'type': channel,
      'time': _noticeTime(),
      'status': '发送失败',
      'title': title,
      'body': content,
      'tag': tag,
      'release_id': null,
    };

    if (usePrimary) {
      try {
        final currentSnap = await TelemetryChannel.fetchTelemetry(force: true);
        final notices = List<TelemetryNotice>.from(
          currentSnap?.notices ?? const <TelemetryNotice>[],
        )..removeWhere((n) => n.tag == tag);
        notices.insert(
          0,
          TelemetryNotice(
            kind: kind,
            tag: tag,
            title: title.isNotEmpty ? title : tag,
            body: fullBody,
          ),
        );
        final snapshot = TelemetrySnapshot(
          updatedAt:
              '${DateTime.now().toUtc().toIso8601String().split('.').first}Z',
          gatesBlock: currentSnap?.gatesBlock ?? '',
          notices: notices,
        );
        final encrypted = await TelemetryChannel.encryptActiveSnapshot(
          snapshot,
        );
        if (encrypted == null) {
          throw const MirrorPublishException('当前构建未启用加密发布通道');
        }
        await MirrorPublisher.pushTelemetry(
          token: mirrorToken,
          encryptedPayload: encrypted,
        );
      } catch (e) {
        _appendNoticeRecord(record);
        throw LocalApiException(502, '主通道发布失败：$e');
      }
    }

    if (useGithub) {
      final base = 'https://api.github.com/repos/$_devRepo/releases';
      final payload = <String, dynamic>{
        'tag_name': tag,
        'name': title.isNotEmpty ? title : tag,
        'body': fullBody,
        'draft': false,
        'prerelease': true,
      };
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
          validateStatus: (_) => true,
          headers: <String, String>{
            'Accept': 'application/vnd.github+json',
            'Authorization': 'Bearer $ghToken',
          },
        ),
      );
      try {
        final existing = await dio.get('$base/tags/$tag');
        final Response<dynamic> response;
        if (existing.statusCode == 200 && existing.data is Map) {
          final id = (existing.data as Map)['id'];
          response = await dio.patch('$base/$id', data: payload);
        } else {
          response = await dio.post(base, data: payload);
        }
        final status = response.statusCode ?? 500;
        if (status < 200 || status >= 300) {
          _appendNoticeRecord(record);
          throw LocalApiException(502, '发布失败：$status');
        }
        if (response.data is Map) {
          record['release_id'] = (response.data as Map)['id'];
        }
      } on LocalApiException {
        rethrow;
      } catch (e) {
        _appendNoticeRecord(record);
        throw LocalApiException(502, '发布失败：$e');
      } finally {
        dio.close();
      }
    }

    record['status'] = '已发送';
    _appendNoticeRecord(record);
    return <String, dynamic>{'success': true, 'tag': tag, 'message': '通知已发送'};
  }

  (bool, bool) _resolvePublishTargets(
    Map<String, dynamic> body, {
    required String ghToken,
    required String mirrorToken,
  }) {
    final target = (body['target'] ?? '').toString().trim().toLowerCase();
    final primaryReady =
        RemoteChannelConfig.hasPublisher && mirrorToken.isNotEmpty;

    final bool usePrimary;
    final bool useGithub;
    if (target == 'primary') {
      usePrimary = true;
      useGithub = false;
    } else if (target == 'github') {
      usePrimary = false;
      useGithub = true;
    } else if (target == 'both') {
      usePrimary = RemoteChannelConfig.hasPublisher;
      useGithub = true;
    } else {
      final dualPublish = body['dual_publish'] != false;
      usePrimary = primaryReady;
      useGithub = !primaryReady || dualPublish;
    }

    if (usePrimary && !RemoteChannelConfig.hasPublisher) {
      throw LocalApiException(400, '当前构建未启用扩展发布通道');
    }
    if (usePrimary && mirrorToken.isEmpty) {
      throw LocalApiException(400, '请先配置扩展发布令牌');
    }
    if (useGithub && ghToken.isEmpty) {
      throw LocalApiException(400, '开发者令牌不可用，请重新登录');
    }
    if (!usePrimary && !useGithub) {
      throw LocalApiException(400, '请选择至少一个发布通道');
    }
    return (usePrimary, useGithub);
  }

  Future<Map<String, dynamic>> _handleDeveloperRecallNotice(
    String recordId,
    Map<String, dynamic> body,
  ) async {
    await _requireDeveloper();
    final records = _loadNoticeRecords();
    Map<String, dynamic>? record;
    for (final item in records) {
      if (item['id']?.toString() == recordId) {
        record = item;
        break;
      }
    }
    if (record == null) {
      throw LocalApiException(404, '通知记录不存在');
    }
    if (record['status'] == '已撤回') {
      return const <String, dynamic>{'success': true, 'message': '通知已撤回'};
    }
    final tag = (record['tag'] ?? '').toString().trim();
    final releaseId = record['release_id'];
    final ghToken = DeveloperAuthService.developerToken();
    final mirrorToken = MirrorPublisher.loadToken();
    final hasMirror =
        RemoteChannelConfig.hasPublisher && mirrorToken.isNotEmpty;
    final target = (body['target'] ?? 'both').toString().trim().toLowerCase();
    final recallPrimary =
        (target == 'primary' || target == 'both') &&
        hasMirror &&
        tag.isNotEmpty;
    final recallGithub =
        (target == 'github' || target == 'both') &&
        ghToken.isNotEmpty &&
        releaseId != null;

    if (!recallPrimary && !recallGithub) {
      throw LocalApiException(400, '该通知没有可撤回的发布记录');
    }

    if (recallPrimary) {
      try {
        final currentSnap = await TelemetryChannel.fetchTelemetry(force: true);
        if (currentSnap != null) {
          final remaining = List<TelemetryNotice>.from(currentSnap.notices)
            ..removeWhere((n) => n.tag == tag);
          final snapshot = TelemetrySnapshot(
            updatedAt:
                '${DateTime.now().toUtc().toIso8601String().split('.').first}Z',
            gatesBlock: currentSnap.gatesBlock,
            notices: remaining,
          );
          final encrypted = await TelemetryChannel.encryptActiveSnapshot(
            snapshot,
          );
          if (encrypted != null) {
            await MirrorPublisher.pushTelemetry(
              token: mirrorToken,
              encryptedPayload: encrypted,
            );
          }
        }
      } catch (e) {
        throw LocalApiException(502, '主通道撤回失败：$e');
      }
    }

    if (recallGithub) {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
          validateStatus: (_) => true,
          headers: <String, String>{
            'Accept': 'application/vnd.github+json',
            'Authorization': 'Bearer $ghToken',
          },
        ),
      );
      try {
        final resp = await dio.delete(
          'https://api.github.com/repos/$_devRepo/releases/$releaseId',
        );
        if (resp.statusCode != 204 && resp.statusCode != 404) {
          throw LocalApiException(502, '撤回失败：${resp.statusCode}');
        }
      } on LocalApiException {
        rethrow;
      } catch (e) {
        throw LocalApiException(502, '撤回失败：$e');
      } finally {
        dio.close();
      }
    }

    record['status'] = '已撤回';
    record['recalled_at'] =
        '${DateTime.now().toUtc().toIso8601String().split('.').first}Z';
    _saveNoticeRecords(records);
    return const <String, dynamic>{'success': true, 'message': '通知已撤回'};
  }

  // ---------- Dev Tools 处理 ----------

  Future<Map<String, dynamic>> _handleQueryOnce() async {
    _requireGate('Flag-1002', '立即查询');

    final settings = SettingsStorage.loadSettings();
    final username = settings['username']?.toString() ?? '';
    final password = settings['password']?.toString() ?? '';
    if (!TeachingAuth.canQuery(username, password)) {
      throw LocalApiException(400, '请先登录并保存凭据');
    }
    AccountLifecycleService.instance.syncAccountIfUnset(username);
    final mergeKey =
        '${username.trim()}#${AccountLifecycleService.instance.sessionEpoch}';
    final existing = _manualQueryInFlight[mergeKey];
    if (existing != null) {
      _log.info('手动刷新与在途请求合并（同一账号与项目）');
      return existing;
    }
    late final Future<Map<String, dynamic>> future;
    future = _performQueryOnce(settings, username, password).whenComplete(() {
      if (identical(_manualQueryInFlight[mergeKey], future)) {
        _manualQueryInFlight.remove(mergeKey);
      }
    });
    _manualQueryInFlight[mergeKey] = future;
    return future;
  }

  Future<Map<String, dynamic>> _performQueryOnce(
    Map<String, dynamic> settings,
    String username,
    String password,
  ) async {
    final isSimple = (settings['notify_mode']?.toString() ?? '详细') == '简洁';
    final sessionEpoch = AccountLifecycleService.instance.sessionEpoch;
    final cacheEpoch = AccountLifecycleService.instance.cacheEpoch;

    bool queryStillValid() =>
        _started &&
        AccountLifecycleService.instance.isValid(
          sessionEpoch: sessionEpoch,
          cacheEpoch: cacheEpoch,
          expectedAccount: username,
        );

    final results = <String, dynamic>{};

    // ---- 成绩查询+对比 ----
    DateTime? gradesNotifiedAt;
    try {
      final oldGrades = CacheStorage.loadLocalGradesOrNull(account: username);
      final gs = GradeService(username, password);
      final result = await gs.fetchGradeJson();
      if (!queryStillValid()) {
        return <String, dynamic>{
          'success': false,
          'message': '会话或缓存状态已变更，已放弃过期查询结果',
        };
      }
      final rawList = result['data'];
      final newDict = GradeService.indexByKth(rawList as List);

      if (oldGrades == null) {
        _log.warning('[手动查询] 本地JSON损坏且无法修复，跳过成绩对比通知');
        if (!queryStillValid()) {
          return <String, dynamic>{
            'success': false,
            'message': '会话或缓存状态已变更，已放弃过期查询结果',
          };
        }
        _updateGradesCache(newDict);
        results['grades'] = <String, dynamic>{
          'total': newDict.length,
          'new_count': 0,
          'changed_count': 0,
        };
      } else {
        final (newCourses, changedCourses) = CacheStorage.diffGrades(
          oldGrades,
          newDict,
        );
        if (!queryStillValid()) {
          return <String, dynamic>{
            'success': false,
            'message': '会话或缓存状态已变更，已放弃过期查询结果',
          };
        }
        _updateGradesCache(newDict);

        if (newCourses.isNotEmpty || changedCourses.isNotEmpty) {
          final allChanged = <Map<String, dynamic>>[
            ...newCourses,
            ...changedCourses,
          ];
          BackendNotificationService.sendGradesNotification(
            newCount: newCourses.length,
            changedCount: changedCourses.length,
            courseDetails: allChanged,
            isSimple: isSimple,
          );
          gradesNotifiedAt = DateTime.now();
          _emitEvent(<String, dynamic>{
            'type': 'grades_changed',
            'new_count': newCourses.length,
            'changed_count': changedCourses.length,
          });
        }
        results['grades'] = <String, dynamic>{
          'total': newDict.length,
          'new_count': newCourses.length,
          'changed_count': changedCourses.length,
        };
      }
    } catch (e) {
      results['grades_error'] = e.toString();
      _log.error('手动查询成绩失败: $e');
    }

    // ---- 排名查询+对比 ----
    try {
      if (!queryStillValid()) {
        return <String, dynamic>{
          'success': false,
          'message': '会话或缓存状态已变更，已放弃过期查询结果',
        };
      }
      final oldRank = CacheStorage.loadLocalRank(account: username);
      final rs = RankService(username, password);
      final newRank = await rs.fetchLatestRank(forceRefreshSemesters: true);
      if (!queryStillValid()) {
        return <String, dynamic>{
          'success': false,
          'message': '会话或缓存状态已变更，已放弃过期查询结果',
        };
      }
      if (newRank != null) {
        final rankChanges = <String>[];
        if (oldRank == null || oldRank.isEmpty) {
          rankChanges.add('首次获取排名数据');
        } else if (!RankService.hasSameSemesterScope(oldRank, newRank)) {
          _log.info('排名统计学期范围变化或旧缓存缺少学期记录，已重建排名监控基线（不发送虚假排名变动通知）');
        } else {
          rankChanges.addAll(RankService.diffRank(oldRank, newRank));
        }
        _updateRankCache(newRank);
        if (rankChanges.isNotEmpty) {
          NotificationScheduler.instance.scheduleDelayedRank(
            gradesNotifiedAt: gradesNotifiedAt,
            targetDelay: MonitorService.effectiveRankNotificationDelay,
            isStillValid: queryStillValid,
            sendRank: () {
              BackendNotificationService.sendRankNotification(
                newRank,
                changeMsgs: rankChanges,
                isSimple: isSimple,
              );
            },
          );
          _emitEvent(<String, dynamic>{
            'type': 'rank_changed',
            'changes': rankChanges,
          });
        }
        results['rank'] = <String, dynamic>{
          'pm': newRank['pm'],
          'changes': rankChanges,
        };
      } else {
        results['rank'] = null;
      }
    } catch (e) {
      results['rank_error'] = e.toString();
      _log.error('手动查询排名失败: $e');
    }

    if (!queryStillValid()) {
      return <String, dynamic>{
        'success': false,
        'message': '会话或缓存状态已变更，已放弃过期查询结果',
      };
    }

    final count = CacheStorage.incrementQueryCount(account: username);
    _log.info(count == null ? '手动查询完成' : '手动查询完成 (累计查询: $count)');
    return <String, dynamic>{
      'success': true,
      'results': results,
      'message': '查询完成',
    };
  }

  Map<String, dynamic> _handleClearCache() {
    return DataCleanupService.instance
        .clearCurrentCache(clearInMemoryCache: _clearInMemoryAcademicCache)
        .toResponse();
  }

  Future<Map<String, dynamic>> _handleClearAllData() async {
    final report = await DataCleanupService.instance.clearAllData(
      stopMonitors: () async {
        if (MonitorService.instance.isRunning) {
          await MonitorService.instance.stop();
        }
        await NewMonitorScheduler.instance.stop();
      },
      clearInMemoryCache: _clearInMemoryAcademicCache,
      purgeCaptchaSessions: () => _purgeCaptchaSessions(forceAll: true),
      logoutDeveloper: DeveloperAuthService.logout,
    );
    return report.toResponse();
  }

  Future<Map<String, dynamic>> _handleOpenLogDir() async {
    final dataDir = CacheStorage.getDataDir();
    if (Platform.isIOS) {
      return <String, dynamic>{
        'success': false,
        'path': dataDir,
        'message': 'iOS 不支持打开文件夹，请使用应用内日志查看器',
      };
    }
    if (Platform.isAndroid) {
      return <String, dynamic>{
        'success': true,
        'path': dataDir,
        'message': 'Android 应用私有目录：$dataDir',
      };
    }
    if (Platform.isMacOS) {
      await Process.run('open', <String>[dataDir]);
    } else if (Platform.isWindows) {
      await Process.run('explorer', <String>[dataDir]);
    } else {
      await Process.run('xdg-open', <String>[dataDir]);
    }
    return <String, dynamic>{'success': true, 'path': dataDir};
  }
}

/// Dio 进程内适配器：直接将前端 ApiClient 的请求路由到 [LocalBackend]，
/// 彻底省去 127.0.0.1:18923 TCP 通信与外部 Python 进程；同时完全兼容
/// 现有单元测试中通过替换 `dio.httpClientAdapter` 注入 mock 的方式。
class LocalBackendHttpAdapter implements HttpClientAdapter {
  LocalBackendHttpAdapter([LocalBackend? backend])
    : _backend = backend ?? LocalBackend.instance;

  final LocalBackend _backend;

  static const Map<String, List<String>> _jsonHeaders = <String, List<String>>{
    Headers.contentTypeHeader: <String>['application/json; charset=utf-8'],
  };

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final result = await _backend.dispatch(
      method: options.method,
      path: options.uri.path,
      queryParameters: options.queryParameters,
      data: options.data,
    );
    return ResponseBody.fromString(
      jsonEncode(result.body),
      result.statusCode,
      headers: _jsonHeaders,
    );
  }

  @override
  void close({bool force = false}) {}
}
