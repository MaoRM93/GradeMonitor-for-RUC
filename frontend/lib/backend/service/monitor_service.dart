/// 自动监控服务。
///
/// 1:1 移植自 `backend/service/monitor_service.py`：
/// 使用纯 Dart 异步循环 + 可取消定时器（非阻塞主 isolate）定时查询成绩/排名，
/// 与本地缓存对比，检测变化后触发系统通知并广播事件。
library;

import '../auth/login_manager.dart';
import '../auth/unified_auth_service.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:grademonitor/core/logger/app_logger.dart';
import 'package:grademonitor/core/service/android_platform_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/views/welcome/agreement_consent.dart';

import '../storage/cache_storage.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/settings_storage.dart';
import 'account_lifecycle_service.dart';
import 'grade_service.dart';
import 'notification_service.dart';
import 'rank_service.dart';

final AppLogger _logger = AppLogger('backend.service.monitor_service');

/// 监控事件监听回调类型（同步或异步均可）。
typedef MonitorEventListener =
    FutureOr<void> Function(Map<String, dynamic> event);

/// 后台自动监控服务（进程内单例）。
///
/// 用法：
/// ```dart
/// MonitorService.instance.onGradesUpdated = ...;
/// MonitorService.instance.onRankUpdated = ...;
/// MonitorService.instance.onEvent = ...;
/// await MonitorService.instance.start();
/// ```
class MonitorService {
  MonitorService._();

  /// 全局单例。
  static final MonitorService instance = MonitorService._();

  /// 同一轮检测到出分并引起排名变化时，两次通知之间的间隔。
  static const Duration rankNotificationDelayAfterGrades = Duration(seconds: 5);

  @visibleForTesting
  static Duration? testRankDelayOverride;

  /// 当前生效的排名通知延迟（供同包后端服务读取，避免直接引用测试字段）。
  static Duration get effectiveRankNotificationDelay =>
      testRankDelayOverride ?? rankNotificationDelayAfterGrades;

  final Random _random = Random();
  final List<MonitorEventListener> _listeners = <MonitorEventListener>[];

  bool _running = false;
  bool _checking = false;
  bool _foregroundPaused = false;
  int _loopGeneration = 0;
  Future<void>? _loopFuture;
  Timer? _sleepTimer;
  Completer<void>? _sleepCompleter;
  Completer<void>? _resumeCompleter;
  DateTime? _nextDueAt;
  DateTime Function()? debugClockOverride;

  DateTime _now() => debugClockOverride?.call() ?? DateTime.now();
  bool get isForegroundPaused => _foregroundPaused;
  DateTime? get nextDueAt => _nextDueAt;

  /// 最近一次完成查询的时间（未查询过时为 `null`）。
  DateTime? lastQueryAt;

  /// 成绩更新回调（用于同步内存缓存与落盘）。
  void Function(Map<String, dynamic>)? onGradesUpdated;

  /// 排名更新回调（用于同步内存缓存与落盘）。
  void Function(Map<String, dynamic>)? onRankUpdated;

  /// 事件广播回调（如 `grades_changed` / `rank_changed`）。
  void Function(Map<String, dynamic>)? onEvent;

  /// 检查前刷新内存缓存回调（允许用户手动编辑 JSON 触发通知）。
  void Function()? onRefreshCache;

  /// 监控循环是否正在运行。
  bool get isRunning => _running;

  // ---------- 事件订阅与回调设置 ----------

  /// 注册事件监听器。
  void addListener(MonitorEventListener callback) {
    if (!_listeners.contains(callback)) {
      _listeners.add(callback);
    }
  }

  /// 移除事件监听器。
  void removeListener(MonitorEventListener callback) {
    _listeners.remove(callback);
  }

  /// 一次性设置缓存同步回调（对齐 Python `set_cache_callbacks`）。
  void setCacheCallbacks({
    required void Function(Map<String, dynamic>) onGradesUpdated,
    required void Function(Map<String, dynamic>) onRankUpdated,
    void Function()? onRefreshCache,
  }) {
    this.onGradesUpdated = onGradesUpdated;
    this.onRankUpdated = onRankUpdated;
    this.onRefreshCache = onRefreshCache;
  }

  Future<void> _broadcast(Map<String, dynamic> event) async {
    final eventHook = onEvent;
    if (eventHook != null) {
      try {
        eventHook(event);
      } catch (_) {}
    }

    final snapshot = List<MonitorEventListener>.from(_listeners);
    for (final listener in snapshot) {
      try {
        await listener(event);
      } catch (_) {}
    }
  }

  // ---------- 生命周期 ----------

  /// 启动监控循环（防重入：已在运行时直接返回 `true`）。
  Future<bool> start() async {
    if (_running) {
      await _syncAndroidBackgroundState(running: true);
      return true;
    }
    _running = true;
    final generation = ++_loopGeneration;
    _loopFuture = _loop(generation);
    await _syncAndroidBackgroundState(running: true);
    _logger.info('监控服务已启动');
    return true;
  }

  /// 停止监控循环并立即唤醒/取消休眠定时器。
  Future<void> stop() async {
    _running = false;
    _foregroundPaused = false;
    _nextDueAt = null;
    _loopGeneration++;
    _cancelSleep();
    final resume = _resumeCompleter;
    _resumeCompleter = null;
    if (resume != null && !resume.isCompleted) resume.complete();

    final pending = _loopFuture;
    _loopFuture = null;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    await _syncAndroidBackgroundState(running: false);
    _logger.info('监控服务已停止');
  }

  /// iOS 进入 inactive/hidden/paused：暂停发起新的自动请求，保留下次到期时间。
  void pauseForForeground() {
    if (!_running || _foregroundPaused) return;
    _foregroundPaused = true;
    _cancelSleep();
    _logger.info('[自动监控] 应用不在前台，暂停发起新自动请求（保留下次到期时间）');
  }

  /// iOS 回到前台：唤醒循环；已到期只补查一次，未到期按剩余时间继续。
  void resumeForForeground() {
    if (!_foregroundPaused) return;
    _foregroundPaused = false;
    final resume = _resumeCompleter;
    _resumeCompleter = null;
    if (resume != null && !resume.isCompleted) resume.complete();
    _logger.info('[自动监控] 恢复前台，按剩余时间或到期状态继续');
  }

  Future<void> _waitForForeground() async {
    if (!_foregroundPaused || !_running) return;
    final completer = Completer<void>();
    _resumeCompleter = completer;
    if (!_foregroundPaused || !_running) {
      if (identical(_resumeCompleter, completer)) _resumeCompleter = null;
      return;
    }
    await completer.future;
  }

  Future<void> _sleepFor(Duration duration, int generation) async {
    _nextDueAt = _now().add(duration);
    await _cancellableSleep(duration, generation);
  }

  /// 外部刷新 Android 后台保活配置（如设置页切换前台保活通知开关、改时段/间隔后调用）。
  Future<void> refreshAndroidBackgroundState() =>
      _syncAndroidBackgroundState(running: _running);

  Future<void> _syncAndroidBackgroundState({required bool running}) async {
    if (!Platform.isAndroid) return;
    try {
      final settings = SettingsStorage.loadSettings();
      final viewOnly = (settings['work_mode'] ?? 'full').toString() == 'view';
      final gradesAllowed =
          settings['auto_monitor_enabled'] == true &&
          FeatureGatesStorage.gateEnabled('Flag-1090');
      final rankAllowed =
          settings['rank_monitor_enabled'] == true &&
          FeatureGatesStorage.gateEnabled('Flag-1091');
      final anyMonitor = gradesAllowed || rankAllowed;
      final shouldKeepAlive = running && !viewOnly && anyMonitor;
      await UiPrefsService.ensureLoaded();
      final useForeground = UiPrefsService.readBoolPref(
        UiPrefsService.prefAndroidForegroundKeepAlive,
        fallback: true,
      );
      await AndroidPlatformService.instance.setUiMonitorActive(shouldKeepAlive);
      await AndroidPlatformService.instance.syncBackgroundMonitor(
        enabled: shouldKeepAlive,
        intervalSeconds: _parseInterval(settings['interval_seconds']),
        foregroundKeepAlive: useForeground,
        startTime: (settings['start_time'] ?? '08:00').toString(),
        endTime: (settings['end_time'] ?? '23:00').toString(),
      );
    } catch (e) {
      _logger.warning('同步 Android 后台保活状态失败: $e');
    }
  }

  /// 供 Android WorkManager 无头后台任务调用的单次检测入口。
  ///
  /// 完整复用主循环的时段检查、防重入保护、成绩/排名差异比较与通知发送逻辑。
  Future<bool> runOnceForBackground() async {
    if (_checking) {
      _logger.info('[后台任务] 已有检测在执行中，跳过本次触发');
      return true;
    }

    final settings = SettingsStorage.loadSettings();
    if ((settings['work_mode'] ?? 'full').toString() == 'view') {
      _logger.info('[后台任务] 工作模式为仅查看，跳过检测');
      return true;
    }

    // 已到 7 天统一重新认证周期：暂停依赖数智人大认证的自动联网任务，
    // 等用户主动重新认证后恢复。周期内允许复用 CAS 票据，后台不延长主动认证周期。
    if (UnifiedAuthService.reauthRequired()) {
      _logger.info('[后台任务] 数智需要重新认证，暂停自动检测');
      return true;
    }

    final username = (settings['username'] ?? '').toString();
    final password = (settings['password'] ?? '').toString();
    if (TeachingAuth.paused || !TeachingAuth.canQuery(username, password)) {
      _logger.info('[后台任务] 等待认证恢复或登录，跳过检测');
      return true;
    }

    final startTime = (settings['start_time'] ?? '08:00').toString();
    final endTime = (settings['end_time'] ?? '22:00').toString();
    if (FeatureGatesStorage.gateEnabled('Flag-1092') &&
        !inTimeWindow(startTime, endTime)) {
      _logger.info('[后台任务] 当前不在监控时段 $startTime-$endTime 内，跳过检测');
      return true;
    }

    final isSimple = (settings['notify_mode'] ?? '详细').toString() == '简洁';
    final autoMonitorEnabled = settings['auto_monitor_enabled'] == true;
    final rankMonitorEnabled = settings['rank_monitor_enabled'] == true;
    if (!autoMonitorEnabled && !rankMonitorEnabled) {
      return true;
    }

    var queried = false;
    _checking = true;
    AccountLifecycleService.instance.syncAccountIfUnset(username);
    final sessionEpoch = AccountLifecycleService.instance.sessionEpoch;
    final cacheEpoch = AccountLifecycleService.instance.cacheEpoch;
    try {
      DateTime? gradesNotifiedAt;
      if (autoMonitorEnabled && FeatureGatesStorage.gateEnabled('Flag-1090')) {
        gradesNotifiedAt = await _checkGrades(
          username,
          password,
          isSimple: isSimple,
          sessionEpoch: sessionEpoch,
          cacheEpoch: cacheEpoch,
        );
        queried = true;
      }
      if (!AccountLifecycleService.instance.isValid(
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
        expectedAccount: username,
      )) {
        return true;
      }
      if (rankMonitorEnabled && FeatureGatesStorage.gateEnabled('Flag-1091')) {
        await _checkRank(
          username,
          password,
          isSimple: isSimple,
          gradesNotifiedAt: gradesNotifiedAt,
          sessionEpoch: sessionEpoch,
          cacheEpoch: cacheEpoch,
        );
        queried = true;
      }
      if (queried &&
          AccountLifecycleService.instance.isValid(
            sessionEpoch: sessionEpoch,
            cacheEpoch: cacheEpoch,
            expectedAccount: username,
          )) {
        CacheStorage.incrementQueryCount(account: username);
        lastQueryAt = DateTime.now();
      }
      return true;
    } catch (e, st) {
      _logger.error('[后台任务] 单次检测异常: $e', e, st);
      return false;
    } finally {
      _checking = false;
    }
  }

  /// 重启监控（设置变更后调用）。
  Future<bool> restart() async {
    await stop();
    return start();
  }

  /// 返回当前监控状态快照，字段与 Python `/api/monitor/status` 完全一致。
  Map<String, dynamic> getStatus() {
    final settings = SettingsStorage.loadSettings();
    return <String, dynamic>{
      'auto_monitor_enabled': settings['auto_monitor_enabled'] == true,
      'rank_monitor_enabled': settings['rank_monitor_enabled'] == true,
      'interval_seconds': _parseInterval(settings['interval_seconds']),
      'start_time': (settings['start_time'] ?? '08:00').toString(),
      'end_time': (settings['end_time'] ?? '22:00').toString(),
      'is_running': _running,
      'last_query_at': lastQueryAt?.toIso8601String(),
      'total_queries': CacheStorage.loadTotalQueryCount(),
    };
  }

  // ---------- 可取消休眠 ----------

  void _cancelSleep() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    final completer = _sleepCompleter;
    _sleepCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  Future<void> _cancellableSleep(Duration duration, int generation) async {
    if (!_running || generation != _loopGeneration || _foregroundPaused) return;
    final completer = Completer<void>();
    _sleepCompleter = completer;
    _sleepTimer = Timer(duration, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    try {
      await completer.future;
    } finally {
      _sleepTimer?.cancel();
      _sleepTimer = null;
      if (identical(_sleepCompleter, completer)) {
        _sleepCompleter = null;
      }
    }
  }

  // ---------- 监控主循环 ----------

  Future<void> _loop(int generation) async {
    while (_running && generation == _loopGeneration) {
      try {
        if (_foregroundPaused) {
          await _waitForForeground();
          if (!_running || generation != _loopGeneration) break;
          final remaining = _nextDueAt?.difference(_now());
          if (remaining != null && remaining > Duration.zero) {
            await _sleepFor(remaining, generation);
            continue;
          }
        }
        final settings = SettingsStorage.loadSettings();
        final username = (settings['username'] ?? '').toString();
        final password = (settings['password'] ?? '').toString();

        // 是否为“这台机器安装以来累计的第一次查询”：
        // 用持久化的累计查询计数判断（stats.json 的 total_queries），
        // 而不是内存标志位 —— 否则每次开机自启动都会被当成第一次。
        var isFirstEverQuery = false;
        try {
          isFirstEverQuery = CacheStorage.loadTotalQueryCount() == 0;
        } catch (_) {
          isFirstEverQuery = false;
        }

        // 工作模式：view（仅查看与管理）不自动查询，等下一轮再看。
        // 界面已经隐藏了开关，这里再兜一层，防止旧配置残留导致后台偷跑。
        if (_foregroundPaused) continue;
        if (Platform.isIOS && !AgreementConsent.accepted) {
          await _sleepFor(const Duration(seconds: 30), generation);
          continue;
        }
        if ((settings['work_mode'] ?? 'full').toString() == 'view') {
          await _sleepFor(const Duration(seconds: 30), generation);
          continue;
        }

        // 已到 7 天统一重新认证周期：暂停自动联网任务。
        if (_foregroundPaused) continue;
        if (UnifiedAuthService.reauthRequired()) {
          await _sleepFor(const Duration(seconds: 30), generation);
          continue;
        }

        // 无凭据时跳过
        if (TeachingAuth.paused || !TeachingAuth.canQuery(username, password)) {
          _logger.info('[自动监控] 等待认证恢复或登录，等待 30s 后重试');
          await _sleepFor(const Duration(seconds: 30), generation);
          continue;
        }

        // 时间窗口检查（功能组 Flag-1092 可远程关闭时间窗，改为全天查询）
        final startTime = (settings['start_time'] ?? '08:00').toString();
        final endTime = (settings['end_time'] ?? '22:00').toString();
        if (FeatureGatesStorage.gateEnabled('Flag-1092') &&
            !inTimeWindow(startTime, endTime)) {
          final now = DateTime.now();
          final nowStr =
              '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
          _logger.info(
            '[自动监控] 当前时间 $nowStr 不在监控时段 $startTime-$endTime 内，等待 60s',
          );
          await _sleepFor(const Duration(seconds: 60), generation);
          continue;
        }

        // 防重入保护：确保同一时刻不会有重叠的查询周期
        if (_checking) {
          await _sleepFor(const Duration(seconds: 5), generation);
          continue;
        }

        var queried = false;
        final isSimple = (settings['notify_mode'] ?? '详细').toString() == '简洁';
        final autoMonitorEnabled = settings['auto_monitor_enabled'] == true;
        final rankMonitorEnabled = settings['rank_monitor_enabled'] == true;
        final rawInterval = _parseInterval(settings['interval_seconds']);

        _logger.info(
          '[自动监控] 开始检测: auto_monitor=$autoMonitorEnabled, '
          'rank_monitor=$rankMonitorEnabled, '
          'interval=${rawInterval}s',
        );

        final sessionEpoch = AccountLifecycleService.instance.sessionEpoch;
        final cacheEpoch = AccountLifecycleService.instance.cacheEpoch;
        AccountLifecycleService.instance.syncAccountIfUnset(username);

        _checking = true;
        try {
          DateTime? gradesNotifiedAt;
          // 功能组闸门：Flag-1090 / Flag-1091 可远程静默停掉对应那一路监控
          if (autoMonitorEnabled &&
              FeatureGatesStorage.gateEnabled('Flag-1090')) {
            gradesNotifiedAt = await _checkGrades(
              username,
              password,
              isSimple: isSimple,
              generation: generation,
              sessionEpoch: sessionEpoch,
              cacheEpoch: cacheEpoch,
            );
            queried = true;
          }

          if (!_isRunContextValid(
            expectedAccount: username,
            generation: generation,
            sessionEpoch: sessionEpoch,
            cacheEpoch: cacheEpoch,
          )) {
            break;
          }

          // 排名监控（应用已进入后台时不再发起下一项自动请求）
          if (!_foregroundPaused &&
              rankMonitorEnabled &&
              FeatureGatesStorage.gateEnabled('Flag-1091')) {
            await _checkRank(
              username,
              password,
              isSimple: isSimple,
              gradesNotifiedAt: gradesNotifiedAt,
              generation: generation,
              sessionEpoch: sessionEpoch,
              cacheEpoch: cacheEpoch,
            );
            queried = true;
          }
        } finally {
          _checking = false;
        }

        if (!_isRunContextValid(
          expectedAccount: username,
          generation: generation,
          sessionEpoch: sessionEpoch,
          cacheEpoch: cacheEpoch,
        )) {
          break;
        }

        if (queried) {
          CacheStorage.incrementQueryCount(account: username);
        }

        lastQueryAt = _now();

        // 首次安装后的第一个查询必须“立刻执行”：本轮不进入随机/定时等待，
        // 直接回到循环顶部继续下一次查询。判断依据是本轮开头读到的持久化
        // 累计计数是否为 0（见 isFirstEverQuery），本轮已完成
        // incrementQueryCount()，计数变 1，下一轮就恢复原有的随机/定时逻辑。
        // 注意：只有本轮真的查询过（queried）才跳过等待，避免两路监控都关闭时
        // 计数永远为 0 导致空转。
        if (isFirstEverQuery &&
            queried &&
            FeatureGatesStorage.gateEnabled('Flag-1094')) {
          _logger.info('[自动监控] 首次安装后的首轮查询完成，跳过本轮等待');
          if (!_foregroundPaused) continue;
          final interval = rawInterval.clamp(60, 86400);
          _nextDueAt = _now().add(Duration(seconds: interval));
          continue;
        }

        // 等待下一轮
        // 安全模式（默认开启）：每轮结束后在设定间隔 ±100 秒内重新
        // 随机取等待时间，降低固定间隔轮询被风控识别的风险。
        // 设置文件可能来自旧版本或被手工编辑；运行时再次收紧边界，
        // 避免负数/零间隔造成对教务系统的紧循环请求。
        final interval = rawInterval.clamp(60, 86400);
        final randomEnabled = settings['random_interval_enabled'] != false;
        int waitSeconds;
        if (randomEnabled && FeatureGatesStorage.gateEnabled('Flag-1093')) {
          final jitter = _random.nextInt(201) - 100; // [-100, +100]
          waitSeconds = max(60, interval + jitter);
          _logger.info('[自动监控] 安全模式生效，本次实际等待 ${waitSeconds}s');
        } else {
          waitSeconds = interval;
        }

        await _sleepFor(Duration(seconds: waitSeconds), generation);
      } catch (e, st) {
        if (!_running || generation != _loopGeneration) {
          break;
        }
        _logger.error('循环异常: $e', e, st);
        await _sleepFor(const Duration(seconds: 60), generation);
      }
    }
  }

  bool _isRunContextValid({
    required String expectedAccount,
    int? generation,
    required int sessionEpoch,
    required int cacheEpoch,
  }) {
    if (generation != null && (!_running || generation != _loopGeneration)) {
      return false;
    }
    if (!AccountLifecycleService.instance.isValid(
      sessionEpoch: sessionEpoch,
      cacheEpoch: cacheEpoch,
      expectedAccount: expectedAccount,
    )) {
      return false;
    }
    final currentUser = (SettingsStorage.loadSettings()['username'] ?? '')
        .toString()
        .trim();
    return currentUser == expectedAccount.trim();
  }

  // ---------- 成绩检查 ----------

  Future<DateTime?> _checkGrades(
    String username,
    String password, {
    bool isSimple = false,
    int? generation,
    required int sessionEpoch,
    required int cacheEpoch,
  }) async {
    try {
      if (!_isRunContextValid(
        expectedAccount: username,
        generation: generation,
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
      )) {
        return null;
      }

      // 先从 JSON 文件重新加载，确保与内存缓存同步（允许用户手动编辑 JSON）
      onRefreshCache?.call();

      final oldGrades = CacheStorage.loadLocalGradesOrNull(account: username);
      if (oldGrades == null) {
        // JSON 彻底无法解析：跳过本轮，避免以空基准误报"全部课程新增"
        _logger.warning('[自动监控] 本地JSON损坏且无法修复，跳过本轮成绩对比');
        return null;
      }
      _logger.info('[自动监控] 本地JSON中有 ${oldGrades.length} 门课程');

      final service = GradeService(username, password);
      final result = await service.fetchGradeJson();

      if (!_isRunContextValid(
        expectedAccount: username,
        generation: generation,
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
      )) {
        _logger.info('[自动监控] 会话、账号或缓存版本已变更，丢弃本轮过期成绩结果');
        return null;
      }

      final rawCourses = result['data'];
      final newGrades = rawCourses is List
          ? GradeService.indexByKth(rawCourses)
          : <String, dynamic>{};
      _logger.info('[自动监控] 服务器返回 ${newGrades.length} 门课程');

      // 对比差异
      final (newCourses, changedCourses) = CacheStorage.diffGrades(
        oldGrades,
        newGrades,
      );
      _logger.info(
        '[自动监控] 对比结果: 新增 ${newCourses.length} 门, 变动 ${changedCourses.length} 门',
      );

      // 写入内存/磁盘缓存前再次确认上下文有效
      if (!_isRunContextValid(
        expectedAccount: username,
        generation: generation,
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
      )) {
        _logger.info('[自动监控] 写入前检测到上下文失效，中止保存成绩缓存');
        return null;
      }

      // 保存最新数据
      final gradesHook = onGradesUpdated;
      if (gradesHook != null) {
        gradesHook(newGrades);
      } else {
        CacheStorage.saveLocalGrades(newGrades, account: username);
      }

      // 有变化则发通知（发通知/广播前再次确认有效）
      if (newCourses.isNotEmpty || changedCourses.isNotEmpty) {
        if (!_isRunContextValid(
          expectedAccount: username,
          generation: generation,
          sessionEpoch: sessionEpoch,
          cacheEpoch: cacheEpoch,
        )) {
          return null;
        }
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
        final notifiedAt = DateTime.now();
        await _broadcast(<String, dynamic>{
          'type': 'grades_changed',
          'new_count': newCourses.length,
          'changed_count': changedCourses.length,
          'total': newGrades.length,
          'timestamp': notifiedAt.toIso8601String(),
        });
        _logger.info(
          '成绩变化: +${newCourses.length} 新, ~${changedCourses.length} 变动',
        );
        return notifiedAt;
      }
    } catch (e, st) {
      _logger.error('成绩检查失败: $e', e, st);
    }
    return null;
  }

  // ---------- 排名检查 ----------

  Future<void> _checkRank(
    String username,
    String password, {
    bool isSimple = false,
    DateTime? gradesNotifiedAt,
    int? generation,
    required int sessionEpoch,
    required int cacheEpoch,
  }) async {
    try {
      if (!_isRunContextValid(
        expectedAccount: username,
        generation: generation,
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
      )) {
        return;
      }

      // 先从 JSON 文件重新加载，确保与内存缓存同步
      onRefreshCache?.call();

      final oldRank = CacheStorage.loadLocalRank(account: username);
      _logger.info(
        "[自动监控] 本地排名: pm=${oldRank != null ? oldRank['pm'] : 'None'}",
      );

      final service = RankService(username, password);
      final newRank = await service.fetchLatestRank(
        forceRefreshSemesters: false,
      );

      if (!_isRunContextValid(
        expectedAccount: username,
        generation: generation,
        sessionEpoch: sessionEpoch,
        cacheEpoch: cacheEpoch,
      )) {
        _logger.info('[自动监控] 会话、账号或缓存版本已变更，丢弃本轮过期排名结果');
        return;
      }

      if (newRank == null) {
        _logger.info('[自动监控] 服务器未返回排名数据');
        return;
      }

      // 通过回调更新内存缓存+文件
      final rankHook = onRankUpdated;
      if (rankHook != null) {
        rankHook(newRank);
      } else {
        CacheStorage.saveLocalRank(newRank, account: username);
      }

      if (oldRank != null && oldRank.isNotEmpty) {
        if (!RankService.hasSameSemesterScope(oldRank, newRank)) {
          _logger.info('[自动监控] 排名统计学期范围已变更或旧基线无学期集合，已重建排名基线');
        }
        final changes = RankService.diffRank(oldRank, newRank);
        if (changes.isNotEmpty) {
          // 若本轮先弹出了出分通知，等待满 5 秒再弹排名通知
          if (gradesNotifiedAt != null) {
            final targetDelay = effectiveRankNotificationDelay;
            final remaining =
                targetDelay - DateTime.now().difference(gradesNotifiedAt);
            if (remaining > Duration.zero) {
              if (generation != null) {
                await _cancellableSleep(remaining, generation);
              } else {
                await Future<void>.delayed(remaining);
              }
            }
          }
          if (_foregroundPaused) {
            _logger.info('[自动监控] 应用已不在前台，取消延迟的排名通知');
            return;
          }
          if (!_isRunContextValid(
            expectedAccount: username,
            generation: generation,
            sessionEpoch: sessionEpoch,
            cacheEpoch: cacheEpoch,
          )) {
            _logger.info('[自动监控] 延迟排名通知等待后上下文已失效，取消发送');
            return;
          }
          BackendNotificationService.sendRankNotification(
            newRank,
            changeMsgs: changes,
            isSimple: isSimple,
          );
          await _broadcast(<String, dynamic>{
            'type': 'rank_changed',
            'changes': changes,
            'timestamp': DateTime.now().toIso8601String(),
          });
          _logger.info("排名变化: ${changes.join('; ')}");
        }
      }
    } catch (e, st) {
      _logger.error('排名检查失败: $e', e, st);
    }
  }

  // ---------- 时间窗口与数值工具 ----------

  static int _parseInterval(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw.trim()) ?? 600;
    return 600;
  }

  static int? _parseTimeOfDaySeconds(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    final second = parts.length == 3 ? int.tryParse(parts[2]) : 0;
    if (hour == null || minute == null || second == null) return null;
    if (hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        second < 0 ||
        second > 59) {
      return null;
    }
    return hour * 3600 + minute * 60 + second;
  }

  /// 判断当前时间是否在窗口内（含跨天）。
  static bool inTimeWindow(String startStr, String endStr, {DateTime? now}) {
    final startSec = _parseTimeOfDaySeconds(startStr);
    final endSec = _parseTimeOfDaySeconds(endStr);
    if (startSec == null || endSec == null) {
      return true;
    }
    final current = now ?? DateTime.now();
    final nowSec = current.hour * 3600 + current.minute * 60 + current.second;
    if (startSec <= endSec) {
      return nowSec >= startSec && nowSec <= endSec;
    } else {
      return nowSec >= startSec || nowSec <= endSec;
    }
  }
}
