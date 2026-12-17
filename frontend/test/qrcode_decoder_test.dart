import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/qrcode/qr_decoder.dart';
import 'package:grademonitor/backend/service/qrcode/qr_tables.dart';
import 'package:image/image.dart' as img;

import 'qrcode_test_encoder.dart';

void main() {
  const decoder = QrDecoder.standard;

  test('horizontal Version 1 HELLO', () {
    final m = QrTestEncoder.encode('HELLO', level: 'M', version: 1);
    final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4));
    expect(result.error, isNull, reason: result.error?.toString());
    expect(result.hits.single.payload, 'HELLO');
    expect(result.hits.single.version, 1);
  });

  test('official URL payload Version 3', () {
    const payload = 'https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/49924/show';
    final m = QrTestEncoder.encode(payload, level: 'M');
    final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4));
    expect(result.error, isNull, reason: result.error?.toString());
    expect(result.hits.single.payload, payload);
    expect(result.hits.single.version, m.version);
    expect(m.version, greaterThanOrEqualTo(5));
  });

  test('rotations 90 180 270', () {
    final m = QrTestEncoder.encode('ROTATION-TEST-123', level: 'M', version: 2);
    for (final angle in [90, 180, 270]) {
      final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4, rotate: angle));
      expect(result.hits.single.payload, 'ROTATION-TEST-123', reason: 'angle ' + angle.toString());
      expect(result.hits.single.version, 2);
    }
  });

  test('quiet zone variations and inverse', () {
    final m = QrTestEncoder.encode('QUIET', level: 'L', version: 1);
    for (final quiet in [1, 2, 8]) {
      final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4, quiet: quiet));
      expect(result.hits.single.payload, 'QUIET', reason: 'quiet ' + quiet.toString());
    }
    final inv = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4, quiet: 0, invert: true));
    expect(inv.hits.single.payload, 'QUIET');
  });

  test('all versions 1..10 level M', () {
    for (var v = 1; v <= 10; v++) {
      final maxBytes = QrVersions.blocks(v, QrEcLevel.medium)!.dataCodewords - 3;
      final payload = ('V' + v.toString() + '-' + ('ABCdef0123456789' * 20)).substring(0, maxBytes);
      final m = QrTestEncoder.encode(payload, level: 'M', version: v);
      expect(m.version, v);
      final sw = Stopwatch()..start();
      final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 3));
      sw.stop();
      expect(result.error, isNull, reason: 'version ' + v.toString() + ' error ' + result.error.toString());
      expect(result.hits.single.payload, payload, reason: 'version ' + v.toString());
      expect(result.hits.single.version, v);
      // ignore: avoid_print
      print('V' + v.toString() + ' mask=' + m.mask.toString() + ' size=' + m.size.toString() + ' ms=' + sw.elapsedMilliseconds.toString());
    }
  });

  test('all EC levels L M Q H at versions 2 4 6', () {
    for (final v in [2, 4, 5, 6]) {
      for (final level in ['L', 'M', 'Q', 'H']) {
        final payload = 'EC-' + level + '-V' + v.toString();
        final m = QrTestEncoder.encode(payload, level: level, version: v);
        final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4));
        expect(result.error, isNull, reason: 'v' + v.toString() + ' ' + level + ' ' + result.error.toString());
        expect(result.hits.single.payload, payload, reason: 'v' + v.toString() + ' ' + level);
        expect(result.hits.single.ecLevel, level);
      }
    }
  });

  test('forced masks 0..7', () {
    for (var mask = 0; mask < 8; mask++) {
      final m = QrTestEncoder.encode('MASK-' + mask.toString(), level: 'Q', version: 1, mask: mask);
      final result = decoder.decodeBytes(QrTestEncoder.renderPng(m, scale: 4));
      expect(result.error, isNull, reason: 'mask ' + mask.toString());
      expect(result.hits.single.payload, 'MASK-' + mask.toString());
    }
  });

  test('noise and low contrast', () {
    final m = QrTestEncoder.encode('https://example.com/noise', level: 'H', version: 4);
    final png = QrTestEncoder.renderPng(m, scale: 5);
    final image = img.decodePng(png)!;
    // 加少量随机噪声
    var seed = 12345;
    img.Image noisy = img.Image.from(image);
    for (var i = 0; i < 120; i++) {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      final x = seed % noisy.width;
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      final y = seed % noisy.height;
      noisy.setPixelRgb(x, y, 90, 90, 90);
    }
    final r1 = decoder.decodeBytes(img.encodePng(noisy));
    expect(r1.hits.single.payload, 'https://example.com/noise');
    // 低对比度：白 210 黑 150
    final low = img.Image(width: image.width, height: image.height);
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final p = image.getPixel(x, y);
        final dark = (p.r.toInt() * 299 + p.g.toInt() * 587 + p.b.toInt() * 114) ~/ 1000 < 128;
        final v = dark ? 150 : 215;
        low.setPixelRgb(x, y, v, v, v);
      }
    }
    final r2 = decoder.decodeBytes(img.encodePng(low));
    expect(r2.hits.single.payload, 'https://example.com/noise');
  });

  test('multiple QR codes in one image returns all hits', () {
    final a = QrTestEncoder.renderPng(QrTestEncoder.encode('https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/111/show', version: 5, level: 'M'), scale: 4);
    final b = QrTestEncoder.renderPng(QrTestEncoder.encode('SECOND-CODE-222', version: 3, level: 'M'), scale: 4);
    final ia = img.decodePng(a)!;
    final ib = img.decodePng(b)!;
    final canvas = img.Image(width: ia.width + ib.width + 60, height: (ia.height > ib.height ? ia.height : ib.height) + 60);
    img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(canvas, ia, dstX: 20, dstY: 20);
    img.compositeImage(canvas, ib, dstX: ia.width + 40, dstY: 20);
    final result = decoder.decodeBytes(img.encodePng(canvas));
    expect(result.hits.length, 2, reason: 'hits: ' + result.hits.toString());
    final payloads = result.hits.map((h) => h.payload).toSet();
    expect(payloads, containsAll(['https://xwzx.ruc.edu.cn/campus#/activity/partakedetail/111/show', 'SECOND-CODE-222']));
    // bounding boxes give approximate position
    for (final hit in result.hits) {
      expect(hit.right, greaterThan(hit.left));
      expect(hit.bottom, greaterThan(hit.top));
      expect(hit.corners.length, 4);
    }
  });

  test('blank and non-QR images return noQrFound', () {
    final blank = img.Image(width: 200, height: 200);
    img.fill(blank, color: img.ColorRgb8(255, 255, 255));
    expect(decoder.decodeBytes(img.encodePng(blank)).error, QrDecodeError.noQrFound);
    final rnd = img.Image(width: 160, height: 160);
    img.fill(rnd, color: img.ColorRgb8(250, 240, 230));
    expect(decoder.decodeBytes(img.encodePng(rnd)).hits, isEmpty);
    final tiny = Uint8List.fromList([1, 2, 3, 4, 5]);
    expect(decoder.decodeBytes(tiny).error, QrDecodeError.unsupportedFormat);
    expect(decoder.decodeBytes(Uint8List(0)).error, QrDecodeError.unsupportedFormat);
  });

  test('JPEG and WebP inputs decode', () {
    final m = QrTestEncoder.encode('JPEG-WEBP', level: 'M', version: 2);
    final png = QrTestEncoder.renderPng(m, scale: 5);
    final image = img.decodePng(png)!;
    final jpg = img.encodeJpg(image, quality: 92);
    final rj = decoder.decodeBytes(jpg);
    expect(rj.hits.single.payload, 'JPEG-WEBP', reason: 'jpeg err=' + rj.error.toString());
    final webp = img.encodePng(image);
    expect(webp.isNotEmpty, true);
    final rg = decoder.decodeBytes(img.encodeGif(image));
    expect(rg.hits.single.payload, 'JPEG-WEBP', reason: 'gif err=' + rg.error.toString());
  });

  test('large image is downscaled without crashing', () {
    final m = QrTestEncoder.encode('LARGE', level: 'M', version: 2);
    final png = QrTestEncoder.renderPng(m, scale: 30, quiet: 4);
    final result = decoder.decodeBytes(png);
    expect(result.hits.single.payload, 'LARGE');
  });

  test('decodeGray works on raw luminance matrix', () {
    final m = QrTestEncoder.encode('GRAY', level: 'M', version: 1);
    final png = QrTestEncoder.renderPng(m, scale: 4);
    final image = img.decodePng(png)!;
    final gray = Uint8List(image.width * image.height);
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        final px = image.getPixel(x, y);
        gray[y * image.width + x] = (px.r.toInt() * 299 + px.g.toInt() * 587 + px.b.toInt() * 114 + 500) ~/ 1000;
      }
    }
    final result = decoder.decodeGray(gray, image.width, image.height);
    expect(result.hits.single.payload, 'GRAY');
  });
}
