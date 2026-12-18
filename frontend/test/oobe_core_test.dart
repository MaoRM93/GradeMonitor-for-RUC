
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/views/oobe/actions/oobe_test_actions.dart';
import 'package:grademonitor/views/oobe/controllers/oobe_session.dart';
import 'package:grademonitor/views/oobe/models/oobe_models.dart';
import 'package:grademonitor/views/oobe/services/oobe_config_repository.dart';
import 'package:grademonitor/views/oobe/services/oobe_flow_resolver.dart';
import 'package:grademonitor/views/oobe/services/oobe_state_storage.dart';
import 'package:grademonitor/views/oobe/services/oobe_version.dart';
import 'package:grademonitor/views/oobe/testing/oobe_test_controller.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/core/theme/app_theme.dart';

const _resolver = OobeFlowResolver();
const _states = [
  OobeFormalState(onboardingCompleted: true, lastSeenVersion: '111.0.0.126'),
  OobeFormalState(onboardingCompleted: true, lastSeenVersion: '1.0.0', seenFeatures: {'desktop_timetable'}, seenFeatureRevisions: {'desktop_timetable': 1, 'grades_rank': 1}),
  OobeFormalState(onboardingCompleted: true, lastSeenVersion: '1.0.0'),
  OobeFormalState(onboardingCompleted: true, lastSeenVersion: '1.0.0', dismissedReleases: {'4.10.0'}),
];

OobeConfigBundle _releaseBundle({int revisionB = 1, String versionB = '4.10.0', bool enabledB = true, bool cap = false}) {
  OobeFeature feature(String id, int priority, {String heading = '', bool desktopOnly = false, bool flag = false}) => OobeFeature(id: id, revision: id == 'b' ? revisionB : 1, template: OobeTemplate.feature, title: id, heading: heading, subheading: '', body: '', caption: '', preview: const OobePreviewSpec(type: OobePreviewType.icon), controls: const [], primaryButton: null, secondaryButton: null, platforms: OobePlatformList(desktopOnly ? ['windows'] : const []), featureGates: flag ? ['Flag-1'] : const [], workModes: const [], priority: priority, enabled: true, visibility: 'public', accessibilityLabel: '', allowSkip: true, swipeEnabled: true, summaryItems: const [], releaseNotes: '');
  OobeRelease release(String version, List<String> ids, {Map<String, OobeFeature> overrides = const {}, int max = 8, bool enabled = true}) => OobeRelease(version: version, enabled: enabled, title: version, features: ids, featureOverrides: overrides, showWelcome: true, showSummary: true, maxFeaturePages: max, welcome: feature('welcome', 0, heading: '版本').copyWith(subheading: '版本 {version}'), summary: feature('summary', 0, heading: '完成'), extras: const [], primaryButton: null, secondaryButton: null, releaseNotes: 'notes');
  final a = feature('a', 100, heading: 'v4.9 a');
  final b = feature('b', 90, heading: 'v4.10 b');
  final c = feature('c', 80, heading: 'c');
  return OobeConfigBundle(
    features: {'a': a, 'b': b, 'c': c, 'windows_only': feature('windows_only', 70, desktopOnly: true), 'gated': feature('gated', 60, flag: true)},
    releases: [
      release('4.9.0', ['a', 'c'], max: 1),
      release(versionB, ['a', 'b', 'c', 'windows_only', 'gated'], overrides: {'a': feature('a', 0, heading: 'v4.10 a')}, max: cap ? 2 : 8, enabled: enabledB),
    ],
    onboarding: const OobeOnboardingConfig(steps: []), previews: const {}, issues: const [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('oobe_test_');
    AppPrefsStorage.debugFilePath = '${dir.path}/app_prefs.json';
    OobeStateStorage.debugFilePath = '${dir.path}/oobe_formal.json';
    OobeTestController.instance.resetForTest();
  });
  tearDown(() {
    OobeTestController.instance.resetForTest();
    AppPrefsStorage.debugFilePath = null;
    OobeStateStorage.debugFilePath = null;
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('本地配置解析', () {
    test('四份实际配置可加载且发布覆盖继承基础字段', () async {
      final bundle = await const OobeAssetConfigSource().loadText('features.json').then((s) => s != null);
      // Asset + JSON 解析在 Dart VM 直接以文件内容验证，避免依赖 Flutter asset bundle。
      final files = <String, String>{};
      for (final name in ['features.json', 'previews.json', 'onboarding.json', 'releases.json']) {
        files[name] = File('assets/oobe/$name').readAsStringSync();
      }
      final parsed = await OobeConfigRepository(source: OobeMemoryConfigSource(files)).load();
      expect(bundle, isTrue);
      expect(parsed.issues, isEmpty);
      expect(parsed.features.length, 8);
      expect(parsed.releases.length, 1);
      expect(parsed.ui['enableLabel'], '启用 OOBE 测试');
      expect(parsed.onboarding.steps.map((s) => s.id), ['welcome', 'feature_overview', 'privacy', 'login', 'work_mode', 'monitor_settings', 'notification_settings', 'background_settings', 'appearance', 'complete']);
      final override = parsed.releases.first.featureOverrides['schedule_reminder']!;
      expect(override.controls.map((c) => c.key), ['reminder_enabled', 'lead_minutes']);
      expect(override.preview.type, OobePreviewType.notification);
      expect(override.preview.data['body'], '高等数学');
      expect(override.releaseNotes, isEmpty);
      expect(parsed.releases.first.releaseNotes, contains('默认提前 20 分钟'));
    });
    test('缺失、损坏、错误类型和非法控件均安全跳过并记录问题', () async {
      final memory = OobeMemoryConfigSource({});
      final empty = await OobeConfigRepository(source: memory).load();
      expect(empty.features, isEmpty);
      expect(empty.releases, isEmpty);
      expect(empty.issues.length, greaterThanOrEqualTo(4));
      final files = jsonDecode(File('assets/oobe/features.json').readAsStringSync()) as Map<String, dynamic>;
      final previews = jsonDecode(File('assets/oobe/previews.json').readAsStringSync()) as Map<String, dynamic>;
      final releases = jsonDecode(File('assets/oobe/releases.json').readAsStringSync()) as Map<String, dynamic>;
      final features = files['features'] as List;
      (features.first as Map)['controls'] = [{'type': 'switch', 'key': 3, 'label': 'bad'}, {'type': 'switch', 'key': 'good', 'label': 'ok'}, {'type': 'minutes_input', 'key': 'm', 'label': 'm', 'min': 20, 'max': 10}, {'type': 'script', 'key': 'x', 'label': 'bad'}];
      features.add({'id': 'unknown', 'template': 'evil'});
      features.add(Map.of(features.first as Map));
      features.add({'id': 'fallback', 'template': 'feature', 'preview': {'type': 'video'}, 'primaryButton': {'label': 'x', 'action': 'run_code'}});
      (previews['previews'] as Map)['test_preview'] = {'type': 'image', 'path': 'https://evil'};
      (previews['previews'] as Map)['ref_missing'] = {'type': 'notification', 'ref': 'missing_ref'};
      (releases['releases'] as List).add({'version': 'bad', 'title': 'bad', 'enabled': true, 'features': ['a']});
      (releases['releases'] as List).add({'version': '112.0.0', 'features': ['missing', 'fallback'], 'featureOverrides': {'fallback': {'template': 'not_registered'}}});
      final filesMap = {'features.json': jsonEncode(files), 'previews.json': jsonEncode(previews), 'releases.json': jsonEncode(releases), 'onboarding.json': '{broken'};
      final b = await OobeConfigRepository(source: OobeMemoryConfigSource(filesMap)).load();
      expect(b.features.keys, containsAll(['desktop_timetable', 'fallback']));
      expect(b.features.containsKey('unknown'), isFalse);
      expect(b.features['desktop_timetable']!.controls.map((c) => c.key), ['good']);
      expect(b.features['fallback']!.preview.type, OobePreviewType.icon);
      expect(b.features['fallback']!.primaryButton, isNull);
      expect(b.releases.length, 2);
      expect(b.releases.where((r) => r.version == '112.0.0').single.features, ['fallback']);
      expect(b.releases.where((r) => r.version == '112.0.0').single.featureOverrides, isEmpty);
      expect(b.issues, isNotEmpty);
      // 缺失关键字段的文档仍可解析，不抛出异常。
      final badFiles = {'features.json': jsonEncode({'schemaVersion': 1, 'features': 'bad'}), 'previews.json': jsonEncode({'schemaVersion': 1, 'previews': []}), 'releases.json': jsonEncode({'schemaVersion': 1}), 'onboarding.json': jsonEncode({'schemaVersion': 1, 'pages': ['missing']})};
      final bad = await OobeConfigRepository(source: OobeMemoryConfigSource(badFiles)).load();
      expect(bad.features, isEmpty);
      expect(bad.issues, isNotEmpty);
    });
  });

  group('版本比较', () {
    test('数值段按数值而非字典序比较', () {
      expect(OobeVersion.parse('4.10.0').compareTo(OobeVersion.parse('4.9.0')), greaterThan(0));
      expect(OobeVersion.parse('v1.0.0'), OobeVersion.parse('1.0.0'));
      expect(OobeVersion.parse('4.10.0') > OobeVersion.parse('4.9.9'), isTrue);
      expect(OobeVersion.parse('111.0.0.126') > OobeVersion.parse('111.0.0.99'), isTrue);
      expect(OobeVersion.parse('1.0.0-alpha') < OobeVersion.parse('1.0.0-beta'), isTrue);
      expect(OobeVersion.parse('1.0.0-beta') < OobeVersion.parse('1.0.0'), isTrue);
      expect(OobeVersion.parse('1.0.0+1'), OobeVersion.parse('1.0.0+99'));
      expect(OobeVersion.parse('1.0').hashCode, OobeVersion.parse('1.0.0').hashCode);
      expect(OobeVersion.parse('1.0.0').toString(), contains('1.0.0'));
    });
    test('无效版本安全回退', () {
      for (final raw in ['', 'v', '1..2', '1.0.0.0.0', '1.a', '1.0.0-', '1.0.0+', ' latest', '1.0.0-01']) {
        expect(OobeVersion.tryParse(raw), isNull, reason: raw);
      }
      expect(OobeVersion.parse('1.0').compareTo(OobeVersion.parse('1.0.0')), 0);
      expect(OobeVersion.parse('1.0').compareTo(OobeVersion.parse('1.0.0')), 0);
    });
  });

  group('正式流程决策', () {
    test('开关默认关闭；非法、同版本、降级均不展示', () {
      final bundle = _releaseBundle();
      const on = OobeFormalState(onboardingCompleted: true, lastSeenVersion: '4.10.0');
      OobeFormalPlan decide({required String current, OobeFormalState? state, String? before, bool pending = false, bool switchOn = true, bool Function(String)? gates, OobeConfigBundle? b}) => _resolver.decideFormal(bundle: b ?? bundle, formalState: state ?? on, currentVersion: current, installedBeforeVersion: before, pendingHighPriorityAction: pending, releaseSwitchEnabled: switchOn, platform: 'android', gateEnabled: gates);
      expect(decide(current: '4.10.0', switchOn: false).decision, OobeFormalDecision.disabled);
      expect(decide(current: 'bad').shouldShow, isFalse);
      expect(decide(current: '4.10.0').decision, OobeFormalDecision.upToDate);
      expect(decide(current: '4.10.0', before: '4.10.0', state: const OobeFormalState(onboardingCompleted: true, lastSeenVersion: '4.10.0')).decision, OobeFormalDecision.upToDate);
      expect(decide(current: '4.9.0', before: '4.10.0', state: const OobeFormalState(onboardingCompleted: true, lastSeenVersion: '4.10.0')).decision, OobeFormalDecision.downgraded);
      expect(decide(current: '4.10.0', state: _states[2], before: '4.9.0', pending: true).decision, OobeFormalDecision.deferred);
      expect(decide(current: '5.0.0').decision, OobeFormalDecision.noReleaseConfig);
      expect(decide(current: '4.10.0', state: const OobeFormalState(onboardingCompleted: true, lastSeenVersion: '4.9.0'), b: _releaseBundle(enabledB: false)).decision, OobeFormalDecision.noReleaseConfig);
    });
    test('首次安装 onboarding 优先且不叠加发布介绍', () {
      final fresh = _resolver.decideFormal(bundle: _releaseBundle(), formalState: const OobeFormalState(), currentVersion: '4.10.0', installedBeforeVersion: '1.0.0', platform: 'android', releaseSwitchEnabled: true);
      expect(fresh.decision, OobeFormalDecision.empty);
      expect(fresh.pages, isEmpty);
      final realBundle = OobeConfigBundle(features: const {}, releases: const [], onboarding: OobeOnboardingConfig(steps: [OobeOnboardingStep(id: 'welcome', config: OobeFeature(id: 'welcome', revision: 1, template: OobeTemplate.welcome, title: '欢迎', heading: '欢迎使用', subheading: '', body: '', caption: '', preview: const OobePreviewSpec(type: OobePreviewType.none), controls: const [], primaryButton: null, secondaryButton: null, platforms: const OobePlatformList([]), featureGates: const [], workModes: const [], priority: 0, enabled: true, visibility: 'public', accessibilityLabel: '', allowSkip: true, swipeEnabled: true, summaryItems: const [], releaseNotes: ''), platforms: const OobePlatformList([]), workModes: const [], featureGates: const [], enabled: true, allowSkip: true, swipeEnabled: true)]), previews: const {}, issues: const []);
      final plan = _resolver.decideFormal(bundle: realBundle, formalState: const OobeFormalState(), currentVersion: '4.10.0', installedBeforeVersion: '1.0.0', platform: 'android', releaseSwitchEnabled: true);
      expect(plan.decision, OobeFormalDecision.onboarding);
      expect(plan.pages.map((p) => p.id), ['welcome']);
    });
    test('跨版本按 4.9.0 到 4.10.0 合并，较新覆盖同功能，过滤平台/开关/已读', () {
      final bundle = _releaseBundle();
      final mergeState = OobeFormalState(onboardingCompleted: true, lastSeenVersion: '1.0.0', seenFeatures: const {'b'}, seenFeatureRevisions: const {'b': 1});
      final plan = _resolver.decideFormal(bundle: bundle, formalState: mergeState, currentVersion: '4.10.0', installedBeforeVersion: '1.0.0', platform: 'android', releaseSwitchEnabled: true, gateEnabled: (g) => g != 'Flag-1');
      expect(plan.decision, OobeFormalDecision.release);
      expect(plan.newFeatures, ['c', 'a']);
      final pa = plan.pages.firstWhere((p) => p.config.id == 'a');
      expect(pa.config.heading, 'v4.10 a');
      expect(pa.config.featureGates, isEmpty);
      expect(plan.pages.any((p) => p.config.id == 'windows_only'), isFalse);
      expect(plan.pages.any((p) => p.config.id == 'gated'), isFalse);
      expect(plan.welcome!.config.subheading, '版本 4.10.0');
      expect(plan.summary, isNotNull);
      expect(plan.newFeatures.length, lessThanOrEqualTo(8));
      final capped = _resolver.decideFormal(bundle: _releaseBundle(cap: true), formalState: _states[2], currentVersion: '4.10.0', installedBeforeVersion: '1.0.0', platform: 'windows', releaseSwitchEnabled: true);
      expect(capped.newFeatures, ['b', 'c']);
      final dismissed = _resolver.decideFormal(bundle: bundle, formalState: _states.last, currentVersion: '4.10.0', installedBeforeVersion: '1.0.0', platform: 'android', releaseSwitchEnabled: true);
      expect(dismissed.newFeatures, ['a']);
    });
    test('修订号增加或首次看到视为新功能，已经读过的版本重读为空', () {
      final bundle = _releaseBundle(revisionB: 2);
      final seen = OobeFormalState(onboardingCompleted: true, lastSeenVersion: '4.9.0', seenFeatures: {'a'}, seenFeatureRevisions: {'a': 1});
      final p = _resolver.decideFormal(bundle: bundle, formalState: seen, currentVersion: '4.10.0', platform: 'android', releaseSwitchEnabled: true);
      expect(p.decision, OobeFormalDecision.release);
      expect(p.newFeatures, isNot(contains('a')));
      expect(p.newFeatures, contains('b'));
      final allRead = OobeFormalState(
        onboardingCompleted: true,
        lastSeenVersion: '4.9.0',
        seenFeatures: {'a', 'b', 'c', 'gated'},
        seenFeatureRevisions: {'a': 1, 'b': 2, 'c': 1, 'gated': 1},
      );
      final none = _resolver.decideFormal(bundle: bundle, formalState: allRead, currentVersion: '4.10.0', platform: 'android', releaseSwitchEnabled: true);
      expect(none.decision, OobeFormalDecision.empty);
      expect(none.shouldShow, isFalse);
    });
  });

  group('测试模式、内存会话与落盘隔离', () {
    test('开关默认关闭，开启才写本地键，立即预览自动复位且可重复', () {
      final c = OobeTestController.instance;
      expect(c.isEnabled, isFalse);
      expect(c.requestPreview(), isFalse);
      expect(File(AppPrefsStorage.debugFilePath!).existsSync(), isFalse);
      c.setEnabled(true);
      final saved = jsonDecode(File(AppPrefsStorage.debugFilePath!).readAsStringSync()) as Map<String, dynamic>;
      expect(saved.keys, [OobeTestController.enabledPrefKey]);
      expect(saved[OobeTestController.enabledPrefKey], true);
      expect(c.requestPreview(), isTrue);
      expect(c.immediatePreview, isTrue);
      expect(c.requestPreview(), isFalse);
      expect(c.consumeImmediatePreview(), isTrue);
      expect(c.immediatePreview, isFalse);
      expect(jsonDecode(File(AppPrefsStorage.debugFilePath!).readAsStringSync()).keys, [OobeTestController.enabledPrefKey]);
      c.closeChooser();
      expect(c.requestPreview(), isTrue);
      expect(c.consumeImmediatePreview(), isTrue);
      c.beginPreview(OobeMode.onboarding);
      expect(c.previewRunning, isTrue);
      expect(c.immediatePreview, isFalse);
      expect(AppPrefsStorage.readBool(OobeTestController.enabledPrefKey), isTrue);
      c.finishPreview();
      expect(c.immediatePreview, isFalse);
      expect(c.session.values, isEmpty);
      expect(c.session.mockAccount, isNull);
      expect(File(OobeStateStorage.debugFilePath!).existsSync(), isFalse);
      c.setEnabled(false);
      expect(AppPrefsStorage.readBool(OobeTestController.enabledPrefKey), isFalse);
      c.load();
      expect(c.isEnabled, isFalse);
      // 仅总开关持久化，正式状态不因测试而创建或变更。
      final formal = OobeStateStorage.loadFormal();
      expect(formal.onboardingCompleted, isFalse);
      expect(formal.lastSeenVersion, isNull);
      expect(OobeStateStorage.saveFormal(const OobeFormalState(onboardingCompleted: true, lastSeenVersion: '1.0.0')), isTrue);
      c.setEnabled(true);
      c.beginPreview(OobeMode.allFeatures);
      c.finishPreview();
      final after = OobeStateStorage.loadFormal();
      expect(after.onboardingCompleted, isTrue);
      expect(after.lastSeenVersion, '1.0.0');
      c.setEnabled(false);
      expect(jsonDecode(File(AppPrefsStorage.debugFilePath!).readAsStringSync()).keys.toSet(), {OobeTestController.enabledPrefKey});
      expect(OobeActionRegistry.registered.length, 14);
      final adapter = OobeMockBusinessAdapter(c.session, () {});
      adapter.mockLogin();
      expect(c.session.mockAccount, '林知夏');
      expect(c.session.values.containsKey('password'), isFalse);
    });
    test('首次使用过滤平台、工作模式与功能开关；全部功能按优先级', () async {
      final bundle = OobeConfigBundle(features: {}, releases: [], onboarding: const OobeOnboardingConfig(steps: []), previews: {}, issues: []);
      final real = OobeConfigRepository(source: OobeMemoryConfigSource({for (final name in ['features.json', 'previews.json', 'releases.json', 'onboarding.json']) name: File('assets/oobe/$name').readAsStringSync()}));
      expect(bundle.issues, isEmpty);
      final b = await real.load();
      expect(_resolver.resolveTest(mode: OobeMode.onboarding, bundle: b, platform: 'windows').pages.map((p) => p.id), isNot(contains('background_settings')));
      expect(_resolver.resolveTest(mode: OobeMode.onboarding, bundle: b, platform: 'windows', workMode: 'view').pages.map((p) => p.id), isNot(contains('notification_settings')));
      expect(_resolver.resolveTest(mode: OobeMode.onboarding, bundle: b, platform: 'android').pages.map((p) => p.id), contains('background_settings'));
      final all = _resolver.resolveTest(mode: OobeMode.allFeatures, bundle: b, platform: 'windows').pages;
      expect(all.map((p) => p.config.id), ['desktop_timetable', 'schedule_reminder', 'grades_rank', 'timetable', 'activities', 'academic_planning', 'notification_preferences', 'appearance']);
      expect(_resolver.flatten(_resolver.resolveTest(mode: OobeMode.release, bundle: b, platform: 'android')).map((p) => p.id), contains('release:111.0.0.126:desktop_timetable'));

    });
    test('测试会话退出与主题隔离', () {
      final testState = OobeTestSessionState()..beginPreview(OobeMode.allFeatures);
      final theme = OobePreviewThemeState();
      final session = OobeSession(mode: OobeMode.allFeatures, resolution: _resolver.resolveTest(mode: OobeMode.allFeatures, bundle: _releaseBundle(), platform: 'android'), platform: 'android', testState: testState, themeState: theme);
      expect(session.pages.length, greaterThanOrEqualTo(4));
      session.next();
      expect(session.currentIndex, 1);
      session.previous();
      expect(session.currentIndex, 0);
      session.goTo(999);
      expect(session.canGoNext, isFalse);
      var exited = false;
      session.onExitRequested = () => exited = true;
      session.execute(OobeActionId.finish);
      expect(exited, isTrue);
      theme.selectPreset(ThemePreset.sageGreen);
      session.dispose();
      expect(theme.preset, isNull);
      expect(() => session.next(), returnsNormally);
    });
  });
}