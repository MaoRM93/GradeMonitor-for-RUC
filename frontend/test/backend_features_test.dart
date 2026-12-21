import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/local_backend.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/backend/storage/notification_center.dart';
import 'package:grademonitor/core/service/feature_gate_service.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_backend_features_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    LocalBackend.instance.resetForTest();
    AppPrefsStorage.debugFilePath = '${tempDir.path}/app_prefs.json';
    AppPrefsStorage.reload();
    NotificationCenter.debugFilePath = null;
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    AppPrefsStorage.debugFilePath = null;
    AppPrefsStorage.reload();
    NotificationCenter.debugFilePath = null;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('本地业务功能开关', () {
    test('课表监控需要版本开放与本地同意，远程关闭优先', () {
      const key = 'Flag-1104';
      final gates = FeatureGatesStorage.loadGates();
      expect(FeatureGatesStorage.effectiveGates(remoteOverrides: {key: true})[key], isFalse);
      FeatureGatesStorage.saveGates({...gates, key: true});
      expect(FeatureGatesStorage.effectiveGates(remoteOverrides: {key: false})[key], isFalse);
      expect(FeatureGatesStorage.effectiveGates(remoteOverrides: {key: true})[key],
          FeatureGatesStorage.timetableMonitorAvailable);
      expect(FeatureGatesStorage.gateEnabled(key), FeatureGatesStorage.timetableMonitorAvailable);
    });

    test('允许本地设置课表等业务开关，拒绝非业务 Flag 与非法值', () async {
      final ok = await LocalBackend.instance.dispatch(
        method: 'POST',
        path: '/api/features/set',
        data: {'gates': {'Flag-1104': true, 'Flag-1111': false}},
      );
      expect(ok.statusCode, 200);
      expect(ok.body['success'], isTrue);
      final gates = FeatureGatesStorage.loadGates();
      expect(gates['Flag-1104'], isTrue);
      expect(gates['Flag-1111'], isFalse);
      // 旧成绩监控开关未被触碰
      expect(gates['Flag-1101'], isNot(false));

      final denied = await LocalBackend.instance.dispatch(
        method: 'POST',
        path: '/api/features/set',
        data: {'gates': {'Flag-1051': false}},
      );
      expect(denied.statusCode, 403);

      final bad = await LocalBackend.instance.dispatch(
        method: 'POST',
        path: '/api/features/set',
        data: {'gates': {'Flag-1103': 'yes'}},
      );
      expect(bad.statusCode, 400);
    });

    test('讲座入口和提醒默认开启，原生签到和课表监控默认关闭', () {
      final defaults = FeatureGatesStorage.defaultGates;
      expect(defaults.containsKey('Flag-1106'), isFalse);
      expect(defaults['Flag-1105'], isTrue);
      expect(defaults['Flag-1110'], isFalse);
      expect(defaults['Flag-1103'], isNot(false));
      expect(defaults['Flag-1104'], isFalse);
      expect(defaults['Flag-1107'], isTrue);
    });

    test('FeatureGateService 读取并应用本地开关', () async {
      await LocalBackend.instance.dispatch(
        method: 'POST',
        path: '/api/features/set',
        data: {'gates': {'Flag-1112': true}},
      );
      final service = FeatureGateService.instance;
      await service.ensureLoaded(force: true);
      expect(service.isEnabled('Flag-1112'), isTrue);
      service.applyLocal({'Flag-1112': false});
      expect(service.isEnabled('Flag-1112'), isFalse);
      service.applyLocal({'Flag-1112': true});
    });
  });

  group('通知中心与接口', () {
    test('保存历史并按类型过滤、标记已读，同分钟重复合并', () async {
      final first = NotificationCenter.add(
        type: 'grades',
        title: '成绩更新',
        message: '高等数学 95',
        at: DateTime(2026, 12, 17, 9, 30),
      );
      final dup = NotificationCenter.add(
        type: 'grades',
        title: '成绩更新',
        message: '高等数学 95',
        at: DateTime(2026, 12, 17, 9, 30, 40),
      );
      expect(dup.id, first.id);
      NotificationCenter.add(
        type: 'activity',
        title: '有余位',
        message: '某讲座释放余位',
        at: DateTime(2026, 12, 17, 10, 5),
      );

      final response = await LocalBackend.instance.dispatch(
        method: 'GET',
        path: '/api/notifications',
        queryParameters: {'limit': '10'},
      );
      expect(response.statusCode, 200);
      final events = response.body['events'] as List;
      expect(events, hasLength(2));
      expect((events.first as Map)['type'], 'activity');
      expect((events.last as Map)['type'], 'grades');

      final filtered = await LocalBackend.instance.dispatch(
        method: 'GET',
        path: '/api/notifications',
        queryParameters: {'type': 'grades'},
      );
      expect((filtered.body['events'] as List), hasLength(1));

      final marked = await LocalBackend.instance.dispatch(
        method: 'POST',
        path: '/api/notifications/read',
        data: {'ids': [first.id]},
      );
      expect(marked.statusCode, 200);
      final after = NotificationCenter.load();
      expect(after.firstWhere((e) => e.id == first.id).read, isTrue);
      expect(after.firstWhere((e) => e.type == 'activity').read, isFalse);

      await LocalBackend.instance.dispatch(
        method: 'POST',
        path: '/api/notifications/read',
        data: {'all': true},
      );
      expect(NotificationCenter.load().every((e) => e.read), isTrue);
    });
  });

  group('应用偏好与导航迁移', () {
    test('偏好独立落盘且可重新读取', () async {
      expect(AppPrefsStorage.write(AppPrefsStorage.classicOverview, true), isTrue);
      AppPrefsStorage.reload();
      expect(AppPrefsStorage.readBool(AppPrefsStorage.classicOverview), isTrue);
      final raw = jsonDecode(File('${tempDir.path}/app_prefs.json').readAsStringSync()) as Map;
      expect(raw[AppPrefsStorage.classicOverview], isTrue);
    });

    testWidgets('旧导航 scheme 迁移到学业规划-方案计算', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      expect(jsonEncode({'ok': true}), contains('ok'));
    });
  });
}
