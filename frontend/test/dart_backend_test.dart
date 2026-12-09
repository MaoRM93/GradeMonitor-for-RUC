import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/local_backend.dart';
import 'package:grademonitor/backend/service/curriculum_service.dart';
import 'package:grademonitor/backend/service/monitor_service.dart';
import 'package:grademonitor/backend/service/notification_service.dart';
import 'package:grademonitor/backend/storage/cache_storage.dart';
import 'package:grademonitor/backend/storage/feature_gates_storage.dart';
import 'package:grademonitor/backend/storage/remote_gates_storage.dart';
import 'package:grademonitor/backend/storage/settings_storage.dart';
import 'package:grademonitor/backend/storage/telemetry_channel.dart';
import 'package:grademonitor/backend/utils/http_session.dart';
import 'package:grademonitor/core/network/api_client.dart';
import 'package:grademonitor/core/network/websocket_service.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_dart_backend_test_');
    CacheStorage.testDataDirOverride = tempDir.path;
    CacheStorage.resetDataDirCache();
    LocalBackend.instance.resetForTest();
  });

  tearDown(() {
    CacheStorage.testDataDirOverride = null;
    CacheStorage.resetDataDirCache();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('CacheStorage & diffGrades', () {
    test('saves/loads grades & rank atomically and diffs changes accurately', () {
      final oldGrades = <String, dynamic>{
        'K1': {
          'kth': 'K1',
          'kcname': '高等数学',
          'zcj': 90,
          'cjxm1': '88',
          'cjxm3': '92',
          'jd': 4,
          'xf': 4,
          'cjlrxq': '2025-2026-1',
        },
      };
      CacheStorage.saveLocalGrades(oldGrades);
      expect(CacheStorage.loadLocalGrades().length, 1);

      final newGrades = <String, dynamic>{
        'K1': {
          'kth': 'K1',
          'kcname': '高等数学',
          'zcj': 90.0, // int 90 vs double 90.0 等价值，不应判为变动
          'cjxm1': ' 88 ', // 前后空白归一化，不应判为变动
          'cjxm3': '92',
          'jd': 4.0,
          'xf': 4,
          'cjlrxq': '2025-2026-1',
        },
        'K2': {
          'kth': 'K2',
          'kcname': '线性代数',
          'zcj': '95',
          'jd': '4.0',
          'xf': '3',
          'cjlrxq': '2025-2026-2',
        },
      };

      final (added, changed) = CacheStorage.diffGrades(oldGrades, newGrades);
      expect(added.length, 1);
      expect(added.first['kth'], 'K2');
      expect(changed, isEmpty);

      CacheStorage.saveLocalGrades(newGrades);
      final semesters = CacheStorage.deriveSemestersFromLocalGrades();
      expect(semesters, containsAll(<String>['2025-2026-1', '2025-2026-2']));
    });
  });

  group('FeatureGates & RemoteGates Ed25519', () {
    test('loads all 69 feature gates and respects default-off Flag-1026', () {
      final gates = FeatureGatesStorage.loadGates();
      expect(gates.length, 69);
      expect(gates['Flag-1001'], isTrue);
      expect(gates['Flag-1026'], isFalse);
      expect(gates['Flag-1068'], isTrue);
    });

    test('signs and verifies control block with Ed25519', () async {
      final keyPair = await Ed25519().newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final block = await RemoteGatesStorage.buildSignedBlock(
        gates: <String, bool>{'Flag-1010': false, 'Flag-1020': true},
        rev: 42,
        privateKey: keyPair,
        issuedAt: '2026-11-30T00:00:00Z',
      );
      expect(block, contains('gm-gates-v1'));
      expect(block, contains('rev=42'));
      expect(block, contains('Flag-1010=false'));
      expect(block, contains('sig='));

      // 用同一公钥手动验签
      final inner = RegExp(
        r'```text\n(.*?)```',
        dotAll: true,
      ).firstMatch(block)!.group(1)!;
      final lines = inner.trim().split('\n');
      final sigB64 = lines.last.substring('sig='.length);
      final payload = '${lines.sublist(0, lines.length - 1).join('\n')}\n';
      final ok = await Ed25519().verify(
        utf8.encode(payload),
        signature: Signature(base64Decode(sigB64), publicKey: pubKey),
      );
      expect(ok, isTrue);

      // 用内置生产公钥验证临时私钥签的块应当失败
      final verifiedByProdKey = await RemoteGatesStorage.parseAndVerifyBlock(
        block,
      );
      expect(verifiedByProdKey, isNull);
    });
  });

  group('CurriculumService AES-GCM compatibility', () {
    test('decrypts real encrypted 2024.pdf.enc into valid PDF header', () async {
      final curriculaDir = '${Directory.current.parent.path}/assets/curricula';
      if (!Directory(curriculaDir).existsSync()) {
        return;
      }
      final grades = CurriculumService.availableGrades(
        curriculaDir: curriculaDir,
      );
      expect(grades, contains('2024'));
      final pdfBytes = await CurriculumService.decrypt(
        '2024',
        curriculaDir: curriculaDir,
      );
      expect(pdfBytes.length, greaterThan(100));
      expect(utf8.decode(pdfBytes.sublist(0, 5)), '%PDF-');
    });
  });

  group('HttpSession CookieJar', () {
    test('matches domain/path and round-trips export/import', () {
      final session = HttpSession(trustEnv: false);
      session.setCookie(
        'token',
        'jwt-abc',
        domain: 'jw.ruc.edu.cn',
        path: '/',
      );
      session.setCookie(
        'CASTGC',
        'tgt-123',
        domain: '.cas.ruc.edu.cn',
        path: '/cas',
      );

      final exported = session.exportCookies();
      expect(exported.length, 2);

      final restored = HttpSession(trustEnv: false);
      restored.importCookies(exported);
      expect(restored.getCookieDict(domain: 'jw.ruc.edu.cn')['token'], 'jwt-abc');
      expect(restored.getCookieDict(domain: 'cas.ruc.edu.cn')['CASTGC'], 'tgt-123');
      session.close();
      restored.close();
    });

    test('enforces Max-Age priority over Expires regardless of order (RFC 6265)', () {
      final session = HttpSession(trustEnv: false);
      final uri = Uri.parse('https://jw.ruc.edu.cn/api/test');

      // Case 1: Expires 在前且已过期，Max-Age 在后且为有效正数 -> Cookie 应保留并采用 Max-Age
      session.storeSetCookieHeader(
        'cookieA=valA; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Max-Age=3600',
        uri,
      );
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn')['cookieA'], 'valA');

      // Case 2: Max-Age 在前且为有效正数，Expires 在后且已过期 -> Cookie 应保留并采用 Max-Age
      session.storeSetCookieHeader(
        'cookieB=valB; Path=/; Max-Age=3600; Expires=Thu, 01 Jan 1970 00:00:00 GMT',
        uri,
      );
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn')['cookieB'], 'valB');

      // Case 3: Expires 在前且为未来日期，Max-Age 在后且 <= 0 -> Cookie 应被删除（过期）
      session.setCookie('cookieC', 'oldVal', domain: 'jw.ruc.edu.cn', path: '/');
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn')['cookieC'], 'oldVal');
      session.storeSetCookieHeader(
        'cookieC=newVal; Path=/; Expires=Wed, 21 Oct 2099 07:28:00 GMT; Max-Age=0',
        uri,
      );
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn').containsKey('cookieC'), isFalse);

      // Case 4: Max-Age 在前且 <= 0，Expires 在后且为未来日期 -> Cookie 应被删除（过期）
      session.setCookie('cookieD', 'oldVal', domain: 'jw.ruc.edu.cn', path: '/');
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn')['cookieD'], 'oldVal');
      session.storeSetCookieHeader(
        'cookieD=newVal; Path=/; Max-Age=0; Expires=Wed, 21 Oct 2099 07:28:00 GMT',
        uri,
      );
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn').containsKey('cookieD'), isFalse);

      // Case 5: 仅有 Expires 为未来日期（且支持带引号和连字符兼容） -> 正常保留
      session.storeSetCookieHeader(
        'cookieE=valE; Path=/; Expires="Wed, 21-Oct-2099 07:28:00 GMT"',
        uri,
      );
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn')['cookieE'], 'valE');

      // Case 6: 无效 Max-Age 回退到有效 Expires
      session.storeSetCookieHeader(
        'cookieF=valF; Path=/; Max-Age=not-a-number; Expires=Wed, 21 Oct 2099 07:28:00 GMT',
        uri,
      );
      expect(session.getCookieDict(domain: 'jw.ruc.edu.cn')['cookieF'], 'valF');

      session.close();
    });
  });

  group('LocalBackend in-process dispatch & WebSocketService', () {
    test('serves ApiClient endpoints without any network socket', () async {
      final api = ApiClient();
      api.dio.httpClientAdapter = LocalBackendHttpAdapter();

      final modesResp = await api.getLoginModes();
      expect(modesResp.statusCode, 200);
      expect((modesResp.data as Map)['default'], 'cas');

      final featuresResp = await api.getFeatures();
      expect(featuresResp.statusCode, 200);
      expect(((featuresResp.data as Map)['features'] as List).length, 69);

      // 校验 interval_seconds 边界拒绝 400
      await expectLater(
        () => api.updateSettings(<String, dynamic>{'interval_seconds': 10}),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'statusCode',
            400,
          ),
        ),
      );

      // 合法设置写入并生效
      final saveResp = await api.updateSettings(<String, dynamic>{
        'interval_seconds': 180,
        'work_mode': 'view',
      });
      expect(saveResp.statusCode, 200);
      final loaded = SettingsStorage.loadSettings();
      expect(loaded['interval_seconds'], 180);
      expect(loaded['work_mode'], 'view');
      expect(loaded['auto_monitor_enabled'], isFalse);
    });

    test('delivers in-process events via WebSocketService stream', () async {
      final ws = WebSocketService();
      final received = <WsEvent>[];
      final completer = Completer<void>();

      final sub = ws.eventStream.listen((event) {
        received.add(event);
        if (event.type == WsEventType.showNotification &&
            !completer.isCompleted) {
          completer.complete();
        }
      });

      ws.connect();
      BackendNotificationService.onEmitEvent = (event) {
        // 复用 LocalBackend 的事件通道
        LocalBackend.instance.dispatch(method: 'GET', path: '/');
      };
      await LocalBackend.instance.start();
      BackendNotificationService.onEmitEvent?.call(<String, dynamic>{
        'type': 'show_notification',
        'title': '测试标题',
        'message': '测试内容',
      });

      await completer.future.timeout(const Duration(seconds: 2));
      expect(received.any((e) => e.type == WsEventType.connected), isTrue);
      expect(
        received.any(
          (e) =>
              e.type == WsEventType.showNotification &&
              e.data['title'] == '测试标题',
        ),
        isTrue,
      );

      await sub.cancel();
      ws.dispose();
      await LocalBackend.instance.stop();
    });
  });

  group('TelemetryChannel GMTC1 & dual-track', () {
    tearDown(() {
      RemoteChannelConfig.overrideForTesting = null;
      TelemetryChannel.clearCacheForTesting();
    });

    test('encrypts with fixed-block padding, round-trips, and rejects tampering', () async {
      final keyBytes = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      const snapEmpty = TelemetrySnapshot(
        updatedAt: '2026-11-30T06:00:00Z',
        gatesBlock: '',
        notices: <TelemetryNotice>[],
      );
      const snapWithNotice = TelemetrySnapshot(
        updatedAt: '2026-11-30T06:05:00Z',
        gatesBlock: '```text\ngm-gates-v1\nrev=7\n```',
        notices: <TelemetryNotice>[
          TelemetryNotice(
            kind: 'blue',
            tag: 'developer-alert',
            title: '维护通知',
            body: '今晚维护\n\n```text\ngm-notice-v1\nkind=blue\n```',
          ),
        ],
      );

      final enc1 = await TelemetryCodec.encryptSnapshot(
        snapEmpty,
        keyBytes: keyBytes,
      );
      final enc2 = await TelemetryCodec.encryptSnapshot(
        snapWithNotice,
        keyBytes: keyBytes,
      );
      // 两者明文均在 4096 字节块内，密文长度完全一致（无法通过体积推断内容）
      expect(enc1.length, enc2.length);

      final dec1 = await TelemetryCodec.decryptEnvelope(
        enc1,
        keyBytes: keyBytes,
      );
      final dec2 = await TelemetryCodec.decryptEnvelope(
        enc2,
        keyBytes: keyBytes,
      );
      expect(dec1, isNotNull);
      expect(dec1!.notices, isEmpty);
      expect(dec2, isNotNull);
      expect(dec2!.gatesBlock, contains('rev=7'));
      expect(dec2.notices.length, 1);
      expect(dec2.notices.first.tag, 'developer-alert');

      // 篡改任一字节均必须失败返回 null
      final rawBytes = base64Decode(enc2);
      rawBytes[rawBytes.length - 10] ^= 0x01;
      expect(
        await TelemetryCodec.decryptEnvelope(
          base64Encode(rawBytes),
          keyBytes: keyBytes,
        ),
        isNull,
      );
    });

    test('reads primary encrypted channel via override and falls back safely', () async {
      final keyBytes = Uint8List.fromList(List<int>.generate(32, (i) => 255 - i));
      const primaryUrl = 'https://mirror.example.invalid/state.dat';
      final testCfg = ChannelEndpointConfig(
        telemetryUrl: primaryUrl,
        latestUrl: 'https://mirror.example.invalid/update.json',
        repoUrl: 'https://mirror.example.invalid/repo.git',
        branch: 'meta',
        symmetricKeyBytes: keyBytes,
      );
      RemoteChannelConfig.overrideForTesting = testCfg;

      final bundle = RemoteChannelConfig.encodeBundle(testCfg);
      final decodedCfg = RemoteChannelConfig.decodeBundle(bundle);
      expect(decodedCfg, isNotNull);
      expect(decodedCfg!.telemetryUrl, primaryUrl);
      expect(decodedCfg.symmetricKeyBytes, keyBytes);

      final keyPair = await Ed25519().newKeyPair();
      final forgedBlock = await RemoteGatesStorage.buildSignedBlock(
        gates: const <String, bool>{'Flag-1010': false},
        rev: 99,
        privateKey: keyPair,
      );
      final enc = await TelemetryCodec.encryptSnapshot(
        TelemetrySnapshot(
          updatedAt: '2026-11-30T06:10:00Z',
          gatesBlock: forgedBlock,
          notices: const <TelemetryNotice>[],
        ),
        keyBytes: keyBytes,
      );

      var hitFallback = false;
      final dio = Dio()
        ..httpClientAdapter = _MockHttpAdapter((options) async {
          if (options.uri.toString() == primaryUrl) {
            return ResponseBody.fromString(enc, 200);
          }
          if (options.uri.host == 'api.github.com') {
            hitFallback = true;
            return ResponseBody.fromString('[]', 200);
          }
          return ResponseBody.fromString('not found', 404);
        });

      final snap = await TelemetryChannel.fetchTelemetry(dio: dio);
      expect(snap, isNotNull);
      expect(snap!.gatesBlock, contains('rev=99'));

      // 伪造密钥签出的开关块不能被采纳，并允许安全回退默认通道
      final refreshRes = await RemoteGatesStorage.refresh(dio: dio);
      expect(refreshRes['applied'], isFalse);
      expect(hitFallback, isTrue);

      // 关闭 Flag-1068 后，不再触发任何 GitHub 非更新请求
      hitFallback = false;
      FeatureGatesStorage.setGate('Flag-1068', false);
      final gatedRes = await RemoteGatesStorage.refresh(dio: dio);
      expect(gatedRes['applied'], isFalse);
      expect(gatedRes['reason'], 'disabled');
      expect(hitFallback, isFalse);
      dio.close();
    });
  });

  group('Notifications format & sequencing', () {
    test('uses simplified grade and rank titles while keeping body unchanged', () {
      final emitted = <Map<String, dynamic>>[];
      final prevEmitter = BackendNotificationService.onEmitEvent;
      BackendNotificationService.onEmitEvent = emitted.add;
      addTearDown(() {
        BackendNotificationService.onEmitEvent = prevEmitter;
      });

      BackendNotificationService.sendGradesNotification(
        courseDetails: <Map<String, dynamic>>[
          <String, dynamic>{
            'kcname': '数据结构与算法',
            'cjxm1': '92',
            'cjxm3': '95',
            'zcj': '94',
            'jd': '4.0',
            'xf': '1.0',
          },
        ],
      );
      expect(emitted, hasLength(1));
      expect(emitted.last['title'], '数据结构与算法 出分了！');
      expect(emitted.last['kind'], 'grades');
      expect(emitted.last['message'], contains('平时分：92；期末分：95；加权分：94'));

      BackendNotificationService.sendGradesNotification(
        courseDetails: <Map<String, dynamic>>[
          <String, dynamic>{'kcname': '高等数学', 'zcj': '90'},
          <String, dynamic>{'kcname': '线性代数', 'zcj': '88'},
        ],
      );
      expect(emitted, hasLength(2));
      expect(emitted.last['title'], '高等数学 等 2 门 出分了！');
      expect(emitted.last['kind'], 'grades');

      BackendNotificationService.sendRankNotification(<String, dynamic>{
        'pjxfjd': '3.87',
        'bjpm': '3',
        'pm': '12',
      }, changeMsgs: <String>['专业排名: 15/100 → 12/100']);
      expect(emitted, hasLength(3));
      expect(emitted.last['title'], '您的排名有变化');
      expect(emitted.last['kind'], 'rank');
      expect(emitted.last['message'], contains('平均学分绩点：3.87'));
      expect(emitted.last['message'], contains('年名：12；班名：3'));

      expect(
        BackendNotificationService.sendNotificationPreview(false),
        startsWith('标题：高等数学 出分了！'),
      );
      expect(
        MonitorService.rankNotificationDelayAfterGrades,
        const Duration(seconds: 5),
      );
    });
  });
}

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _handler(options);

  @override
  void close({bool force = false}) {}
}
