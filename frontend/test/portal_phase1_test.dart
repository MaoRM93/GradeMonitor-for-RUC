import 'dart:convert';
import 'dart:io';
import 'package:grademonitor/views/portal/portal_shortcut.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/portal/portal_catalog_service.dart';
import 'package:grademonitor/backend/service/portal/portal_models.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/utils/http_session.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_portal_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('StoredCookie 完整属性与序列化', () {
    test('Set-Cookie 正确采集 hostOnly / Domain / Path / Secure / HttpOnly / SameSite', () {
      final session = HttpSession();
      addTearDown(session.close);

      session.storeSetCookieHeader(
        'CASTGC=TGT-demo; Path=/cas; Secure; HttpOnly; SameSite=Lax; Max-Age=3600',
        Uri.parse('https://cas.ruc.edu.cn/cas/login'),
      );
      session.storeSetCookieHeader(
        'SESSION=abc; Domain=.ruc.edu.cn; Path=/; Secure; HttpOnly; SameSite=None',
        Uri.parse('https://jw.ruc.edu.cn/Njw2017/'),
      );

      final exported = session.exportCookies();
      expect(exported.length, 2);

      final castgc = exported.firstWhere((c) => c.name == 'CASTGC');
      expect(castgc.hostOnly, isTrue);
      expect(castgc.httpOnly, isTrue);
      expect(castgc.secure, isTrue);
      expect(castgc.sameSite, 'Lax');
      expect(castgc.path, '/cas');
      expect(castgc.hasCompleteAttributes, isTrue);
      expect(castgc.isBridgeSafe, isTrue);

      final roundTrip = StoredCookie.fromJson(castgc.toJson());
      expect(roundTrip.hostOnly, isTrue);
      expect(roundTrip.httpOnly, isTrue);
      expect(roundTrip.secure, isTrue);
      expect(roundTrip.sameSite, 'Lax');
      expect(roundTrip.hasCompleteAttributes, isTrue);
      expect(roundTrip.isBridgeSafe, isTrue);

      final shared = exported.firstWhere((c) => c.name == 'SESSION');
      expect(shared.hostOnly, isFalse);
      expect(shared.domain, '.ruc.edu.cn');
      expect(shared.sameSite, 'None');
      expect(shared.hasCompleteAttributes, isTrue);
    });

    test('旧版本缺少属性的 StoredCookie 被标记为不完整且禁止桥接', () {
      final legacy = StoredCookie.fromJson(<String, dynamic>{
        'name': 'CASTGC',
        'value': 'old-value',
        'domain': 'cas.ruc.edu.cn',
        'path': '/',
        'secure': true,
      });

      expect(legacy.hasCompleteAttributes, isFalse);
      expect(legacy.isBridgeSafe, isFalse);

      final plan = PortalCookieBridgePlan.build(<StoredCookie>[legacy]);
      expect(plan.canBridge, isFalse);
      expect(plan.reason, 'legacy_incomplete_cookie_attributes');
    });

    test('PortalCookieBridgePlan 仅放行可信 CAS/教务主机且过滤无关域与过期 Cookie', () {
      final futureExp = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 3600;
      final pastExp = (DateTime.now().millisecondsSinceEpoch ~/ 1000) - 60;
      final plan = PortalCookieBridgePlan.build(<StoredCookie>[
        StoredCookie(
          name: 'CASTGC',
          value: 'ok',
          domain: 'cas.ruc.edu.cn',
          path: '/cas',
          secure: true,
          httpOnly: true,
          hostOnly: true,
          sameSite: 'Lax',
          expires: futureExp,
          hasCompleteAttributes: true,
        ),
        StoredCookie(
          name: 'OTHER',
          value: 'skip',
          domain: 'example.com',
          path: '/',
          secure: true,
          httpOnly: true,
          hostOnly: true,
          hasCompleteAttributes: true,
        ),
        StoredCookie(
          name: 'EXPIRED',
          value: 'skip',
          domain: 'jw.ruc.edu.cn',
          path: '/',
          secure: true,
          httpOnly: true,
          hostOnly: true,
          expires: pastExp,
          hasCompleteAttributes: true,
        ),
      ]);

      expect(plan.canBridge, isTrue);
      expect(plan.cookies.length, 1);
      expect(plan.cookies.first['originUrl'], 'https://cas.ruc.edu.cn');
      expect(plan.cookies.first['name'], 'CASTGC');
      expect(plan.cookies.first['hostOnly'], isTrue);
      expect(plan.cookies.first['httpOnly'], isTrue);
      expect(plan.skippedCount, 2);
    });
  });

  group('PortalUrlPolicy 安全策略', () {
    test('区分可信学校 HTTPS、外部站点与不安全协议', () {
      expect(
        PortalUrlPolicy.evaluate('https://jw.ruc.edu.cn/Njw2017/index.html#/'),
        PortalNavigationDecision.allowInApp,
      );
      expect(
        PortalUrlPolicy.evaluate('https://service.ruc.edu.cn/v2/matter/start?id=546'),
        PortalNavigationDecision.allowInApp,
      );
      expect(
        PortalUrlPolicy.evaluate('https://www.ycmooc.com/'),
        PortalNavigationDecision.promptExternal,
      );
      expect(
        PortalUrlPolicy.evaluate('https://jw.ruc.edu.cn:8443/'),
        PortalNavigationDecision.promptExternal,
      );
      expect(
        PortalUrlPolicy.evaluate('http://jw.ruc.edu.cn/'),
        PortalNavigationDecision.allowInApp,
      );
      expect(
        PortalUrlPolicy.evaluate('http://10.21.2.36/FINPortal/casRdLogin'),
        PortalNavigationDecision.allowInApp,
      );
      expect(
        PortalUrlPolicy.evaluate('javascript:alert(1)'),
        PortalNavigationDecision.blockInsecure,
      );
      expect(
        PortalUrlPolicy.evaluate('file:///etc/passwd'),
        PortalNavigationDecision.blockInsecure,
      );
      expect(
        PortalUrlPolicy.evaluate('data:text/html,hi'),
        PortalNavigationDecision.blockInsecure,
      );
    });
  });

  group('PortalCatalogService 种子、合并与账号隔离', () {
    test('种子目录完整包含全部 297 条真实入口且全部绑定已存在的原始图标文件', () async {
      final seedFile = File('assets/portal_catalog_seed.json');
      expect(seedFile.existsSync(), isTrue);
      final items = await PortalCatalogService.instance.loadSeed(
        overrideJson: seedFile.readAsStringSync(),
      );
      expect(items.length, 297);
      expect(items.map((e) => e.id).toSet().length, items.length);
      expect(items.map((e) => e.stableKey).toSet().length, items.length);

      final core = items.where((e) => e.batch == '核心').length;
      final offline = items.where((e) => e.isOffline).length;
      expect(core, 29);
      expect(offline, greaterThanOrEqualTo(17));

      for (final item in items) {
        expect(item.iconAsset, isNotEmpty, reason: '${item.id} 缺少 iconAsset');
        expect(
          File(item.iconAsset).existsSync(),
          isTrue,
          reason: '${item.id} 图标文件不存在: ${item.iconAsset}',
        );
        expect(
          RegExp(r'^[A-Z#]$').hasMatch(item.sortInitial),
          isTrue,
          reason: '${item.id} sortInitial 非法: ${item.sortInitial}',
        );
      }

      // H10385 为教职工专属，默认不进本科生列表
      final h10385 = items.firstWhere((e) => e.id == 'H10385');
      expect(h10385.defaultHidden, isTrue);
      expect(h10385.isExplicitlyDenied, isTrue);
    });

    test('JSONP 响应解析与按稳定标识合并实时权限（不依赖下标）', () async {
      final seedJson = File('assets/portal_catalog_seed.json').readAsStringSync();
      final base = await PortalCatalogService.instance.loadSeed(
        overrideJson: seedJson,
      );

      final jsonpBody = 'jQuery123('
          '${jsonEncode(<String, dynamic>{
            'result': '1',
            'data': <String, dynamic>{
              'appList': <Map<String, dynamic>>[
                <String, dynamic>{
                  'serviceNumber': '10386',
                  'isAllow': true,
                  'isOpen': true,
                  'reason': '',
                },
                <String, dynamic>{
                  'serviceNumber': '10047',
                  'isAllow': false,
                  'isOpen': true,
                  'reason': '维护中',
                },
              ],
            },
          })}'
          ');';

      final parsedHall = PortalCatalogService.parseCatalogAppList(jsonpBody);
      expect(parsedHall.length, 2);

      final merged = await PortalCatalogService.instance.mergeLiveResponses(
        account: 'student_a',
        baseItems: base,
        hallApps: parsedHall,
        mgmtApps: const <Map<String, dynamic>>[],
        nowUtc: DateTime.utc(2026, 12, 28, 12, 0),
      );

      final h10386 = merged.items.firstWhere((e) => e.id == 'H10386');
      final h10047 = merged.items.firstWhere((e) => e.id == 'H10047');
      expect(h10386.isAllow, isTrue);
      expect(h10047.isAllow, isFalse);
      expect(h10047.denyReason, '维护中');
      expect(merged.isLiveSynced, isTrue);
    });

    test('收藏远端优先去重，失败响应与空匹配保留旧配置', () async {
      final service = PortalCatalogService.instance;
      service.saveFavorites('student', {'local', 'shared'});
      await service.applyRemoteFavorites(
        account: 'student',
        remoteFavorites: {'shared', 'remote'},
      );
      expect(PortalCatalogService.parseFavoriteAppList(
        'cb({"result":"0","data":[{"id":1}]})',
      ), isEmpty);
      await service.applyRemoteFavorites(
        account: 'student',
        remoteFavorites: <String>{},
      );
      expect(service.loadFavorites('student').toList(), ['shared', 'remote', 'local']);
    });

    test('本地快捷图标和说明可恢复且按账号隔离', () async {
      final bytes = File('assets/tray_icon.png').readAsBytesSync();
      await PortalShortcut(label: '我的课表', icon: bytes).save('a', 'test');
      final saved = (await PortalShortcut.load('a'))['test']!;
      expect(saved.label, '我的课表');
      expect(saved.icon, orderedEquals(bytes));
      expect(await PortalShortcut.load('b'), isEmpty);
      await const PortalShortcut().save('a', 'test');
      expect(await PortalShortcut.load('a'), isEmpty);
    });

    test('首页拖动排序跨同步保留，不改变远端优先级和其他账号', () async {
      final service = PortalCatalogService.instance;
      service.saveFavorites('a', {'local'});
      await service.applyRemoteFavorites(account: 'a', remoteFavorites: {'remote'});
      service.saveHomeOrder('a', ['local', 'remote']);
      final keys = await service.applyRemoteFavorites(
        account: 'a', remoteFavorites: {'remote', 'new'},
      );
      expect(service.homeKeys('a', keys), ['local', 'remote', 'new']);
      expect(service.loadFavorites('a').first, 'remote');
      expect(service.homeKeys('b', keys), keys.toList());
    });

    test('收藏与缓存按账号严格隔离，A 退出清理不影响 B', () async {
      final service = PortalCatalogService.instance;
      service.toggleFavorite('account_a', 'mgmt:100:a');
      service.toggleFavorite('account_b', 'hall:10047');

      expect(service.loadFavorites('account_a'), <String>{'mgmt:100:a'});
      expect(service.loadFavorites('account_b'), <String>{'hall:10047'});

      service.clearAccountCache('account_a');
      expect(service.loadFavorites('account_a'), isEmpty);
      expect(service.loadFavorites('account_b'), <String>{'hall:10047'});
    });

    test('T11/T13/T14/T15/T16: 旧版缓存废弃、损坏回退、退出不落盘与双来源独立新鲜度', () async {
      final seedJson = File('assets/portal_catalog_seed.json').readAsStringSync();
      final svc = PortalCatalogService.instance;
      const acct = '20239999';

      svc.saveFavorites(acct, {'hall:10386'});

      final cacheFile = File(
        CacheStorage.getDataFilePath('portal_catalog_${PortalCatalogService.accountKey(acct)}.json'),
      );
      cacheFile.parent.createSync(recursive: true);
      cacheFile.writeAsStringSync(jsonEncode({
        'catalogVersion': 1,
        'accountKey': PortalCatalogService.accountKey(acct),
        'snapshotDate': '2026-01-01',
        'fetchedAtUtc': '2026-01-01T00:00:00Z',
        'isLiveSynced': true,
        'items': const [],
      }));
      final migrated = await svc.loadSnapshot(account: acct, overrideSeedJson: seedJson);
      expect(migrated.items.length, 297);
      expect(svc.loadFavorites(acct), contains('hall:10386'));

      cacheFile.writeAsStringSync('{corrupted json');
      final recovered = await svc.loadSnapshot(account: acct, overrideSeedJson: seedJson);
      expect(recovered.items.length, 297);

      if (cacheFile.existsSync()) cacheFile.deleteSync();
      await svc.mergeLiveResponses(
        account: acct,
        baseItems: recovered.items,
        hallApps: const [{'serviceNumber': '10386', 'isAllow': true, 'isOpen': true}],
        mgmtApps: const [],
        hallSucceeded: true,
        mgmtSucceeded: false,
        shouldPersist: () => false,
      );
      expect(cacheFile.existsSync(), isFalse);

      final t1 = DateTime.utc(2026, 6, 1, 12, 0);
      final partialSnap = await svc.mergeLiveResponses(
        account: acct,
        baseItems: recovered.items,
        previousSnapshot: recovered,
        hallApps: const [{'serviceNumber': '10386', 'isAllow': true, 'isOpen': true}],
        mgmtApps: const [],
        hallSucceeded: true,
        mgmtSucceeded: false,
        nowUtc: t1,
      );
      expect(partialSnap.hallFetchedAtUtc, t1);
      expect(partialSnap.mgmtFetchedAtUtc, isNull);
      expect(partialSnap.hallSyncStatus, PortalSourceSyncStatus.ok);
      expect(partialSnap.mgmtSyncStatus, PortalSourceSyncStatus.failed);
      expect(partialSnap.isStale(now: t1.add(const Duration(minutes: 1))), isTrue);
    });
  });
}
