/// 开发机签名密钥访问层。
///
/// 1:1 移植自 `backend/storage/signing_keys.py`：
/// - 私钥只保存在 macOS 钥匙串（`service=GradeMonitorSigning`），经由开发机
///   `keychain_secret` 辅助程序读取，绝不回退到应用支持目录或普通文件。
/// - 更新/通知签名与远程控制签名严格使用两枚不同的 Ed25519 私钥。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'signing_key_loader.dart';

/// 开发机 Ed25519 签名密钥存储与解析。
class SigningKeysStorage {
  SigningKeysStorage._();

  static const String keychainService = SigningKeyLoader.keychainService;
  static const String controlKeySecret = SigningKeyLoader.controlKeySecret;
  static const String releaseKeySecret = SigningKeyLoader.releaseKeySecret;

  /// 专用于远程功能控制的独立 Ed25519 私钥。
  static Future<SimpleKeyPair> controlPrivateKey() =>
      SigningKeyLoader.controlPrivateKey();

  /// 专用于更新包与通知签名的 Ed25519 私钥。
  static Future<SimpleKeyPair> releasePrivateKey() =>
      SigningKeyLoader.releasePrivateKey();

  /// 仅开发机初始化时写入；通过 stdin 交给 `keychain_secret`，不经过 argv。
  static Future<void> storeDeveloperKey(String secretName, String pem) async {
    await SigningKeyLoader.runKeychain(
      'write',
      secretName,
      data: Uint8List.fromList(utf8.encode(pem)),
    );
  }

  /// 解析 PKCS#8 PEM 格式的 Ed25519 私钥，提取 32 字节 seed。
  static Uint8List parsePkcs8Ed25519Seed(String pem) =>
      SigningKeyLoader.parsePkcs8Ed25519Seed(pem);
}
