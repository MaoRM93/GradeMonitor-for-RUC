/// 自动化测试专用存储隔离辅助工具。
///
/// 在测试 `setUp` 中调用 [install]，在 `tearDown` 中调用 [uninstall]，
/// 确保测试永不访问 macOS Keychain、Windows DPAPI、Android Keystore 或正式文件目录。
library;

import 'package:grademonitor/backend/auth/session_store.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/credentials_storage.dart';

class TestStorageIsolation {
  TestStorageIsolation._();

  static InMemoryCredentialsBackend? credentials;
  static InMemorySessionBackend? sessions;

  /// 安装纯内存凭据与会话后端，并禁止访问正式系统安全存储。
  static void install({String? dataDir}) {
    final creds = InMemoryCredentialsBackend();
    final sess = InMemorySessionBackend();
    credentials = creds;
    sessions = sess;
    if (dataDir != null) {
      CacheStorage.testDataDirOverride = dataDir;
      CacheStorage.resetDataDirCache();
    }
    CredentialsStorage.resetMemoryCache();
    CredentialsStorage.blockRealStorage = true;
    CredentialsStorage.testBackendOverride = creds;
    SessionStore.resetMemoryCache();
    SessionStore.testBackendOverride = sess;
  }

  /// 清理测试隔离状态与内存缓存。
  static void uninstall({bool clearDataDirOverride = false}) {
    CredentialsStorage.resetTestOverrides();
    SessionStore.resetTestOverrides();
    credentials = null;
    sessions = null;
    if (clearDataDirOverride) {
      CacheStorage.testDataDirOverride = null;
      CacheStorage.resetDataDirCache();
    }
  }
}
