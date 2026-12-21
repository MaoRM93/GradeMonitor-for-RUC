/// 串行执行诊断检查项的轻量调度器。
library;

import 'package:flutter/foundation.dart';

import '../logger/app_logger.dart';
import 'diagnostic_models.dart';

class DiagnosticRunner extends ChangeNotifier {
  DiagnosticRunner(this.items);

  static final AppLogger _log = AppLogger('diagnostics');

  final List<DiagnosticItem> items;
  final Map<String, DiagnosticResult> _results = <String, DiagnosticResult>{};
  final Set<String> _runningIds = <String>{};
  bool _batchRunning = false;
  bool _cancelled = false;
  int _batchDone = 0;
  int _batchTotal = 0;

  bool get batchRunning => _batchRunning;
  int get batchDone => _batchDone;
  int get batchTotal => _batchTotal;

  DiagnosticResult? resultOf(String id) => _results[id];

  bool isRunning(String id) => _runningIds.contains(id);

  int get passedCount =>
      _results.values.where((r) => r.status == DiagnosticStatus.passed).length;

  int get failedCount =>
      _results.values.where((r) => r.status == DiagnosticStatus.failed).length;

  int get skippedCount => _results.values.where((r) => r.isSkippedLike).length;

  int get pendingCount => items.length - _results.length;

  void cancel() {
    _cancelled = true;
    notifyListeners();
  }

  Future<DiagnosticResult> runOne(DiagnosticItem item) async {
    if (_runningIds.contains(item.id)) {
      return _results[item.id] ??
          DiagnosticResult(
            status: DiagnosticStatus.running,
            summary: '检查中',
            durationMs: 0,
            executedAt: DateTime.now(),
          );
    }
    _runningIds.add(item.id);
    notifyListeners();
    try {
      final result = await item.run();
      _results[item.id] = result;
      _log.info(
        '检查 ${item.title}: ${result.status.name} (${result.durationMs} ms)',
      );
      return result;
    } catch (e) {
      final fallback = DiagnosticResult(
        status: DiagnosticStatus.failed,
        summary: '检查出错',
        detail: AppLogger.redactSensitive('$e'),
        durationMs: 0,
        executedAt: DateTime.now(),
      );
      _results[item.id] = fallback;
      _log.warning('检查 ${item.title} 异常: ${e.runtimeType}');
      return fallback;
    } finally {
      _runningIds.remove(item.id);
      notifyListeners();
    }
  }

  /// 仅串行执行允许批量运行的项目（localCheck 与 simulation）。
  Future<void> runBatch({bool failedOnly = false}) async {
    if (_batchRunning) return;
    final targets = items.where((item) {
      if (!item.batchAllowed) return false;
      if (!failedOnly) return true;
      return _results[item.id]?.status == DiagnosticStatus.failed;
    }).toList();
    if (targets.isEmpty) return;

    _batchRunning = true;
    _cancelled = false;
    _batchDone = 0;
    _batchTotal = targets.length;
    notifyListeners();
    try {
      for (final item in targets) {
        if (_cancelled) break;
        await runOne(item);
        _batchDone++;
        notifyListeners();
      }
    } finally {
      _batchRunning = false;
      notifyListeners();
    }
  }

  /// 生成脱敏后的检查报告文本。
  String buildReport() {
    final buf = StringBuffer();
    buf.writeln('GradeMonitor 诊断报告');
    buf.writeln(
      '通过 $passedCount  异常 $failedCount  跳过 $skippedCount  未检查 $pendingCount',
    );
    buf.writeln();
    for (final item in items) {
      final res = _results[item.id];
      final statusText = res == null ? '未检查' : res.status.name;
      final summary = res == null ? '' : ' ${res.summary}';
      final cost = res == null ? '' : ' (${res.durationMs} ms)';
      buf.writeln('[${item.category}] ${item.title}: $statusText$summary$cost');
      if (res?.detail != null && res!.detail!.isNotEmpty) {
        buf.writeln('  详情: ${AppLogger.redactSensitive(res.detail!)}');
      }
    }
    return AppLogger.redactSensitive(buf.toString().trimRight());
  }
}
