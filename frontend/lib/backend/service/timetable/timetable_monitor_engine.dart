/// 课表监控状态机（纯逻辑，无 Timer/IO 之外副作用，通知通过回调注入）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../storage/timetable_storage.dart';
import 'timetable_models.dart';

typedef TimetableNotifyCallback = FutureOr<void> Function(
  String title,
  String body,
  String type,
);

/// 监控事件类型。
enum TimetableEventType {
  published,
  added,
  removed,
  timeChanged,
  adjusted,
  changed,
}

class TimetableMonitorEvent {
  final TimetableEventType type;
  final String title;
  final String body;
  final String notifyType;
  final List<String> courseIds;
  final String fingerprint;

  const TimetableMonitorEvent({
    required this.type,
    required this.title,
    required this.body,
    required this.notifyType,
    required this.courseIds,
    required this.fingerprint,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': type.name,
        'title': title,
        'body': body,
        'notifyType': notifyType,
        'courseIds': courseIds,
        'fingerprint': fingerprint,
      };
}

/// 一次评估结果。
class TimetableEngineOutcome {
  final TimetableCacheEntry entry;
  final TimetableDiff diff;
  final List<TimetableMonitorEvent> events;
  final List<TimetableMonitorEvent> emittedEvents;
  final bool notified;
  final bool needsReview;
  final bool baselineEstablished;

  const TimetableEngineOutcome({
    required this.entry,
    required this.diff,
    required this.events,
    required this.emittedEvents,
    required this.notified,
    required this.needsReview,
    required this.baselineEstablished,
  });
}

/// 监控状态机。
class TimetableMonitorEngine {
  final TimetableStorage storage;
  final String account;
  final String? semesterId;
  final DateTime Function() clock;
  final TimetableNotifyCallback? onNotify;

  TimetableMonitorEngine({
    required this.storage,
    required this.account,
    this.semesterId,
    DateTime Function()? clock,
    this.onNotify,
  }) : clock = clock ?? DateTime.now;

  /// 基于新拉取的快照评估变化并更新缓存。
  Future<TimetableEngineOutcome> evaluate(
    TimetableSnapshot snapshot, {
    Set<String>? adjustedIds,
  }) async {
    final sid = snapshot.semesterId.isNotEmpty ? snapshot.semesterId : (semesterId ?? '');
    final existing = storage.loadEntry(account, sid);
    final nowUtc = clock().toUtc();

    // 首轮无缓存：仅建立基线，不通知。
    if (existing == null || !existing.baselineEstablished) {
      // 未确认空且无课程：不建立可用基线，也不覆盖任何旧数据。
      if (snapshot.courses.isEmpty && !snapshot.confirmedEmpty) {
        return TimetableEngineOutcome(
          entry: existing ??
              TimetableCacheEntry(
                lastCheckedAt: nowUtc,
                lastRefreshAt: existing?.lastRefreshAt,
              ),
          diff: TimetableDiff.empty,
          events: const <TimetableMonitorEvent>[],
          emittedEvents: const <TimetableMonitorEvent>[],
          notified: false,
          needsReview: false,
          baselineEstablished: existing?.baselineEstablished ?? false,
        );
      }
      final entry = TimetableCacheEntry(
        snapshot: snapshot,
        baselineEstablished: true,
        baselineWasEmpty: snapshot.confirmedEmpty,
        notifiedFingerprints: existing?.notifiedFingerprints ?? const <String>[],
        lastRefreshAt: snapshot.fetchedAt,
        lastCheckedAt: nowUtc,
        needsReview: false,
        reviewReason: '',
      );
      storage.saveEntry(account, sid, entry);
      return TimetableEngineOutcome(
        entry: entry,
        diff: TimetableDiff.empty,
        events: const <TimetableMonitorEvent>[],
        emittedEvents: const <TimetableMonitorEvent>[],
        notified: false,
        needsReview: false,
        baselineEstablished: true,
      );
    }

    final previous = existing.monitorBaseline ?? existing.snapshot;
    // 服务端给出 success 但未证明空表：不当作删课。
    if (snapshot.courses.isEmpty && !snapshot.confirmedEmpty) {
      final entry = existing.copyWith(
        lastCheckedAt: nowUtc, pendingRemoval: '', needsReview: false, reviewReason: '',
      );
      storage.saveEntry(account, sid, entry);
      return TimetableEngineOutcome(
        entry: entry,
        diff: TimetableDiff.empty,
        events: const <TimetableMonitorEvent>[],
        emittedEvents: const <TimetableMonitorEvent>[],
        notified: false,
        needsReview: false,
        baselineEstablished: true,
      );
    }

    final resolvedAdjusted = <String>{
      for (final c in snapshot.courses)
        if (c.isAdjusted) c.id,
      ...?adjustedIds,
    };
    final diff = diffTimetable(previous, snapshot, adjustedIds: resolvedAdjusted.toList());
    final baselineWasEmpty = existing.baselineWasEmpty && (previous?.courses.isEmpty ?? false);

    final events = <TimetableMonitorEvent>[];
    String names(Iterable<TimetableCourse> cs) {
      final list = <String>[];
      for (final c in cs) {
        final n = c.kcName.isNotEmpty ? c.kcName : c.ktmcName;
        if (n.isNotEmpty && !list.contains(n)) list.add(n);
      }
      return list.join('、');
    }

    // 已确认空表 → 首次出现课程：新学期课表已发布。
    if (baselineWasEmpty && diff.newCourses.isNotEmpty) {
      final courseCount = diff.newCourses.length;
      events.add(TimetableMonitorEvent(
        type: TimetableEventType.published,
        title: '新学期课表已发布',
        body: '新学期课表已发布，共 $courseCount 门课程。',
        notifyType: 'timetable_published',
        courseIds: diff.newCourses.map((c) => c.id).toList(),
        fingerprint: _fingerprint([
          'published',
          ...(diff.newCourses.map((c) => c.id).toList()..sort()),
        ]),
      ));
    }

    // 新增课程（发布首轮之外的常规增课）。
    final addedBeyondPublish = baselineWasEmpty
        ? const <TimetableCourse>[]
        : diff.newCourses.where((c) => !c.isAdjusted).toList();
    if (addedBeyondPublish.isNotEmpty) {
      events.add(TimetableMonitorEvent(
        type: TimetableEventType.added,
        title: '课表新增课程',
        body: '新增：${names(addedBeyondPublish)}',
        notifyType: 'timetable_added',
        courseIds: addedBeyondPublish.map((c) => c.id).toList(),
        fingerprint: _fingerprint([
          'added',
          ...(addedBeyondPublish.map((c) => '${c.id}:${_hashJson(c.normalized())}').toList()..sort()),
        ]),
      ));
    }

    if (diff.timeOrRoomChanged.isNotEmpty) {
      events.add(TimetableMonitorEvent(
        type: TimetableEventType.timeChanged,
        title: '上课时间地点有变',
        body: names(diff.timeOrRoomChanged),
        notifyType: 'timetable_time_changed',
        courseIds: diff.timeOrRoomChanged.map((c) => c.id).toList(),
        fingerprint: _fingerprint([
          'time_changed',
          ...(diff.timeOrRoomChanged.map((c) => '${c.id}:${_hashJson(c.normalized())}').toList()..sort()),
        ]),
      ));
    }

    if (diff.otherChanged.isNotEmpty) {
      events.add(TimetableMonitorEvent(
        type: TimetableEventType.changed,
        title: '课表有变化',
        body: names(diff.otherChanged),
        notifyType: 'timetable_changed',
        courseIds: diff.otherChanged.map((c) => c.id).toList(),
        fingerprint: _fingerprint([
          'changed',
          ...(diff.otherChanged.map((c) => '${c.id}:${_hashJson(c.normalized())}').toList()..sort()),
        ]),
      ));
    }

    if (diff.adjusted.isNotEmpty) {
      final parts = <String>[];
      for (final c in diff.adjusted) {
        final status = c.statusText.isNotEmpty ? c.statusText : '调停课';
        final base = '${c.kcName.isEmpty ? c.ktmcName : c.kcName}  $status';
        parts.add(base);
      }
      events.add(TimetableMonitorEvent(
        type: TimetableEventType.adjusted,
        title: '调停课提醒',
        body: parts.join('；'),
        notifyType: 'timetable_adjusted',
        courseIds: diff.adjusted.map((c) => c.id).toList(),
        fingerprint: _fingerprint([
          'adjusted',
          ...(diff.adjusted.map((c) {
            final n = c.normalized();
            return '${c.id}:${n['status']}:${n['date']}:${n['start']}:${n['end']}:${n['classroom']}';
          }).toList()..sort()),
        ]),
      ));
    }

    // 两轮有效快照缺少同一组课程才确认删除。缺失集合变化则重新复核。
    final missing = diff.removedIds.toSet();
    final removalKey = missing.isEmpty ? '' : _hashJson(missing.toList()..sort());
    final confirmed = missing.isNotEmpty && existing.pendingRemoval == removalKey;
    if (confirmed && previous != null) {
      events.add(TimetableMonitorEvent(
        type: TimetableEventType.removed,
        title: '课表课程已移除',
        body: names(previous.courses.where((c) => missing.contains(c.id))),
        notifyType: 'timetable_removed',
        courseIds: missing.toList(),
        fingerprint: _fingerprint(['removed', removalKey, previous.fetchedAt.toIso8601String()]),
      ));
    }

    // 去重通知（持久化已通知的指纹）。
    final already = existing.notifiedFingerprints.toSet();
    final freshEvents = <TimetableMonitorEvent>[];
    for (final e in events) {
      if (already.contains(e.fingerprint)) continue;
      already.add(e.fingerprint);
      freshEvents.add(e);
    }

    var notified = false;
    for (final e in freshEvents) {
      final cb = onNotify;
      if (cb == null) continue;
      await cb(e.title, e.body, e.notifyType);
      notified = true;
    }
    final keepFingerprints = already.toList();
    // 限制去重状态长度，保留最近 200 条。
    while (keepFingerprints.length > 200) {
      keepFingerprints.removeAt(0);
    }

    if (missing.isNotEmpty && !confirmed) {
      final entry = existing.copyWith(
        pendingRemoval: removalKey,
        lastCheckedAt: nowUtc,
        notifiedFingerprints: keepFingerprints,
        needsReview: true,
        reviewReason: snapshot.confirmedEmpty
            ? '整表为空，保留旧缓存待复核'
            : '存在移除记录，保留旧缓存待复核',
      );
      storage.saveEntry(account, sid, entry);
      return TimetableEngineOutcome(
        entry: entry,
        diff: diff,
        events: events,
        emittedEvents: freshEvents,
        notified: notified,
        needsReview: true,
        baselineEstablished: true,
      );
    }

    // 正常更新或复核通过后，展示与监控重新共用最新快照。
    final entry = existing.copyWith(
      snapshot: snapshot,
      clearMonitorBaseline: true,
      pendingRemoval: '',
      baselineWasEmpty: snapshot.confirmedEmpty && snapshot.courses.isEmpty,
      notifiedFingerprints: keepFingerprints,
      lastRefreshAt: snapshot.fetchedAt,
      lastCheckedAt: nowUtc,
      needsReview: false,
      reviewReason: '',
    );
    storage.saveEntry(account, sid, entry);
    return TimetableEngineOutcome(
      entry: entry,
      diff: diff,
      events: events,
      emittedEvents: freshEvents,
      notified: notified,
      needsReview: false,
      baselineEstablished: true,
    );
  }

  static String _hashJson(Object? value) =>
      sha1.convert(utf8.encode(jsonEncode(value))).toString();

  static String _fingerprint(List<String> parts) => _hashJson(parts);
}
