/// 课表监控任务：无自有 Timer，由统一调度器调用 trigger。
library;

import '../../auth/login_manager.dart';
import '../../storage/timetable_storage.dart';
import 'timetable_models.dart';
import 'timetable_monitor_engine.dart';
import 'timetable_repository.dart';
import 'timetable_time.dart';

/// 课表任务结果。
class TimetableTaskResult {
  final bool ok;
  final String status;
  final String error;
  final DateTime checkedAt;
  final int nextIntervalMinutes;
  final int nextPollIntervalMinutes;
  final bool needsReview;
  final bool notified;
  final TimetableDiff diff;
  final TimetableSnapshot? snapshot;
  final TimetableEngineOutcome? outcome;
  final bool calendarRefreshed;
  final bool skipped;

  const TimetableTaskResult({
    required this.ok,
    required this.status,
    this.error = '',
    required this.checkedAt,
    required this.nextIntervalMinutes,
    required this.nextPollIntervalMinutes,
    this.needsReview = false,
    this.notified = false,
    this.diff = TimetableDiff.empty,
    this.snapshot,
    this.outcome,
    this.calendarRefreshed = false,
    this.skipped = false,
  });
}

/// 拉取函数签名（可注入 fake）。
typedef TimetableSnapshotFetcher = Future<TimetableSnapshot> Function(
  String semesterId,
  String semesterName,
);

/// 课表监控任务。
class TimetableMonitorTask {
  static const String name = 'timetable_monitor';
  static const int defaultIntervalMinutes = 30;
  static const int adjustmentIntervalMinutes = 60;
  static const int calendarIntervalHours = 24;

  final String account;
  final TimetableRepository repository;
  final TimetableStorage storage;
  final DateTime Function() clock;
  final TimetableNotifyCallback? onNotify;
  final String? semesterId;
  final int intervalMinutes;
  final int calendarRefreshHours;
  final TimetableSnapshotFetcher? fetchOverride;
  final bool Function()? isValid;

  TimetableMonitorTask({
    required this.account,
    required this.repository,
    TimetableStorage? storage,
    DateTime Function()? clock,
    this.onNotify,
    this.semesterId,
    this.intervalMinutes = defaultIntervalMinutes,
    this.calendarRefreshHours = calendarIntervalHours,
    this.fetchOverride,
    this.isValid,
  })  : storage = storage ?? TimetableStorage(),
        clock = clock ?? DateTime.now;

  /// 强制拉取并执行 engine；当学期/间隔未到且非 force 时跳过。
  Future<TimetableTaskResult> trigger({
    bool force = false,
    String? semesterOverride,
    String? semesterName,
  }) async {
    final now = clock().toUtc();
    final requestedSemester = (semesterOverride != null && semesterOverride.isNotEmpty)
        ? semesterOverride
        : semesterId;
    final entryBefore = requestedSemester == null
        ? null
        : storage.loadEntry(account, requestedSemester);

    // 间隔门控（force 跳过）。
    if (!force && requestedSemester != null && entryBefore?.lastCheckedAt != null) {
      final elapsed = now.difference(entryBefore!.lastCheckedAt!);
      if (elapsed.inMinutes < intervalMinutes && elapsed >= Duration.zero) {
        return TimetableTaskResult(
          ok: true,
          status: 'skipped',
          checkedAt: now,
          nextIntervalMinutes: (intervalMinutes - elapsed.inMinutes).clamp(1, intervalMinutes),
          nextPollIntervalMinutes: intervalMinutes,
          needsReview: entryBefore.needsReview,
          snapshot: entryBefore.snapshot,
          skipped: true,
        );
      }
    }

    try {
      // 解析学期：优先指定，否则从缓存学期列表/学期列表接口选择当前学期。
      var targetSemester = requestedSemester;
      String? resolvedName = semesterName;
      if (targetSemester == null || targetSemester.isEmpty) {
        final cached = storage.loadSemesters(account);
        if (cached.isNotEmpty) {
          final active = _pickCurrent(cached, now);
          targetSemester = active.id;
          resolvedName ??= active.name;
        }
      }
      if (targetSemester == null || targetSemester.isEmpty) {
        final semesters = await repository.fetchSemesters();
        if (isValid != null && !isValid!()) {
          return TimetableTaskResult(
            ok: false,
            status: 'cancelled',
            checkedAt: now,
            nextIntervalMinutes: intervalMinutes,
            nextPollIntervalMinutes: intervalMinutes,
            skipped: true,
          );
        }
        if (semesters.isEmpty) {
          return TimetableTaskResult(
            ok: false,
            status: 'error',
            error: '未获取到学期列表',
            checkedAt: now,
            nextIntervalMinutes: intervalMinutes,
            nextPollIntervalMinutes: _backoff(status: 'error'),
          );
        }
        storage.saveSemesters(account, semesters);
        final active = _pickCurrent(semesters, now);
        targetSemester = active.id;
        resolvedName ??= active.name;
      }
      resolvedName ??= targetSemester;

      final fetcher = fetchOverride;
      final snapshot = fetcher != null
          ? await fetcher(targetSemester, resolvedName)
          : await repository.fetchSnapshot(
              targetSemester,
              semesterName: resolvedName,
            );
      if (isValid != null && !isValid!()) {
        return TimetableTaskResult(
          ok: false,
          status: 'cancelled',
          checkedAt: now,
          nextIntervalMinutes: intervalMinutes,
          nextPollIntervalMinutes: intervalMinutes,
          skipped: true,
        );
      }
      final normalizedSnapshot = snapshot.semesterName.isEmpty || snapshot.semesterName == snapshot.semesterId
          ? snapshot.copyWith(semesterName: resolvedName)
          : snapshot;

      final engine = TimetableMonitorEngine(
        storage: storage,
        account: account,
        semesterId: targetSemester,
        clock: clock,
        onNotify: onNotify,
      );
      final outcome = await engine.evaluate(normalizedSnapshot);
      final hasAdjustment = outcome.events.any((e) => e.type == TimetableEventType.adjusted);
      final review = outcome.needsReview;
      final nextPoll = review
          ? intervalMinutes
          : (hasAdjustment ? adjustmentIntervalMinutes : intervalMinutes);
      return TimetableTaskResult(
        ok: true,
        status: review ? 'needs_review' : (outcome.notified ? 'changed' : 'unchanged'),
        checkedAt: now,
        nextIntervalMinutes: nextPoll,
        nextPollIntervalMinutes: nextPoll,
        needsReview: review,
        notified: outcome.notified,
        diff: outcome.diff,
        snapshot: outcome.entry.snapshot,
        outcome: outcome,
        calendarRefreshed: false,
      );
    } on TimetableApiException catch (e) {
      final offline = e.offline;
      final auth = e.authFailure;
      return TimetableTaskResult(
        ok: false,
        status: auth ? 'auth_required' : (offline ? 'offline' : 'error'),
        error: e.message,
        checkedAt: now,
        nextIntervalMinutes: auth ? intervalMinutes * 4 : _backoff(status: offline ? 'offline' : 'error'),
        nextPollIntervalMinutes: _backoff(status: offline ? 'offline' : 'error'),
        snapshot: entryBefore?.snapshot,
        needsReview: entryBefore?.needsReview ?? false,
      );
    } on LoginError catch (e) {
      final auth = e.kind == LoginError.kindCaptchaRequired ||
          e.kind == LoginError.kindCaptchaInvalid ||
          e.kind == LoginError.kindBadCredentials ||
          e.kind == LoginError.kindAccountLocked ||
          e.kind == LoginError.kindSsoFailed;
      final offline = e.kind == LoginError.kindNetwork ||
          e.kind == LoginError.kindCampusNetwork;
      return TimetableTaskResult(
        ok: false,
        status: auth ? 'auth_required' : (offline ? 'offline' : 'error'),
        error: e.userMessage.isNotEmpty ? e.userMessage : '认证状态异常',
        checkedAt: now,
        nextIntervalMinutes: auth ? intervalMinutes * 4 : _backoff(status: offline ? 'offline' : 'error'),
        nextPollIntervalMinutes: _backoff(status: offline ? 'offline' : 'error'),
        snapshot: entryBefore?.snapshot,
        needsReview: entryBefore?.needsReview ?? false,
      );
    } catch (_) {
      return TimetableTaskResult(
        ok: false,
        status: 'error',
        error: '课表刷新失败',
        checkedAt: now,
        nextIntervalMinutes: _backoff(status: 'error'),
        nextPollIntervalMinutes: _backoff(status: 'error'),
        snapshot: entryBefore?.snapshot,
        needsReview: entryBefore?.needsReview ?? false,
      );
    }
  }

  int _backoff({required String status}) {
    if (status == 'offline' || status == 'error') return intervalMinutes * 2;
    return intervalMinutes;
  }

  Semester _pickCurrent(List<Semester> semesters, DateTime utcNow) {
    final wall = beijingWallClock(utcNow);
    // 按学期 id 形如 YYYY-YYYY-N 选择当前自然学期，否则取列表第一个。
    // 9-12 月及次年 1 月为第一学期，2-8 月为第二学期。
    final y = wall.year;
    final m = wall.month;
    final candidates = <String>[
      if (m >= 8) ...<String>['$y-${y + 1}-1', '$y-${y + 1}-2']
      else if (m == 1) ...<String>['${y - 1}-$y-1', '${y - 1}-$y-2']
      else ...<String>['${y - 1}-$y-2', '${y - 1}-$y-1'],
    ];
    for (final c in candidates) {
      for (final s in semesters) {
        if (s.id == c) return s;
      }
    }
    return semesters.first;
  }
}
