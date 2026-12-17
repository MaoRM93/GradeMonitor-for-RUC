import 'dart:async';
import 'activity_filter.dart';
import 'activity_models.dart';
import 'activity_time.dart';

/// 活动提醒事件类型。
enum ActivityEventType {
  newlyPublished,
  registrationOpened,
  remainderReleased,
  deadlineApproaching,
  rescheduled,
  scoreArrived,
}

String activityEventLabel(ActivityEventType type) {
  switch (type) {
    case ActivityEventType.newlyPublished:
      return '新发布';
    case ActivityEventType.registrationOpened:
      return '开放报名';
    case ActivityEventType.remainderReleased:
      return '余位释放';
    case ActivityEventType.deadlineApproaching:
      return '即将截止';
    case ActivityEventType.rescheduled:
      return '活动改期';
    case ActivityEventType.scoreArrived:
      return '积分到账';
  }
}

/// 监控事件（toast/通知载荷），aid 用于点击直达。
class ActivityMonitorEvent {
  final ActivityEventType type;
  final String aid;
  final String title;
  final String body;
  final DateTime at;
  const ActivityMonitorEvent({
    required this.type,
    required this.aid,
    required this.title,
    required this.body,
    required this.at,
  });

  String get key => '${type.name}:$aid:${at.millisecondsSinceEpoch}';

  Map<String, dynamic> toJson() => {
    'type': type.name,
    'aid': aid,
    'title': title,
    'body': body,
    'at': at.toUtc().toIso8601String(),
  };

  static ActivityMonitorEvent? fromJson(Map<String, dynamic> json) {
    ActivityEventType? type;
    for (final t in ActivityEventType.values) {
      if (t.name == json['type']) type = t;
    }
    if (type == null) return null;
    return ActivityMonitorEvent(
      type: type,
      aid: (json['aid'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      at: DateTime.tryParse(json['at']?.toString() ?? '')?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

/// 需要持久化的去重状态：已见活动、每项最近一次通知时间、满员释放轮次。
class ActivityMonitorState {
  final bool initialized;
  final Map<String, Map<String, dynamic>> known;
  final Map<String, String> emitted;
  /// aid -> 最近一次通知的余位；只有当余位回到 0 后再 >0 才算再次释放。
  final Map<String, int> lastNotifiedRemainder;
  /// aid -> 每次都递增的释放批次，用于区分“再次释放”。
  final Map<String, int> releaseGeneration;
  /// aid -> 最近一次已提醒的 0 余位（满员）状态。
  final Set<String> fullSinceLastRelease;
  /// 积分到账去重：aid -> {awarded: bool}。
  final Map<String, Map<String, dynamic>> scoreKnown;
  final bool scoresInitialized;
  final DateTime? updatedAt;

  const ActivityMonitorState({
    this.initialized = false,
    this.known = const <String, Map<String, dynamic>>{},
    this.emitted = const <String, String>{},
    this.lastNotifiedRemainder = const <String, int>{},
    this.releaseGeneration = const <String, int>{},
    this.fullSinceLastRelease = const <String>{},
    this.scoreKnown = const <String, Map<String, dynamic>>{},
    this.scoresInitialized = false,
    this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
    'version': 1,
    'initialized': initialized,
    'known': known,
    'emitted': emitted,
    'lastNotifiedRemainder': lastNotifiedRemainder,
    'releaseGeneration': releaseGeneration,
    'fullSinceLastRelease': fullSinceLastRelease.toList(),
    'scoreKnown': scoreKnown,
    'scoresInitialized': scoresInitialized,
    'updatedAt': updatedAt?.toUtc().toIso8601String(),
  };

  static ActivityMonitorState fromJson(Map<String, dynamic> json) {
    Map<String, int> intMap(dynamic raw) {
      if (raw is! Map) return <String, int>{};
      final out = <String, int>{};
      raw.forEach((k, v) {
        if (v is num) out[k.toString()] = v.toInt();
      });
      return out;
    }
    final knownOut = <String, Map<String, dynamic>>{};
    final rawKnown = json['known'];
    if (rawKnown is Map) {
      rawKnown.forEach((k, v) {
        if (v is Map) knownOut[k.toString()] = Map<String, dynamic>.from(v);
      });
    }
    final emittedOut = <String, String>{};
    final rawEmitted = json['emitted'];
    if (rawEmitted is Map) {
      rawEmitted.forEach((k, v) => emittedOut[k.toString()] = v.toString());
    }
    final fullSet = <String>{};
    final rawFull = json['fullSinceLastRelease'];
    if (rawFull is List) {
      for (final e in rawFull) {
        fullSet.add(e.toString());
      }
    }
    final scoreKnownOut = <String, Map<String, dynamic>>{};
    final rawScoreKnown = json['scoreKnown'];
    if (rawScoreKnown is Map) {
      rawScoreKnown.forEach((k, v) {
        if (v is Map) scoreKnownOut[k.toString()] = Map<String, dynamic>.from(v);
      });
    }
    return ActivityMonitorState(
      initialized: json['initialized'] == true,
      known: knownOut,
      emitted: emittedOut,
      lastNotifiedRemainder: intMap(json['lastNotifiedRemainder']),
      releaseGeneration: intMap(json['releaseGeneration']),
      fullSinceLastRelease: fullSet,
      scoreKnown: scoreKnownOut,
      scoresInitialized: json['scoresInitialized'] == true,
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '')?.toUtc(),
    );
  }
}

/// 活动监控纯逻辑：evaluate(previous, current, now, clock) -> 事件列表。
///
/// - 首轮（previous == null 或未初始化）只建基线，不产生事件。
/// - 余位释放采用持久化去重：同一批剩余名额只提醒一次；
///   满员（余位 0/已满）后再次出现余位 > 0 会开启新批次并再次提醒。
/// - 全部判定使用传入的虚拟时钟，不读系统时间（除解析时间字符串时）。
class ActivityMonitor {
  ActivityMonitor({
    this.filter = ActivityFilter.empty,
    this.deadlineWindow = const Duration(hours: 24),
    this.startedAt,
    this.onNotify,
  });

  ActivityFilter filter;
  /// 事件回调 (title, body, aid)；由上层转发到通知服务，不在此模块内直接发通知。
  void Function(String title, String body, String aid)? onNotify;
  /// 距报名截止多久内触发即将截止。
  Duration deadlineWindow;
  DateTime? startedAt;

  /// 供上层写入基线标记。
  ActivityMonitorState markInitialized(ActivityMonitorState state, {required DateTime now}) {
    return ActivityMonitorState(
      initialized: true,
      known: state.known,
      emitted: state.emitted,
      lastNotifiedRemainder: state.lastNotifiedRemainder,
      releaseGeneration: state.releaseGeneration,
      fullSinceLastRelease: state.fullSinceLastRelease,
      scoreKnown: state.scoreKnown,
      scoresInitialized: state.scoresInitialized,
      updatedAt: now.toUtc(),
    );
  }

  /// 计算本轮事件并返回新状态（不修改入参）。
  ({List<ActivityMonitorEvent> events, ActivityMonitorState next}) evaluateDetailed({
    required ActivityMonitorState? previous,
    required List<SchoolActivity> current,
    required DateTime now,
    required DateTime Function() clock,
    List<ActivityScoreEntry>? scores,
  }) {
    final nowUtc = now.toUtc();
    final events = <ActivityMonitorEvent>[];
    final firstRun = previous == null || !previous.initialized;
    final nextKnown = <String, Map<String, dynamic>>{
      if (previous != null) ...previous.known,
    };
    final nextEmitted = <String, String>{
      if (previous != null) ...previous.emitted,
    };
    final nextLastRem = <String, int>{
      if (previous != null) ...previous.lastNotifiedRemainder,
    };
    final nextGen = <String, int>{
      if (previous != null) ...previous.releaseGeneration,
    };
    final nextFull = <String>{
      if (previous != null) ...previous.fullSinceLastRelease,
    };
    final nextScoreKnown = <String, Map<String, dynamic>>{
      if (previous != null) ...previous.scoreKnown,
    };
    var nextScoresInit = previous?.scoresInitialized ?? false;

    void notify(ActivityMonitorEvent? e) {
      if (e == null) return;
      final already = nextEmitted[e.key];
      if (already != null && already == e.key) return;
      nextEmitted[e.key] = e.key;
      events.add(e);
    }

    // 只处理匹配订阅过滤条件的活动（关键词、类别、校区、积分、状态）。
    final candidates = <SchoolActivity>[];
    for (final a in current) {
      if (a.aid.isEmpty) continue;
      if (!_matchesSubscription(a, nowUtc)) continue;
      candidates.add(a);
    }

    ActivityMonitorEvent? eventFor(ActivityEventType type, SchoolActivity a, String title, String body) {
      return ActivityMonitorEvent(type: type, aid: a.aid, title: title, body: body, at: nowUtc);
    }

    if (firstRun) {
      for (final a in candidates) {
        nextKnown[a.aid] = _snapshot(a);
        if (a.remainder != null) {
          nextLastRem[a.aid] = a.remainder!;
          if (a.remainder! <= 0) nextFull.add(a.aid);
        }
        if (a.registrationState == RegistrationState.full) nextFull.add(a.aid);
      }
      return (
        events: const <ActivityMonitorEvent>[],
        next: ActivityMonitorState(
          initialized: true,
          known: nextKnown,
          emitted: nextEmitted,
          lastNotifiedRemainder: nextLastRem,
          releaseGeneration: nextGen,
          fullSinceLastRelease: nextFull,
          scoreKnown: {
            for (final e in scores ?? const <ActivityScoreEntry>[]) e.aid: _scoreSnapshot(e),
          },
          scoresInitialized: scores != null,
          updatedAt: nowUtc,
        ),
      );
    }

    for (final a in candidates) {
      final prev = nextKnown[a.aid];
      final nowSnap = _snapshot(a);
      final name = a.name.isEmpty ? '活动 ${a.aid}' : a.name;
      if (prev == null) {
        // 基线之后首次出现的活动即新发布。
        notify(eventFor(ActivityEventType.newlyPublished, a, '新发布讲座', name));
        // 新活动首次出现时，若已处于可报且有余位，不额外报“释放”避免同轮重复。
        if (a.remainder != null) {
          nextLastRem[a.aid] = a.remainder!;
          if (a.remainder! <= 0) nextFull.add(a.aid);
        }
      } else {
        // 改期：开始时间或结束时间变化。
        final prevStart = parseActivityTime(prev['startTime']);
        final prevEnd = parseActivityTime(prev['endTime']);
        final timeChanged = (prevStart != null && a.startTime != null && !prevStart.isAtSameMomentAs(a.startTime!)) ||
            (prevStart != null && a.startTime == null) ||
            (prevEnd != null && a.endTime != null && !prevEnd.isAtSameMomentAs(a.endTime!));
        if (timeChanged) {
          notify(eventFor(ActivityEventType.rescheduled, a, '活动改期', '$name 时间已调整'));
        }
        // 开放报名：之前未开放或状态未知，现在可报名。
        final prevState = prev['registrationState']?.toString();
        if (a.registrationState == RegistrationState.available &&
            prevState != RegistrationState.available.name &&
            prevState != RegistrationState.registered.name &&
            prevState != RegistrationState.full.name) {
          notify(eventFor(ActivityEventType.registrationOpened, a, '报名已开放', name));
        }
      }

      // 名额：先处理满员记忆，再处理释放批次。
      final rem = a.remainder;
      if (rem != null) {
        if (rem <= 0) {
          nextFull.add(a.aid);
          nextLastRem[a.aid] = 0;
        } else {
          final last = nextLastRem[a.aid];
          final prevRem = prev == null ? null : (prev['remainder'] is num ? (prev['remainder'] as num).toInt() : null);
          // 释放：本轮余位 > 0，且（此前满员 或 上轮余位为 0）且从未就这一批提醒过。
          final releasedAfterFull = (_wasFull(prev) || prevRem == 0);
          final alreadyNotifiedThisBatch = last != null && last == rem;
          final increased = prevRem != null && rem > prevRem;
          if ((releasedAfterFull || increased) && !alreadyNotifiedThisBatch) {
            final gen = (nextGen[a.aid] ?? 0) + 1;
            nextGen[a.aid] = gen;
            nextLastRem[a.aid] = rem;
            nextFull.remove(a.aid);
            notify(eventFor(ActivityEventType.remainderReleased, a, '名额已释放', '$name 剩余 $rem 个报名名额'));
          }
          // 首次看到可报名且有明确余位：仅当此前无记录时不做释放提醒，避免首轮/新发布即误报。
        }
      }

      // 即将截止：进入窗口且尚未截止，同一 aid 的同一截止时间只提醒一次。
      final deadline = a.registrationEnd;
      if (deadline != null && deadline.isAfter(nowUtc) && deadline.difference(nowUtc) <= deadlineWindow) {
        final key = 'deadline:${a.aid}:${deadline.millisecondsSinceEpoch}';
        if (nextEmitted[key] == null) {
          nextEmitted[key] = key;
          events.add(eventFor(ActivityEventType.deadlineApproaching, a, '报名即将截止', '$name 将于 ${formatBeijingDeadline(deadline)} 截止')!);
        }
      }

      nextKnown[a.aid] = nowSnap;
    }

    // 积分到账：上一轮已见且未发放，本轮变为已发放；首轮仅建基线。
    if (scores != null) {
      if (!nextScoresInit) {
        for (final e in scores) {
          if (e.aid.isNotEmpty) nextScoreKnown[e.aid] = _scoreSnapshot(e);
        }
        nextScoresInit = true;
      } else {
        for (final e in scores) {
          if (e.aid.isEmpty) continue;
          final prev = nextScoreKnown[e.aid];
          final awardedNow = _scoreAwarded(e);
          final title = e.title.isEmpty ? '活动 ${e.aid}' : e.title;
          if (prev != null) {
            final wasAwarded = prev['awarded'] == true;
            if (awardedNow && !wasAwarded) {
              final amount = e.awardedScore ?? e.configuredScore;
              final label = amount == null ? title : '$title ${formatSignedScore(amount)} 分';
              notify(ActivityMonitorEvent(type: ActivityEventType.scoreArrived, aid: e.aid, title: '活动积分到账', body: label, at: nowUtc));
            }
          }
          nextScoreKnown[e.aid] = _scoreSnapshot(e);
        }
      }
    }

    _emit(events);
    return (
      events: events,
      next: ActivityMonitorState(
        initialized: true,
        known: nextKnown,
        emitted: nextEmitted,
        lastNotifiedRemainder: nextLastRem,
        releaseGeneration: nextGen,
        fullSinceLastRelease: nextFull,
        scoreKnown: nextScoreKnown,
        scoresInitialized: nextScoresInit,
        updatedAt: nowUtc,
      ),
    );
  }

  void _emit(List<ActivityMonitorEvent> events) {
    final cb = onNotify;
    if (cb == null) return;
    for (final e in events) {
      try {
        cb(e.title, e.body, e.aid);
      } catch (_) {
        // 通知回调异常不影响监控状态落盘。
      }
    }
  }

  bool _scoreAwarded(ActivityScoreEntry e) {
    if (e.pending) return false;
    final value = e.awardedScore ?? e.configuredScore;
    return value != null && value > 0;
  }

  Map<String, dynamic> _scoreSnapshot(ActivityScoreEntry e) => {
    'awarded': _scoreAwarded(e),
    'awardedScore': e.awardedScore,
    'statusName': e.statusName,
  };

  bool _wasFull(Map<String, dynamic>? prev) {
    if (prev == null) return false;
    final state = prev['registrationState']?.toString();
    if (state == RegistrationState.full.name) return true;
    final rem = prev['remainder'];
    if (rem is num && rem <= 0) return true;
    return false;
  }

  Map<String, dynamic> _snapshot(SchoolActivity a) => {
    'startTime': a.startTime?.toUtc().toIso8601String(),
    'endTime': a.endTime?.toUtc().toIso8601String(),
    'registrationState': a.registrationState.name,
    'remainder': a.remainder,
    'registrationEnd': a.registrationEnd?.toUtc().toIso8601String(),
    'partakeScore': a.partakeScore,
    'name': a.name,
  };

  /// 判断活动是否匹配订阅过滤（监控用，不处理无冲突等本地派生条件）。
  bool _matchesSubscription(SchoolActivity a, DateTime nowUtc) {
    final k = filter.keyword.trim().toLowerCase();
    if (k.isNotEmpty) {
      final hay = '${a.name}\n${a.abstractText}\n${a.category}\n${a.sponsors}'.toLowerCase();
      if (!hay.contains(k)) return false;
    }
    if (filter.category != null && filter.category!.isNotEmpty && a.category != filter.category) return false;
    if (filter.campus != null && filter.campus!.isNotEmpty && a.campus != filter.campus) return false;
    if (filter.sponsor != null && filter.sponsor!.isNotEmpty && a.sponsors != filter.sponsor) return false;
    if (filter.minScore != null && (a.partakeScore ?? 0) < filter.minScore!) return false;
    if (filter.withScore && !a.hasScore) return false;
    if (!filter.includeEnded && a.status == ActivityStatus.ended) return false;
    if (!activityMatchesTimeScope(a, filter.timeScope, nowUtc)) return false;
    if (filter.availableOnly && a.registrationState != RegistrationState.available) return false;
    if (filter.registrationState != null && a.registrationState != filter.registrationState) return false;
    if (filter.hasRemainder == true && !(a.remainder != null && a.remainder! > 0)) return false;
    if (filter.hasRemainder == false && !(a.remainder != null && a.remainder! <= 0)) return false;
    return true;
  }

  ActivityMonitorState evaluate(ActivityMonitorState? previous, List<SchoolActivity> current, DateTime now, {DateTime Function()? clock, List<ActivityScoreEntry>? scores}) {
    final c = clock ?? () => now;
    return evaluateDetailed(previous: previous, current: current, now: now, clock: c, scores: scores).next;
  }

  /// 纯事件入口：不负责持久化，适合单元测试。
  List<ActivityMonitorEvent> eventsFor({
    required ActivityMonitorState? previous,
    required List<SchoolActivity> current,
    required DateTime now,
    DateTime Function()? clock,
    List<ActivityScoreEntry>? scores,
  }) {
    return evaluateDetailed(previous: previous, current: current, now: now, clock: clock ?? () => now, scores: scores).events;
  }
}

/// 调度器：默认关闭，start()/stop() 独立；stop() 释放 timer，无任何残留 timer。
/// 只调用注入的 tick 回调，不访问网络，不直接依赖通知服务。
class ActivityMonitorScheduler {
  ActivityMonitorScheduler({
    required this.tick,
    this.interval = const Duration(minutes: 10),
    this.clock = _systemClock,
  });

  static DateTime _systemClock() => DateTime.now().toUtc();

  /// 一次轮询：由上层完成列表拉取与 monitor.evaluate，并将事件通过 onNotify 发出。
  final Future<void> Function(DateTime now) tick;
  final Duration interval;
  final DateTime Function() clock;
  Timer? _timer;
  bool _running = false;
  bool get isRunning => _running;
  bool get hasTimer => _timer != null;

  /// 启动周期调度。默认关闭，必须显式调用。若已在运行先停止再重建。
  void start() {
    if (_running) return;
    _running = true;
    _timer = Timer.periodic(interval, (_) => _fire());
  }

  void stop() {
    _running = false;
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _fire() async {
    if (!_running) return;
    try {
      await tick(clock());
    } catch (_) {
      // 单轮失败不终止调度，也不会自动重发写操作。
    }
  }

  Future<void> triggerTick() async {
    if (!_running) return;
    await _fire();
  }
}
