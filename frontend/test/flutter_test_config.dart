import 'dart:async';

import 'package:grademonitor/backend/storage/credentials_storage.dart';

/// 全局测试启动钩子：默认禁止任何测试访问正式系统安全存储。
///
/// 即使新建测试未显式调用 `TestStorageIsolation.install()`，
/// 也会在读写正式钥匙串 / DPAPI / Keystore 前直接抛出 [StateError]。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  CredentialsStorage.blockRealStorage = true;
  await testMain();
}
