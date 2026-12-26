/// 新业务（课表监控、活动监控、冲突检查等）共用的可取消后台调度器。
///
/// 与旧 [MonitorService] 的成绩/排名循环完全独立：不改动旧循环的计时、
/// 请求次数统计或启停语义。本调度器只在至少一个“新任务”开启且处于完整
/// 模式、存在登录账号时运行；退出登录、切换到仅查看、关闭相关功能组或
/// 保存设置时由调用方触发 [reschedule]，立即取消待执行任务并重新计算。
library;

import 'dart:async';
import 'dart:io';

import '../../core/logger/app_logger.dart';
import '../../views/welcome/agreement_consent.dart';
import '../auth/unified_auth_service.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/settings_storage.dart';

/// 新任务执行器：返回距下一次需要执行的时间；返回 null 表示当前无事可做。
/// 调度器自身不访问网络，所有限流/退避由执行器按任务维度决策，
/// 执行器抛出异常时由调度器做整体指数退避（避免失败时立即连刷）。
typedef NewTaskRunner = Future<Duration?> Function();

/// 判断当前是否应运行新任务（默认：有账号、非仅查看、至少一个任务开关开启）。
typedef NewTaskEligibility = bool Function();

class NewMonitorScheduler {
  NewMonitorScheduler._();

  static final NewMonitorScheduler instance = NewMonitorScheduler._();

  final _log = AppLogger('new-scheduler');

  /// 只要这些开关中任意一个开启，就认为存在需要调度的新任务。
  static const List<String> taskGates = <String>[
    'Flag-1104', // 课表监控
    'Flag-1107', // 活动监控
    'Flag-1119', // 考试日程自动检测
  ];

  NewTaskRunner? _runner;
  NewTaskEligibility _eligibility = _defaultEligibility;

  bool _running = false;
  bool _busy = false;
  bool _foregroundPaused = false;
  int _generation = 0;
  Timer? _timer;
  Completer<void>? _sleepCompleter;
  Future<void>? _pending;
  Future<void>? _inFlight;
  DateTime? _lastRunAt;
  DateTime? _nextRunAt;
  String? _lastReason;
  int _consecutiveFailures = 0;

  /// 测试注入时钟，生产环境使用系统时间。
  DateTime Function()? debugClockOverride;

  DateTime _now() => debugClockOverride?.call() ?? DateTime.now();

  bool get isRunning => _running;
  bool get isBusy => _busy;
  bool get isForegroundPaused => _foregroundPaused;
  DateTime? get lastRunAt => _lastRunAt;
  DateTime? get nextRunAt => _nextRunAt;

  /// 注册实际执行器（LocalBackend.start 时接入）。
  void setRunner(NewTaskRunner runner, {NewTaskEligibility? eligibility}) {
    _runner = runner;
    if (eligibility != null) _eligibility = eligibility;
  }

  /// 清除执行器（测试或停止后端时使用）。
  void clearRunner() {
    _runner = null;
    _eligibility = _defaultEligibility;
  }

  static bool _defaultEligibility() {
    try {
      final settings = SettingsStorage.publicSettings();
      if ((settings['username']?.toString() ?? '').isEmpty) return false;
      if (Platform.isIOS && !AgreementConsent.accepted) return false;
      if (settings['work_mode']?.toString() == 'view') return false;
      if (UnifiedAuthService.reauthRequired()) return false;
      return taskGates.any(FeatureGatesStorage.gateEnabled);
    } catch (_) {
      return false;
    }
  }

  /// 是否满足运行条件（供 UI 展示“新监控将随设置生效”提示）。
  bool get eligible {
    try {
      return _eligibility();
    } catch (_) {
      return false;
    }
  }

  /// 启动或保持运行：条件不满足时不执行任何任务。
  Future<void> start() async {
    if (_runner == null) return;
    if (_running) return;
    if (!_eligibility()) {
      _log.info('新任务调度未启动：当前不满足条件');
      return;
    }
    _running = true;
    final gen = ++_generation;
    _log.info('新任务调度已启动');
    if (_foregroundPaused) {
      _log.info('应用不在前台，新任务调度已登记并等待恢复前台');
      return;
    }
    // 异步拉起后台循环，严禁 await 死循环阻塞启动/登录/设置保存。
    unawaited(_runLoop(gen, immediate: true));
  }

  /// iOS 进入 inactive/hidden/paused 时调用：取消前景定时器但保留用户开关与下次到期时间。
  void pauseForForeground() {
    if (!_running || _foregroundPaused) return;
    _foregroundPaused = true;
    _generation++;
    _timer?.cancel();
    _timer = null;
    final sleep = _sleepCompleter;
    _sleepCompleter = null;
    if (sleep != null && !sleep.isCompleted) sleep.complete();
    _log.info('新任务调度已暂停发起新请求（保留下次到期时间）');
  }

  /// iOS 回到前台时调用：已到期最多补跑一次，未到期只等待剩余时间。
  void resumeForForeground() {
    if (!_foregroundPaused) return;
    _foregroundPaused = false;
    if (!_running) {
      _nextRunAt = null;
      return;
    }
    if (_runner == null || !_eligibility()) {
      _running = false;
      _nextRunAt = null;
      return;
    }
    final next = _nextRunAt;
    final remaining = next == null ? Duration.zero : next.difference(_now());
    final delay = remaining.isNegative ? Duration.zero : remaining;
    final gen = ++_generation;
    _log.info(
      '新任务调度恢复前台，${delay == Duration.zero ? "立即补查一次" : "剩余 ${delay.inSeconds}s"}',
    );
    unawaited(_runLoop(gen, initialDelay: delay));
  }

  /// 停止：取消计时、忽略在途结果并等待当前执行器收尾。
  Future<void> stop() async {
    if (!_running && _timer == null && _pending == null) return;
    _running = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    _nextRunAt = null;
    final sleep = _sleepCompleter;
    _sleepCompleter = null;
    if (sleep != null && !sleep.isCompleted) sleep.complete();
    final pending = _pending;
    _pending = null;
    if (pending != null) {
      try {
        await pending.timeout(const Duration(seconds: 20));
      } catch (_) {}
    }
    _log.info('新任务调度已停止');
  }

  /// 重新评估：先停再按当前设置/开关决定是否启动。
  Future<void> reschedule() async {
    await stop();
    if (_runner == null) return;
    if (_eligibility()) {
      await start();
    }
  }

  /// 立即执行一轮（例如用户点击“刷新”后），不改变是否常驻运行。
  Future<void> triggerNow() async {
    final runner = _runner;
    if (runner == null || _busy || _foregroundPaused) return;
    if (!_eligibility()) return;
    await _invoke(runner, _generation);
  }

  Future<void> _runLoop(
    int gen, {
    bool immediate = false,
    Duration? initialDelay,
  }) async {
    var delay =
        initialDelay ??
        (immediate ? Duration.zero : const Duration(seconds: 1));
    while (_running && gen == _generation) {
      if (_foregroundPaused) return;
      if (delay > Duration.zero) {
        _nextRunAt = _now().add(delay);
        final ok = await _sleep(delay, gen);
        if (!ok) return;
      }
      if (!_running || gen != _generation) return;
      if (_foregroundPaused) return;
      if (!_eligibility()) {
        _log.info('新任务调度条件不再满足，自动暂停');
        await stop();
        return;
      }
      final runner = _runner;
      if (runner == null) return;
      _busy = true;
      Duration? next;
      try {
        next = await _invoke(runner, gen);
        if (gen != _generation) return;
        _consecutiveFailures = 0;
        _lastRunAt = _now();
        _lastReason = null;
      } catch (e) {
        if (gen != _generation) return;
        _consecutiveFailures++;
        _log.warning('新任务执行失败（第 $_consecutiveFailures 次），稍后重试');
        _lastReason = 'error';
        final backoffMinutes = (1 << (_consecutiveFailures.clamp(1, 6) - 1));
        next = Duration(minutes: backoffMinutes);
      } finally {
        _busy = false;
      }
      if (!_running || gen != _generation) return;
      if (next == null) {
        _log.info('当前无待调度新任务，释放计时器');
        _running = false;
        _nextRunAt = null;
        return;
      }
      delay = _sanitizeDelay(next);
      _nextRunAt = _now().add(delay);
    }
  }

  Future<Duration?> _invoke(NewTaskRunner runner, int gen) async {
    // 上一次请求可能跨前后台完成；新循环等它安全收尾后再发起，避免同类任务重叠。
    final previous = _inFlight;
    if (previous != null) {
      // 等待上一轮已发出的请求自然收尾，避免恢复前台时同类任务重叠。
      await previous;
    }
    if (gen != _generation || !_running || _foregroundPaused) {
      return null;
    }
    final pending = Future<Duration?>.sync(runner);
    final tracked = pending.then((_) {}, onError: (_) {});
    _inFlight = tracked;
    _pending = tracked;
    try {
      return await pending;
    } finally {
      if (identical(_inFlight, tracked)) _inFlight = null;
      if (gen == _generation && identical(_pending, tracked)) _pending = null;
    }
  }

  Duration _sanitizeDelay(Duration? next) {
    if (next == null) return const Duration(hours: 1);
    if (next.isNegative) return Duration.zero;
    const max = Duration(hours: 6);
    return next > max ? max : next;
  }

  Future<bool> _sleep(Duration delay, int gen) {
    final completer = Completer<void>();
    _sleepCompleter = completer;
    final timer = Timer(delay, () {
      if (!completer.isCompleted) completer.complete();
    });
    _timer = timer;
    return completer.future.then((_) {
      timer.cancel();
      if (identical(_sleepCompleter, completer)) _sleepCompleter = null;
      return _running && gen == _generation;
    });
  }

  /// 状态快照（供监控详情或测试读取）。
  Map<String, dynamic> getStatus() => <String, dynamic>{
    'is_running': _running,
    'is_busy': _busy,
    'eligible': eligible,
    'last_run_at': _lastRunAt?.toIso8601String(),
    'next_run_at': _nextRunAt?.toIso8601String(),
    'last_reason': _lastReason,
    'task_gates': {
      for (final g in taskGates) g: FeatureGatesStorage.gateEnabled(g),
    },
  };

  /// 测试用：重置状态（不触发 IO）。
  void resetForTest() {
    _running = false;
    _busy = false;
    _foregroundPaused = false;
    debugClockOverride = null;
    _generation++;
    _timer?.cancel();
    _timer = null;
    final sleep = _sleepCompleter;
    _sleepCompleter = null;
    if (sleep != null && !sleep.isCompleted) sleep.complete();
    _pending = null;
    _inFlight = null;
    _lastRunAt = null;
    _nextRunAt = null;
    _lastReason = null;
    _consecutiveFailures = 0;
  }
}
