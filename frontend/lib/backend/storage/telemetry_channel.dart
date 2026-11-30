/// 远端配置与更新元数据主通道（仅在构建期注入扩展配置时启用，未注入时静默回退默认源）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

import 'remote_channel_config.dart';
import 'telemetry_codec.dart';

export 'remote_channel_config.dart';
export 'telemetry_codec.dart';

class TelemetryChannel {
  TelemetryChannel._();

  static final AppLogger _logger = AppLogger('telemetry_channel');

  static const String telemetrySchema = TelemetryCodec.telemetrySchema;
  static const String latestSchema = TelemetryCodec.latestSchema;

  static const Duration _timeout = Duration(seconds: 12);
  static const Duration _cacheTtl = Duration(minutes: 5);

  static TelemetrySnapshot? _cached;
  static DateTime? _cachedAt;
  static Future<TelemetrySnapshot?>? _inFlight;

  /// 清理进程内缓存（供测试及发布刷新后使用）。
  static void clearCacheForTesting() {
    _cached = null;
    _cachedAt = null;
    _inFlight = null;
  }

  static Dio _createDio() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: _timeout,
        receiveTimeout: _timeout,
        sendTimeout: _timeout,
        headers: const <String, String>{
          'Accept': 'text/plain, application/json',
          'User-Agent': 'GradeMonitor-Client',
        },
        validateStatus: (_) => true,
      ),
    );
    (dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
      final client = HttpClient();
      client.findProxy = (uri) => HttpClient.findProxyFromEnvironment(
        uri,
        environment: Platform.environment,
      );
      return client;
    };
    return dio;
  }

  static Future<String?> encryptActiveSnapshot(
    TelemetrySnapshot snapshot, {
    int padBlock = TelemetryCodec.defaultPadBlock,
  }) async {
    final cfg = RemoteChannelConfig.activeConfig();
    if (cfg == null || !cfg.hasTelemetry) return null;
    return TelemetryCodec.encryptSnapshot(
      snapshot,
      keyBytes: cfg.symmetricKeyBytes,
      padBlock: padBlock,
    );
  }

  static Future<TelemetrySnapshot?> decryptWithActiveConfig(
    String encoded,
  ) async {
    final cfg = RemoteChannelConfig.activeConfig();
    if (cfg == null || !cfg.hasTelemetry) return null;
    return TelemetryCodec.decryptEnvelope(
      encoded,
      keyBytes: cfg.symmetricKeyBytes,
    );
  }

  /// 拉取并解密主通道远端配置；未配置或失败返回 null（绝不抛异常）。
  static Future<TelemetrySnapshot?> fetchTelemetry({
    Dio? dio,
    bool force = false,
  }) {
    final cfg = RemoteChannelConfig.activeConfig();
    if (cfg == null || !cfg.hasTelemetry) {
      return Future<TelemetrySnapshot?>.value(null);
    }
    if (dio != null) {
      return _loadTelemetry(cfg, dio: dio, useCache: false);
    }
    final cached = _cached;
    final cachedAt = _cachedAt;
    if (!force &&
        cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _cacheTtl) {
      return Future<TelemetrySnapshot?>.value(cached);
    }
    final running = _inFlight;
    if (running != null) return running;
    final future = _loadTelemetry(cfg, useCache: true);
    _inFlight = future;
    return future.whenComplete(() => _inFlight = null);
  }

  static Future<TelemetrySnapshot?> _loadTelemetry(
    ChannelEndpointConfig cfg, {
    Dio? dio,
    required bool useCache,
  }) async {
    final client = dio ?? _createDio();
    try {
      final response = await client.get<dynamic>(
        cfg.telemetryUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: _timeout,
          sendTimeout: _timeout,
          validateStatus: (_) => true,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        _logger.info('主配置通道暂不可用（HTTP $status）');
        return null;
      }
      final body = (response.data ?? '').toString();
      final snapshot = await TelemetryCodec.decryptEnvelope(
        body,
        keyBytes: cfg.symmetricKeyBytes,
      );
      if (snapshot == null) {
        _logger.warning('主配置通道内容校验未通过');
        return null;
      }
      if (useCache) {
        _cached = snapshot;
        _cachedAt = DateTime.now();
      }
      return snapshot;
    } catch (e) {
      _logger.info('主配置通道读取失败：$e');
      return null;
    } finally {
      if (dio == null) {
        client.close();
      }
    }
  }

  /// 拉取主通道更新元数据；未配置或失败返回 null。
  static Future<Map<String, dynamic>?> fetchLatestManifest({Dio? dio}) async {
    final cfg = RemoteChannelConfig.activeConfig();
    if (cfg == null || !cfg.hasLatest) {
      return null;
    }
    final client = dio ?? _createDio();
    try {
      final response = await client.get<dynamic>(
        cfg.latestUrl,
        options: Options(
          responseType: ResponseType.plain,
          receiveTimeout: _timeout,
          sendTimeout: _timeout,
          validateStatus: (_) => true,
        ),
      );
      final status = response.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        _logger.info('主更新通道暂不可用（HTTP $status）');
        return null;
      }
      final raw = response.data;
      final decoded = raw is Map ? raw : jsonDecode((raw ?? '').toString());
      if (decoded is! Map) return null;
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    } catch (e) {
      _logger.info('主更新通道读取失败：$e');
      return null;
    } finally {
      if (dio == null) {
        client.close();
      }
    }
  }
}
