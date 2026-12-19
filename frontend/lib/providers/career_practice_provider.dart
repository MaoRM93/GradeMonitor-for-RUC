import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../backend/service/activities/activity_time.dart';
import '../backend/service/activities/activity_store.dart';
import '../backend/service/career_lectures/career_lecture_models.dart';
import '../backend/service/schedule/schedule_coordinator.dart';
import '../backend/storage/cache_storage.dart';
import '../backend/service/career_practice/career_practice_models.dart';
import '../core/network/api_client.dart';
import 'career_lectures_provider.dart';

/// 职业实践接口客户端。默认就是全局 [ApiClient] 单例，测试可整体覆盖。
final careerPracticeApiProvider = Provider<ApiClient>((ref) => ApiClient());

/// 原生报名列表。复用职业讲座的列表服务与海报缓存，但控制器与“讲座列表”
/// 完全独立：搜索词、分页和失败状态互不影响，也不会改写讲座列表。
final careerPracticeListProvider =
    StateNotifierProvider<CareerLectureController, CareerLectureState>((ref) {
      return CareerLectureController(
        service: ref.watch(careerLectureServiceProvider),
      );
    });

/// 单个职业实践活动的报名详情；key 是官网活动 ID（字符串，不能转整数）。
final careerPracticeDetailProvider = StateNotifierProvider.autoDispose
    .family<CareerPracticeDetailController, CareerPracticeDetailState, String>(
      (ref, activityId) => CareerPracticeDetailController(
        api: ref.watch(careerPracticeApiProvider),
        activityId: activityId,
      ),
    );

/// 报名相关失败的分类，与后端 `detail.kind` 一一对应。
enum CareerPracticeIssueKind {
  auth,
  network,
  unavailable,
  unsupportedForm,
  business,
  unknown,
}

/// 一条可直接展示给用户的失败说明。文案不含表单内容、个人资料或令牌。
class CareerPracticeIssue {
  const CareerPracticeIssue({
    required this.kind,
    required this.message,
    this.timedOut = false,
    this.statusCode,
  });

  final CareerPracticeIssueKind kind;
  final String message;
  final bool timedOut;
  final int? statusCode;

  /// 授权失效：界面必须给出“重新授权”入口。
  bool get isAuth => kind == CareerPracticeIssueKind.auth;

  /// 只读请求可以重试；写请求超时后不再自动重发，只提示刷新状态。
  bool get retryable =>
      kind == CareerPracticeIssueKind.network ||
      kind == CareerPracticeIssueKind.unavailable ||
      kind == CareerPracticeIssueKind.unknown;
}

/// 把 [DioException] 拆成可展示的失败说明。
///
/// 后端 `detail` 有两种形态：`{'kind': …, 'message': …}` 与纯字符串
/// （例如 409 `该活动已报名，请勿重复提交`），两者都必须能读出来。
CareerPracticeIssue careerPracticeIssueOf(Object error, {String? action}) {
  if (error is! DioException) {
    return const CareerPracticeIssue(
      kind: CareerPracticeIssueKind.unknown,
      message: '请求失败，请稍后重试',
    );
  }
  final timeout = switch (error.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout => true,
    _ => false,
  };
  final label = action?.trim() ?? '';
  if (timeout) {
    return CareerPracticeIssue(
      kind: CareerPracticeIssueKind.network,
      timedOut: true,
      statusCode: error.response?.statusCode,
      message: label.isEmpty
          ? '职业发展平台响应超时，请稍后重试'
          : '$label请求超时，请稍后在活动详情确认报名状态',
    );
  }
  final data = error.response?.data;
  final detail = data is Map ? data['detail'] : null;
  final status = error.response?.statusCode;
  if (detail is String) {
    final text = detail.trim();
    if (text.isNotEmpty) {
      return CareerPracticeIssue(
        kind: _kindFromStatus(status),
        message: text,
        statusCode: status,
      );
    }
  }
  if (detail is Map) {
    final rawKind = (detail['kind'] ?? '').toString().trim().toLowerCase();
    final rawMessage = (detail['message'] ?? '').toString().trim();
    final kind = _kindFromName(rawKind) ?? _kindFromStatus(status);
    return CareerPracticeIssue(
      kind: kind,
      message: rawMessage.isNotEmpty
          ? rawMessage
          : _fallbackMessage(kind, status: status),
      timedOut: detail['timed_out'] == true,
      statusCode: status,
    );
  }
  if (error.type == DioExceptionType.connectionError) {
    return CareerPracticeIssue(
      kind: CareerPracticeIssueKind.network,
      message: '无法连接职业发展平台，请确认已连接校园网',
      statusCode: status,
    );
  }
  final kind = _kindFromStatus(status);
  return CareerPracticeIssue(
    kind: kind,
    message: _fallbackMessage(kind, status: status),
    statusCode: status,
  );
}

CareerPracticeIssueKind? _kindFromName(String raw) {
  switch (raw) {
    case 'auth':
      return CareerPracticeIssueKind.auth;
    case 'network':
      return CareerPracticeIssueKind.network;
    case 'unavailable':
      return CareerPracticeIssueKind.unavailable;
    case 'unsupportedform':
      return CareerPracticeIssueKind.unsupportedForm;
    case 'business':
      return CareerPracticeIssueKind.business;
  }
  return null;
}

CareerPracticeIssueKind _kindFromStatus(int? status) {
  if (status == 401 || status == 403) return CareerPracticeIssueKind.auth;
  if (status != null && status >= 500) {
    return CareerPracticeIssueKind.unavailable;
  }
  if (status == null) return CareerPracticeIssueKind.network;
  return CareerPracticeIssueKind.business;
}

String _fallbackMessage(CareerPracticeIssueKind kind, {int? status}) {
  switch (kind) {
    case CareerPracticeIssueKind.auth:
      return '职业发展平台授权已失效，请重新授权后再试';
    case CareerPracticeIssueKind.network:
      return '无法连接职业发展平台，请确认已连接校园网';
    case CareerPracticeIssueKind.unavailable:
      return '职业发展平台暂时不可用，请稍后重试';
    case CareerPracticeIssueKind.unsupportedForm:
      return '报名表单包含暂不支持的字段类型';
    case CareerPracticeIssueKind.business:
      return status == null ? '请求未被职业发展平台接受' : '请求未被接受（HTTP $status）';
    case CareerPracticeIssueKind.unknown:
      return '请求失败，请稍后重试';
  }
}

/// 一次详情请求的结果：官方原始详情 + 后端判定的报名状态。
class CareerPracticeDetailData {
  const CareerPracticeDetailData({
    required this.detail,
    required this.enrollState,
    required this.hasForm,
    required this.enrollWindowOpen,
  });

  final CareerActivityDetail detail;
  final CareerEnrollState enrollState;

  /// 后端确认的 `has_form`；缺失时回退到详情里的表单是否为空。
  final bool hasForm;
  final bool enrollWindowOpen;

  bool get canEnroll =>
      enrollState == CareerEnrollState.notEnrolled && enrollWindowOpen;

  /// 窗口未开放时区分“未开始”“已结束”，避免统一显示“未开放”。
  String get windowLabel {
    if (enrollWindowOpen) return '';
    final start = parseActivityTime(detail.enrollStartTime);
    final end = parseActivityTime(detail.enrollEndTime);
    final now = DateTime.now().toUtc();
    if (start != null && now.isBefore(start)) return '报名未开始';
    if (end != null && now.isAfter(end)) return '报名已结束';
    return '报名未开放';
  }

  /// 表单里是否存在当前版本无法渲染的字段；存在时必须禁用提交。
  bool get hasUnsupportedField =>
      detail.form.any((field) => !field.isExplain && !field.supported);
}

/// 详情页状态。写操作用独立的 loading 位，保证同一时刻只发一次请求。
class CareerPracticeDetailState {
  const CareerPracticeDetailState({
    this.data,
    this.loading = false,
    this.refreshing = false,
    this.submitting = false,
    this.removing = false,
    this.reauthorizing = false,
    this.issue,
    this.authExpired = false,
    this.message,
  });

  final CareerPracticeDetailData? data;
  final bool loading;
  final bool refreshing;
  final bool submitting;
  final bool removing;
  final bool reauthorizing;
  final CareerPracticeIssue? issue;

  /// 授权失效标记。只影响本页的报名入口，绝不触碰成绩/排名/课表状态。
  final bool authExpired;

  /// 一次性的成功提示文案。
  final String? message;

  bool get busy =>
      loading || refreshing || submitting || removing || reauthorizing;
  bool get hasData => data != null;

  CareerPracticeDetailState copyWith({
    CareerPracticeDetailData? data,
    bool? loading,
    bool? refreshing,
    bool? submitting,
    bool? removing,
    bool? reauthorizing,
    CareerPracticeIssue? issue,
    bool clearIssue = false,
    bool? authExpired,
    String? message,
    bool clearMessage = false,
  }) {
    return CareerPracticeDetailState(
      data: data ?? this.data,
      loading: loading ?? this.loading,
      refreshing: refreshing ?? this.refreshing,
      submitting: submitting ?? this.submitting,
      removing: removing ?? this.removing,
      reauthorizing: reauthorizing ?? this.reauthorizing,
      issue: clearIssue ? null : (issue ?? this.issue),
      authExpired: authExpired ?? this.authExpired,
      message: clearMessage ? null : (message ?? this.message),
    );
  }
}

/// 单个活动的详情与报名动作。任何失败都只落在本控制器状态里。
class CareerPracticeDetailController
    extends StateNotifier<CareerPracticeDetailState> {
  CareerPracticeDetailController({
    required this._api,
    required this.activityId,
  }) : super(const CareerPracticeDetailState());

  final ApiClient _api;
  final String activityId;

  final String? _account = CacheStorage.activeAccount;

  void _syncEnrollment(CareerPracticeDetailData? data, {bool cancelled = false}) {
    final account = _account;
    if (account == null || account != CacheStorage.activeAccount) return;
    final status = cancelled ? CareerEnrollState.notEnrolled : data?.enrollState;
    if (status == null || status == CareerEnrollState.unknown) return;
    final detail = data?.detail;
    final remove = status == CareerEnrollState.notEnrolled ||
        status == CareerEnrollState.rejected;
    if (!remove && detail == null) return;
    final lecture = remove ? null : CareerLecture(
      id: activityId,
      title: detail!.title,
      location: detail.location,
      startTime: parseActivityTime(detail.startTime),
      endTime: parseActivityTime(detail.endTime),
    );
    if (ActivityLocalStore(account: account).setEnrolledLecture(activityId, lecture)) {
      ScheduleCoordinator.instance.onEnrollmentChanged(account);
    }
  }

  /// 首次进入与“刷新状态”都走这里；已加载过数据时保留内容并显示刷新中。
  Future<void> load() async {
    if (state.loading ||
        state.refreshing ||
        state.submitting ||
        state.removing) {
      return;
    }
    final keep = state.data != null;
    state = state.copyWith(
      loading: !keep,
      refreshing: keep,
      clearIssue: true,
      clearMessage: true,
    );
    try {
      final data = await _fetch();
      _syncEnrollment(data);
      if (!mounted) return;
      state = CareerPracticeDetailState(data: data);
    } on FormatException {
      if (!mounted) return;
      state = state.copyWith(
        loading: false,
        refreshing: false,
        issue: const CareerPracticeIssue(
          kind: CareerPracticeIssueKind.unknown,
          message: '报名信息解析失败，请稍后重试',
        ),
      );
    } on DioException catch (error) {
      if (!mounted) return;
      final issue = careerPracticeIssueOf(error);
      state = state.copyWith(
        loading: false,
        refreshing: false,
        issue: issue,
        authExpired: issue.isAuth,
      );
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(
        loading: false,
        refreshing: false,
        issue: const CareerPracticeIssue(
          kind: CareerPracticeIssueKind.unknown,
          message: '报名信息读取失败，请稍后重试',
        ),
      );
    }
  }

  /// 提交报名。调用方必须先做过二次确认；这里只保证一次请求。
  Future<bool> submit(List<CareerFormField> fields) async {
    if (state.busy) return false;
    state = state.copyWith(
      submitting: true,
      clearIssue: true,
      clearMessage: true,
    );
    try {
      final response = await _api.careerPracticeEnroll(
        activityId: activityId,
        answers: <Map<String, dynamic>>[
          for (final field in fields)
            if (!field.isExplain)
              <String, dynamic>{
                'question': field.question,
                'value': field.value,
              },
        ],
      );
      final body = response.data;
      final message = _messageOf(body) ?? '报名成功';
      final latest = _dataFromBody(body) ?? await _fetchQuietly();
      _syncEnrollment(latest);
      if (!mounted) return true;
      state = CareerPracticeDetailState(
        data: latest ?? state.data,
        message: message,
      );
      return true;
    } on DioException catch (error) {
      if (!mounted) return false;
      final issue = careerPracticeIssueOf(error, action: '报名');
      state = state.copyWith(
        submitting: false,
        issue: issue,
        authExpired: issue.isAuth,
      );
      return false;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        submitting: false,
        issue: const CareerPracticeIssue(
          kind: CareerPracticeIssueKind.unknown,
          message: '报名请求未完成，请稍后在活动详情确认报名状态',
        ),
      );
      return false;
    }
  }

  /// 取消报名。成功后回读详情，让按钮与列表都回到未报名状态。
  Future<bool> removeEnroll() async {
    if (state.busy) return false;
    state = state.copyWith(
      removing: true,
      clearIssue: true,
      clearMessage: true,
    );
    try {
      final response = await _api.careerPracticeRemove(activityId);
      final body = response.data;
      final message = _messageOf(body) ?? '已取消报名';
      final latest = _dataFromBody(body) ?? await _fetchQuietly();
      _syncEnrollment(latest, cancelled: true);
      if (!mounted) return true;
      state = CareerPracticeDetailState(
        data: latest ?? state.data,
        message: message,
      );
      return true;
    } on DioException catch (error) {
      if (!mounted) return false;
      final issue = careerPracticeIssueOf(error, action: '取消报名');
      state = state.copyWith(
        removing: false,
        issue: issue,
        authExpired: issue.isAuth,
      );
      return false;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        removing: false,
        issue: const CareerPracticeIssue(
          kind: CareerPracticeIssueKind.unknown,
          message: '取消报名请求未完成，请稍后在活动详情确认报名状态',
        ),
      );
      return false;
    }
  }

  /// 授权失效后的静默重建：后端会用仍有效的微人大会话重新换取授权。
  Future<bool> reauthorize() async {
    if (state.reauthorizing) return false;
    state = state.copyWith(
      reauthorizing: true,
      clearIssue: true,
      clearMessage: true,
    );
    try {
      final response = await _api.getCareerPracticeStatus();
      final body = response.data;
      final map = body is Map ? body : const <String, dynamic>{};
      final authorized = map['authorized'] == true;
      final kind = (map['state'] ?? '').toString().trim();
      if (!mounted) return authorized;
      if (authorized && kind == 'authenticated') {
        state = state.copyWith(reauthorizing: false, authExpired: false);
        await load();
        if (!mounted) return true;
        state = state.copyWith(message: '授权已恢复');
        return true;
      }
      state = state.copyWith(
        reauthorizing: false,
        authExpired: true,
        issue: const CareerPracticeIssue(
          kind: CareerPracticeIssueKind.auth,
          message: '重新授权未成功，请到“设置 → 校园账号”重新验证微账号',
        ),
      );
      return false;
    } on DioException catch (error) {
      if (!mounted) return false;
      final issue = careerPracticeIssueOf(error);
      state = state.copyWith(
        reauthorizing: false,
        issue: issue,
        authExpired: issue.isAuth || state.authExpired,
      );
      return false;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        reauthorizing: false,
        issue: const CareerPracticeIssue(
          kind: CareerPracticeIssueKind.unknown,
          message: '重新授权未成功，请稍后重试',
        ),
      );
      return false;
    }
  }

  Future<CareerPracticeDetailData> _fetch() async {
    final response = await _api.getCareerPracticeDetail(activityId);
    final data = _dataFromBody(response.data);
    if (data == null) throw const FormatException('职业平台详情结构异常');
    return data;
  }

  /// 写操作成功后的回读：失败不影响已成功的报名结果，只保留旧数据。
  Future<CareerPracticeDetailData?> _fetchQuietly() async {
    try {
      return await _fetch();
    } catch (_) {
      return null;
    }
  }

  CareerPracticeDetailData? _dataFromBody(dynamic body) {
    if (body is! Map) return null;
    final raw = body['detail'];
    if (raw is! Map) return null;
    final CareerActivityDetail detail;
    try {
      detail = CareerActivityDetail.fromJson(Map<String, dynamic>.from(raw));
    } on FormatException {
      return null;
    }
    final stateName = (body['enroll_state'] ?? '').toString().trim();
    final hasFormRaw = body['has_form'];
    final windowRaw = body['enroll_window_open'];
    return CareerPracticeDetailData(
      detail: detail,
      enrollState: _enrollStateOf(stateName) ?? detail.enrollStateKind,
      hasForm: hasFormRaw is bool ? hasFormRaw : detail.hasForm,
      enrollWindowOpen: windowRaw is bool
          ? windowRaw
          : detail.enrollWindowOpen,
    );
  }

  String? _messageOf(dynamic body) {
    if (body is! Map) return null;
    final message = (body['message'] ?? '').toString().trim();
    return message.isEmpty ? null : message;
  }
}

/// 后端返回的是枚举名（`pendingAudit` 等），大小写不敏感地还原。
CareerEnrollState? _enrollStateOf(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'notenrolled':
      return CareerEnrollState.notEnrolled;
    case 'submitted':
      return CareerEnrollState.submitted;
    case 'pendingaudit':
      return CareerEnrollState.pendingAudit;
    case 'passed':
      return CareerEnrollState.passed;
    case 'rejected':
      return CareerEnrollState.rejected;
    case 'unknown':
      return CareerEnrollState.unknown;
  }
  return null;
}
