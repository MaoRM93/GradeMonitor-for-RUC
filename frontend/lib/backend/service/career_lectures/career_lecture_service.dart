import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../storage/poster_cache.dart';
import '../../utils/http_session.dart';
import '../activities/activity_parser.dart';
import '../career_practice/career_practice_models.dart';
import 'career_lecture_models.dart';

enum CareerLectureFailureKind { network, auth, unavailable }

class CareerLectureFailure implements Exception {
  const CareerLectureFailure(
    this.kind, {
    this.statusCode,
    this.timedOut = false,
    this.accessBlocked = false,
  });
  final bool timedOut;
  final bool accessBlocked;
  final CareerLectureFailureKind kind;
  final int? statusCode;

  String get message => switch (kind) {
    CareerLectureFailureKind.network =>
      timedOut ? '职业发展平台响应超时，请确认校园网连接后重试' : '无法连接职业发展平台，请确认已连接校园网',
    CareerLectureFailureKind.auth => '请前往官方平台查看活动详情并办理报名',
    CareerLectureFailureKind.unavailable => '职业发展平台暂时不可用',
  };

  @override
  String toString() => 'CareerLectureFailure($kind, status: $statusCode)';
}

/// 仅负责职业平台的 HTTP 传输，不复用学务/教务的 cookie、令牌或鉴权拦截器。
abstract class CareerLectureClient {
  Future<HttpSessionResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    String? loginToken,
  });
  Future<HttpSessionResponse> getJson(Uri uri, {String? loginToken});
  Future<Uint8List> getBytes(Uri uri, {int maxBytes = 6 * 1024 * 1024});
  void close();
}

class HttpCareerLectureClient implements CareerLectureClient {
  HttpCareerLectureClient({
    this.timeout = const Duration(seconds: 8),
    HttpSession? session,
  }) : _session =
           session ??
           HttpSession(
             trustEnv: false,
             defaultHeaders: const {
               'Accept': 'application/json, text/plain, */*',
               'Accept-Language': 'zh-CN,zh;q=0.9',
             },
           );
  final Duration timeout;
  final HttpSession _session;
  bool _closed = false;

  Uri _check(Uri uri) {
    if (_closed ||
        uri.scheme != 'https' ||
        uri.host != 'career.ruc.edu.cn' ||
        (uri.hasPort && uri.port != 443)) {
      throw ArgumentError('仅允许职业发展平台官方 HTTPS 地址');
    }
    return uri;
  }

  @override
  Future<HttpSessionResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    String? loginToken,
  }) => _session.post(
    _check(uri).toString(),
    jsonBody: body,
    timeout: timeout,
    allowRedirects: false,
    headers: {
      if (loginToken != null) 'Authorization': 'Bearer $loginToken',
      'Referer': careerLecturesStudentBase,
      'Origin': careerLecturesOrigin,
    },
  );

  @override
  Future<HttpSessionResponse> getJson(Uri uri, {String? loginToken}) => _session.get(
    _check(uri).toString(),
    timeout: timeout,
    allowRedirects: false,
    headers: {
      if (loginToken != null) 'Authorization': 'Bearer $loginToken',
      'Referer': careerLecturesStudentBase,
    },
  );

  @override
  Future<Uint8List> getBytes(Uri uri, {int maxBytes = 6 * 1024 * 1024}) async {
    final r = await _session.get(
      _check(uri).toString(),
      timeout: timeout,
      allowRedirects: false,
      headers: const {
        'Accept': 'image/webp,image/png,image/jpeg,image/*;q=0.8',
        'Referer': careerLecturesStudentBase,
      },
    );
    if (r.statusCode < 200 ||
        r.statusCode >= 300 ||
        r.bodyBytes.isEmpty ||
        r.bodyBytes.length > maxBytes) {
      throw HttpException('职业平台海报下载失败', uri: uri);
    }
    return r.bodyBytes;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _session.close();
  }
}

class CareerLectureService {
  CareerLectureService({
    CareerLectureClient? client,
    this.readToken,
    this.posterCache = const PosterCache(),
  }) : _client = client ?? HttpCareerLectureClient() {
    if (readToken == null && _client is HttpCareerLectureClient) {
      throw ArgumentError('访问职业平台前必须验证微人大');
    }
  }
  final Future<String?> Function()? readToken;
  final CareerLectureClient _client;
  final PosterCache? posterCache;

  Future<String> verifyAccess() async {
    try {
      final token = await readToken?.call();
      if (token == null || token.isEmpty) {
        throw const CareerLectureFailure(CareerLectureFailureKind.auth, accessBlocked: true);
      }
      return token;
    } on CareerPracticeFailure catch (failure) {
      throw CareerLectureFailure(
        failure.kind == CareerPracticeFailureKind.auth
            ? CareerLectureFailureKind.auth
            : CareerLectureFailureKind.network,
        accessBlocked: true,
      );
    }
  }

  static const listUri = '$careerLecturesOrigin/open/api/activity/guiding/list';
  static const detailUri =
      '$careerLecturesOrigin/open/api/activity/guiding/show';
  static const maxPosterEntries = 32;
  static const maxPosterBytes = 6 * 1024 * 1024;
  final Map<String, Uint8List> _posterCache = <String, Uint8List>{};
  final Map<String, Future<Uint8List?>> _posterInFlight = {};
  bool _closed = false;

  Future<HttpSessionResponse> _request(
    Future<HttpSessionResponse> Function() send,
  ) async {
    if (_closed) {
      throw const CareerLectureFailure(CareerLectureFailureKind.unavailable);
    }
    try {
      return await send();
    } on TimeoutException {
      throw const CareerLectureFailure(
        CareerLectureFailureKind.network,
        timedOut: true,
      );
    } on IOException {
      throw const CareerLectureFailure(CareerLectureFailureKind.network);
    } on CareerLectureFailure {
      rethrow;
    } catch (_) {
      throw const CareerLectureFailure(CareerLectureFailureKind.unavailable);
    }
  }

  Future<HttpSessionResponse> _checked(
    Future<HttpSessionResponse> Function(String?) send,
  ) async {
    // 仅列表查询和详情读取经过这里。短暂超时或网关故障最多补查一次。
    Future<HttpSessionResponse> attempt() =>
        _request(() async {
          final token = readToken == null ? null : await verifyAccess();
          if (_closed) {
            throw const CareerLectureFailure(CareerLectureFailureKind.unavailable);
          }
          return send(token).timeout(const Duration(seconds: 8));
        });
    HttpSessionResponse r;
    try {
      r = await attempt();
    } on CareerLectureFailure catch (failure) {
      if (!failure.timedOut) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 350));
      r = await attempt();
      return _validateResponse(r);
    }
    if (r.statusCode == 504) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      r = await attempt();
    }
    return _validateResponse(r);
  }

  HttpSessionResponse _validateResponse(HttpSessionResponse r) {
    final status = r.statusCode;
    if (status == 401 || status == 403) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.auth,
        statusCode: status,
      );
    }
    if (status >= 300 && status < 400) {
      final location = r.header('location') ?? '';
      final target =
          Uri.tryParse(location) ?? Uri.tryParse(r.url)?.resolve(location);
      final login =
          location.toLowerCase().contains('login') ||
          location.toLowerCase().contains('oauth') ||
          location.toLowerCase().contains('authorization') ||
          target?.host == 'v.ruc.edu.cn';
      throw CareerLectureFailure(
        login
            ? CareerLectureFailureKind.auth
            : CareerLectureFailureKind.unavailable,
        statusCode: status,
      );
    }
    if (status < 200 || status >= 300) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: status,
      );
    }
    return r;
  }

  dynamic _decode(HttpSessionResponse r) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(r.text);
    } catch (_) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: r.statusCode,
      );
    }
    if (decoded is! Map) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: r.statusCode,
      );
    }
    final code = decoded['code'];
    if (code == 401 || code == 403 || code == '401' || code == '403') {
      throw CareerLectureFailure(
        CareerLectureFailureKind.auth,
        statusCode: r.statusCode,
      );
    }
    if (code == null ||
        !(code == 0 || code == 200 || code == '0' || code == '200')) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: r.statusCode,
      );
    }
    if (!decoded.containsKey('data') || decoded['data'] == null) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: r.statusCode,
      );
    }
    return decoded['data'];
  }

  /// 保留官网已观察到的空筛选字段，不给首版增加额外筛选功能。ID/搜索词都在请求体中。
  Future<CareerLectureListPage> fetchList({
    int current = 1,
    int size = 6,
    String search = '',
  }) async {
    if (current < 1 || size < 1) throw ArgumentError('分页参数必须为正数');
    final r = await _checked(
      (token) => _client.postJson(Uri.parse(listUri), <String, dynamic>{
        'current': current,
        'size': size,
        'search': search.trim(),
        'type': '',
        'field': '',
        'startTime': '',
        'endTime': '',
        'state': '',
      }, loginToken: token),
    );
    try {
      return parseCareerLectureList(_decode(r));
    } catch (error) {
      if (error is CareerLectureFailure) rethrow;
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: r.statusCode,
      );
    }
  }

  /// 详情与列表共用当前账号的在线验证。
  Future<CareerLecture> fetchDetail(String id) async {
    final clean = id.trim();
    if (clean.isEmpty) throw ArgumentError('活动 ID 不能为空');
    final r = await _checked(
      (token) => _client.getJson(
        Uri.parse(detailUri).replace(queryParameters: {'id': clean}),
        loginToken: token,
      ),
    );
    try {
      final parsed = parseCareerLecture(_decode(r));
      if (parsed.id != clean) {
        throw const FormatException('职业讲座详情 ID 与请求不符');
      }
      return CareerLecture(
        id: parsed.id,
        title: parsed.title,
        startTime: parsed.startTime,
        endTime: parsed.endTime,
        location: parsed.location,
        period: parsed.period,
        coverImage: parsed.coverImage,
        briefIntroduction: parsed.briefIntroduction,
        enrollStartTime: parsed.enrollStartTime,
        enrollEndTime: parsed.enrollEndTime,
        description: sanitizeActivityHtml(parsed.description),
        typeName: parsed.typeName,
      );
    } on CareerLectureFailure {
      rethrow;
    } catch (_) {
      throw CareerLectureFailure(
        CareerLectureFailureKind.unavailable,
        statusCode: r.statusCode,
      );
    }
  }

  Uint8List? peekPoster(String url) =>
      _posterCache[careerLecturePosterUrl(url)];

  Future<void> preloadPosters(Iterable<String> urls) async {
    if (_closed) return;
    final pending = urls
        .where((url) => careerLecturePosterUrl(url).isNotEmpty)
        .toSet()
        .take(maxPosterEntries)
        .iterator;
    Future<void> worker() async {
      while (!_closed && pending.moveNext()) {
        await fetchPoster(pending.current);
      }
    }

    await Future.wait([worker(), worker(), worker()]);
  }

  Future<Uint8List?> fetchPoster(String url) async {
    if (_closed) return null;
    final normalized = careerLecturePosterUrl(url);
    if (normalized.isEmpty) return null;
    final hit = _posterCache[normalized];
    if (hit != null) return hit;
    final running = _posterInFlight[normalized];
    if (running != null) return running;
    final future = () async {
      try {
        final cached = await posterCache?.read(normalized, maxPosterBytes);
        if (_closed) return null;
        if (cached == null && readToken != null) await verifyAccess();
        if (_closed) return null;
        final bytes = cached ?? await _client.getBytes(
          Uri.parse(normalized),
          maxBytes: maxPosterBytes,
        );
        if (bytes.isEmpty || bytes.length > maxPosterBytes || _closed) {
          return null;
        }
        if (cached == null) await posterCache?.write(normalized, bytes);
        if (_closed) return null;
        if (_posterCache.length >= maxPosterEntries) {
          _posterCache.remove(_posterCache.keys.first);
        }
        _posterCache[normalized] = bytes;
        return bytes;
      } catch (_) {
        return null;
      } finally {
        _posterInFlight.remove(normalized);
      }
    }();
    _posterInFlight[normalized] = future;
    return future;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _posterInFlight.clear();
    _posterCache.clear();
    _client.close();
  }
}
