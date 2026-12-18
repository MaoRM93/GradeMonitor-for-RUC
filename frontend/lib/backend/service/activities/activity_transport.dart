import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../auth/cas_login.dart';
import '../../auth/login_manager.dart';
import '../../auth/session_store.dart';
import '../../utils/http_session.dart';

/// 学务中心官方来源常量。只允许 HTTPS 官方域名。
const String activityOfficialOrigin = 'https://xwzx.ruc.edu.cn';
const String activityOfficialBasePath = '/campus';
const String activityOfficialPageBase = '$activityOfficialOrigin$activityOfficialBasePath';
const String activityOfficialHost = 'xwzx.ruc.edu.cn';

final RegExp activityAidPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// 校验 aid，防止注入路径片段。
bool isValidActivityAid(String aid) => activityAidPattern.hasMatch(aid);

/// 官方详情页地址：/campus#/activity/partakedetail/{aid}/show。
String activityOfficialUrl(String aid) {
  return '$activityOfficialPageBase#/activity/partakedetail/${Uri.encodeComponent(aid)}/show';
}

/// 标准化接口路径：必须以 `/` 开头的相对路径，禁止目录穿越和绝对 URL。
String normalizeActivityApiPath(String path) {
  final p = path.trim();
  if (p.isEmpty || !p.startsWith('/') || p.startsWith('//')) {
    throw ArgumentError('活动接口路径必须是站内相对路径');
  }
  if (p.contains('://') || p.contains('..') || p.contains('#') || p.contains('?') || RegExp(r'[\s\\]').hasMatch(p)) {
    throw ArgumentError('活动接口路径不合法');
  }
  return p;
}

/// 构造官方 API Uri，只指向 https://xwzx.ruc.edu.cn/campus/*。
Uri buildActivityApiUri(String path, {Map<String, String>? query}) {
  final normalized = normalizeActivityApiPath(path);
  final uri = Uri.parse(activityOfficialOrigin).replace(
    path: '$activityOfficialBasePath$normalized',
    queryParameters: (query == null || query.isEmpty) ? null : query,
  );
  if (uri.scheme != 'https' || uri.host != activityOfficialHost) {
    throw ArgumentError('仅允许官方 HTTPS 来源');
  }
  return uri;
}

/// 构造官方海报图片 Uri，保留 `/campus` 或站内根路径，避免重复拼 `/campus/campus`。
Uri buildActivityPosterUri(String path) {
  final relative = Uri.parse(path);
  normalizeActivityApiPath(relative.path);
  if (relative.hasAuthority || relative.hasScheme || relative.hasFragment) {
    throw ArgumentError('海报地址必须是站内相对路径');
  }
  final uri = Uri.parse(activityOfficialOrigin).resolveUri(relative);
  if (uri.scheme != 'https' || uri.host != activityOfficialHost) {
    throw ArgumentError('仅允许官方 HTTPS 来源');
  }
  return uri;
}

/// 进程内学务中心会话缓存（按账号隔离，仅内存，退出/切换账号时清空）。
class XwzxSessionCache {
  XwzxSessionCache._();

  static String _account = '';
  static List<StoredCookie> _cookies = const <StoredCookie>[];

  static List<StoredCookie> loadFor(String account) {
    if (account.isEmpty || _account != account) return const <StoredCookie>[];
    return _cookies.where((c) => !c.isExpired && c.value.isNotEmpty).toList();
  }

  static void saveFor(String account, List<StoredCookie> cookies) {
    if (account.isEmpty) return;
    final filtered = cookies
        .where(
          (c) =>
              !c.isExpired &&
              c.value.isNotEmpty &&
              (c.domain.replaceFirst(RegExp(r'^\.'), '') == activityOfficialHost),
        )
        .toList();
    if (filtered.isEmpty) return;
    _account = account;
    _cookies = filtered;
  }

  static void invalidate(String account) {
    if (_account == account) clear();
  }

  static void clear() {
    _account = '';
    _cookies = const <StoredCookie>[];
  }
}
/// 轻量 HTTP 响应。headers 键统一小写存储。
class ActivityHttpResp {
  final int statusCode;
  final String body;
  final Map<String, String> headers;

  ActivityHttpResp({
    required this.statusCode,
    this.body = '',
    Map<String, String> headers = const <String, String>{},
  }) : headers = {
         for (final entry in headers.entries)
           entry.key.toLowerCase(): entry.value,
       };

  bool get isSuccess => statusCode >= 200 && statusCode < 300;

  String? header(String name) => headers[name.toLowerCase()];

  /// Retry-After 支持秒数与 HTTP 日期。无法解析返回 null。
  /// 传入 [now] 可配合虚拟时钟测试 HTTP 日期形式。
  Duration? retryAfterAt(DateTime now) {
    final raw = header('retry-after')?.trim();
    if (raw == null || raw.isEmpty) return null;
    final seconds = int.tryParse(raw);
    if (seconds != null) {
      return Duration(seconds: seconds < 0 ? 0 : seconds);
    }
    try {
      final when = HttpDate.parse(raw);
      final delta = when.difference(now);
      return delta.isNegative ? Duration.zero : delta;
    } catch (_) {
      return null;
    }
  }

  Duration? get retryAfter => retryAfterAt(DateTime.now());

  dynamic tryJson() {
    if (body.trim().isEmpty) return null;
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }
}

/// 可注入传输层。生产实现是 [ActivityHttpTransport]；测试注入假实现，禁止真实网络。
abstract class ActivityTransport {
  Future<ActivityHttpResp> get(String path, {Map<String, String>? query});
  Future<ActivityHttpResp> postForm(String path, Map<String, String> body);
  /// 二进制 GET（用于官方海报图片，带内存缓存由 service 负责）。
  /// 默认不支持；[ActivityHttpTransport] 已实现。
  Future<Uint8List> getBytes(String path, {int maxBytes = 20 * 1024 * 1024}) {
    throw UnsupportedError('二进制传输未实现');
  }
  void close() {}
}

/// 真实传输：dart:io HttpClient，只指向 https://xwzx.ruc.edu.cn/campus。
/// 不跟随重定向（避免把会话带到非官方地址）；不自动登录、不固化令牌。
class ActivityHttpTransport implements ActivityTransport {
  ActivityHttpTransport({
    HttpClient? client,
    this.cookieHeader,
    this.timeout = const Duration(seconds: 20),
    this.connectionTimeout = const Duration(seconds: 10),
    this.maxResponseBytes = 4 * 1024 * 1024,
  }) : _client = client ?? HttpClient() {
    _client.connectionTimeout = connectionTimeout;
  }

  final HttpClient _client;
  final Duration timeout;
  final Duration connectionTimeout;
  final int maxResponseBytes;
  /// 由上层正常认证流程提供 Cookie（仅内存）。默认 null，不发送凭据。
  final String? Function()? cookieHeader;

  Never _rejectNonOfficial() => throw ArgumentError('仅允许官方 HTTPS 来源');

  @override
  Future<ActivityHttpResp> get(String path, {Map<String, String>? query}) async {
    final uri = buildActivityApiUri(path, query: query);
    if (uri.scheme != 'https' || uri.host != activityOfficialHost) {
      _rejectNonOfficial();
    }
    HttpClientRequest? request;
    try {
      request = await _client.getUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json, text/plain, */*');
      _applyCookies(request);
      return await _read(request);
    } on TimeoutException {
      request?.abort();
      rethrow;
    }
  }

  @override
  Future<Uint8List> getBytes(String path, {int maxBytes = 20 * 1024 * 1024}) async {
    final uri = buildActivityPosterUri(path);
    if (uri.scheme != 'https' || uri.host != activityOfficialHost) {
      _rejectNonOfficial();
    }
    HttpClientRequest? request;
    try {
      request = await _client.getUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'image/webp,image/png,image/jpeg,image/*;q=0.8');
      _applyCookies(request);
      final response = await request.close().timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw HttpException('海报下载失败', uri: uri);
      }
      final declared = response.contentLength;
      if (declared > maxBytes) {
        await response.drain<void>();
        throw const HttpException('海报响应过大');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        builder.add(chunk);
        if (builder.length > maxBytes) {
          throw const HttpException('海报响应过大');
        }
      }
      return builder.takeBytes();
    } on TimeoutException {
      request?.abort();
      rethrow;
    }
  }

  @override
  Future<ActivityHttpResp> postForm(String path, Map<String, String> body) async {
    final uri = buildActivityApiUri(path);
    if (uri.scheme != 'https' || uri.host != activityOfficialHost) {
      _rejectNonOfficial();
    }
    HttpClientRequest? request;
    try {
      request = await _client.postUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/x-www-form-urlencoded; charset=utf-8');
      _applyCookies(request);
      request.add(utf8.encode(Uri(queryParameters: body).query));
      return await _read(request);
    } on TimeoutException {
      request?.abort();
      rethrow;
    }
  }

  void _applyCookies(HttpClientRequest request) {
    final cookie = cookieHeader?.call();
    if (cookie != null && cookie.isNotEmpty) {
      request.headers.set(HttpHeaders.cookieHeader, cookie);
    }
  }

  Future<ActivityHttpResp> _read(HttpClientRequest request) async {
    final response = await request.close().timeout(timeout);
    final declared = response.contentLength;
    if (declared > maxResponseBytes) {
      throw const HttpException('响应过大');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      builder.add(chunk);
      if (builder.length > maxResponseBytes) {
        throw const HttpException('响应过大');
      }
    }
    final headers = <String, String>{};
    response.headers.forEach((name, values) {
      headers[name.toLowerCase()] = values.join(', ');
    });
    return ActivityHttpResp(
      statusCode: response.statusCode,
      body: utf8.decode(builder.takeBytes(), allowMalformed: true),
      headers: headers,
    );
  }

  @override
  void close() {
    _client.close(force: true);
  }
}

/// 活动列表也需要独立学务会话。只在官方 HTTPS 跳转链中使用本账号 CAS。
class XwzxLiveTransport implements ActivityTransport {
  XwzxLiveTransport({
    required this.account,
    this.timeout = const Duration(seconds: 20),
    this.maxResponseBytes = 4 * 1024 * 1024,
    HttpSession? session,
  }) : _session = session ?? HttpSession(
         defaultHeaders: const <String, String>{
           'User-Agent':
               'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
               'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
           'Accept-Language': 'zh-CN,zh;q=0.9',
         },
         trustEnv: false,
       ) {
    _hydrateCookies();
  }

  final String account;
  final Duration timeout;
  final int maxResponseBytes;
  final HttpSession _session;
  bool _closed = false;
  bool _ready = false;
  Future<bool>? _connecting;
  int _epoch = TeachingAuth.epoch;

  static const _allowedHosts = {activityOfficialHost, CasLogin.casHost};

  void _hydrateCookies() {
    if (account.isEmpty) return;
    final cached = XwzxSessionCache.loadFor(account);
    if (cached.isNotEmpty) {
      _session.importCookies(cached);
      _ready = true;
    }
    final payload = SessionStore.load();
    if (TeachingAuth.owns(account, payload)) {
      final stored = payload?['cookies'];
      if (stored is List && stored.isNotEmpty) {
        _session.importCookies([
          for (final item in stored.whereType<Map>())
            if (item['domain'] == CasLogin.casHost || item['domain'] == '.cas.ruc.edu.cn')
              StoredCookie.fromJson(Map<String, dynamic>.from(item)),
        ]);
      }
      if (!CasLogin.hasCastgc(_session)) {
        SessionStore.applyToSession(_session, CasLogin.casHost);
      }
    }
  }

  Future<bool> _ensureCasSsoSession() {
    if (_closed || account.isEmpty) return Future.value(false);
    if (_epoch != TeachingAuth.epoch) {
      _epoch = TeachingAuth.epoch;
      _session.clearCookies();
      _ready = false;
      _hydrateCookies();
    }
    if (_ready) return Future.value(true);
    return _connecting ??= _connect().whenComplete(() => _connecting = null);
  }

  Future<bool> _connect() async {
    if (!CasLogin.hasCastgc(_session)) {
      _hydrateCookies();
      if (_ready) return true;
      if (!CasLogin.hasCastgc(_session)) return false;
    }
    // /campus -> Login -> SSO -> OAuth -> CAS -> OAuth 回调 -> campus。
    // 登录前也会收到匿名 Cookie，不能拿 Cookie 存在与否判断业务授权。
    final epoch = _epoch;
    final response = await _followOfficialHttps(activityOfficialPageBase);
    if (response.statusCode == 429 || response.statusCode >= 500) {
      throw const HttpException('学务认证暂不可用，请稍后再试');
    }
    final finalUri = Uri.parse(response.url);
    return _ready = !_closed && epoch == TeachingAuth.epoch &&
        response.statusCode == 200 && finalUri.host == activityOfficialHost &&
        (finalUri.path == '/campus' || finalUri.path == '/campus/');
  }

  Future<HttpSessionResponse> _followOfficialHttps(
    String startUrl, {
    int maxHops = 20,
  }) async {
    var current = Uri.parse(startUrl);
    for (var hop = 0; hop < maxHops; hop++) {
      if (current.scheme != 'https' || current.port != 443 ||
          current.userInfo.isNotEmpty || !_allowedHosts.contains(current.host)) {
        throw ArgumentError('拒绝跳转到非官方 HTTPS 地址');
      }
      final resp = await _session.get(
        current.toString(),
        timeout: timeout,
        allowRedirects: false,
      );
      if (resp.statusCode >= 300 && resp.statusCode < 400) {
        final loc = resp.header('location') ?? '';
        if (loc.isEmpty) return resp;
        final next = current.resolve(loc);
        // 学务中心偶发跳转回 http 同域时，在严格白名单下升级为 https，不发送明文凭据。
        final upgraded = (next.scheme == 'http' && next.host == activityOfficialHost)
            ? next.replace(scheme: 'https')
            : next;
        if (upgraded.scheme != 'https' ||
            !_allowedHosts.contains(upgraded.host)) {
          throw ArgumentError('拒绝跳转到非官方 HTTPS 地址');
        }
        current = upgraded;
        continue;
      }
      return resp;
    }
    throw const HttpException('学务认证跳转次数超限');
  }

  bool _looksLikeAuthRedirect(HttpSessionResponse resp) {
    if (resp.statusCode == 401) return true;
    if (resp.statusCode == 200) {
      if (Uri.parse(resp.url).host == CasLogin.casHost) return true;
      if (resp.text.trimLeft().startsWith('{')) {
        try {
          final data = resp.json;
          return data is Map && data['err_code']?.toString() == '401';
        } on FormatException {
          return false;
        }
      }
    }
    if (resp.statusCode >= 300 && resp.statusCode < 400) {
      final loc = (resp.header('location') ?? '').toLowerCase();
      return loc.contains('cas.ruc.edu.cn') || loc.contains('login');
    }
    return false;
  }

  ActivityHttpResp _toActivityResp(HttpSessionResponse resp) {
    if (resp.bodyBytes.length > maxResponseBytes) {
      throw const HttpException('响应过大');
    }
    final headers = <String, String>{};
    resp.headers.forEach((k, v) {
      headers[k.toLowerCase()] = v.join(', ');
    });
    return ActivityHttpResp(
      statusCode: resp.statusCode,
      body: resp.text,
      headers: headers,
    );
  }

  Future<ActivityHttpResp> _request(
    Uri uri, {Map<String, String>? form, bool readOnly = true}
  ) async {
    final cached = _ready && _epoch == TeachingAuth.epoch;
    if (!await _ensureCasSsoSession()) return ActivityHttpResp(statusCode: 401);
    final epoch = _epoch;
    Future<HttpSessionResponse> send() {
      const headers = {
        'Accept': 'application/json, text/plain, */*',
        'Referer': activityOfficialPageBase,
        'X-Requested-With': 'XMLHttpRequest',
      };
      if (form == null) {
        return _session.get(uri.toString(), headers: headers, timeout: timeout, allowRedirects: false);
      }
      return _session.post(uri.toString(), formData: form,
          headers: {...headers, 'Origin': activityOfficialOrigin},
          timeout: timeout, allowRedirects: false);
    }

    var resp = await send();
    if (_looksLikeAuthRedirect(resp)) {
      _ready = false;
      XwzxSessionCache.invalidate(account);
      // 只对旧会话的只读请求续期一次，写操作永不自动重放。
      if (cached && readOnly && epoch == TeachingAuth.epoch && await _ensureCasSsoSession()) {
        resp = await send();
      }
      if (_looksLikeAuthRedirect(resp)) {
        _ready = false;
        return ActivityHttpResp(statusCode: 401);
      }
    }
    if (_closed || epoch != TeachingAuth.epoch) return ActivityHttpResp(statusCode: 401);
    if (resp.statusCode == 200 && resp.text.trimLeft().startsWith('{')) {
      XwzxSessionCache.saveFor(account, _session.exportCookies());
    }
    return _toActivityResp(resp);
  }

  @override
  Future<ActivityHttpResp> get(String path, {Map<String, String>? query}) =>
      _request(buildActivityApiUri(path, query: query));

  @override
  Future<ActivityHttpResp> postForm(String path, Map<String, String> body) =>
      _request(buildActivityApiUri(path), form: body, readOnly: const {
        '/Regist/Info', '/Join/getMyJoinList', '/Score/stats',
        '/Score/statsByTag', '/Index/honor', '/Regist/getMyInfo',
      }.contains(path));

  @override
  Future<Uint8List> getBytes(String path, {int maxBytes = 20 * 1024 * 1024}) async {
    final uri = buildActivityPosterUri(path);
    var current = uri;
    for (var hop = 0; hop < 4; hop++) {
      final response = await _session.get(
        current.toString(),
        headers: const {
          'Accept': 'image/webp,image/png,image/jpeg,image/*;q=0.8',
          'Referer': activityOfficialPageBase,
        },
        timeout: timeout,
        allowRedirects: false,
      );
      final location = response.header('location');
      if (response.statusCode >= 300 && response.statusCode < 400 && location != null) {
        final next = current.resolve(location);
        if (next.scheme != 'https' || next.origin != uri.origin || next.userInfo.isNotEmpty) break;
        current = next;
        continue;
      }
      if (response.statusCode == 200 && response.bodyBytes.length <= maxBytes) {
        return response.bodyBytes;
      }
      break;
    }
    throw HttpException('海报下载失败', uri: uri);
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _session.close();
  }
}
