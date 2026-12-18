import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:grademonitor/core/logger/app_logger.dart';

import '../storage/cache_storage.dart';
import '../storage/feature_gates_storage.dart';
import '../storage/settings_storage.dart';

/// 成绩变动的可选移动端通知转发器（Bark / MeoW / ntfy）。
class ForwarderService {
  ForwarderService._();

  static final AppLogger _logger = AppLogger('forwarder_service');
  static const Duration _requestTimeout = Duration(seconds: 10);

  static const Map<String, Map<String, dynamic>> defaultConfig =
      <String, Map<String, dynamic>>{
    'bark': <String, dynamic>{'enabled': false, 'url': ''},
    'meow': <String, dynamic>{'enabled': false, 'nickname': ''},
    'ntfy': <String, dynamic>{
      'enabled': false,
      'server': 'https://ntfy.sh',
      'topic': '',
    },
  };

  /// 功能组编号 → 通道名；任一通道被远程关闭即静默跳过。
  static const Map<String, String> _channelGates = <String, String>{
    'bark': 'Flag-1030',
    'meow': 'Flag-1031',
    'ntfy': 'Flag-1032',
  };

  static const Set<String> _secretKeys = <String>{'url', 'nickname', 'topic'};

  static String get _filePath =>
      CacheStorage.getDataFilePath('notification_forwarders.json');

  static Map<String, Map<String, dynamic>> _config() {
    Map<String, dynamic> raw = <String, dynamic>{};
    try {
      final file = File(_filePath);
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          raw = decoded;
        }
      }
    } catch (_) {
      raw = <String, dynamic>{};
    }

    final result = <String, Map<String, dynamic>>{
      for (final entry in defaultConfig.entries)
        entry.key: Map<String, dynamic>.from(entry.value),
    };

    for (final entry in result.entries) {
      final channelRaw = raw[entry.key];
      if (channelRaw is Map) {
        for (final key in entry.value.keys) {
          if (channelRaw.containsKey(key)) {
            entry.value[key] = channelRaw[key];
          }
        }
      }
    }
    return result;
  }

  /// 返回配置状态，供不需要编辑凭据的调用方使用。
  static Map<String, dynamic> publicConfig() {
    final cfg = _config();
    final bark = cfg['bark']!;
    final meow = cfg['meow']!;
    final ntfy = cfg['ntfy']!;
    return <String, dynamic>{
      'bark': <String, dynamic>{
        'enabled': bark['enabled'] == true,
        'configured': (bark['url'] ?? '').toString().isNotEmpty,
      },
      'meow': <String, dynamic>{
        'enabled': meow['enabled'] == true,
        'configured': (meow['nickname'] ?? '').toString().isNotEmpty,
      },
      'ntfy': <String, dynamic>{
        'enabled': ntfy['enabled'] == true,
        'configured': (ntfy['topic'] ?? '').toString().isNotEmpty,
        'server': (ntfy['server'] ?? 'https://ntfy.sh').toString(),
      },
    };
  }

  /// 返回本机 UI 重启后回填所需的完整配置。
  static Map<String, dynamic> clientConfig() => _config();

  /// 保存转发器配置；空的密钥字段表示保持原值。
  static Map<String, dynamic> saveConfig(Map<String, dynamic> incoming) {
    final current = _config();
    for (final channel in current.keys) {
      final value = incoming[channel];
      if (value is! Map) continue;
      final target = current[channel]!;
      for (final key in target.keys) {
        if (!value.containsKey(key)) continue;
        final newVal = value[key];
        if (_secretKeys.contains(key) && newVal == '') {
          continue;
        }
        target[key] = newVal;
      }
    }
    CacheStorage.atomicWriteJson(_filePath, current);
    return publicConfig();
  }

  /// 读取转发配置并剔除被功能组下线或 view 模式下禁用的通道。
  static Map<String, Map<String, dynamic>> _enabledConfig() {
    final cfg = _config();
    var viewOnly = false;
    try {
      viewOnly = (SettingsStorage.loadSettings()['work_mode'] ?? 'full') == 'view';
    } catch (_) {
      viewOnly = false;
    }

    for (final entry in _channelGates.entries) {
      final channel = entry.key;
      final gid = entry.value;
      if (cfg.containsKey(channel) &&
          (viewOnly || !FeatureGatesStorage.gateEnabled(gid))) {
        cfg[channel] = <String, dynamic>{
          ...cfg[channel]!,
          'enabled': false,
        };
      }
    }
    return cfg;
  }

  /// 向各已启用通道投递同一条通知。
  static Future<Map<String, String>> _sendChannels(
    Map<String, Map<String, dynamic>> cfg,
    String title,
    String message, {
    String? ntfyMessage,
    String category = '成绩',
  }) async {
    final results = <String, String>{};
    final dio = Dio(
      BaseOptions(
        connectTimeout: _requestTimeout,
        receiveTimeout: _requestTimeout,
        sendTimeout: _requestTimeout,
        validateStatus: (_) => true,
      ),
    );

    try {
      final bark = cfg['bark']!;
      final barkUrl = (bark['url'] ?? '').toString().trim();
      if (bark['enabled'] == true && barkUrl.isNotEmpty) {
        try {
          final endpoint = barkUrl.replaceFirst(RegExp(r'/+$'), '');
          final r = await dio.post<dynamic>(
            endpoint,
            data: <String, dynamic>{
              'title': title,
              'body': message,
              'group': 'GradeMonitor',
            },
          );
          final code = r.statusCode ?? 0;
          results['bark'] =
              (code >= 200 && code < 400) ? '成功' : 'HTTP $code';
        } catch (e) {
          results['bark'] = '失败：$e';
        }
      }

      final meow = cfg['meow']!;
      final nickname = (meow['nickname'] ?? '').toString();
      if (meow['enabled'] == true && nickname.isNotEmpty) {
        try {
          final url =
              'https://api.chuckfang.com/${Uri.encodeComponent(nickname)}';
          final r = await dio.post<dynamic>(
            url,
            data: <String, dynamic>{
              'title': title,
              'msg': message,
              'category': category,
            },
          );
          final code = r.statusCode ?? 0;
          dynamic body = r.data;
          if (body is String) {
            try {
              body = jsonDecode(body);
            } catch (_) {}
          }
          final statusOk = body is Map && body['status'] == 200;
          results['meow'] =
              (code >= 200 && code < 400 && statusOk) ? '成功' : '服务拒绝请求';
        } catch (e) {
          results['meow'] = '失败：$e';
        }
      }

      final ntfy = cfg['ntfy']!;
      final topic = (ntfy['topic'] ?? '').toString().trim();
      if (ntfy['enabled'] == true && topic.isNotEmpty) {
        try {
          final rawServer = (ntfy['server'] ?? '').toString().trim();
          final base = (rawServer.isEmpty ? 'https://ntfy.sh' : rawServer)
              .replaceFirst(RegExp(r'/+$'), '');
          final endpoint = '$base/${Uri.encodeComponent(topic)}';
          final bodyText =
              (ntfyMessage != null && ntfyMessage.isNotEmpty)
                  ? ntfyMessage
                  : message;
          final r = await dio.post<dynamic>(
            endpoint,
            data: utf8.encode(bodyText),
            options: Options(
              headers: <String, String>{
                'Content-Type': 'text/plain; charset=utf-8',
                'Accept': 'application/json',
              },
            ),
          );
          final code = r.statusCode ?? 0;
          results['ntfy'] =
              (code >= 200 && code < 400) ? '成功' : 'HTTP $code';
        } catch (e) {
          results['ntfy'] = '失败：$e';
        }
      }
    } finally {
      dio.close();
    }

    return results;
  }

  /// 测试钩子：覆盖真实网络转发，便于单元测试验证按渠道追踪与重试。
  @visibleForTesting
  static Future<Map<String, bool>> Function(
    String title,
    String message, {
    String? ntfyMessage,
    String category,
    Set<String>? onlyChannels,
  })? testSendHook;

  /// 返回当前已启用且已配置凭据的转发通道集合（已考虑 view 模式与远程开关）。
  static Set<String> enabledConfiguredChannels() {
    final cfg = _enabledConfig();
    final out = <String>{};
    final bark = cfg['bark']!;
    if (bark['enabled'] == true &&
        (bark['url'] ?? '').toString().trim().isNotEmpty) {
      out.add('bark');
    }
    final meow = cfg['meow']!;
    if (meow['enabled'] == true &&
        (meow['nickname'] ?? '').toString().trim().isNotEmpty) {
      out.add('meow');
    }
    final ntfy = cfg['ntfy']!;
    if (ntfy['enabled'] == true &&
        (ntfy['topic'] ?? '').toString().trim().isNotEmpty) {
      out.add('ntfy');
    }
    return out;
  }

  /// 向指定或全部已启用通道投递通知，并返回各通道是否成功。
  static Future<Map<String, bool>> sendWithResult(
    String title,
    String message, {
    String? ntfyMessage,
    String category = '成绩',
    Set<String>? onlyChannels,
  }) async {
    final hook = testSendHook;
    if (hook != null) {
      return hook(
        title,
        message,
        ntfyMessage: ntfyMessage,
        category: category,
        onlyChannels: onlyChannels,
      );
    }
    final cfg = _enabledConfig();
    if (onlyChannels != null) {
      for (final ch in cfg.keys) {
        if (!onlyChannels.contains(ch)) {
          cfg[ch] = <String, dynamic>{...cfg[ch]!, 'enabled': false};
        }
      }
    }
    final raw = await _sendChannels(
      cfg,
      title,
      message,
      ntfyMessage: ntfyMessage,
      category: category,
    );
    return <String, bool>{
      for (final entry in raw.entries) entry.key: entry.value == '成功',
    };
  }

  /// 异步触发移动端转发（不阻塞监控循环；网络异常不影响本机通知）。
  static void send(
    String title,
    String message, {
    String? ntfyMessage,
  }) {
    unawaited(_forwardAsync(title, message, ntfyMessage: ntfyMessage));
  }

  /// 与 Python `forward_notification` 同名的语义别名。
  static void forwardNotification(
    String title,
    String message, {
    String? ntfyMessage,
  }) {
    send(title, message, ntfyMessage: ntfyMessage);
  }

  static Future<void> _forwardAsync(
    String title,
    String message, {
    String? ntfyMessage,
  }) async {
    try {
      final results = await _sendChannels(
        _enabledConfig(),
        title,
        message,
        ntfyMessage: ntfyMessage,
      );
      if (results.isNotEmpty) {
        _logger.info('移动端通知转发结果: $results');
      }
    } catch (e) {
      _logger.warning('移动端通知转发失败: $e');
    }
  }

  /// 测试单个转发通道。
  static Future<Map<String, dynamic>> testForwarder(String channel) async {
    final gid = _channelGates[channel];
    if (gid != null && !FeatureGatesStorage.gateEnabled(gid)) {
      return <String, dynamic>{'success': false, 'message': '该通道当前不可用'};
    }
    final cfg = _config();
    if (!cfg.containsKey(channel)) {
      return <String, dynamic>{'success': false, 'message': '未知通道'};
    }
    for (final name in cfg.keys) {
      cfg[name]!['enabled'] = name == channel;
    }

    final ntfyTest = channel == 'ntfy'
        ? '示例课程名/绩：4.0/平：99/末：99/总：99/班：1/年：1'
        : null;

    final result = await _sendChannels(
      cfg,
      'GradeMonitor 测试通知',
      '测试成功后，成绩或排名更新会通过此通道发送到你的设备。',
      ntfyMessage: ntfyTest,
    );
    final text = result[channel] ?? '该通道尚未配置';
    return <String, dynamic>{'success': text == '成功', 'message': text};
  }
}
