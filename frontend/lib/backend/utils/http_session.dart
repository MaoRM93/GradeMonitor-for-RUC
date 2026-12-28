import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 单次 HTTP 请求的响应快照，语义对齐 Python `requests.Response`。
class HttpSessionResponse {
  final int statusCode;
  final String url;
  final Map<String, List<String>> headers;
  final Uint8List bodyBytes;

  const HttpSessionResponse({
    required this.statusCode,
    required this.url,
    required this.headers,
    required this.bodyBytes,
  });

  /// 按 UTF-8 解码响应体（容忍畸形字节序列）。
  String get text => utf8.decode(bodyBytes, allowMalformed: true);

  /// 将响应体按 JSON 解析。
  dynamic get json => jsonDecode(text);

  /// 与 `requests.Response.ok` 一致：2xx/3xx 视为成功。
  bool get ok => statusCode >= 200 && statusCode < 400;

  /// 读取首个指定响应头（名称不区分大小写）。
  String? header(String name) {
    final values = headers[name.toLowerCase()];
    if (values == null || values.isEmpty) return null;
    return values.first;
  }
}

/// 可序列化的 Cookie 条目，字段格式兼容 Python `session_store.py`。
///
/// 新增 RFC 6265 完整作用域属性（`hostOnly` / `httpOnly` / `sameSite` /
/// `hasCompleteAttributes`），用于判断是否允许安全桥接到 Android WebView。
/// 旧版本保存的记录缺少这些字段时，`hasCompleteAttributes` 为 `false`，
/// 桥接层会拒绝复用并要求重新正常认证。
class StoredCookie {
  final String name;
  final String value;
  final String domain;
  final String path;
  final bool secure;
  final int? expires;
  final bool hostOnly;
  final bool httpOnly;
  final String? sameSite;
  final bool hasCompleteAttributes;

  const StoredCookie({
    required this.name,
    required this.value,
    this.domain = '',
    this.path = '/',
    this.secure = false,
    this.expires,
    this.hostOnly = true,
    this.httpOnly = false,
    this.sameSite,
    this.hasCompleteAttributes = false,
  });

  bool get isExpired {
    final exp = expires;
    if (exp == null) return false;
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return exp <= nowSeconds;
  }

  /// 是否具备安全桥接到 Android WebView 所需的完整属性。
  bool get isBridgeSafe =>
      hasCompleteAttributes &&
      name.isNotEmpty &&
      value.isNotEmpty &&
      domain.isNotEmpty &&
      !isExpired;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'value': value,
        'domain': domain,
        'path': path,
        'secure': secure,
        'expires': expires,
        'host_only': hostOnly,
        'http_only': httpOnly,
        if (sameSite != null && sameSite!.isNotEmpty) 'same_site': sameSite,
        'attr_complete': hasCompleteAttributes,
      };

  factory StoredCookie.fromJson(Map<String, dynamic> json) {
    final rawExpires = json['expires'];
    int? parsedExpires;
    if (rawExpires is int) {
      parsedExpires = rawExpires;
    } else if (rawExpires is num) {
      parsedExpires = rawExpires.toInt();
    } else if (rawExpires is String && rawExpires.trim().isNotEmpty) {
      parsedExpires = int.tryParse(rawExpires.trim());
    }

    final hasHostOnly = json.containsKey('host_only');
    final hasHttpOnly = json.containsKey('http_only');
    final explicitComplete = json['attr_complete'] == true;
    final rawDomain = (json['domain'] ?? '').toString();
    final rawSameSite = json['same_site']?.toString().trim();

    return StoredCookie(
      name: (json['name'] ?? '').toString(),
      value: (json['value'] ?? '').toString(),
      domain: rawDomain,
      path: (json['path'] ?? '/').toString().isEmpty
          ? '/'
          : (json['path'] ?? '/').toString(),
      secure: json['secure'] == true,
      expires: parsedExpires,
      hostOnly: hasHostOnly
          ? json['host_only'] == true
          : !rawDomain.startsWith('.'),
      httpOnly: hasHttpOnly ? json['http_only'] == true : false,
      sameSite: (rawSameSite == null || rawSameSite.isEmpty)
          ? null
          : rawSameSite,
      hasCompleteAttributes: explicitComplete && hasHostOnly && hasHttpOnly,
    );
  }
}

/// 纯 Dart HTTP 会话客户端，替代 Python `requests.Session`。
///
/// 核心能力：
/// - 独立的 Cookie Jar（RFC 6265 domain/path 匹配、多 `Set-Cookie`、过期与空值清理）
/// - 手动 301/302/303/307/308 重定向（每跳采集 `Set-Cookie`、相对 `Location` 解析、
///   301/302/303 下 POST→GET 转换、跨 host 剥离敏感请求头）
/// - `trustEnv == false` 时绕过系统代理直连（对齐 `session.trust_env = False`）
class HttpSession {
  static const Set<int> _redirectStatuses = <int>{301, 302, 303, 307, 308};

  final HttpClient _client;
  final Map<String, String> defaultHeaders;
  final List<StoredCookie> _cookies = <StoredCookie>[];

  HttpSession({
    Map<String, String>? defaultHeaders,
    bool trustEnv = false,
  })  : _client = HttpClient(),
        defaultHeaders = <String, String>{...?defaultHeaders} {
    _client.autoUncompress = true;
    if (!trustEnv) {
      _client.findProxy = (_) => 'DIRECT';
    }
  }

  // --------------------------------------------------------------- Cookie 管理

  void setCookie(
    String name,
    String value, {
    String domain = '',
    String path = '/',
    bool secure = false,
    int? expires,
    bool hostOnly = true,
    bool httpOnly = false,
    String? sameSite,
    bool hasCompleteAttributes = false,
  }) {
    final cleanName = name.trim();
    if (cleanName.isEmpty) return;
    final cleanDomain = domain.trim().toLowerCase();
    final cleanPath = path.trim().isEmpty ? '/' : path.trim();

    _cookies.removeWhere(
      (c) =>
          c.name == cleanName &&
          c.domain.toLowerCase() == cleanDomain &&
          c.path == cleanPath,
    );

    final cookie = StoredCookie(
      name: cleanName,
      value: value,
      domain: cleanDomain,
      path: cleanPath,
      secure: secure,
      expires: expires,
      hostOnly: hostOnly,
      httpOnly: httpOnly,
      sameSite: sameSite,
      hasCompleteAttributes: hasCompleteAttributes,
    );

    if (value.isEmpty || cookie.isExpired) {
      return;
    }
    _cookies.add(cookie);
  }

  Map<String, String> getCookieDict({String? domain}) {
    _purgeExpired();
    final result = <String, String>{};
    final target = domain?.trim().toLowerCase();
    for (final c in _cookies) {
      if (target == null || target.isEmpty) {
        result[c.name] = c.value;
      } else if (_domainMatchesQuery(c.domain, target)) {
        result[c.name] = c.value;
      }
    }
    return result;
  }

  List<StoredCookie> exportCookies() {
    _purgeExpired();
    return List<StoredCookie>.unmodifiable(_cookies);
  }

  void importCookies(List<StoredCookie> cookies) {
    for (final c in cookies) {
      if (c.isExpired || c.value.isEmpty) continue;
      setCookie(
        c.name,
        c.value,
        domain: c.domain,
        path: c.path,
        secure: c.secure,
        expires: c.expires,
        hostOnly: c.hostOnly,
        httpOnly: c.httpOnly,
        sameSite: c.sameSite,
        hasCompleteAttributes: c.hasCompleteAttributes,
      );
    }
  }

  void clearCookies({String? domain, bool exactDomain = false}) {
    final target = domain?.trim().toLowerCase();
    if (target == null || target.isEmpty) {
      _cookies.clear();
      return;
    }
    _cookies.removeWhere((c) => exactDomain
      ? c.domain.toLowerCase().replaceFirst(RegExp(r'^\.'), '') == target
      : _domainMatchesQuery(c.domain, target));
  }

  /// 解析并存储单条 Set-Cookie 响应头字符串（符合 RFC 6265）。
  void storeSetCookieHeader(String rawHeader, Uri requestUri) {
    _storeSetCookie(rawHeader, requestUri);
  }

  // --------------------------------------------------------------- 请求入口

  Future<HttpSessionResponse> get(
    String url, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) {
    return _send(
      method: 'GET',
      url: url,
      headers: headers,
      timeout: timeout,
      allowRedirects: allowRedirects,
      maxRedirects: maxRedirects,
    );
  }

  Future<HttpSessionResponse> post(
    String url, {
    Object? body,
    Map<String, String>? formData,
    Map<String, dynamic>? jsonBody,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 20),
    bool allowRedirects = true,
    int maxRedirects = 15,
  }) {
    final mergedHeaders = <String, String>{...?headers};
    Uint8List? payload;

    if (jsonBody != null) {
      payload = Uint8List.fromList(utf8.encode(jsonEncode(jsonBody)));
      if (!_hasHeaderIgnoreCase(mergedHeaders, 'content-type') &&
          !_hasHeaderIgnoreCase(defaultHeaders, 'content-type')) {
        mergedHeaders['Content-Type'] = 'application/json; charset=utf-8';
      }
    } else if (formData != null) {
      final encoded = formData.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
          )
          .join('&');
      payload = Uint8List.fromList(utf8.encode(encoded));
      if (!_hasHeaderIgnoreCase(mergedHeaders, 'content-type') &&
          !_hasHeaderIgnoreCase(defaultHeaders, 'content-type')) {
        mergedHeaders['Content-Type'] = 'application/x-www-form-urlencoded';
      }
    } else if (body != null) {
      if (body is Uint8List) {
        payload = body;
      } else if (body is List<int>) {
        payload = Uint8List.fromList(body);
      } else if (body is String) {
        payload = Uint8List.fromList(utf8.encode(body));
      } else {
        payload = Uint8List.fromList(utf8.encode(body.toString()));
      }
    }

    return _send(
      method: 'POST',
      url: url,
      bodyBytes: payload,
      headers: mergedHeaders,
      timeout: timeout,
      allowRedirects: allowRedirects,
      maxRedirects: maxRedirects,
    );
  }

  void close() {
    _client.close(force: true);
  }

  // --------------------------------------------------------------- 内部实现

  Future<HttpSessionResponse> _send({
    required String method,
    required String url,
    Uint8List? bodyBytes,
    Map<String, String>? headers,
    required Duration timeout,
    required bool allowRedirects,
    required int maxRedirects,
  }) async {
    var currentUri = Uri.parse(url);
    var currentMethod = method.toUpperCase();
    var currentBody = bodyBytes;
    var currentRequestHeaders = <String, String>{...?headers};
    var redirectCount = 0;

    while (true) {
      final request =
          await _client.openUrl(currentMethod, currentUri).timeout(timeout);
      request.followRedirects = false;

      // 合并默认头与本次请求头（按小写键去重，后者覆盖前者）
      final effectiveHeaders = _mergeHeaders(
        defaultHeaders,
        currentRequestHeaders,
      );
      effectiveHeaders.forEach((key, value) {
        if (key.toLowerCase() == 'cookie') return;
        request.headers.set(key, value);
      });

      // 自动携带匹配当前 URI 的 Cookie
      final cookieHeader = _buildCookieHeader(
        currentUri,
        manualCookie: _getHeaderIgnoreCase(effectiveHeaders, 'cookie'),
      );
      if (cookieHeader != null && cookieHeader.isNotEmpty) {
        request.headers.set(HttpHeaders.cookieHeader, cookieHeader);
      }

      if (currentBody != null) {
        request.contentLength = currentBody.length;
        request.add(currentBody);
      }

      final response = await request.close().timeout(timeout);

      // 收集响应头（全部 key 规范化为小写）
      final responseHeaders = <String, List<String>>{};
      response.headers.forEach((name, values) {
        responseHeaders[name.toLowerCase()] = List<String>.from(values);
      });

      // 每跳都先收集 Set-Cookie
      final setCookies = responseHeaders['set-cookie'];
      if (setCookies != null && setCookies.isNotEmpty) {
        for (final raw in setCookies) {
          _storeSetCookie(raw, currentUri);
        }
      }

      final statusCode = response.statusCode;
      final location = responseHeaders['location']?.firstOrNull?.trim();

      if (allowRedirects &&
          _redirectStatuses.contains(statusCode) &&
          location != null &&
          location.isNotEmpty) {
        // 丢弃重定向响应体以释放底层连接
        await response.drain<void>().timeout(timeout);

        redirectCount++;
        if (redirectCount > maxRedirects) {
          throw HttpException(
            'Exceeded max redirects ($maxRedirects)',
            uri: currentUri,
          );
        }

        final nextUri = currentUri.resolve(location);
        final crossHost = !_isSameOriginHost(currentUri, nextUri);

        // 301/302/303：POST 转为 GET 并移除请求体
        if ((statusCode == 301 || statusCode == 302 || statusCode == 303) &&
            currentMethod == 'POST') {
          currentMethod = 'GET';
          currentBody = null;
          _removeHeaderIgnoreCase(currentRequestHeaders, 'content-type');
          _removeHeaderIgnoreCase(currentRequestHeaders, 'content-length');
        }

        // 跨 host 剥离敏感头，避免凭据泄露
        if (crossHost) {
          _removeHeaderIgnoreCase(currentRequestHeaders, 'authorization');
          _removeHeaderIgnoreCase(currentRequestHeaders, 'proxy-authorization');
          _removeHeaderIgnoreCase(currentRequestHeaders, 'cookie');
          _removeHeaderIgnoreCase(currentRequestHeaders, 'host');
        }
        // HTTPS → HTTP 降级时剥离 Referer
        if (currentUri.scheme.toLowerCase() == 'https' &&
            nextUri.scheme.toLowerCase() == 'http') {
          _removeHeaderIgnoreCase(currentRequestHeaders, 'referer');
        }

        currentUri = nextUri;
        continue;
      }

      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        builder.add(chunk);
      }

      return HttpSessionResponse(
        statusCode: statusCode,
        url: currentUri.toString(),
        headers: responseHeaders,
        bodyBytes: builder.takeBytes(),
      );
    }
  }

  // --------------------------------------------------------------- Cookie 工具

  void _purgeExpired() {
    _cookies.removeWhere((c) => c.isExpired);
  }

  void _storeSetCookie(String rawHeader, Uri requestUri) {
    final parts = rawHeader.split(';');
    if (parts.isEmpty) return;

    final first = parts.first.trim();
    final eqIndex = first.indexOf('=');
    if (eqIndex <= 0) return;

    final name = first.substring(0, eqIndex).trim();
    final value = first.substring(eqIndex + 1).trim();
    if (name.isEmpty) return;

    final requestHost = requestUri.host.toLowerCase();
    String domain = requestHost;
    String path = _defaultCookiePath(requestUri.path);
    bool secure = false;
    bool hostOnly = true;
    bool httpOnly = false;
    String? sameSite;
    int? maxAgeSecs;
    bool hasMaxAge = false;
    DateTime? parsedExpires;

    for (var i = 1; i < parts.length; i++) {
      final attr = parts[i].trim();
      if (attr.isEmpty) continue;
      final attrEq = attr.indexOf('=');
      final attrName =
          (attrEq < 0 ? attr : attr.substring(0, attrEq)).trim().toLowerCase();
      final attrVal = attrEq < 0 ? '' : attr.substring(attrEq + 1).trim();

      switch (attrName) {
        case 'domain':
          if (attrVal.isNotEmpty) {
            final normalized = attrVal.startsWith('.')
                ? attrVal.substring(1).toLowerCase()
                : attrVal.toLowerCase();
            if (normalized.isNotEmpty &&
                (requestHost == normalized ||
                    requestHost.endsWith('.$normalized'))) {
              domain = '.$normalized';
              hostOnly = false;
            } else {
              // 非法跨站 Domain 属性，按 RFC 6265 忽略该 Cookie
              return;
            }
          }
          break;
        case 'path':
          if (attrVal.isNotEmpty && attrVal.startsWith('/')) {
            path = attrVal;
          }
          break;
        case 'secure':
          secure = true;
          break;
        case 'httponly':
          httpOnly = true;
          break;
        case 'samesite':
          final normalizedSameSite = attrVal.toLowerCase();
          if (normalizedSameSite == 'lax') {
            sameSite = 'Lax';
          } else if (normalizedSameSite == 'strict') {
            sameSite = 'Strict';
          } else if (normalizedSameSite == 'none') {
            sameSite = 'None';
          }
          break;
        case 'max-age':
          final secs = int.tryParse(attrVal);
          if (secs != null) {
            hasMaxAge = true;
            maxAgeSecs = secs;
          }
          break;
        case 'expires':
          if (attrVal.isNotEmpty) {
            final parsed = _parseHttpDate(attrVal);
            if (parsed != null) {
              parsedExpires = parsed;
            }
          }
          break;
      }
    }

    int? expires;
    bool expiredByAttr = false;

    // RFC 6265 §5.3：如果 Set-Cookie 同时包含 Max-Age 与 Expires，
    // 无论书写先后顺序，Max-Age 均具有最高优先级；仅在无有效 Max-Age 时才采用 Expires。
    if (hasMaxAge) {
      final secs = maxAgeSecs!;
      if (secs <= 0) {
        expiredByAttr = true;
        expires = 0;
      } else {
        expiredByAttr = false;
        expires = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + secs;
      }
    } else if (parsedExpires != null) {
      expires = parsedExpires.millisecondsSinceEpoch ~/ 1000;
      if (expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000) {
        expiredByAttr = true;
      }
    }

    // 删除同 (name, domain, path) 旧条目；若为空值或已过期则仅删除不写回
    _cookies.removeWhere(
      (c) =>
          c.name == name &&
          c.domain.toLowerCase() == domain.toLowerCase() &&
          c.path == path,
    );

    if (expiredByAttr || value.isEmpty) {
      return;
    }

    _cookies.add(
      StoredCookie(
        name: name,
        value: value,
        domain: domain,
        path: path,
        secure: secure,
        expires: expires,
        hostOnly: hostOnly,
        httpOnly: httpOnly,
        sameSite: sameSite,
        hasCompleteAttributes: true,
      ),
    );
  }

  String? _buildCookieHeader(Uri uri, {String? manualCookie}) {
    _purgeExpired();
    final host = uri.host.toLowerCase();
    final reqPath = uri.path.isEmpty ? '/' : uri.path;
    final isHttps = uri.scheme.toLowerCase() == 'https';

    final matched = _cookies.where((c) {
      if (c.secure && !isHttps) return false;
      if (!_domainMatches(c.domain, host)) return false;
      if (!_pathMatches(c.path, reqPath)) return false;
      return true;
    }).toList();

    // RFC 6265 §5.4：更长 path 排在前面
    matched.sort((a, b) => b.path.length.compareTo(a.path.length));

    final pairs = <String>[
      for (final c in matched) '${c.name}=${c.value}',
    ];
    if (manualCookie != null && manualCookie.trim().isNotEmpty) {
      pairs.add(manualCookie.trim());
    }
    if (pairs.isEmpty) return null;
    return pairs.join('; ');
  }

  static bool _domainMatches(String cookieDomain, String requestHost) {
    if (cookieDomain.isEmpty) return true;
    final cd = cookieDomain.toLowerCase();
    final host = requestHost.toLowerCase();
    if (cd.startsWith('.')) {
      final bare = cd.substring(1);
      return host == bare || host.endsWith(cd);
    }
    return host == cd;
  }

  static bool _domainMatchesQuery(String cookieDomain, String queryDomain) {
    if (cookieDomain.isEmpty) return true;
    final cd = cookieDomain.toLowerCase();
    final qd = queryDomain.toLowerCase();
    final bareQuery = qd.startsWith('.') ? qd.substring(1) : qd;
    if (cd == qd || cd == bareQuery || cd == '.$bareQuery') {
      return true;
    }
    if (cd.startsWith('.')) {
      return bareQuery == cd.substring(1) || bareQuery.endsWith(cd);
    }
    return false;
  }

  static bool _pathMatches(String cookiePath, String requestPath) {
    final cp = cookiePath.isEmpty ? '/' : cookiePath;
    final rp = requestPath.isEmpty ? '/' : requestPath;
    if (rp == cp) return true;
    if (!rp.startsWith(cp)) return false;
    if (cp.endsWith('/')) return true;
    return rp.length > cp.length && rp[cp.length] == '/';
  }

  static String _defaultCookiePath(String uriPath) {
    if (uriPath.isEmpty || !uriPath.startsWith('/')) return '/';
    final lastSlash = uriPath.lastIndexOf('/');
    if (lastSlash <= 0) return '/';
    return uriPath.substring(0, lastSlash);
  }

  static DateTime? _parseHttpDate(String raw) {
    var cleaned = raw.trim();
    if (cleaned.startsWith('"') &&
        cleaned.endsWith('"') &&
        cleaned.length >= 2) {
      cleaned = cleaned.substring(1, cleaned.length - 1).trim();
    }
    try {
      return HttpDate.parse(cleaned);
    } catch (_) {
      // 兼容部分旧服务器使用连字符日期格式（如 `Thu, 01-Jan-1970 00:00:00 GMT`）
      final normalized = cleaned.replaceAll('-', ' ');
      try {
        return HttpDate.parse(normalized);
      } catch (_) {
        return null;
      }
    }
  }

  // --------------------------------------------------------------- Header 工具

  static Map<String, String> _mergeHeaders(
    Map<String, String> base,
    Map<String, String> override,
  ) {
    final result = <String, String>{};
    final lowerToKey = <String, String>{};

    void putAll(Map<String, String> src) {
      src.forEach((key, value) {
        final lower = key.toLowerCase();
        final existingKey = lowerToKey[lower];
        if (existingKey != null && existingKey != key) {
          result.remove(existingKey);
        }
        lowerToKey[lower] = key;
        result[key] = value;
      });
    }

    putAll(base);
    putAll(override);
    return result;
  }

  static bool _hasHeaderIgnoreCase(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final k in headers.keys) {
      if (k.toLowerCase() == target) return true;
    }
    return false;
  }

  static String? _getHeaderIgnoreCase(
    Map<String, String> headers,
    String name,
  ) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }

  static void _removeHeaderIgnoreCase(
    Map<String, String> headers,
    String name,
  ) {
    final target = name.toLowerCase();
    headers.removeWhere((k, _) => k.toLowerCase() == target);
  }

  static bool _isSameOriginHost(Uri a, Uri b) {
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        a.port == b.port;
  }
}
