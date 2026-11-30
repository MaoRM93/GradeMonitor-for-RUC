/// 扩展远端通道发布器（集成系统凭据存储与进程缓存失效）。
library;

import 'dart:io';

import '../storage/credentials_storage.dart';
import '../storage/telemetry_channel.dart';
import 'mirror_git_client.dart';

export 'mirror_git_client.dart' show MirrorPublishException;

class MirrorPublisher {
  MirrorPublisher._();

  static const String tokenSecret = 'mirror-publish-token';

  static String loadToken([String? overrideToken]) {
    final override = (overrideToken ?? '').trim();
    if (override.isNotEmpty) return override;
    final stored = (CredentialsStorage.loadSecret(tokenSecret) ?? '').trim();
    if (stored.isNotEmpty) return stored;
    return (Platform.environment['GM_MIRROR_TOKEN'] ?? '').trim();
  }

  static bool saveToken(String token) {
    final clean = token.trim();
    if (clean.isEmpty) {
      CredentialsStorage.clearSecret(tokenSecret);
      return true;
    }
    return CredentialsStorage.saveSecret(tokenSecret, clean);
  }

  static String _telemetryFileName(ChannelEndpointConfig cfg) {
    final segs = Uri.tryParse(cfg.telemetryUrl)?.pathSegments ?? const <String>[];
    return segs.isNotEmpty && segs.last.isNotEmpty ? segs.last : 'state.dat';
  }

  static Future<void> pushTelemetry({
    required String token,
    required String encryptedPayload,
  }) async {
    final cfg = RemoteChannelConfig.activeConfig();
    if (cfg == null || !cfg.hasPublisher) {
      throw const MirrorPublishException('当前构建未配置扩展发布通道');
    }
    final fileName = _telemetryFileName(cfg);
    await MirrorGitClient.pushFiles(
      token: token,
      repoUrl: cfg.repoUrl,
      branch: cfg.branch,
      files: <String, String>{fileName: encryptedPayload},
    );
    TelemetryChannel.clearCacheForTesting();
  }
}
