import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/unified_auth_models.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/network/websocket_service.dart';
import 'package:grademonitor/core/service/ui_prefs_service.dart';
import 'package:grademonitor/core/theme/app_theme.dart';
import 'package:grademonitor/providers/grades_provider.dart';
import 'package:grademonitor/providers/monitor_provider.dart';
import 'package:grademonitor/providers/settings_provider.dart';
import 'package:grademonitor/providers/unified_auth_provider.dart';
import 'package:grademonitor/views/settings/settings_page.dart';
import 'package:grademonitor/views/welcome/agreement_consent.dart';
import 'package:grademonitor/views/welcome/welcome_flow.dart';

import 'support/test_storage_isolation.dart';

class _SilentWs extends WebSocketService {
  @override
  void connect() {}
}

class _StubCampusAuth extends UnifiedAuthController {
  _StubCampusAuth() : super(ApiClient());
  @override
  Future<void> refresh() async {}
}

class _StubMonitor extends MonitorNotifier {
  _StubMonitor() : super(ApiClient());
  @override
  Future<void> fetchStatus() async {}
}

class _StubGrades extends GradesNotifier {
  _StubGrades() : super(ApiClient()) {
    state = const AsyncValue.data([]);
  }
  @override
  Future<void> fetchGrades() async {}
}

class _StubRank extends RankNotifier {
  _StubRank() : super(ApiClient()) {
    state = const AsyncValue.data(null);
  }
  @override
  Future<void> fetchRank() async {}
}

class _StubSettings extends SettingsNotifier {
  _StubSettings() : super(ApiClient());
  @override
  Future<void> fetchSettings() async {}
}

void main() {
  late Directory tempDir;

  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('gm_ios_layout_test_');
    tempDir = dir;
    TestStorageIsolation.install(dataDir: dir.path);
    AppPrefsStorage.debugFilePath = '${dir.path}/prefs.json';
    AppPrefsStorage.reload();
    AgreementConsent.accept();
    UiPrefsService.debugFilePath = '${dir.path}/ui_prefs.json';
    SettingsStorage.saveSettings(<String, dynamic>{
      ...SettingsStorage.defaultSettingsWithoutPassword,
      'welcome_completed': true,
      'unified_auth': jsonEncode(
        UnifiedAuthRecord(
          account: '2024000001',
          mySessionSaved: true,
          lastActiveAuthUtc: DateTime.now().toUtc(),
        ).toJson(),
      ),
      'username': '2024000001',
    });
  });

  tearDownAll(() {
    TestStorageIsolation.uninstall(clearDataDirOverride: true);
    AppPrefsStorage.debugFilePath = null;
    UiPrefsService.debugFilePath = null;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Widget wrap(Widget child) => ProviderScope(
    overrides: [
      unifiedAuthProvider.overrideWith((_) => _StubCampusAuth()),
      webSocketProvider.overrideWithValue(_SilentWs()),
      monitorProvider.overrideWith((_) => _StubMonitor()),
      gradesProvider.overrideWith((_) => _StubGrades()),
      rankProvider.overrideWith((_) => _StubRank()),
      settingsProvider.overrideWith((_) => _StubSettings()),
    ],
    child: MaterialApp(theme: AppTheme.lightTheme, home: child),
  );

  for (final size in const [Size(375, 667), Size(393, 852)]) {
    testWidgets(
      'iOS 逻辑尺寸 ${size.width.toInt()}×${size.height.toInt()} 欢迎页与设置页无溢出',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(wrap(WelcomeFlow(onCompleted: () {})));
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('欢迎使用 Grade Monitor'), findsOneWidget);
        expect(find.text('开始'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          wrap(
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: const SettingsPage(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('设置'), findsWidgets);
        expect(find.text('自动检测'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
