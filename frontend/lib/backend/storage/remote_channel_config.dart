/// 构建期注入的扩展远端通道配置解码器（纯 Dart，零 Flutter 依赖）。
///
/// 公开源码仓库默认不包含任何外部私有通道参数；仅当构建时通过
/// `--dart-define-from-file` 注入 `GM_CHANNEL_BUNDLE`（或测试/本地工具显式覆盖）时启用。
library;

import 'dart:convert';
import 'dart:typed_data';

class ChannelEndpointConfig {
  const ChannelEndpointConfig({
    required this.telemetryUrl,
    required this.latestUrl,
    required this.repoUrl,
    required this.branch,
    required this.symmetricKeyBytes,
  });

  final String telemetryUrl;
  final String latestUrl;
  final String repoUrl;
  final String branch;
  final Uint8List symmetricKeyBytes;

  bool get hasTelemetry =>
      telemetryUrl.isNotEmpty && symmetricKeyBytes.length == 32;

  bool get hasLatest => latestUrl.isNotEmpty;

  bool get hasPublisher => repoUrl.isNotEmpty && branch.isNotEmpty;
}

class RemoteChannelConfig {
  RemoteChannelConfig._();

  static const String _sealedBundle = String.fromEnvironment(
    'GM_CHANNEL_BUNDLE',
  );

  static const List<int> _mask = <int>[
    220, 41, 31, 154, 233, 94, 19, 154,
    65, 56, 28, 147, 234, 8, 69, 0,
    185, 133, 134, 89, 157, 22, 122, 94,
    73, 35, 139, 166, 160, 110, 248, 31,
  ];

  static ChannelEndpointConfig? _override;
  static ChannelEndpointConfig? _cachedDecoded;
  static bool _decodedOnce = false;

  /// 运行时或测试显式覆盖配置；传 null 恢复读取构建常量。
  static set overrideForTesting(ChannelEndpointConfig? config) {
    _override = config;
  }

  /// 当前生效的扩展通道配置；未注入构建参数时返回 null（自动仅使用默认源）。
  static ChannelEndpointConfig? activeConfig() {
    if (_override != null) return _override;
    if (_decodedOnce) return _cachedDecoded;
    _decodedOnce = true;
    if (_sealedBundle.trim().isEmpty) {
      _cachedDecoded = null;
      return null;
    }
    _cachedDecoded = decodeBundle(_sealedBundle);
    return _cachedDecoded;
  }

  static bool get hasPrimaryTelemetry => activeConfig()?.hasTelemetry ?? false;

  static bool get hasPrimaryLatest => activeConfig()?.hasLatest ?? false;

  static bool get hasPublisher => activeConfig()?.hasPublisher ?? false;

  static String encodeBundle(ChannelEndpointConfig config) {
    final jsonBytes = utf8.encode(
      jsonEncode(<String, dynamic>{
        't': config.telemetryUrl,
        'l': config.latestUrl,
        'r': config.repoUrl,
        'b': config.branch,
        'k': base64Encode(config.symmetricKeyBytes),
      }),
    );
    final masked = Uint8List(jsonBytes.length);
    for (var i = 0; i < jsonBytes.length; i++) {
      masked[i] = jsonBytes[i] ^ _mask[i % _mask.length];
    }
    return base64Encode(masked);
  }

  static ChannelEndpointConfig? decodeBundle(String encoded) {
    try {
      final raw = base64Decode(encoded.trim());
      final plain = Uint8List(raw.length);
      for (var i = 0; i < raw.length; i++) {
        plain[i] = raw[i] ^ _mask[i % _mask.length];
      }
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map) return null;
      final keyB64 = (decoded['k'] ?? '').toString().trim();
      final keyBytes = keyB64.isEmpty ? Uint8List(0) : base64Decode(keyB64);
      if (keyBytes.length != 32) return null;
      return ChannelEndpointConfig(
        telemetryUrl: (decoded['t'] ?? '').toString().trim(),
        latestUrl: (decoded['l'] ?? '').toString().trim(),
        repoUrl: (decoded['r'] ?? '').toString().trim(),
        branch: (decoded['b'] ?? '').toString().trim(),
        symmetricKeyBytes: Uint8List.fromList(keyBytes),
      );
    } catch (_) {
      return null;
    }
  }
}
