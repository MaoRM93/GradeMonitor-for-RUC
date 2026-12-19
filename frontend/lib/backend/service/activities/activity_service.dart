import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../storage/poster_cache.dart';
import 'activity_demo_data.dart';
import 'activity_filter.dart';
import 'activity_monitor.dart';
import 'activity_parser.dart';
import 'activity_store.dart';
import 'activity_transport.dart';
import 'activity_time.dart';
import 'activity_models.dart';

/// 活动模块异常。
class ActivityServiceException implements Exception {
  final String message;
  final int? statusCode;
  const ActivityServiceException(this.message, {this.statusCode});
  @override
  String toString() => 'ActivityServiceException($message)';
}

enum ActivityWriteOutcome { submitted, unsupported, failed }

class ActivityWriteResult {
  final ActivityWriteOutcome outcome;
  final String message;
  final RegistrationInfo? info;
  const ActivityWriteResult(this.outcome, this.message, {this.info});
  bool get isSubmitted => outcome == ActivityWriteOutcome.submitted;
  bool get isUnsupported => outcome == ActivityWriteOutcome.unsupported;
}

/// 一轮刷新的结果。
class ActivityRefreshResult {
  final List<SchoolActivity> activities;
  final List<MyActivityItem> myActivities;
  final ActivityScoreSummary scores;
  final int totalCount;
  final bool partial;
  final String? warning;
  final DateTime at;
  const ActivityRefreshResult({
    required this.activities,
    required this.myActivities,
    required this.scores,
    required this.totalCount,
    this.partial = false,
    this.warning,
    required this.at,
  });
}

/// 学务中心活动服务（纯 Dart）。默认离线：只有显式调用 refresh/fetch 方法时才使用注入的 transport。
/// 真实网络入口只在 ActivityHttpTransport 中；测试注入 fake。
class ActivityService {
  ActivityService({
    ActivityTransport? transport,
    String? account,
    String? storeDir,
    DateTime Function()? clock,
    this.conflictChecker,
    this.useDemoData = false,
    bool inMemoryStore = false,
    Future<void> Function(Duration)? wait,
    this.maxRequestsPerRefresh = 16,
    this.onRequest,
  })  : transport = transport,
        clock = clock ?? _systemClock,
        _wait = wait,
        store = ActivityLocalStore(baseDir: storeDir, account: account ?? '', inMemory: inMemoryStore || useDemoData);

  static DateTime _systemClock() => DateTime.now().toUtc();

  /// 传输为 null 时完全离线（不发任何请求）。
  final ActivityTransport? transport;
  final DateTime Function() clock;
  final Future<void> Function(Duration)? _wait;
  /// 冲突检测回调：返回 true 有冲突 / false 无冲突 / null 日程未知。为 null 时一律日程未知。
  final bool? Function(SchoolActivity activity)? conflictChecker;
  final bool useDemoData;
  final ActivityLocalStore store;
  final int maxRequestsPerRefresh;
  /// 测试用请求观察钩子。
  final void Function(String method, String path)? onRequest;

  bool get _offline => transport == null;
  bool get isOffline => _offline;
  bool get hasTransport => transport != null;

  bool get nativeWritesAvailable => !useDemoData && transport != null;
  final Set<String> _pendingWrites = {};

  /// 当前账号哈希 key（不暴露原始账号）。
  String get accountKey => store.accountKey;

  // ---------------- 本地缓存 / 订阅 / 监控状态 ----------------

  ActivityCachedData readCache() => store.readCache();
  void writeCache(ActivityCachedData data) => store.writeCache(data);
  ActivitySubscription readSubscription() => store.readSubscription();
  void writeSubscription(ActivitySubscription subscription) => store.writeSubscription(subscription);
  ActivityMonitorState? readMonitorState() => store.readMonitorState();
  void writeMonitorState(ActivityMonitorState state) => store.writeMonitorState(state);
  double? readPersonalGoal() => store.readPersonalGoal();
  void writePersonalGoal(double? goal) => store.writePersonalGoal(goal);
  void clearLocalData() => store.clearAll();

  // ---------------- 底层请求：预算 / 串行 / 429 / 退避

  int _budgetUsed = 0;
  int _budgetLimit = 16;

  void resetBudget([int? limit]) {
    _budgetUsed = 0;
    _budgetLimit = limit ?? maxRequestsPerRefresh;
  }

  int get budgetUsed => _budgetUsed;

  Future<void> _consumeBudget(String method, String path) async {
    if (_budgetUsed >= _budgetLimit) {
      throw const ActivityServiceException('本轮请求已达上限');
    }
    _budgetUsed++;
    onRequest?.call(method, path);
  }

  Future<ActivityHttpResp> _get(String path, {Map<String, String>? query}) async {
    final t = transport;
    if (t == null) throw const ActivityServiceException('离线模式，未发起请求');
    var attempt = 0;
    while (true) {
      await _consumeBudget('GET', path);
      final resp = await t.get(path, query: query);
      if (resp.statusCode == 429) {
        final delay = resp.retryAfterAt(clock()) ?? _backoff(attempt);
        if (attempt >= 1) {
          throw ActivityServiceException('请求过于频繁，请稍后再试', statusCode: 429);
        }
        await _sleep(delay);
        attempt++;
        continue;
      }
      if (resp.statusCode >= 500 && resp.statusCode < 600) {
        if (attempt >= 1) {
          throw ActivityServiceException('学校服务暂时不可用', statusCode: resp.statusCode);
        }
        await _sleep(_backoff(attempt));
        attempt++;
        continue;
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw ActivityServiceException('学务中心登录状态失效，请在应用设置中使用 CAS 统一身份验证', statusCode: resp.statusCode);
      }
      if (!resp.isSuccess) {
        throw ActivityServiceException('请求失败（${resp.statusCode}）', statusCode: resp.statusCode);
      }
      return resp;
    }
  }

  Duration _backoff(int attempt) {
    final base = 2;
    final seconds = base * (1 << attempt.clamp(0, 4));
    return Duration(seconds: seconds);
  }

  Future<void> _sleep(Duration d) async {
    final w = _wait;
    if (w != null) {
      await w(d);
    } else if (d > Duration.zero) {
      await Future<void>.delayed(d);
    }
  }

  Future<dynamic> _getJson(String path, {Map<String, String>? query}) async {
    final resp = await _get(path, query: query);
    final decoded = resp.tryJson();
    if (decoded == null) {
      throw const ActivityServiceException('响应格式异常');
    }
    return decoded;
  }

  // ---------------- 查询接口（只在显式 refresh/fetch 时调用）

  /// GET /v2/getlist?type=new&perpage=12
  Future<ActivityListPage> fetchActivityList({int page = 1, int perPage = 12}) async {
    final decoded = await _getJson('/v2/getlist', query: {
      'type': 'new',
      'perpage': '$perPage',
      if (page > 1) 'page': '$page',
    });
    return parseActivityList(decoded, now: clock());
  }

  /// GET /v2/getActivity/{aid}
  Future<SchoolActivity> fetchActivityDetail(String aid, {SchoolActivity? fallback}) async {
    if (!isValidActivityAid(aid)) {
      throw const ActivityServiceException('活动编号不合法');
    }
    final decoded = await _getJson('/v2/getActivity/${Uri.encodeComponent(aid)}');
    var detail = parseActivityDetail(decoded, fallbackAid: aid, now: clock(), mergedInto: fallback);
    // 列表已有 counts 时，详情若没有可解析人数则保留旧值（只信任正则结果）。
    if (!detail.hasReliableRemainder && fallback != null && fallback.hasReliableRemainder) {
      detail = detail.copyWith(registerCount: fallback.registerCount, remainder: fallback.remainder);
    }
    if (detail.name.isEmpty && fallback != null) {
      detail = detail.copyWith(name: fallback.name);
    }
    return detail;
  }

  /// POST /Regist/Info 表单 aid=xxx（只读查询）。
  Future<RegistrationInfo> fetchRegistrationInfo(String aid, {SchoolActivity? activity, bool overrideState = true, bool fresh = false}) async {
    if (!isValidActivityAid(aid)) {
      throw const ActivityServiceException('活动编号不合法');
    }
    final t = transport;
    if (t == null) throw const ActivityServiceException('离线模式，未发起请求');
    final key = 'REG:INFO:$aid';
    final cached = _registrationCache[key];
    if (!fresh && cached != null && clock().difference(cached.fetchedAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)) < const Duration(minutes: 2)) {
      return cached;
    }
    if (!fresh) await _consumeBudget('POST', '/Regist/Info');
    final resp = await t.postForm('/Regist/Info', {'aid': aid});
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw ActivityServiceException('学务中心登录状态失效，请在应用设置中使用 CAS 统一身份验证', statusCode: resp.statusCode);
    }
    if (!resp.isSuccess) {
      throw ActivityServiceException('查询报名状态失败（${resp.statusCode}）', statusCode: resp.statusCode);
    }
    final decoded = resp.tryJson();
    if (decoded is! Map) {
      throw const ActivityServiceException('报名状态响应格式异常');
    }
    var info = parseRegistrationInfo(Map<String, dynamic>.from(decoded), aid: aid, now: clock());
    if (overrideState) {
      var state = info.state;
      final now = clock().toUtc();
      if (state == RegistrationState.unknown) {
        state = inferRegistrationState(
          code: info.code,
          msg: info.msg,
          registrationStart: activity?.registrationStart,
          registrationEnd: activity?.registrationEnd,
          now: now,
        );
      }
      if (activity != null && (state == RegistrationState.available || state == RegistrationState.full || state == RegistrationState.unknown)) {
        if (activity.status == ActivityStatus.ended || (activity.registrationEnd != null && now.isAfter(activity.registrationEnd!)) || activity.effectiveRegistrationState == RegistrationState.closed) {
          state = RegistrationState.closed;
        } else if (activity.registrationStart != null && now.isBefore(activity.registrationStart!)) {
          state = RegistrationState.notOpen;
        }
      }
      if (state != info.state) {
        info = RegistrationInfo(
          aid: info.aid,
          registrationId: info.registrationId,
          code: info.code,
          msg: info.msg,
          data: info.data,
          state: state,
          registerCount: info.registerCount,
          remainder: info.remainder,
          registered: state == RegistrationState.registered,
          eligibilityNote: info.eligibilityNote,
          fetchedAt: info.fetchedAt,
        );
      }
    }
    _registrationCache[key] = info;
    return info;
  }

  final Map<String, RegistrationInfo> _registrationCache = <String, RegistrationInfo>{};

  /// GET /Join/getMyJoinList
  Future<List<MyActivityItem>> fetchMyActivities() async {
    final decoded = await _getJson('/Join/getMyJoinList');
    return parseMyActivityList(decoded);
  }

  /// GET /Score/stats
  Future<ActivityScoreSummary> fetchScores() async {
    final decoded = await _getJson('/Score/stats');
    return parseActivityScores(decoded);
  }

  // ---------------- 海报内存与磁盘缓存

  final Map<String, Uint8List> _posterCache = <String, Uint8List>{};
  final Map<String, Future<Uint8List?>> _posterInFlight = <String, Future<Uint8List?>>{};
  bool _closed = false;
  static const int maxPosterEntries = 32;
  static const int maxPosterBytes = 20 * 1024 * 1024;

  Uint8List? peekPoster(String url) => _posterCache[_normalizePosterUrl(url) ?? ''];

  String? _normalizePosterUrl(String url) {
    final safe = sanitizeImageUrl(url);
    if (safe == null) return null;
    final uri = Uri.tryParse(safe);
    if (uri == null) return null;
    if (uri.host == activityOfficialHost) return uri.path + (uri.query.isEmpty ? '' : '?${uri.query}');
    return uri.toString();
  }

  /// 从列表直接预取海报，不等待详情请求；已有缓存和正在下载的图片共用同一途径。
  Future<void> preloadPosters(Iterable<SchoolActivity> activities) async {
    if (isOffline || useDemoData || _closed) return;
    final urls = activities
        .map((activity) => activity.posterUrl)
        .where((url) => url.isNotEmpty)
        .toSet()
        .take(maxPosterEntries)
        .iterator;
    Future<void> download() async {
      while (!_closed && urls.moveNext()) {
        await fetchPoster(urls.current);
      }
    }

    await Future.wait([download(), download(), download()]);
  }

  /// 校验官方地址后，先读账号隔离的本地海报，再按需下载。
  Future<Uint8List?> fetchPoster(String url) async {
    if (_closed) return null;
    final key = _normalizePosterUrl(url);
    if (key == null) return null;
    final hit = _posterCache[key];
    if (hit != null) return hit;
    final running = _posterInFlight[key];
    if (running != null) return running;
    final t = transport;
    if (t == null) return null;
    final future = () async {
      try {
        final uri = Uri.parse(sanitizeImageUrl(url)!);
        if (uri.scheme != 'https' || uri.host != activityOfficialHost || uri.hasPort && uri.port != 443) return null;
        // Poster loading is independent of the per-refresh API budget.
        final disk = store.inMemory ? null : PosterCache(baseDir: store.baseDir);
        final diskKey = 'xwzx:${store.accountKey}:$key';
        final cached = await disk?.read(diskKey, maxPosterBytes);
        if (_closed) return null;
        final bytes = cached ?? await t.getBytes(key, maxBytes: maxPosterBytes);
        if (bytes.isEmpty || bytes.length > maxPosterBytes || _closed) return null;
        if (cached == null) await disk?.write(diskKey, bytes);
        if (_closed) return null;
        if (_posterCache.length >= maxPosterEntries) {
          _posterCache.remove(_posterCache.keys.first);
        }
        _posterCache[key] = bytes;
        return bytes;
      } catch (_) {
        return null;
      } finally {
        _posterInFlight.remove(key);
      }
    }();
    _posterInFlight[key] = future;
    return future;
  }

  // ---------------- 刷新

  Future<void> _refreshTail = Future<void>.value();

  /// 完整手动刷新：列表分页（单轮上限）-> 仅对候选 aid 补详情 -> 我的活动 -> 积分。
  /// 串行执行；一轮内的请求受 maxRequestsPerRefresh 预算限制。离线/演示模式不发请求。
  Future<ActivityRefreshResult> refreshAll({
    int perPage = 12,
    int maxPages = 1,
    int maxDetailFetches = 6,
    bool includeMy = true,
    bool includeScores = true,
    Set<String>? candidateAids,
    int? budget,
    bool preloadListPosters = false,
  }) {
    final completer = Completer<ActivityRefreshResult>();
    final previous = _refreshTail;
    _refreshTail = previous.then((_) async {
      try {
        final result = await _doRefresh(
          perPage: perPage,
          maxPages: maxPages,
          maxDetailFetches: maxDetailFetches,
          includeMy: includeMy,
          includeScores: includeScores,
          candidateAids: candidateAids,
          budget: budget,
          preloadListPosters: preloadListPosters,
        );
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<ActivityRefreshResult> _doRefresh({
    required int perPage,
    required int maxPages,
    required int maxDetailFetches,
    required bool includeMy,
    required bool includeScores,
    Set<String>? candidateAids,
    int? budget,
    required bool preloadListPosters,
  }) async {
    final now = clock().toUtc();
    if (useDemoData || _offline) {
      // 离线/演示不访问网络。离线且已有缓存时保留缓存；演示模式返回内存演示数据。
      final cached = readCache();
      if (useDemoData) {
        final acts = ActivityDemoData.activities();
        final mine = ActivityDemoData.myActivities();
        final scores = ActivityScoreSummary(entries: ActivityDemoData.scores(), loaded: true);
        return ActivityRefreshResult(activities: acts, myActivities: mine, scores: scores, totalCount: acts.length, at: now);
      }
      return ActivityRefreshResult(
        activities: cached.activities,
        myActivities: cached.myActivities,
        scores: ActivityScoreSummary(entries: cached.scoreEntries, totalAwarded: cached.totalScore, loaded: !cached.isEmpty),
        totalCount: cached.activities.length,
        partial: true,
        warning: '离线模式，显示本地缓存',
        at: now,
      );
    }
    resetBudget(budget ?? maxRequestsPerRefresh);
    _registrationCache.clear();
    final warnings = <String>[];
    final items = <String, SchoolActivity>{};
    var totalCount = 0;
    var partial = false;

    // 1. 列表分页：page=1 参数与规范一致（type=new&perpage=12）。
    for (var page = 1; page <= maxPages; page++) {
      try {
        final p = await fetchActivityList(page: page, perPage: perPage);
        totalCount = p.count;
        for (final a in p.items) {
          items[a.aid] = a;
        }
        if (p.items.length < perPage || items.length >= p.count) break;
      } catch (e) {
        if (page == 1) {
          rethrow;
        }
        partial = true;
        warnings.add('分页加载未完成');
        break;
      }
    }

    if (preloadListPosters) unawaited(preloadPosters(items.values));

    // 2. 仅对候选项补详情：首轮候选项为全部新列表活动（上限 maxDetailFetches，按原顺序）。
    final detailTargets = <SchoolActivity>[];
    for (final a in items.values) {
      if (candidateAids != null && !candidateAids.contains(a.aid)) continue;
      detailTargets.add(a);
      if (detailTargets.length >= maxDetailFetches) break;
    }
    for (final a in detailTargets) {
      try {
        final detail = await fetchActivityDetail(a.aid, fallback: a);
        items[a.aid] = detail;
      } catch (_) {
        partial = true;
        warnings.add('部分活动详情未更新');
        if (_budgetUsed >= _budgetLimit) break;
      }
    }

    // 3. 我的活动与积分：独立失败不影响列表；超出预算则跳过。
    // 个人列表失败或预算不足时保留已有报名，不能将失败当成全部退报。
    var my = readCache().myActivities;
    if (includeMy && _budgetUsed < _budgetLimit) {
      try {
        my = await fetchMyActivities();
      } catch (_) {
        partial = true;
        warnings.add('我的活动未更新');
      }
    }
    var scores = const ActivityScoreSummary();
    if (includeScores && _budgetUsed < _budgetLimit) {
      try {
        scores = await fetchScores();
      } catch (_) {
        partial = true;
        warnings.add('活动积分未更新');
      }
    }

    // 4. 对最终列表中的候选项查询个人报名状态（POST Regist/Info，同样是只读查询）。
    //    仅在预算允许时进行；失败保持未知，不猜测。
    final finalActivities = items.values.toList(growable: false);
    final updated = <SchoolActivity>[];
    for (final a in finalActivities) {
      if (_budgetUsed < _budgetLimit && detailTargets.any((d) => d.aid == a.aid)) {
        try {
          final info = await fetchRegistrationInfo(a.aid, activity: a);
          updated.add(applyRegistration(a, info));
          continue;
        } catch (_) {
          partial = true;
        }
      }
      updated.add(a);
    }

    final result = ActivityRefreshResult(
      activities: updated,
      myActivities: my,
      scores: scores,
      totalCount: totalCount,
      partial: partial,
      warning: warnings.isEmpty ? null : warnings.toSet().join('  '),
      at: now,
    );
    return result;
  }

  SchoolActivity applyRegistration(SchoolActivity a, RegistrationInfo info) {
    var next = a.copyWith(
      registrationState: info.state,
      registrationMessage: info.msg,
      registered: info.state == RegistrationState.registered || info.registered,
    );
    if (info.hasReliableRemainder) {
      next = next.copyWith(registerCount: info.registerCount, remainder: info.remainder);
    } else if (info.state == RegistrationState.registered || info.state == RegistrationState.full) {
      next = next.copyWith(clearCounts: true);
    }
    if (info.eligibilityNote.isNotEmpty) {
      next = next.copyWith(eligibilityNote: info.eligibilityNote);
    }
    return next;
  }

  /// 刷新单个活动（从官方页面返回后调用）：只重新拉取该活动并查状态。
  Future<SchoolActivity?> refreshOne(String aid, {SchoolActivity? fallback}) async {
    if (useDemoData || _offline) return fallback;
    resetBudget(3);
    final detail = await fetchActivityDetail(aid, fallback: fallback);
    try {
      final info = await fetchRegistrationInfo(aid, activity: detail, fresh: true);
      return applyRegistration(detail, info);
    } catch (_) {
      return detail;
    }
  }

  Future<ActivityWriteResult> register(SchoolActivity activity) =>
      _writeRegistration(activity, cancel: false);

  Future<ActivityWriteResult> cancel(SchoolActivity activity) =>
      _writeRegistration(activity, cancel: true);

  Future<ActivityWriteResult> _writeRegistration(
    SchoolActivity activity, {required bool cancel}
  ) async {
    final label = cancel ? '退报' : '报名';
    if (!nativeWritesAvailable) {
      assert(() {
        // ignore: avoid_print
        print('[Activities] $label blocked: useDemoData=$useDemoData, hasTransport=${transport != null}');
        return true;
      }());
      return ActivityWriteResult(
        ActivityWriteOutcome.unsupported,
        '当前未登录或处于离线演示模式，暂不支持应用内$label，可前往官方页面办理',
      );
    }
    final aid = activity.aid;
    if (!isValidActivityAid(aid)) {
      return const ActivityWriteResult(ActivityWriteOutcome.failed, '活动编号不合法');
    }
    if (!_pendingWrites.add(aid)) {
      return const ActivityWriteResult(ActivityWriteOutcome.failed, '正在处理，请稍候');
    }

    try {
      final before = await fetchRegistrationInfo(aid, activity: activity, fresh: true);
      final expected = cancel ? RegistrationState.registered : RegistrationState.available;
      if (before.state != expected) {
        return ActivityWriteResult(
          ActivityWriteOutcome.failed,
          '当前状态无法$label',
          info: before,
        );
      }
      // 只处理明确可报名或可取消的普通流程。表单、审核、资格限制和官方候补在官网处理。
      final recordId = before.registrationId;
      final cleanedData = before.data is String
          ? (before.data as String).replaceAll(RegExp(r'<[^>]*>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()
          : '';
      final combinedText = '$cleanedData ${before.msg} ${before.eligibilityNote}';
      final hasSpecialFlow = !cancel &&
          (before.eligibilityNote.isNotEmpty ||
              RegExp(r'表单|填写|审核|资格|仅限|候补').hasMatch(combinedText));
      if (before.code != (cancel ? 3 : 2) ||
          (cancel && (recordId == null || recordId.isEmpty)) ||
          hasSpecialFlow) {
        return const ActivityWriteResult(ActivityWriteOutcome.unsupported, '请在官方页面完成此活动的报名操作');
      }

      ActivityHttpResp? response;
      try {
        response = await transport!.postForm(
          cancel ? '/Regist/cancel' : '/Regist/regist',
          cancel ? {'id': recordId!} : {'aid': aid},
        );
      } on TimeoutException {
        // 服务端可能已经执行，继续读取状态，绝不重发。
      } on IOException {
        // 连接中断时同样查询最终状态。
      }
      _registrationCache.remove('REG:INFO:$aid');
      if (response?.statusCode == 429 || response?.statusCode == 403 ||
          response?.statusCode == 401) {
        return ActivityWriteResult(ActivityWriteOutcome.failed, '$label请求被拒绝，请在官方页面确认');
      }
      final after = await fetchRegistrationInfo(aid, fresh: true);
      final result = response?.tryJson();
      // 超时或断连时只根据回查确认。收到明确业务失败时不能报成功。
      final accepted = response == null ||
          (response.isSuccess && result is Map && result['code']?.toString() == '0');
      final confirmed = accepted && (cancel
          ? (after.code == 1 || after.code == 2) &&
              (after.state == RegistrationState.available || after.state == RegistrationState.full)
          : after.code == 3 && after.state == RegistrationState.registered);
      return ActivityWriteResult(
        confirmed ? ActivityWriteOutcome.submitted : ActivityWriteOutcome.failed,
        confirmed ? '$label成功' : '暂未确认$label结果，请查看官方状态',
        info: after,
      );
    } catch (_) {
      return ActivityWriteResult(ActivityWriteOutcome.failed, '无法确认$label状态，请查看官方页面');
    } finally {
      _pendingWrites.remove(aid);
    }
  }

  // ---------------- 日程导出（.ics）

  /// 生成 .ics 文本（北京时间按 UTC Z 格式输出，稳定 UID）。
  String buildIcs(List<SchoolActivity> activities) {
    final now = clock().toUtc();
    final out = StringBuffer();
    out.writeln('BEGIN:VCALENDAR');
    out.writeln('VERSION:2.0');
    out.writeln('PRODID:-//GradeMonitor//Activities//ZH');
    out.writeln('CALSCALE:GREGORIAN');
    out.writeln('METHOD:PUBLISH');
    for (final a in activities) {
      final start = a.startTime;
      if (start == null) continue;
      final end = a.endTime ?? start.add(const Duration(hours: 2));
      out.writeln('BEGIN:VEVENT');
      out.writeln('UID:activity-${a.aid}@xwzx.ruc.edu.cn');
      out.writeln('DTSTAMP:${formatIcsUtc(now)}');
      out.writeln('DTSTART:${formatIcsUtc(start)}');
      out.writeln('DTEND:${formatIcsUtc(end)}');
      out.writeln('SUMMARY:${_icsEscape(a.name)}');
      final loc = joinActivityMeta([a.location, a.campus]);
      if (loc.isNotEmpty) out.writeln('LOCATION:${_icsEscape(loc)}');
      out.writeln('DESCRIPTION:${_icsEscape('来源：$activityOfficialOrigin${a.aid.isEmpty ? '' : '  活动编号：${a.aid}'}')}');
      out.writeln('END:VEVENT');
    }
    out.writeln('END:VCALENDAR');
    return out.toString();
  }

  String _icsEscape(String raw) {
    return raw.replaceAll('\\', '\\\\').replaceAll(';', '\\;').replaceAll(',', '\\,').replaceAll('\r\n', '\\n').replaceAll('\n', '\\n');
  }

  /// 导出 .ics 到应用数据目录下的 activities 子目录；失败返回 null。
  Future<String?> exportIcsFile(List<SchoolActivity> activities) async {
    try {
      final text = buildIcs(activities);
      final dir = Directory(store.baseDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file = File('${dir.path}/activity_${clock().millisecondsSinceEpoch}.ics');
      file.writeAsStringSync(text);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  // ---------------- 监控（纯逻辑委托；不访问网络）

  /// 用最近一次缓存的活动/积分跑一轮监控评估并持久化状态。
  /// 首轮只建基线。调用方通过返回值获取事件并转通知，不在此发系统通知。
  Future<List<ActivityMonitorEvent>> runMonitorOnce({
    ActivitySubscription? subscription,
    ActivityFilter? filter,
    List<SchoolActivity>? activities,
    List<ActivityScoreEntry>? scores,
    DateTime? now,
    ActivityMonitor? monitor,
  }) async {
    final sub = subscription ?? readSubscription();
    final cached = readCache();
    final current = activities ?? cached.activities;
    final currentScores = scores ?? cached.scoreEntries;
    final nowUtc = (now ?? clock()).toUtc();
    final m = monitor ?? ActivityMonitor(filter: filter ?? sub.filter);
    final previous = readMonitorState();
    final result = m.evaluateDetailed(
      previous: previous,
      current: current,
      now: nowUtc,
      clock: clock,
      scores: currentScores,
    );
    try {
      writeMonitorState(result.next);
    } catch (_) {}
    return result.events;
  }

  /// 由冲突检测回调计算；null 表示日程未知。
  bool? conflictFor(SchoolActivity activity) {
    final cb = conflictChecker;
    if (cb == null) return null;
    try {
      return cb(activity);
    } catch (_) {
      return null;
    }
  }

  /// 关闭底层 transport（如有）。
  void close() {
    _closed = true;
    transport?.close();
  }
}
