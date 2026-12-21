import 'dart:async';
import '../auth/login_manager.dart';

import '../auth/unified_auth_models.dart';
import '../auth/unified_auth_service.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/settings_storage.dart';
import 'account_lifecycle_service.dart';
import 'auth_reminder_service.dart';
import 'career_practice/career_practice_models.dart';
import 'career_practice/career_practice_service.dart';
import 'new_background_scheduler.dart';
import 'monitor_service.dart';

/// 统一认证 / 职业实践接口抛出的业务异常。
///
/// 由 local_backend 的 dispatch 统一转换成 HTTP 响应，
/// 避免业务逻辑直接依赖 LocalApiException。
class UnifiedApiException implements Exception {
  const UnifiedApiException(this.statusCode, this.detail);

  final int statusCode;
  final dynamic detail;

  @override
  String toString() => 'UnifiedApiException($statusCode, $detail)';
}

/// 统一认证相关的接口实现。
///
/// 只负责把 HTTP 层参数翻译成 [UnifiedAuthService] 调用，
/// 具体认证逻辑保留在 auth/ 下的服务里。
class UnifiedAuthApi {
  UnifiedAuthApi({
    required this.clearInMemoryCache,
    required this.reloadAccountCache,
  });

  final void Function() clearInMemoryCache;
  final void Function() reloadAccountCache;

  UnifiedAuthService get _auth => UnifiedAuthService.instance;

  static void _requireGate(String gateId, String feature) {
    if (!FeatureGatesStorage.gateEnabled(gateId)) {
      throw UnifiedApiException(403, '$feature当前不可用');
    }
  }

  Future<Map<String, dynamic>> status() async {
    final snapshot = await _auth.refresh();
    final record = _auth.loadRecord();
    return <String, dynamic>{
      'career_enabled': record.careerEnabled,
      'account': snapshot.account,
      'masked_account': snapshot.maskedAccount,
      'passwords_shared': record.passwordsShared,
      'credential_saved': snapshot.credentialSaved,
      'secure_storage_available': snapshot.secureStorageAvailable,
      'career_authorized': snapshot.careerAuthorized,
      'career_state': snapshot.careerState.name,
      'needs_reauth': snapshot.needsReauth,
      'last_active_auth_utc': record.lastActiveAuthUtc?.toIso8601String(),
      'next_reauth_utc': record.nextReauthUtc?.toIso8601String(),
      'my': _platformJson(snapshot.my),
      'v': _platformJson(snapshot.v),
    };
  }

  Map<String, dynamic> _platformJson(PlatformAuthSnapshot snapshot) {
    return <String, dynamic>{
      'platform': snapshot.platform.name,
      'state': snapshot.state.name,
      'label': snapshot.state.label,
      'session_saved': snapshot.sessionSaved,
      'error_message': snapshot.errorMessage,
      'last_active_auth_utc': snapshot.lastActiveAuthUtc?.toIso8601String(),
      'next_reauth_utc': snapshot.nextReauthUtc?.toIso8601String(),
    };
  }

  Future<Map<String, dynamic>> captcha(Map<String, dynamic> body) async {
    _requireGate('Flag-1085', '验证码');
    final platform = _parsePlatform(body['platform']);
    try {
      final result = await _auth.fetchCaptcha(platform);
      return result.toJson();
    } on UnifiedAuthError catch (error) {
      throw UnifiedApiException(400, <String, dynamic>{
        'kind': error.kind.name,
        'platform': platform.name,
        'message': error.userMessage,
      });
    }
  }

  Future<Map<String, dynamic>> login(Map<String, dynamic> body) async {
    _requireGate('Flag-1081', '数智登录');
    final account = (body['username'] ?? '').toString().trim();
    final password = (body['password'] ?? '').toString();
    final passwordsShared = body['passwords_shared'] != false;
    final vPassword = passwordsShared
        ? null
        : (body['v_password'] ?? '').toString();
    final result = await _auth.login(
      includeCareer: body['include_career'] == true,
      renewCasOnly: body['renew_cas_only'] == true,
      account: account,
      password: password,
      vPassword: vPassword,
      passwordsShared: passwordsShared,
      myCaptcha: (body['my_captcha'] ?? '').toString(),
      vCaptcha: (body['v_captcha'] ?? '').toString(),
      remember: body['remember_me'] != false,
    );
    if (result.teachingCommitted) {
      AccountLifecycleService.instance.onLoginSuccess(
        account,
        clearInMemoryCache: clearInMemoryCache,
        reloadAccountCache: reloadAccountCache,
      );
      unawaited(AuthReminderService.instance.onLoginSuccess());
      final settings = SettingsStorage.loadSettings();
      if (settings['work_mode'] != 'view' &&
          (settings['auto_monitor_enabled'] == true ||
              settings['rank_monitor_enabled'] == true)) {
        unawaited(MonitorService.instance.restart());
      }
      unawaited(NewMonitorScheduler.instance.reschedule());
    }
    return result.toJson();
  }

  Future<Map<String, dynamic>> reauth(Map<String, dynamic> body) =>
      login({...body, 'renew_cas_only': true, 'include_career': false});
  Future<Map<String, dynamic>> platform(Map<String, dynamic> body) async {
    if (body['platform'] != 'v') {
      throw const UnifiedApiException(409, '请完成数智登录');
    }
    return _auth.reauthenticateV(
      account: (body['username'] ?? '').toString().trim(),
      password: (body['password'] ?? '').toString(),
      captcha: (body['captcha'] ?? '').toString(),
    );
  }

  Future<Map<String, dynamic>> clearCredentials() async =>
      throw const UnifiedApiException(409, '请使用退出登录');

  Future<Map<String, dynamic>> reminderCheck() async {
    final result = await AuthReminderService.instance.check();
    return <String, dynamic>{'result': result.name};
  }

  AuthPlatform _parsePlatform(Object? raw) {
    return raw?.toString() == 'v' ? AuthPlatform.v : AuthPlatform.my;
  }

  CareerPracticeService _newCareerService() =>
      CareerPracticeService(sessionProvider: _auth.career);

  Future<Map<String, dynamic>> careerDetail(Map<String, dynamic> query) async {
    final id = (query['id'] ?? '').toString().trim();
    if (id.isEmpty) throw const UnifiedApiException(400, '缺少活动 ID');
    final service = _newCareerService();
    try {
      final detail = await service.fetchDetail(id);
      return <String, dynamic>{
        'detail': detail.raw,
        'enroll_state': detail.enrollStateKind.name,
        'has_form': detail.hasForm,
        'enroll_window_open': detail.enrollWindowOpen,
      };
    } on CareerPracticeFailure catch (failure) {
      throw _careerFailure(failure);
    } finally {
      service.close();
    }
  }

  Future<Map<String, dynamic>> careerEnrollRecord(
    Map<String, dynamic> query,
  ) async {
    final id = (query['id'] ?? '').toString().trim();
    if (id.isEmpty) throw const UnifiedApiException(400, '缺少活动 ID');
    final service = _newCareerService();
    try {
      final record = await service.fetchEnrollRecord(id);
      return <String, dynamic>{'enrolled': record != null};
    } on CareerPracticeFailure catch (failure) {
      throw _careerFailure(failure);
    } finally {
      service.close();
    }
  }

  Future<Map<String, dynamic>> careerProfile() async {
    final service = _newCareerService();
    try {
      final profile = await service.fetchProfile();
      // 只回传官方报名必需的字段，不持久化完整个人资料。
      return <String, dynamic>{
        'profile': <String, dynamic>{
          'userNumber': profile.userNumber,
          'userName': profile.userName,
          'userDepartment': profile.userDepartment,
          'userClass': profile.userClass,
          'userEducation': profile.userEducation,
          'userGender': profile.userGender,
        },
      };
    } on CareerPracticeFailure catch (failure) {
      throw _careerFailure(failure);
    } finally {
      service.close();
    }
  }

  Future<Map<String, dynamic>> careerEnroll(Map<String, dynamic> body) async {
    final id = (body['activity_id'] ?? '').toString().trim();
    if (id.isEmpty) throw const UnifiedApiException(400, '缺少活动 ID');
    final service = _newCareerService();
    try {
      // 1. 重新拉取详情，确保状态与表单是最新的。
      final detail = await service.fetchDetail(id);
      // 2. 已报名时不再重复提交，避免重复写操作。
      if (detail.enrollStateKind != CareerEnrollState.notEnrolled) {
        throw const UnifiedApiException(409, '该活动已报名，请勿重复提交');
      }
      final profile = await service.fetchProfile();
      final form = _buildCareerForm(detail, body['answers']);
      final outcome = await service.submitEnroll(
        detail: detail,
        profile: profile,
        form: form,
      );
      if (!outcome.submitted) {
        throw UnifiedApiException(400, <String, dynamic>{
          'kind': outcome.failure?.kind.name ?? 'business',
          'message': outcome.message,
        });
      }
      // 3. 提交后回读详情确认最终状态。
      CareerActivityDetail? latest;
      try {
        latest = await service.fetchDetail(id);
      } on CareerPracticeFailure {
        latest = null;
      }
      return <String, dynamic>{
        'success': true,
        'message': outcome.message,
        'enroll_state': latest?.enrollStateKind.name,
        'detail': latest?.raw,
      };
    } on CareerPracticeFailure catch (failure) {
      throw _careerFailure(failure);
    } finally {
      service.close();
    }
  }

  Future<Map<String, dynamic>> careerRemove(Map<String, dynamic> body) async {
    final id = (body['activity_id'] ?? '').toString().trim();
    if (id.isEmpty) throw const UnifiedApiException(400, '缺少活动 ID');
    final service = _newCareerService();
    try {
      // 1. 实时确认当前确实已报名。
      final detail = await service.fetchDetail(id);
      if (detail.enrollStateKind == CareerEnrollState.notEnrolled) {
        throw const UnifiedApiException(409, '当前没有可取消的报名记录');
      }
      final outcome = await service.removeEnroll(id);
      if (!outcome.submitted) {
        throw UnifiedApiException(400, <String, dynamic>{
          'kind': outcome.failure?.kind.name ?? 'business',
          'message': outcome.message,
        });
      }
      CareerActivityDetail? latest;
      try {
        latest = await service.fetchDetail(id);
      } on CareerPracticeFailure {
        latest = null;
      }
      return <String, dynamic>{
        'success': true,
        'message': outcome.message,
        'enroll_state': latest?.enrollStateKind.name,
        'detail': latest?.raw,
      };
    } on CareerPracticeFailure catch (failure) {
      throw _careerFailure(failure);
    } finally {
      service.close();
    }
  }

  Future<Map<String, dynamic>> careerStatus() async {
    if (!_auth.loadRecord().careerEnabled)
      return {'authorized': false, 'state': 'signedOut'};
    await _auth.career.load();
    var state = await _auth.career.checkStatus();
    if (LoginManager.automaticRenewal &&
        state == PlatformAuthState.authorizationInvalid) {
      // 授权失效时优先用仍然有效的微人大会话静默重建。
      final token = await _auth.career.trySilentAuthorize();
      if (token != null && token.isNotEmpty) {
        return <String, dynamic>{
          'state': PlatformAuthState.authenticated.name,
          'authorized': true,
          'recovered': true,
        };
      }
      // 微人大会话本身也过期了：用已保存密码 + 本地验证码识别重建会话，
      // 授权会在重建链路里一并完成，成功后再确认一次。
      if (await _auth.renewVSilently()) {
        state = await _auth.career.checkStatus();
      }
    }
    return <String, dynamic>{
      'state': state.name,
      'authorized': state == PlatformAuthState.authenticated,
      'recovered': false,
    };
  }

  /// 依据官方下发的 formJson 结构，把用户答案回填到原始字段上。
  List<CareerFormField> _buildCareerForm(
    CareerActivityDetail detail,
    Object? answers,
  ) {
    final submitted = <String, dynamic>{};
    if (answers is List) {
      for (final item in answers) {
        if (item is Map) {
          final question = item['question']?.toString() ?? '';
          if (question.isNotEmpty) submitted[question] = item['value'];
        }
      }
    } else if (answers is Map) {
      answers.forEach((key, value) => submitted[key.toString()] = value);
    }
    return <CareerFormField>[
      for (final field in detail.form)
        submitted.containsKey(field.question)
            ? field.copyWithValue(submitted[field.question])
            : field,
    ];
  }

  UnifiedApiException _careerFailure(CareerPracticeFailure failure) {
    return UnifiedApiException(400, <String, dynamic>{
      'kind': failure.kind.name,
      'message': failure.message,
      if (failure.statusCode != null) 'status': failure.statusCode,
      if (failure.timedOut) 'timed_out': true,
    });
  }
}
