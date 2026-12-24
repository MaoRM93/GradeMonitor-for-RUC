/// 职业规划平台（`career.ruc.edu.cn`）授权会话管理。
///
/// 与数智人大认证完全解耦：这里只关心微人大身份会话与职业平台 OAuth 令牌，
/// 任何失败都不会影响成绩、排名、课表等依赖 CAS 的功能。
library;

import '../storage/settings_storage.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/auth/v_login.dart';
import 'package:grademonitor/backend/service/career_practice/career_practice_models.dart';
import 'package:grademonitor/backend/service/career_practice/career_practice_service.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

final AppLogger _logger = AppLogger('backend.auth.career_oauth');

/// 职业平台授权会话的持久化结果。
class CareerCredential {
  const CareerCredential({
    required this.account,
    required this.token,
    this.savedAtUtc,
  });

  final String account;
  final String token;
  final DateTime? savedAtUtc;

  bool get isUsable => token.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'account': account,
    'token': token,
    'saved_at_utc': savedAtUtc?.toUtc().toIso8601String(),
  };

  static CareerCredential? fromJsonString(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final token = decoded['token']?.toString() ?? '';
      if (token.isEmpty) return null;
      final saved = decoded['saved_at_utc']?.toString();
      return CareerCredential(
        account: decoded['account']?.toString() ?? '',
        token: token,
        savedAtUtc: savedAtRaw(saved),
      );
    } catch (_) {
      return null;
    }
  }

  static DateTime? savedAtRaw(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toUtc();
  }
}

/// 微人大会话 Cookie 的安全存储载体（只保存 Cookie，不含密码）。
class VSessionCredential {
  const VSessionCredential({
    required this.account,
    required this.cookies,
    this.savedAtUtc,
  });

  final String account;
  final Map<String, String> cookies;
  final DateTime? savedAtUtc;

  bool get isUsable => cookies.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'account': account,
    'cookies': cookies,
    'saved_at_utc': savedAtUtc?.toUtc().toIso8601String(),
  };

  static VSessionCredential? fromJsonString(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final rawCookies = decoded['cookies'];
      if (rawCookies is! Map) return null;
      final cookies = <String, String>{};
      rawCookies.forEach((key, value) {
        final name = key.toString();
        final val = value?.toString() ?? '';
        if (name.isNotEmpty && val.isNotEmpty) cookies[name] = val;
      });
      if (cookies.isEmpty) return null;
      return VSessionCredential(
        account: decoded['account']?.toString() ?? '',
        cookies: cookies,
        savedAtUtc: CareerCredential.savedAtRaw(
          decoded['saved_at_utc']?.toString(),
        ),
      );
    } catch (_) {
      return null;
    }
  }
}

/// 职业平台授权服务：同时充当 [CareerSessionProvider]。
class CareerOAuthService implements CareerSessionProvider {
  CareerOAuthService({
    CredentialBackend? backend,
    this._timeout = const Duration(seconds: 12),
  }) : _backend = backend ?? const SecureCredentialBackend();

  static const String tokenSecretName = 'career-oauth-credentials';
  static const String sessionSecretName = 'career-oauth-session';

  final CredentialBackend _backend;
  final Duration _timeout;

  CareerCredential? _token;
  VSessionCredential? _vSession;
  bool _loaded = false;
  Future<void>? _loading;
  int _revision = 0;

  /// 最近一次已知的授权状态，供界面展示。
  PlatformAuthState state = PlatformAuthState.signedOut;

  /// 从安全存储加载（幂等）。
  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    await (_loading ??= _readSavedSession().whenComplete(() => _loading = null));
  }

  Future<void> _readSavedSession() async {
    final revision = _revision;
    final token = CareerCredential.fromJsonString(
      await _backend.readSecret(tokenSecretName),
    );
    final identity = VSessionCredential.fromJsonString(
      await _backend.readSecret(sessionSecretName),
    );
    if (_revision != revision) return;
    _loaded = true;
    _token = token;
    _vSession = identity;
    state = _token?.isUsable == true
        ? PlatformAuthState.authenticated
        : PlatformAuthState.signedOut;
  }

  String? get vAccount => _vSession?.account;
  bool get matchesAccount {
    final settings = SettingsStorage.publicSettings();
    final record = UnifiedAuthRecord.fromJsonString(settings['unified_auth']);
    return record.account.isNotEmpty &&
        record.account == settings['username'] &&
        record.account == account &&
        account == vAccount &&
        record.careerEnabled &&
        record.mySessionSaved &&
        record.vSessionSaved &&
        !AuthPolicy.isReauthDue(record.lastActiveAuthUtc);
  }

  bool get hasToken => _token?.isUsable == true;

  String? get account => _token?.account;

  Future<void> saveAuthorization({
    required String account,
    required String token,
    Map<String, String>? cookies,
  }) async {
    final now = DateTime.now().toUtc();
    _revision++;
    _token = CareerCredential(account: account, token: token, savedAtUtc: now);
    state = PlatformAuthState.authenticated;
    _loaded = true;
    final ok = await _backend.writeSecret(
      tokenSecretName,
      jsonEncode(_token!.toJson()),
    );
    if (!ok) {
      _logger.warning('职业平台授权令牌未能写入安全存储，本次仅在内存有效');
    }
    if (cookies != null && cookies.isNotEmpty) {
      await saveVSession(account: account, cookies: cookies);
    }
  }

  Future<void> saveVSession({
    required String account,
    required Map<String, String> cookies,
  }) async {
    if (cookies.isEmpty) return;
    _revision++;
    _vSession = VSessionCredential(
      account: account,
      cookies: Map<String, String>.from(cookies),
      savedAtUtc: DateTime.now().toUtc(),
    );
    _loaded = true;
    if (!await _backend.writeSecret(
      sessionSecretName,
      jsonEncode(_vSession!.toJson()),
    ))
      throw StateError('微会话保存失败');
  }

  Map<String, String>? get vCookies => _vSession?.cookies;

  /// 清除职业平台授权（不动微人大会话）。
  Future<void> clearAuthorization() async {
    _revision++;
    _token = null;
    state = PlatformAuthState.signedOut;
    await _backend.deleteSecret(tokenSecretName);
  }

  /// 退出登录 / 切换账号时彻底清理；返回底层安全存储是否全部清理成功。
  Future<bool> clearAll() async {
    _revision++;
    _token = null;
    _vSession = null;
    _loaded = true;
    state = PlatformAuthState.signedOut;
    if (_backend is SecureCredentialBackend) {
      final tokenOk = await CredentialsStorage.clearSecretAsync(
        tokenSecretName,
        reason: CredentialClearReason.userLogout,
        source: 'CareerOAuthService.clearAll',
      );
      final sessionOk = await CredentialsStorage.clearSecretAsync(
        sessionSecretName,
        reason: CredentialClearReason.userLogout,
        source: 'CareerOAuthService.clearAll',
      );
      return tokenOk && sessionOk;
    }
    await _backend.deleteSecret(tokenSecretName);
    await _backend.deleteSecret(sessionSecretName);
    return true;
  }

  @override
  void invalidate() {
    _revision++;
    _token = null;
    state = PlatformAuthState.authorizationInvalid;
    // 失效令牌立即从安全存储移除，避免后续写操作误用。
    unawaited(_backend.deleteSecret(tokenSecretName));
  }

  void Function(String account)? onVExpired;

  Future<String> currentToken() async {
    await load();
    final identity = _vSession;
    final credential = _token;
    if (identity == null || identity.cookies.isEmpty ||
        credential == null || !hasToken || !matchesAccount) {
      throw const CareerPracticeFailure(CareerPracticeFailureKind.auth);
    }
    final session = VLogin.newSession();
    try {
      identity.cookies.forEach((name, value) {
        session.setCookie(name, value, domain: VLogin.vHost, path: '/', secure: true);
      });
      final result = await VLogin.probeForCareer(session);
      if (result == PlatformAuthState.sessionExpired) {
        if (identical(identity, _vSession) && identical(credential, _token)) {
          onVExpired?.call(identity.account);
        }
        throw const CareerPracticeFailure(CareerPracticeFailureKind.auth);
      }
      if (result != PlatformAuthState.authenticated) {
        throw const CareerPracticeFailure(CareerPracticeFailureKind.network);
      }
      if (!identical(identity, _vSession) || !identical(credential, _token) ||
          !hasToken || !matchesAccount) {
        throw const CareerPracticeFailure(CareerPracticeFailureKind.auth);
      }
      return credential.token;
    } finally {
      session.close();
    }
  }

  @override
  Future<HttpSession> requireSession() async {
    final token = await currentToken();
    return authorizedSession(token);
  }

  /// 构造携带 Bearer 令牌的官方会话。
  static HttpSession authorizedSession(String token) {
    return HttpSession(
      defaultHeaders: <String, String>{
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
        'Referer': 'https://career.ruc.edu.cn/stu/',
      },
      trustEnv: false,
    );
  }

  /// 检查职业平台授权状态（区分授权失效、网络不可用与服务异常）。
  Future<PlatformAuthState> checkStatus() async {
    final String token;
    try {
      token = await currentToken();
    } on CareerPracticeFailure catch (failure) {
      state = failure.kind == CareerPracticeFailureKind.network
          ? PlatformAuthState.networkUnavailable
          : PlatformAuthState.authorizationInvalid;
      return state;
    }
    final session = authorizedSession(token);
    try {
      final response = await session.get(
        '${VLogin.careerOrigin}${VLogin.loggedPath}',
        timeout: _timeout,
        headers: const <String, String>{'Accept': 'application/json'},
      );
      if (response.statusCode == 401 || response.statusCode == 403) {
        invalidate();
        return PlatformAuthState.authorizationInvalid;
      }
      if (response.statusCode >= 500) {
        state = PlatformAuthState.serverUnavailable;
        return state;
      }
      if (response.statusCode != 200) {
        state = PlatformAuthState.serverUnavailable;
        return state;
      }
      final body = response.json;
      if (body is Map) {
        final code = body['code'];
        if (code == 401 || code == 403) {
          invalidate();
          return PlatformAuthState.authorizationInvalid;
        }
        final data = body['data'];
        if (data is Map) {
          final logged = data['logged'];
          if (logged == false || logged == 0) {
            invalidate();
            return PlatformAuthState.authorizationInvalid;
          }
        }
      }
      state = PlatformAuthState.authenticated;
      return state;
    } on TimeoutException {
      state = PlatformAuthState.networkUnavailable;
      return state;
    } on IOException {
      state = PlatformAuthState.networkUnavailable;
      return state;
    } catch (_) {
      state = PlatformAuthState.serverUnavailable;
      return state;
    } finally {
      session.close();
    }
  }

  /// 用仍然有效的微人大会话静默重建职业平台授权（无需用户输入验证码）。
  Future<String?> trySilentAuthorize() async {
    await load();
    final cookies = _vSession?.cookies;
    if (cookies == null || cookies.isEmpty) return null;
    final session = VLogin.newSession();
    try {
      for (final entry in cookies.entries) {
        session.setCookie(
          entry.key,
          entry.value,
          domain: VLogin.vHost,
          path: '/',
          secure: true,
        );
      }
      final entry = await session.get(
        '${VLogin.careerOrigin}${VLogin.careerEntryPath}',
        allowRedirects: false,
        timeout: _timeout,
      );
      var current = _location(entry);
      for (var hop = 0; hop < 10; hop++) {
        if (current == null) return null;
        if (current.origin == VLogin.careerOrigin &&
            current.path == VLogin.careerCallbackPath) {
          final landing = await session.get(
            current.toString(),
            allowRedirects: false,
            timeout: _timeout,
          );
          final next = _location(landing);
          if (next == null || next.origin != VLogin.careerOrigin) return null;
          final token = VLogin.extractTokenFromFragment(next.fragment);
          if (token == null || token.isEmpty) return null;
          await saveAuthorization(
            account: _vSession?.account.isNotEmpty == true
                ? _vSession!.account
                : (_token?.account ?? ''),
            token: token,
          );
          return token;
        }
        if (current.origin != VLogin.vOrigin &&
            current.origin != VLogin.careerOrigin) {
          return null;
        }
        final response = await session.get(
          current.toString(),
          allowRedirects: false,
          timeout: _timeout,
        );
        // 回到登录页说明微人大会话已失效，需要用户重新登录。
        if (response.statusCode == 200 &&
            response.text.contains('csrf') &&
            current.path.contains('login')) {
          return null;
        }
        current = _location(response);
      }
      return null;
    } on TimeoutException {
      state = PlatformAuthState.networkUnavailable;
      return null;
    } on IOException {
      state = PlatformAuthState.networkUnavailable;
      return null;
    } catch (_) {
      return null;
    } finally {
      session.close();
    }
  }

  Uri? _location(HttpSessionResponse response) {
    final raw = response.header('location');
    if (raw == null || raw.isEmpty) return null;
    return Uri.parse(response.url).resolve(raw);
  }
}

/// 凭据后端抽象：便于测试注入模拟安全存储。
abstract class CredentialBackend {
  Future<String?> readSecret(String name);
  Future<bool> writeSecret(String name, String value);
  Future<void> deleteSecret(String name);
  Future<String?> readPassword();
  Future<bool> writePassword(String value);
  Future<void> deletePassword();
  bool get secureStorageAvailable;
}

/// 生产实现：走系统安全存储（Keychain / DPAPI / Keystore）。
class SecureCredentialBackend implements CredentialBackend {
  const SecureCredentialBackend();

  @override
  Future<String?> readSecret(String name) async =>
      CredentialsStorage.loadSecret(name, useCache: false);

  @override
  Future<bool> writeSecret(String name, String value) async =>
      CredentialsStorage.saveSecret(name, value);

  @override
  Future<void> deleteSecret(String name) async =>
      CredentialsStorage.clearSecret(name);

  @override
  Future<String?> readPassword() async =>
      CredentialsStorage.loadPassword(useCache: false);

  @override
  Future<bool> writePassword(String value) async =>
      CredentialsStorage.savePassword(value);

  @override
  Future<void> deletePassword() async =>
      CredentialsStorage.clearPasswordAsync();

  @override
  bool get secureStorageAvailable => CredentialsStorage.secureStorageSupported;
}
