import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/checkin/checkin_code_parser.dart';
import 'package:grademonitor/backend/service/checkin/checkin_verifier.dart';
import 'package:grademonitor/backend/service/qrcode/qr_decoder.dart';
import 'package:grademonitor/backend/service/qrcode/qr_image_picker.dart';
import 'package:grademonitor/providers/checkin_provider.dart';
import 'package:grademonitor/views/checkin/qr_scan_page.dart';

import 'qrcode_test_encoder.dart';

const String _official = 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show';

/// 测试用假图片源：不访问平台通道，不访问真实相机/相册。
class _FakePicker implements QrImagePicker, QrLiveCameraInput {
  _FakePicker({
    this.galleryImage,
    this.galleryError,
    this.galleryReturnsNull = false,
    this.cameraPreview,
    this.cameraError,
    this.cameraFrames = const <QrCameraFrame>[],
    this.torchSupported = false,
  });

  QrPickedImage? galleryImage;
  QrInputException? galleryError;
  bool galleryReturnsNull;
  QrCameraPreview? cameraPreview;
  QrInputException? cameraError;
  List<QrCameraFrame> cameraFrames;
  int _frameIndex = 0;
  int galleryCalls = 0;
  int cameraCalls = 0;
  int startCameraCalls = 0;
  int stopCameraCalls = 0;
  int acquireFrameCalls = 0;
  int clipboardCalls = 0;
  int torchCalls = 0;
  final List<bool> torchValues = <bool>[];
  bool torchSupported;

  @override
  Future<QrPickedImage?> pickFromGallery() async {
    galleryCalls++;
    final e = galleryError;
    if (e != null) throw e;
    if (galleryReturnsNull) return null;
    return galleryImage;
  }

  @override
  Future<QrPickedImage?> capturePhoto() async {
    cameraCalls++;
    final e = galleryError;
    if (e != null) throw e;
    return galleryImage;
  }

  @override
  Future<QrPickedImage?> readClipboardImage() async {
    clipboardCalls++;
    final e = galleryError;
    if (e != null) throw e;
    return galleryImage;
  }

  @override
  Future<bool> setTorch(bool on) async {
    torchCalls++;
    torchValues.add(on);
    return torchSupported;
  }

  @override
  Future<QrCameraPreview?> startCameraPreview() async {
    startCameraCalls++;
    final e = cameraError;
    if (e != null) throw e;
    return cameraPreview;
  }

  @override
  Future<QrCameraFrame?> acquireCameraFrame() async {
    acquireFrameCalls++;
    if (_frameIndex >= cameraFrames.length) return null;
    return cameraFrames[_frameIndex++];
  }

  @override
  Future<void> stopCameraPreview() async {
    stopCameraCalls++;
  }
}

class _FakeDecoder extends QrDecoder {
  _FakeDecoder(this.result);
  QrDecodeResult result;
  int calls = 0;
  Uint8List? lastBytes;

  @override
  Future<QrDecodeResult> decodeBytesAsync(Uint8List imageBytes) async {
    calls++;
    lastBytes = imageBytes;
    return result;
  }

  @override
  QrDecodeResult decodeBytes(Uint8List imageBytes) {
    calls++;
    lastBytes = imageBytes;
    return result;
  }

  @override
  Future<QrDecodeResult> decodeGrayAsync(Uint8List gray, int width, int height) async {
    calls++;
    lastBytes = gray;
    return result;
  }
}

QrDecodeResult _hits(List<String> payloads) => QrDecodeResult(
      hits: [
        for (final p in payloads)
          QrCodeHit(
            payload: p,
            left: 0,
            top: 0,
            right: 100,
            bottom: 100,
            corners: const <QrPoint>[
              QrPoint(0, 0),
              QrPoint(100, 0),
              QrPoint(100, 100),
              QrPoint(0, 100),
            ],
            version: 2,
            ecLevel: 'M',
          ),
      ],
    );

Widget _host({required Widget child}) => MaterialApp(home: Scaffold(body: Center(child: child)));

void main() {
  final fakeBytes = Uint8List.fromList(<int>[137, 80, 78, 71, 1, 2, 3]);

  group('QrScanController 会话状态', () {
    test('识别后暂停、去重同一 payload，不重复触发', () async {
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final decoder = _FakeDecoder(_hits(<String>[_official]));
      final c = QrScanController(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10));
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.paused, isTrue);
      expect(c.phase, QrScanPhase.ready);
      expect(c.triggerCount, 1);
      expect(c.outcome?.verification.recognized, isTrue);
      expect(c.outcome?.verification.status, CheckinStatus.notSigned);
      expect(c.outcome?.verification.isSuccess, isFalse);
      // 同一 payload 再次识别：暂停期间直接忽略。
      await c.acquire(QrImageSource.gallery);
      expect(picker.galleryCalls, 1);
      expect(c.triggerCount, 1);
      await c.handleDecodeResult(_hits(<String>[_official]));
      expect(c.triggerCount, 1);
      expect(c.outcome?.verification.recognized, isTrue);
      expect(c.seenPayloads, <String>{_official});
    });

    test('未知内容不猜活动编号，不给出官方入口', () async {
      final decoder = _FakeDecoder(_hits(<String>['hello world']));
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10));
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      final v = c.outcome!.verification;
      expect(v.recognized, isFalse);
      expect(v.aid, isNull);
      expect(v.officialUri, isNull);
      expect(v.canOpenOfficialFlow, isFalse);
      expect(v.status, CheckinStatus.unknown);
      expect(c.errorMessage, isNull);
      expect(c.paused, isTrue);
    });

    test('多码保存候选列表并由用户选择', () async {
      final decoder = _FakeDecoder(_hits(<String>[_official, 'https://example.com/x', '12345']));
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10));
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.phase, QrScanPhase.multiple);
      expect(c.hits.length, 3);
      expect(c.outcome, isNull);
      expect(c.paused, isTrue);
      await c.selectHit(0);
      expect(c.outcome?.verification.aid, '49924');
      expect(c.outcome?.verification.recognized, isTrue);
      expect(c.triggerCount, 1);
    });

    test('多码列表重复 payload 过滤', () async {
      final decoder = _FakeDecoder(_hits(<String>[_official, _official]));
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, decoder: decoder);
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.camera);
      expect(c.phase, QrScanPhase.ready);
      expect(c.triggerCount, 1);
      expect(c.hits.length, 1);
    });

    test('相册拒权显示提示但不崩溃，可再次选图成功', () async {
      final picker = _FakePicker(galleryError: const QrInputException(QrInputErrorCode.permissionDenied, '相册权限被拒绝'));
      final c = QrScanController(picker: picker, decoder: _FakeDecoder(_hits(<String>[_official])));
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.inputError, QrInputErrorCode.permissionDenied);
      expect(c.errorMessage, isNotEmpty);
      expect(c.phase, QrScanPhase.failed);
      expect(c.canScan, isTrue);
      picker.galleryError = null;
      picker.galleryImage = QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery);
      await c.acquire(QrImageSource.gallery);
      expect(c.outcome?.verification.recognized, isTrue);
    });

    test('平台通道缺失 (MissingPluginException) 降级为提示', () async {
      final picker = _FakePicker(galleryError: const QrInputException(QrInputErrorCode.missingPlugin, '当前平台不支持'));
      final c = QrScanController(picker: picker, decoder: _FakeDecoder(_hits(<String>[_official])));
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.camera);
      expect(c.inputError, QrInputErrorCode.missingPlugin);
      expect(c.phase, QrScanPhase.failed);
      expect(picker.cameraCalls, 1);
    });

    test('未识别到二维码给出失败提示，不暂停', () async {
      final decoder = _FakeDecoder(const QrDecodeResult(hits: <QrCodeHit>[], error: QrDecodeError.noQrFound));
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, decoder: decoder);
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.phase, QrScanPhase.failed);
      expect(c.errorMessage, contains('未识别到二维码'));
      expect(c.paused, isFalse);
      expect(c.canScan, isTrue);
    });

    test('不支持的图片格式给出明确提示', () async {
      final decoder = _FakeDecoder(const QrDecodeResult(hits: <QrCodeHit>[], error: QrDecodeError.unsupportedFormat));
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, decoder: decoder);
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.errorMessage, '不支持该图片格式');
    });

    test('cancel 返回 null 回到 idle，不产生错误', () async {
      final picker = _FakePicker(galleryReturnsNull: true);
      final c = QrScanController(picker: picker);
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.phase, QrScanPhase.idle);
      expect(c.errorMessage, isNull);
      expect(c.outcome, isNull);
    });

    test('dispose 通知相机释放；重置后可重新扫描', () async {
      final decoder = _FakeDecoder(_hits(<String>[_official]));
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10));
      final events = <bool>[];
      c.onCameraStateChanged = (on) async => events.add(on);
      await c.acquire(QrImageSource.gallery);
      expect(c.paused, isTrue);
      c.reset();
      expect(c.paused, isFalse);
      expect(c.outcome, isNull);
      expect(c.seenPayloads, isEmpty);
      c.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(events, <bool>[false]);
    });

    test('真实解码路径：合成 PNG 经会话识别官方 URL', () async {
      final qr = QrTestEncoder.encode(_official, level: 'M', version: 5);
      final png = QrTestEncoder.renderPng(qr, scale: 4, quiet: 4);
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: png, source: QrImageSource.gallery));
      final c = QrScanController(picker: picker, now: () => DateTime.utc(2026, 12, 17, 10));
      addTearDown(c.dispose);
      await c.acquire(QrImageSource.gallery);
      expect(c.outcome?.payload, _official);
      expect(c.outcome?.verification.recognized, isTrue);
      expect(c.outcome?.verification.aid, '49924');
      expect(c.outcome?.verification.isSuccess, isFalse);
      expect(c.triggerCount, 1);
    });

    test('上下文显示已签到或过期时不会变成 success', () async {
      final verifier = CheckinVerifier();
      final expired = QrScanController(
        decoder: _FakeDecoder(_hits(<String>[_official])),
        verifier: verifier,
        contextProvider: (aid) async => CheckinContext(now: DateTime.utc(2026, 12, 17, 10), signEnd: DateTime.utc(2026, 12, 17, 9)),
      );
      addTearDown(expired.dispose);
      await expired.handleDecodeResult(_hits(<String>[_official]));
      expect(expired.outcome?.verification.status, CheckinStatus.expired);
      expect(expired.outcome?.verification.isSuccess, isFalse);
      final signed = QrScanController(
        decoder: _FakeDecoder(_hits(<String>['12345'])),
        verifier: verifier,
        contextProvider: (aid) async => CheckinContext(now: DateTime.utc(2026, 12, 17, 10), alreadySigned: true),
      );
      addTearDown(signed.dispose);
      await signed.handleDecodeResult(_hits(<String>['12345']));
      expect(signed.outcome?.verification.status, CheckinStatus.signed);
      expect(signed.outcome?.verification.isSuccess, isFalse);
    });
  });

  group('QrScanPage Widget', () {
    testWidgets('桌面弹窗约 480×440，选择图片按钮始终存在，粘贴按钮存在', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final picker = _FakePicker(galleryReturnsNull: true);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF8B1A1A)),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  showQrScanDialog(context, options: QrScanOptions(picker: picker, decoder: _FakeDecoder(_hits(<String>[_official]))));
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(QrScanPage), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);
      // 卡片尺寸 480×440，居中显示在 1280×800 中。
      final pageFinder = find.byType(QrScanPage);
      final size = tester.getSize(pageFinder);
      expect(size.width, closeTo(480, 1.0));
      expect(size.height, closeTo(440, 1.0));
      final center = tester.getCenter(pageFinder);
      expect(center.dx, closeTo(640, 2.0));
      expect(center.dy, closeTo(400, 2.0));
      expect(find.text('选择图片'), findsOneWidget);
      expect(find.text('粘贴图片'), findsOneWidget);
      expect(find.text('扫码签到'), findsOneWidget);
      expect(find.text('拖入图片，或选择图片、粘贴图片'), findsOneWidget);
      // 无溢出。
      expect(tester.takeException(), isNull);
    });

    testWidgets('点击选择图片走假 picker 并显示已识别与活动编号，不显示签到成功', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final decoder = _FakeDecoder(_hits(<String>[_official]));
      var opened = 0;
      Uri? openedUri;
      CheckinVerification? reported;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrScanPage(
            options: QrScanOptions(
              picker: picker,
              decoder: decoder,
              now: () => DateTime.utc(2026, 12, 17, 10),
              openOfficial: (uri) async {
                opened++;
                openedUri = uri;
                return true;
              },
            ),
            onVerification: (v) => reported = v,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(picker.galleryCalls, 1);
      expect(decoder.calls, 1);
      expect(find.text('已识别'), findsOneWidget);
      expect(find.text('49924'), findsOneWidget);
      expect(find.text('进入官方签到'), findsOneWidget);
      expect(find.text('是否进入官方签到流程？'), findsOneWidget);
      expect(find.textContaining('签到成功'), findsNothing);
      expect(reported?.recognized, isTrue);
      expect(reported?.isSuccess, isFalse);
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);

      // 点击进入官方签到：先确认，launcher 未被调用。
      await tester.tap(find.byKey(const ValueKey<String>('qr-open-official-button')));
      await tester.pumpAndSettle();
      expect(find.text('前往官方页面'), findsOneWidget);
      expect(opened, 0);
      // 取消不调用。
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(opened, 0);
      // 再次确认打开。
      await tester.tap(find.byKey(const ValueKey<String>('qr-open-official-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('前往官方页面'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(opened, 1);
      expect(openedUri?.scheme, 'https');
      expect(openedUri?.host, 'xwzx.ruc.edu.cn');
      expect(openedUri.toString(), _official);
      // 打开官方页面后仍不显示签到成功。
      expect(find.textContaining('签到成功'), findsNothing);
      expect(find.text('已识别'), findsOneWidget);
    });

    testWidgets('相册权限被拒绝时显示简短状态，选择图片按钮仍存在可继续选图', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final picker = _FakePicker(galleryError: const QrInputException(QrInputErrorCode.permissionDenied, '相册权限被拒绝'));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrScanPage(options: QrScanOptions(picker: picker, decoder: _FakeDecoder(_hits(<String>[_official])))),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(find.text('相册权限被拒绝'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);
      // 再次选图恢复成功。
      picker.galleryError = null;
      picker.galleryImage = QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery);
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(find.text('已识别'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('多码时展示列表，点击选中后才给出校验结果', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final decoder = _FakeDecoder(_hits(<String>[
        'https://example.com/not-official',
        _official,
        '887766',
      ]));
      var verifications = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrScanPage(
            options: QrScanOptions(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10)),
            onVerification: (_) => verifications++,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(find.text('识别到多个二维码，请选择'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-hit-0')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-hit-1')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-hit-2')), findsOneWidget);
      expect(find.text('未识别的二维码'), findsOneWidget);
      expect(find.text('官方活动 49924'), findsOneWidget);
      expect(find.text('活动编号 887766'), findsOneWidget);
      expect(verifications, 0);
      expect(find.textContaining('example.com'), findsNothing);
      await tester.tap(find.byKey(const ValueKey<String>('qr-hit-1')));
      await tester.pumpAndSettle();
      expect(verifications, 1);
      expect(find.text('已识别'), findsOneWidget);
      expect(find.text('49924'), findsOneWidget);
    });

    testWidgets('重复 payload 不重复触发（Widget 层）', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final decoder = _FakeDecoder(_hits(<String>[_official]));
      var verifications = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrScanPage(
            options: QrScanOptions(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10)),
            onVerification: (_) => verifications++,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(verifications, 1);
      // 结果态下再次点击选择图片不会重新触发。
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(picker.galleryCalls, 1);
      expect(verifications, 1);
      // 重新扫描后同一 payload 仍被会话去重，不会再次触发校验。
      await tester.tap(find.byKey(const ValueKey<String>('qr-rescan-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(picker.galleryCalls, 2);
      expect(verifications, 1);
    });

    testWidgets('未知/非官方码明确显示未识别且没有进入官方签到按钮', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final picker = _FakePicker(galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery));
      final decoder = _FakeDecoder(_hits(<String>['https://evil.example/x']));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: QrScanPage(options: QrScanOptions(picker: picker, decoder: decoder))),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(find.text('未识别'), findsOneWidget);
      expect(find.text('该内容不是学校官方活动签到码。'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-open-official-button')), findsNothing);
      expect(find.textContaining('evil.example'), findsNothing);
    });

    testWidgets('移动端：直接请求相机权限展示实时预览、手电筒可切换、不显示打开相机按钮，且选图可用', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final picker = _FakePicker(
        galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery),
        cameraPreview: const QrCameraPreview(
          textureId: 7,
          width: 640,
          height: 480,
          quarterTurns: 1,
          torchAvailable: true,
        ),
        cameraFrames: <QrCameraFrame>[
          QrCameraFrame(grayBytes: Uint8List(64), width: 8, height: 8),
        ],
        torchSupported: true,
      );
      final decoder = _FakeDecoder(_hits(<String>[_official]));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showQrScanDialog(context, options: QrScanOptions(picker: picker, decoder: decoder, now: () => DateTime.utc(2026, 12, 17, 10))),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(QrScanPage), findsOneWidget);
      final regions = tester.widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.descendant(
          of: find.byType(QrScanPage),
          matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        ),
      );
      expect(regions, isNotEmpty);
      expect(regions.first.value.statusBarIconBrightness, Brightness.light);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-torch-button')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-open-camera-button')), findsNothing);
      expect(find.text('打开相机拍照'), findsNothing);
      expect(picker.startCameraCalls, 1);
      // 首帧解码后进入识别结果；关闭结果回到扫描态后仍可切换手电筒与选图。
      expect(find.text('已识别'), findsOneWidget);
      // 重新扫描并测试手电筒开关。
      await tester.tap(find.byKey(const ValueKey<String>('qr-rescan-button')));
      await tester.pump();
      expect(find.byType(Texture), findsOneWidget);
      expect(find.text('将活动签到码放入框内'), findsOneWidget);
      expect(tester.getBottomRight(find.byKey(const ValueKey<String>('qr-gallery-button'))).dy, lessThanOrEqualTo(780));
      // 闪光灯开启与关闭均正常生效。
      await tester.tap(find.byKey(const ValueKey<String>('qr-torch-button')));
      await tester.pump();
      expect(picker.torchValues, contains(true));
      expect(find.byIcon(Icons.flashlight_on_rounded), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('qr-torch-button')));
      await tester.pump();
      expect(picker.torchValues, <bool>[true, false]);
      expect(find.byIcon(Icons.flashlight_off_rounded), findsOneWidget);
      // 相册返回另一个官方活动码，避免与相机已识别的 payload 去重。
      decoder.result = _hits(<String>['https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/60001/show']);
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('已识别'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('移动端相机拒权时直接显示提示与授权按钮，且仍可选图', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final picker = _FakePicker(
        cameraError: const QrInputException(QrInputErrorCode.permissionDenied, '相机权限被拒绝'),
        galleryImage: QrPickedImage(bytes: fakeBytes, source: QrImageSource.gallery),
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: QrScanPage(options: QrScanOptions(picker: picker, decoder: _FakeDecoder(_hits(<String>[_official]))))),
      ));
      await tester.pumpAndSettle();
      expect(picker.startCameraCalls, 1);
      expect(find.text('相机权限被拒绝'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-retry-camera-button')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('qr-gallery-button')));
      await tester.pumpAndSettle();
      expect(find.text('已识别'), findsOneWidget);
    });

    testWidgets('移动端窄屏 320 宽无溢出', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final picker = _FakePicker();
      await tester.pumpWidget(MaterialApp(home: QrScanPage(options: QrScanOptions(picker: picker))));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('qr-gallery-button')), findsOneWidget);
    });
  });
}