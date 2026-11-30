/// 纯 Dart 开发机钥匙串签名私钥读取与 PKCS#8 Ed25519 解析（零 Flutter 依赖）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

class SigningKeyLoader {
  SigningKeyLoader._();

  static const String keychainService = 'GradeMonitorSigning';
  static const String controlKeySecret = 'control-signing-ed25519-v2';
  static const String releaseKeySecret = 'release-signing-ed25519-v2';
  static const Duration _keychainTimeout = Duration(seconds: 60);
  static const List<int> _ed25519OidBytes = <int>[0x2B, 0x65, 0x70];

  static Future<SimpleKeyPair> controlPrivateKey() =>
      loadEd25519(controlKeySecret);

  static Future<SimpleKeyPair> releasePrivateKey() =>
      loadEd25519(releaseKeySecret);

  static String? findKeychainHelper() {
    final envHelper = Platform.environment['GRADEMONITOR_KEYCHAIN_HELPER'];
    if (envHelper != null && envHelper.isNotEmpty) {
      if (File(envHelper).existsSync()) return envHelper;
    }

    final roots = <Directory>[Directory.current];
    try {
      roots.add(File(Platform.resolvedExecutable).parent);
    } catch (_) {}

    const relativeCandidates = <String>[
      'backend/bin/keychain_secret',
      'bin/keychain_secret',
      'Resources/backend/bin/keychain_secret',
    ];

    for (final start in roots) {
      var dir = start;
      for (var i = 0; i < 8; i++) {
        for (final rel in relativeCandidates) {
          final candidate = File(p.join(dir.path, rel));
          if (candidate.existsSync()) {
            return candidate.path;
          }
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    }
    return null;
  }

  static Future<Uint8List> runKeychain(
    String operation,
    String account, {
    Uint8List? data,
  }) async {
    final helperPath = findKeychainHelper();
    if (helperPath == null || !File(helperPath).existsSync()) {
      throw const FileSystemException(
        '缺少开发机钥匙串辅助程序，请重新安装开发者工具。',
      );
    }

    final process = await Process.start(
      helperPath,
      <String>[operation, keychainService, account],
    );

    if (data != null) {
      process.stdin.add(data);
    }
    await process.stdin.close();

    final stdoutFuture = _collectBytes(process.stdout);
    final stderrFuture = _collectBytes(process.stderr);

    final exitCode = await process.exitCode.timeout(
      _keychainTimeout,
      onTimeout: () {
        process.kill();
        throw TimeoutException('读取开发机钥匙串超时', _keychainTimeout);
      },
    );

    final stdoutBytes = await stdoutFuture;
    final stderrBytes = await stderrFuture;

    if (exitCode != 0) {
      final message = utf8.decode(stderrBytes, allowMalformed: true).trim();
      throw FileSystemException(
        message.isNotEmpty ? message : '开发机钥匙串中缺少签名密钥',
      );
    }
    return stdoutBytes;
  }

  static Future<SimpleKeyPair> loadEd25519(String secretName) async {
    final pemBytes = await runKeychain('read', secretName);
    final pemText = utf8.decode(pemBytes);
    final seed = parsePkcs8Ed25519Seed(pemText);

    final algorithm = Ed25519();
    final generated = await algorithm.newKeyPairFromSeed(seed);
    final publicKey = await generated.extractPublicKey();
    return SimpleKeyPairData(
      seed,
      publicKey: publicKey,
      type: KeyPairType.ed25519,
    );
  }

  /// 解析 PKCS#8 PEM 格式的 Ed25519 私钥，提取 32 字节 seed。
  static Uint8List parsePkcs8Ed25519Seed(String pem) {
    final lines = pem
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('-----'))
        .join();
    if (lines.isEmpty) {
      throw const FormatException('PEM 私钥内容为空');
    }
    final der = base64.decode(lines);

    final outer = _readTlv(der, 0, expectedTag: 0x30);
    var offset = outer.valueOffset;
    final outerEnd = outer.endOffset;

    final version = _readTlv(der, offset, expectedTag: 0x02);
    offset = version.endOffset;

    final algSeq = _readTlv(der, offset, expectedTag: 0x30);
    offset = algSeq.endOffset;

    final oid = _readTlv(der, algSeq.valueOffset, expectedTag: 0x06);
    if (oid.length != _ed25519OidBytes.length) {
      throw const FormatException('钥匙串中的签名密钥不是 Ed25519 私钥');
    }
    for (var i = 0; i < _ed25519OidBytes.length; i++) {
      if (der[oid.valueOffset + i] != _ed25519OidBytes[i]) {
        throw const FormatException('钥匙串中的签名密钥不是 Ed25519 私钥');
      }
    }

    if (offset >= outerEnd) {
      throw const FormatException('PKCS#8 私钥缺少 privateKey 字段');
    }

    final privOctet = _readTlv(der, offset, expectedTag: 0x04);
    final inner = _readTlv(der, privOctet.valueOffset, expectedTag: 0x04);
    if (inner.length != 32) {
      throw FormatException(
        'Ed25519 私钥 seed 长度异常（期望 32 字节，实际 ${inner.length} 字节）',
      );
    }

    return Uint8List.fromList(
      der.sublist(inner.valueOffset, inner.valueOffset + 32),
    );
  }

  static Future<Uint8List> _collectBytes(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static _Asn1Tlv _readTlv(
    Uint8List bytes,
    int offset, {
    required int expectedTag,
  }) {
    if (offset + 2 > bytes.length) {
      throw const FormatException('无效的 ASN.1 DER 数据：长度不足');
    }
    final tag = bytes[offset];
    if (tag != expectedTag) {
      throw FormatException(
        '无效的 ASN.1 标签：期望 0x${expectedTag.toRadixString(16)}，'
        '实际 0x${tag.toRadixString(16)}',
      );
    }
    var pos = offset + 1;
    final firstLen = bytes[pos++];
    int length;
    if ((firstLen & 0x80) == 0) {
      length = firstLen;
    } else {
      final numBytes = firstLen & 0x7F;
      if (numBytes == 0 || numBytes > 4 || pos + numBytes > bytes.length) {
        throw const FormatException('无效的 ASN.1 长度编码');
      }
      length = 0;
      for (var i = 0; i < numBytes; i++) {
        length = (length << 8) | bytes[pos++];
      }
    }
    final end = pos + length;
    if (end > bytes.length) {
      throw const FormatException('无效的 ASN.1 DER 数据：越界');
    }
    return _Asn1Tlv(valueOffset: pos, length: length, endOffset: end);
  }
}

class _Asn1Tlv {
  const _Asn1Tlv({
    required this.valueOffset,
    required this.length,
    required this.endOffset,
  });

  final int valueOffset;
  final int length;
  final int endOffset;
}
