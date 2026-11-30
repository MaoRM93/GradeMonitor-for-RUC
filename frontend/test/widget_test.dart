import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grademonitor/backend/local_backend.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/core/network/websocket_service.dart';
import 'package:grademonitor/core/service/update_service.dart';
import 'package:grademonitor/main.dart';
import 'package:grademonitor/providers/monitor_provider.dart';

/// 测试替身：不真正订阅事件流。
class _SilentWebSocketService extends WebSocketService {
  @override
  void connect() {}
}

void main() {
  testWidgets('App renders without error', (WidgetTester tester) async {
    // 隔离临时数据目录，避免测试读写本机真实数据目录
    final tempDir = Directory.systemTemp.createTempSync('gm_widget_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    LocalBackend.instance.resetForTest();

    addTearDown(() {
      UpdateService().cancelTimers();
      CacheStorage.testDataDirOverride = null;
      CacheStorage.resetDataDirCache();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          webSocketProvider.overrideWithValue(_SilentWebSocketService()),
        ],
        child: const GradeMonitorApp(),
      ),
    );
    // 进程内 Dart 后端会立即返回 200 并渲染欢迎页（含持续动画），
    // 使用有限步进 pump 而非无限等待的 pumpAndSettle。
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    expect(find.byType(GradeMonitorApp), findsOneWidget);
  });
}
