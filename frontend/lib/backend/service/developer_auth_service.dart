import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

import '../storage/credentials_storage.dart';

/// 一位合法开发者。
///
/// [userId] 是 GitHub 的数字 id，**唯一可靠的判定依据**；[login] 仅供展示。
class Manager {
  final String mngId;
  final String login;
  final int userId;

  const Manager({
    required this.mngId,
    required this.login,
    required this.userId,
  });
}

/// 开发者鉴权失败异常。[message] 可直接展示给用户。
class DeveloperAuthError implements Exception {
  final String message;
  final int statusCode;

  const DeveloperAuthError(this.message, {this.statusCode = 401});

  @override
  String toString() => 'DeveloperAuthError($statusCode): $message';
}

/// 开发者身份鉴权：用 GitHub 账号 + 令牌确认操作者为内置管理者。
///
/// 主判定基于 GitHub 数字 [Manager.userId]（永不可变），令牌持久化在系统凭据存储，
/// 并在本进程内提供 15 分钟复核缓存。
class DeveloperAuthService {
  DeveloperAuthService._();

  static final AppLogger _logger = AppLogger('developer_auth');

  /// 内置管理者注册表。
  static const List<Manager> managers = <Manager>[
    Manager(mngId: 'MaoRM93', login: 'MaoRM93', userId: 120912792),
  ];

  // 凭据存储条目名（仅小写字母、数字、连字符）
  static const String _secretToken = 'developer-token';
  static const String _secretLogin = 'developer-login';
  static const String _secretMngId = 'developer-mngid';
  static const String _secretUserId = 'developer-userid';

  static const String _githubUserUrl = 'https://api.github.com/user';
  static const Duration _githubTimeout = Duration(seconds: 15);

  /// 进程内复核缓存有效期（15 分钟）。
  static const Duration _authCacheDuration = Duration(minutes: 15);
  static final Stopwatch _monotonicClock = Stopwatch()..start();
  static int? _verifiedUserId;
  static Duration? _verifiedAt;

  /// 统一的拒绝文案（前端原样红字显示）
  static const String rejectMessage = '您登录的不是合法的开发者账户。';
  static const String networkMessage = '无法连接 GitHub 验证身份，请检查网络后重试。';

  // --------------------------------------------------------------- 会话状态

  static Manager? _lookup(String mngId) {
    final key = mngId.trim();
    if (key.isEmpty) return null;
    final lower = key.toLowerCase();
    for (final m in managers) {
      if (m.mngId.toLowerCase() == lower) return m;
    }
    return null;
  }

  static Manager? _lookupByUserId(int userId) {
    for (final m in managers) {
      if (m.userId == userId) return m;
    }
    return null;
  }

  /// 已保存的开发者 GitHub 登录名；未登录时返回空串。
  static String currentLogin() =>
      (CredentialsStorage.loadSecret(_secretLogin) ?? '').trim();

  /// 已保存的管理者编号；未登录时返回空串。
  static String currentManagerId() =>
      (CredentialsStorage.loadSecret(_secretMngId) ?? '').trim();

  /// 是否已保存令牌。
  static bool hasToken() =>
      (CredentialsStorage.loadSecret(_secretToken) ?? '').trim().isNotEmpty;

  /// 取出已保存的令牌（供控制台复用，避免重复粘贴 PAT）。
  static String developerToken() =>
      (CredentialsStorage.loadSecret(_secretToken) ?? '').trim();

  /// 本机是否存有一个通过校验的开发者身份。
  ///
  /// 敏感操作前会周期性向 GitHub 复核令牌归属（15 分钟内复用进程缓存）。
  static Future<bool> isAuthenticated() async {
    final token = developerToken();
    if (token.isEmpty) return false;

    final raw = (CredentialsStorage.loadSecret(_secretUserId) ?? '').trim();
    if (raw.isEmpty) return false;
    final userId = int.tryParse(raw);
    if (userId == null) return false;

    final manager = _lookupByUserId(userId);
    if (manager == null) return false;

    final verifiedAt = _verifiedAt;
    if (_verifiedUserId == manager.userId &&
        verifiedAt != null &&
        _monotonicClock.elapsed - verifiedAt < _authCacheDuration) {
      return true;
    }

    try {
      final (actualId, actualLogin) = await _fetchGithubIdentity(token);
      if (actualId != manager.userId ||
          actualLogin.toLowerCase() != manager.login.toLowerCase()) {
        return false;
      }
      _verifiedUserId = manager.userId;
      _verifiedAt = _monotonicClock.elapsed;
      return true;
    } on DeveloperAuthError {
      return false;
    }
  }

  // --------------------------------------------------------------- 校验与登录

  /// 用令牌换取 GitHub 数字 id 与登录名。异常统一转成 [DeveloperAuthError]。
  static Future<(int, String)> _fetchGithubIdentity(String token) async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: _githubTimeout,
        receiveTimeout: _githubTimeout,
        sendTimeout: _githubTimeout,
        validateStatus: (_) => true,
      ),
    );

    Response<dynamic> response;
    try {
      response = await dio.get<dynamic>(
        _githubUserUrl,
        options: Options(
          headers: <String, String>{
            'Accept': 'application/vnd.github+json',
            'Authorization': 'Bearer $token',
            'User-Agent': 'GradeMonitor',
            'X-GitHub-Api-Version': '2022-11-28',
          },
          responseType: ResponseType.plain,
        ),
      );
    } on DioException catch (e) {
      _logger.warning('GitHub 身份校验请求失败: $e');
      throw const DeveloperAuthError(networkMessage, statusCode: 502);
    } catch (e) {
      _logger.warning('GitHub 身份校验请求失败: $e');
      throw const DeveloperAuthError(networkMessage, statusCode: 502);
    } finally {
      dio.close();
    }

    final statusCode = response.statusCode ?? 0;
    final rawText = (response.data ?? '').toString();
    final snippet = rawText.length > 200 ? rawText.substring(0, 200) : rawText;

    if (statusCode == 401) {
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }
    if (statusCode == 403) {
      _logger.warning('GitHub 返回 403：$snippet');
      throw const DeveloperAuthError(networkMessage, statusCode: 502);
    }
    if (statusCode < 200 || statusCode >= 400) {
      _logger.warning('GitHub 身份校验异常 $statusCode：$snippet');
      throw const DeveloperAuthError(networkMessage, statusCode: 502);
    }

    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(rawText);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('response is not JSON object');
      }
      payload = decoded;
    } catch (_) {
      throw const DeveloperAuthError(networkMessage, statusCode: 502);
    }

    // 组织 / Bot 令牌一律拒绝：注册表里只有个人账号
    if ((payload['type'] ?? '').toString() != 'User') {
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    final rawId = payload['id'];
    final int? userId;
    if (rawId is int) {
      userId = rawId;
    } else if (rawId is num) {
      userId = rawId.toInt();
    } else if (rawId != null) {
      userId = int.tryParse(rawId.toString());
    } else {
      userId = null;
    }
    if (userId == null) {
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    final login = (payload['login'] ?? '').toString().trim();
    if (login.isEmpty) {
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    return (userId, login);
  }

  /// 校验身份输入；通过则持久化身份并返回会话信息。
  ///
  /// [mngId] 为空时用 [account] 反查管理者注册表。
  /// 失败抛出 [DeveloperAuthError]。
  static Future<Map<String, dynamic>> verifyAndStore(
    String mngId,
    String account,
    String token,
  ) async {
    final cleanMngId = mngId.trim();
    final cleanAccount = account.trim();
    var cleanToken = token.trim();
    if (cleanToken.toLowerCase().startsWith('bearer ')) {
      cleanToken = cleanToken.substring(7).trim();
    } else if (cleanToken.toLowerCase().startsWith('token ')) {
      cleanToken = cleanToken.substring(6).trim();
    }
    cleanToken = cleanToken.replaceAll(RegExp(r'\s+'), '');

    if (cleanAccount.isEmpty || cleanToken.isEmpty) {
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    final manager = cleanMngId.isNotEmpty
        ? _lookup(cleanMngId)
        : _lookup(cleanAccount);
    if (manager == null) {
      _logger.info('开发者登录被拒：LoginMngID 未命中注册表');
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    if (cleanAccount.toLowerCase() != manager.login.toLowerCase()) {
      _logger.info('开发者登录被拒：Account 与 LoginMngID 指向不同账号');
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    final (userId, actualLogin) = await _fetchGithubIdentity(cleanToken);
    if (userId != manager.userId) {
      _logger.info(
        '开发者登录被拒：令牌属于 id=$userId（$actualLogin），期望 id=${manager.userId}',
      );
      throw const DeveloperAuthError(rejectMessage, statusCode: 401);
    }

    if (!CredentialsStorage.saveSecret(_secretToken, cleanToken)) {
      if (!CredentialsStorage.secureStorageSupported) {
        throw const DeveloperAuthError(
          '当前平台暂不支持安全凭据存储，无法保存开发者登录状态。',
          statusCode: 500,
        );
      }
      throw const DeveloperAuthError('无法安全保存登录信息，请检查系统钥匙串权限。', statusCode: 500);
    }

    final savedMetadata =
        CredentialsStorage.saveSecret(_secretLogin, actualLogin) &&
        CredentialsStorage.saveSecret(_secretMngId, manager.mngId) &&
        CredentialsStorage.saveSecret(_secretUserId, manager.userId.toString());
    if (!savedMetadata) {
      logout();
      throw const DeveloperAuthError('无法安全保存登录信息，请检查系统钥匙串权限。', statusCode: 500);
    }

    _verifiedUserId = manager.userId;
    _verifiedAt = _monotonicClock.elapsed;

    _logger.info('开发者身份校验通过：$actualLogin (id=${manager.userId})');
    return <String, dynamic>{
      'success': true,
      'login': actualLogin,
      'manager_id': manager.mngId,
      'message': '开发者身份已验证',
    };
  }

  /// 清除已保存的开发者身份（令牌 + 登录名 + 编号 + id）。
  static void logout() {
    CredentialsStorage.clearSecret(_secretToken);
    CredentialsStorage.clearSecret(_secretLogin);
    CredentialsStorage.clearSecret(_secretMngId);
    CredentialsStorage.clearSecret(_secretUserId);
    _verifiedUserId = null;
    _verifiedAt = null;
    _logger.info('已清除开发者登录信息');
  }

  /// 给前端的状态快照（不含令牌本身）。
  static Future<Map<String, dynamic>> sessionPayload() async {
    final authenticated = await isAuthenticated();
    return <String, dynamic>{
      'unlocked': authenticated,
      'login': authenticated ? currentLogin() : '',
      'manager_id': authenticated ? currentManagerId() : '',
      'token_saved': authenticated ? hasToken() : false,
    };
  }
}
