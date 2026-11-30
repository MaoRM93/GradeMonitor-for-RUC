/// 纯 Dart 远端状态密文编解码器（零 Flutter 依赖）。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// 密文包内的单条远程通知。
class TelemetryNotice {
  const TelemetryNotice({
    required this.kind,
    required this.tag,
    required this.title,
    required this.body,
  });

  /// `red` / `blue` / `broadcast` / `disable114`
  final String kind;
  final String tag;
  final String title;

  /// 包含 Markdown 正文与 `gm-notice-v1` 签名块的完整原文。
  final String body;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'kind': kind,
    'tag': tag,
    'title': title,
    'body': body,
  };

  static TelemetryNotice? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = (raw['kind'] ?? '').toString().trim();
    final tag = (raw['tag'] ?? '').toString().trim();
    final title = (raw['title'] ?? '').toString().trim();
    final body = (raw['body'] ?? '').toString();
    if (kind.isEmpty || tag.isEmpty || body.trim().isEmpty) {
      return null;
    }
    return TelemetryNotice(kind: kind, tag: tag, title: title, body: body);
  }
}

/// 解密后的远端状态快照。
class TelemetrySnapshot {
  const TelemetrySnapshot({
    required this.updatedAt,
    required this.gatesBlock,
    required this.notices,
  });

  final String updatedAt;

  /// `gm-gates-v1` 围栏块或裸块文本；为空表示暂未下发远端开关块。
  final String gatesBlock;

  /// 当前生效的远程通知列表（仍需调用方逐条验证 `gm-notice-v1` 签名）。
  final List<TelemetryNotice> notices;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schema': TelemetryCodec.telemetrySchema,
    'updated_at': updatedAt,
    'gates_block': gatesBlock,
    'notices': notices.map((n) => n.toJson()).toList(),
  };
}

/// `GMTC1`（AES-256-GCM + 定长空格填充）编解码器。
class TelemetryCodec {
  TelemetryCodec._();

  static const String telemetrySchema = 'gm-telemetry-v1';
  static const String latestSchema = 'gm-latest-v1';

  static const List<int> _magic = <int>[0x47, 0x4D, 0x54, 0x43, 0x31]; // GMTC1
  static const int _nonceLen = 12;
  static const int _macLen = 16;
  static const int defaultPadBlock = 4096;

  /// 将 [snapshot] 序列化、定长空格填充后使用 [keyBytes] 做 AES-256-GCM 加密并 Base64 编码。
  static Future<String> encryptSnapshot(
    TelemetrySnapshot snapshot, {
    required List<int> keyBytes,
    int padBlock = defaultPadBlock,
  }) async {
    if (keyBytes.length != 32) {
      throw ArgumentError('对称密钥长度必须为 32 字节');
    }
    final jsonBytes = utf8.encode(jsonEncode(snapshot.toJson()));
    final targetLen = padBlock <= 0
        ? jsonBytes.length
        : ((jsonBytes.length + padBlock - 1) ~/ padBlock) * padBlock;
    final padded = Uint8List(targetLen > 0 ? targetLen : padBlock);
    padded.setRange(0, jsonBytes.length, jsonBytes);
    for (var i = jsonBytes.length; i < padded.length; i++) {
      padded[i] = 0x20;
    }

    final rng = Random.secure();
    final nonce = Uint8List.fromList(
      List<int>.generate(_nonceLen, (_) => rng.nextInt(256)),
    );

    final aesGcm = AesGcm.with256bits();
    final box = await aesGcm.encrypt(
      padded,
      secretKey: SecretKey(keyBytes),
      nonce: nonce,
      aad: _magic,
    );

    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return base64Encode(out.toBytes());
  }

  /// 解密 `GMTC1` Base64 密文并解析为 [TelemetrySnapshot]；任何校验失败返回 null。
  static Future<TelemetrySnapshot?> decryptEnvelope(
    String encoded, {
    required List<int> keyBytes,
  }) async {
    if (keyBytes.length != 32) return null;
    final trimmed = encoded.replaceAll(RegExp(r'\s+'), '');
    if (trimmed.isEmpty) return null;

    Uint8List raw;
    try {
      raw = base64Decode(trimmed);
    } catch (_) {
      return null;
    }

    const headerLen = 5 + _nonceLen;
    if (raw.length < headerLen + _macLen + 2) {
      return null;
    }
    for (var i = 0; i < _magic.length; i++) {
      if (raw[i] != _magic[i]) return null;
    }

    final nonce = raw.sublist(5, headerLen);
    final cipherEnd = raw.length - _macLen;
    final cipherText = raw.sublist(headerLen, cipherEnd);
    final macBytes = raw.sublist(cipherEnd);

    Uint8List plain;
    try {
      final aesGcm = AesGcm.with256bits();
      final decrypted = await aesGcm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: SecretKey(keyBytes),
        aad: _magic,
      );
      plain = Uint8List.fromList(decrypted);
    } catch (_) {
      return null;
    }

    try {
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map) return null;
      if (decoded['schema']?.toString() != telemetrySchema) return null;

      final updatedAt = (decoded['updated_at'] ?? '').toString().trim();
      final gatesBlock = (decoded['gates_block'] ?? '').toString();
      final notices = <TelemetryNotice>[];
      final rawNotices = decoded['notices'];
      if (rawNotices is List) {
        for (final item in rawNotices) {
          final parsed = TelemetryNotice.fromJson(item);
          if (parsed != null) notices.add(parsed);
        }
      }
      return TelemetrySnapshot(
        updatedAt: updatedAt,
        gatesBlock: gatesBlock,
        notices: notices,
      );
    } catch (_) {
      return null;
    }
  }
}
