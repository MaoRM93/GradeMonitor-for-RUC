/// 纯 Dart 二维码解码器（不依赖任何原生库或第三方识别包）。
///
/// 覆盖范围：Version 1-10（21x21 到 57x57），纠错等级 L/M/Q/H，Byte / 数字 /
/// 字母数字模式，ECI（UTF-8 / Latin-1），多块交织与 Reed-Solomon 纠错。
/// 输入为像素 RGBA 或灰度矩阵；图像文件格式由 image 包解码（PNG/JPEG/WebP 等），
/// 自动应用 EXIF orientation，并在内存中缩小到最长边 maxImageSide。
library;

import 'dart:convert' show utf8;
import 'dart:isolate' show Isolate;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'qr_tables.dart';

/// 解码失败原因。
enum QrDecodeError {
  /// 图片有效，但未找到可解码的二维码。
  noQrFound,

  /// 图片格式不受支持（或不是受支持的位图格式）。当前 image 包支持 PNG/JPEG/
  /// WebP（VP8/VP8L/动图/透明）/GIF/BMP/TIFF 等；SVG、HEIC 等不支持。
  unsupportedFormat,

  /// 找到了疑似二维码的结构，但纠错或数据解析失败。
  decodeFailed,

  /// 图片像素数或边长超出安全上限。
  imageTooLarge,
}

/// 图像坐标系中的点（像素坐标，x 向右、y 向下）。
class QrPoint {
  const QrPoint(this.x, this.y);
  final double x;
  final double y;

  @override
  String toString() => 'QrPoint(${x.toStringAsFixed(1)}, ${y.toStringAsFixed(1)})';
}

/// 单个二维码命中结果。
class QrCodeHit {
  const QrCodeHit({
    required this.payload,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.corners = const <QrPoint>[],
    this.version,
    this.ecLevel,
  });

  final String payload;
  final int left;
  final int top;
  final int right;
  final int bottom;

  /// 二维码外轮廓四角，顺序为左上、右上、右下、左下（按码自身方向）。
  final List<QrPoint> corners;
  final int? version;
  final String? ecLevel;

  @override
  String toString() =>
      'QrCodeHit(version=$version, ec=$ecLevel, box=$left,$top-$right,$bottom)';
}

/// 解码结果。有命中时 error 为 null；无命中时给出原因。
class QrDecodeResult {
  const QrDecodeResult({this.hits = const <QrCodeHit>[], this.error});

  final List<QrCodeHit> hits;
  final QrDecodeError? error;

  bool get hasHits => hits.isNotEmpty;

  String? get errorMessage => switch (error) {
        QrDecodeError.noQrFound => '未识别到二维码',
        QrDecodeError.unsupportedFormat => '暂不支持该图片格式',
        QrDecodeError.decodeFailed => '二维码不完整或过于模糊',
        QrDecodeError.imageTooLarge => '图片尺寸过大',
        null => null,
      };
}

/// 二维码解码器。无状态、可复用；所有计算均为纯 Dart。
class QrDecoder {
  const QrDecoder({this.maxImageSide = 1280, this.maxInputPixels = 50000000});

  /// 解码前把图片最长边缩小到该值以内。
  final int maxImageSide;

  /// 安全上限：超过后直接返回 imageTooLarge，避免解码时内存暴涨。
  final int maxInputPixels;

  static const QrDecoder standard = QrDecoder();

  /// 解码图片字节（PNG/JPEG/WebP/GIF/BMP/TIFF 等 image 包支持格式）。
  QrDecodeResult decodeBytes(Uint8List imageBytes) {
    if (imageBytes.isEmpty) {
      return const QrDecodeResult(error: QrDecodeError.unsupportedFormat);
    }
    final kind = _sniffImageKind(imageBytes);
    if (kind == _ImageKind.unknown) {
      return const QrDecodeResult(error: QrDecodeError.unsupportedFormat);
    }
    final headerDims = _readHeaderDimensions(imageBytes, kind);
    if (headerDims != null) {
      final pixels = headerDims.$1 * headerDims.$2;
      if (pixels > maxInputPixels) {
        return const QrDecodeResult(error: QrDecodeError.imageTooLarge);
      }
    }
    img.Image? decoded;
    try {
      decoded = img.decodeImage(imageBytes);
    } catch (_) {
      decoded = null;
    }
    if (decoded == null) {
      return const QrDecodeResult(error: QrDecodeError.decodeFailed);
    }
    if (decoded.width * decoded.height > maxInputPixels) {
      return const QrDecodeResult(error: QrDecodeError.imageTooLarge);
    }
    img.Image oriented;
    try {
      oriented = img.bakeOrientation(decoded);
    } catch (_) {
      oriented = decoded;
    }
    var work = oriented;
    final maxSide = math.max(work.width, work.height);
    if (maxSide > maxImageSide && maxSide > 0) {
      final scale = maxImageSide / maxSide;
      final nw = math.max(1, (work.width * scale).round());
      final nh = math.max(1, (work.height * scale).round());
      try {
        work = img.copyResize(
          work,
          width: nw,
          height: nh,
          interpolation: img.Interpolation.average,
        );
      } catch (_) {
        work = oriented;
      }
    }
    final rgbaImage = work.convert(numChannels: 4);
    final rgba = rgbaImage.getBytes(order: img.ChannelOrder.rgba);
    return decodeRgba(rgba, rgbaImage.width, rgbaImage.height);
  }

  /// 在后台 isolate 中执行 [decodeBytes]，避免大图解码阻塞 UI 线程。
  /// 当前 isolate 不可用时退回同步解码。
  Future<QrDecodeResult> decodeBytesAsync(Uint8List imageBytes) async {
    if (imageBytes.isEmpty) {
      return const QrDecodeResult(error: QrDecodeError.unsupportedFormat);
    }
    try {
      final side = maxImageSide;
      final maxPixels = maxInputPixels;
      final copy = Uint8List.fromList(imageBytes);
      return await Isolate.run<QrDecodeResult>(() {
        return QrDecoder(maxImageSide: side, maxInputPixels: maxPixels).decodeBytes(copy);
      });
    } catch (_) {
      return decodeBytes(imageBytes);
    }
  }

  /// 解码 RGBA8888 像素（row-major，每像素 4 字节 R,G,B,A）。
  QrDecodeResult decodeRgba(Uint8List rgba, int width, int height) {
    if (width <= 0 || height <= 0 || width * height > maxInputPixels) {
      return const QrDecodeResult(error: QrDecodeError.imageTooLarge);
    }
    if (rgba.length < width * height * 4) {
      return const QrDecodeResult(error: QrDecodeError.decodeFailed);
    }
    final gray = Uint8List(width * height);
    var p = 0;
    for (var i = 0; i < gray.length; i++) {
      final r = rgba[p];
      final g = rgba[p + 1];
      final b = rgba[p + 2];
      final a = rgba[p + 3];
      // 透明像素视为白色；不透明像素按 ITU-R BT.601 亮度。
      var lum = (r * 299 + g * 587 + b * 114 + 500) ~/ 1000;
      if (a < 255) {
        lum = (lum * a + 255 * (255 - a)) ~/ 255;
      }
      gray[i] = lum;
      p += 4;
    }
    return _decodeGrayInternal(gray, width, height);
  }

  /// 解码灰度亮度矩阵（row-major，每像素 1 字节，0 黑 255 白）。
  QrDecodeResult decodeGray(Uint8List gray, int width, int height) {
    if (width <= 0 || height <= 0 || width * height > maxInputPixels) {
      return const QrDecodeResult(error: QrDecodeError.imageTooLarge);
    }
    if (gray.length < width * height) {
      return const QrDecodeResult(error: QrDecodeError.decodeFailed);
    }
    final grayCopy = gray.length == width * height
        ? gray
        : Uint8List.sublistView(gray, 0, width * height);
    return _decodeGrayInternal(grayCopy, width, height);
  }

  /// 在后台 isolate 中执行 [decodeGray]，避免实时相机预览帧阻塞 UI 线程。
  Future<QrDecodeResult> decodeGrayAsync(Uint8List gray, int width, int height) async {
    if (gray.isEmpty || width <= 0 || height <= 0) {
      return const QrDecodeResult(error: QrDecodeError.noQrFound);
    }
    try {
      final side = maxImageSide;
      final maxPixels = maxInputPixels;
      final copy = Uint8List.fromList(gray);
      return await Isolate.run<QrDecodeResult>(() {
        return QrDecoder(maxImageSide: side, maxInputPixels: maxPixels)
            .decodeGray(copy, width, height);
      });
    } catch (_) {
      return decodeGray(gray, width, height);
    }
  }

  QrDecodeResult _decodeGrayInternal(Uint8List gray, int width, int height) {
    if (width < 21 || height < 21) {
      return const QrDecodeResult(error: QrDecodeError.noQrFound);
    }
    final otsu = _otsuThreshold(gray);
    final attempts = <_BitMatrix>[
      _BitMatrix(_binarizeGlobal(gray, width, height, otsu), width, height),
      _BitMatrix(
        _binarizeGlobal(gray, width, height, math.min(255, (otsu * 0.92).round())),
        width,
        height,
      ),
      _BitMatrix(_binarizeAdaptive(gray, width, height), width, height),
      // 反色码（深底浅码）也尝试一次：翻转 Otsu 结果。
      _BitMatrix(
        _invertBits(_binarizeGlobal(gray, width, height, otsu)),
        width,
        height,
      ),
    ];
    var sawQrLike = false;
    final hits = <QrCodeHit>[];
    for (final bits in attempts) {
      final patterns = _findFinderPatterns(bits);
      if (patterns.isEmpty) continue;
      final outcome = _decodeAll(bits, patterns);
      if (outcome.$1.isNotEmpty) {
        _mergeHits(hits, outcome.$1);
      }
      sawQrLike = sawQrLike || outcome.$2;
    }
    if (hits.isNotEmpty) {
      return QrDecodeResult(hits: List.unmodifiable(hits));
    }
    return QrDecodeResult(
      error: sawQrLike ? QrDecodeError.decodeFailed : QrDecodeError.noQrFound,
    );
  }

  void _mergeHits(List<QrCodeHit> into, List<QrCodeHit> more) {
    for (final h in more) {
      final duplicate = into.any((e) =>
          e.payload == h.payload &&
          (e.left - h.left).abs() <= 6 &&
          (e.top - h.top).abs() <= 6);
      if (!duplicate) into.add(h);
    }
  }
}

// ---------------------------------------------------------------------------
// 图像格式与二值化
// ---------------------------------------------------------------------------

enum _ImageKind { png, jpeg, webp, gif, bmp, tiff, unknown }

_ImageKind _sniffImageKind(Uint8List b) {
  bool starts(List<int> sig) {
    if (b.length < sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (b[i] != sig[i]) return false;
    }
    return true;
  }

  if (starts(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return _ImageKind.png;
  }
  if (starts(const <int>[0xFF, 0xD8, 0xFF])) return _ImageKind.jpeg;
  if (b.length >= 12 &&
      starts(const <int>[0x52, 0x49, 0x46, 0x46]) &&
      b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50) {
    return _ImageKind.webp;
  }
  if (starts(const <int>[0x47, 0x49, 0x46, 0x38])) return _ImageKind.gif;
  if (starts(const <int>[0x42, 0x4D])) return _ImageKind.bmp;
  if (starts(const <int>[0x49, 0x49, 0x2A, 0x00]) ||
      starts(const <int>[0x4D, 0x4D, 0x00, 0x2A])) {
    return _ImageKind.tiff;
  }
  return _ImageKind.unknown;
}

(int, int)? _readHeaderDimensions(Uint8List b, _ImageKind kind) {
  int be16(int o) => (b[o] << 8) | b[o + 1];
  int be32(int o) => (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
  int le16(int o) => b[o] | (b[o + 1] << 8);
  int le32(int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);
  try {
    switch (kind) {
      case _ImageKind.png:
        if (b.length >= 24) return (be32(16), be32(20));
      case _ImageKind.gif:
        if (b.length >= 10) return (le16(6), le16(8));
      case _ImageKind.bmp:
        if (b.length >= 26) return (le32(18), le32(22).abs());
      case _ImageKind.jpeg:
        var i = 2;
        while (i + 8 < b.length) {
          if (b[i] != 0xFF) {
            i++;
            continue;
          }
          var marker = b[i + 1];
          while (marker == 0xFF && i + 2 < b.length) {
            i++;
            marker = b[i + 1];
          }
          if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
            i += 2;
            continue;
          }
          if (marker == 0xD9 || marker == 0xDA) break;
          final len = be16(i + 2);
          if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
            final h = be16(i + 5);
            final w = be16(i + 7);
            return (w, h);
          }
          if (len < 2) break;
          i += 2 + len;
        }
      case _ImageKind.webp:
        // 仅解析 VP8X / VP8L / VP8 的粗略尺寸做上限检查；解析失败交给 image 包。
        if (b.length >= 30) {
          final fourcc = String.fromCharCodes(b.sublist(12, 16));
          if (fourcc == 'VP8X') {
            final w = 1 + (b[24] | (b[25] << 8) | (b[26] << 16));
            final h = 1 + (b[27] | (b[28] << 8) | (b[29] << 16));
            return (w, h);
          }
          if (fourcc == 'VP8L') {
            final v = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
            return ((v & 0x3FFF) + 1, ((v >> 14) & 0x3FFF) + 1);
          }
          if (fourcc == 'VP8 ') {
            final w = le16(26) & 0x3FFF;
            final h = le16(28) & 0x3FFF;
            return (w, h);
          }
        }
      case _ImageKind.tiff:
        return null;
      case _ImageKind.unknown:
        return null;
    }
  } catch (_) {
    return null;
  }
  return null;
}

int _otsuThreshold(Uint8List gray) {
  final hist = List<int>.filled(256, 0);
  for (final v in gray) {
    hist[v]++;
  }
  final total = gray.length;
  var sumAll = 0;
  for (var i = 0; i < 256; i++) {
    sumAll += i * hist[i];
  }
  var sumB = 0.0;
  var wB = 0;
  var best = 0.0;
  var threshold = 127;
  for (var t = 0; t < 256; t++) {
    wB += hist[t];
    if (wB == 0) continue;
    final wF = total - wB;
    if (wF == 0) break;
    sumB += t * hist[t];
    final mB = sumB / wB;
    final mF = (sumAll - sumB) / wF;
    final between = wB * wF * (mB - mF) * (mB - mF);
    if (between > best) {
      best = between;
      threshold = t;
    }
  }
  return threshold;
}

Uint8List _binarizeGlobal(Uint8List gray, int w, int h, int threshold) {
  final out = Uint8List(w * h);
  for (var i = 0; i < out.length; i++) {
    out[i] = gray[i] <= threshold ? 1 : 0;
  }
  return out;
}

Uint8List _invertBits(Uint8List bits) {
  final out = Uint8List(bits.length);
  for (var i = 0; i < bits.length; i++) {
    out[i] = bits[i] ^ 1;
  }
  return out;
}

/// Bradley 局部自适应阈值（积分图），用于光照不均的图片。
Uint8List _binarizeAdaptive(Uint8List gray, int w, int h) {
  final integral = Int64List((w + 1) * (h + 1));
  for (var y = 0; y < h; y++) {
    var rowSum = 0;
    final above = y * (w + 1);
    final cur = (y + 1) * (w + 1);
    final gRow = y * w;
    for (var x = 0; x < w; x++) {
      rowSum += gray[gRow + x];
      integral[cur + x + 1] = integral[above + x + 1] + rowSum;
    }
  }
  final half = math.max(8, math.min(w, h) ~/ 12);
  final out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    final y0 = math.max(0, y - half);
    final y1 = math.min(h - 1, y + half);
    for (var x = 0; x < w; x++) {
      final x0 = math.max(0, x - half);
      final x1 = math.min(w - 1, x + half);
      final count = (x1 - x0 + 1) * (y1 - y0 + 1);
      final sum = integral[(y1 + 1) * (w + 1) + (x1 + 1)] -
          integral[y0 * (w + 1) + (x1 + 1)] -
          integral[(y1 + 1) * (w + 1) + x0] +
          integral[y0 * (w + 1) + x0];
      out[y * w + x] = gray[y * w + x] * count < sum * 0.88 ? 1 : 0;
    }
  }
  return out;
}

class _BitMatrix {
  _BitMatrix(this.data, this.width, this.height);
  final Uint8List data;
  final int width;
  final int height;

  int get(int x, int y) => data[y * width + x];
}

// ---------------------------------------------------------------------------
// 定位图案查找
// ---------------------------------------------------------------------------

class _FinderPattern {
  _FinderPattern(this.x, this.y, this.moduleSize);
  double x;
  double y;
  double moduleSize;
  int count = 1;
}

bool _foundPatternCross(int a, int b, int c, int d, int e) {
  final total = a + b + c + d + e;
  if (total < 7) return false;
  final module = total / 7.0;
  final maxVariance = module * 0.72;
  return (a - module).abs() < maxVariance &&
      (b - module).abs() < maxVariance &&
      (c - 3 * module).abs() < 3 * maxVariance &&
      (d - module).abs() < maxVariance &&
      (e - module).abs() < maxVariance;
}

class _CrossResult {
  _CrossResult(this.center, this.state);
  final double center;
  final List<int> state;
}

_CrossResult? _crossCheckVertical(_BitMatrix bits, int cx, int startY) {
  final h = bits.height;
  final state = List<int>.filled(5, 0);
  var y = startY;
  while (y >= 0 && bits.get(cx, y) == 1) {
    state[2]++;
    y--;
  }
  if (y < 0) return null;
  while (y >= 0 && bits.get(cx, y) == 0) {
    state[1]++;
    y--;
  }
  if (y < 0) return null;
  while (y >= 0 && bits.get(cx, y) == 1) {
    state[0]++;
    y--;
  }
  if (state[0] == 0) return null;
  var down = startY + 1;
  while (down < h && bits.get(cx, down) == 1) {
    state[2]++;
    down++;
  }
  if (down >= h) return null;
  while (down < h && bits.get(cx, down) == 0) {
    state[3]++;
    down++;
  }
  if (down >= h) return null;
  while (down < h && bits.get(cx, down) == 1) {
    state[4]++;
    down++;
  }
  if (state[3] == 0 || state[4] == 0) return null;
  if (!_foundPatternCross(state[0], state[1], state[2], state[3], state[4])) {
    return null;
  }
  final center = down - state[4] - state[3] - state[2] / 2.0;
  return _CrossResult(center, state);
}

_CrossResult? _crossCheckHorizontal(_BitMatrix bits, int startX, int cy) {
  final w = bits.width;
  final state = List<int>.filled(5, 0);
  var x = startX;
  while (x >= 0 && bits.get(x, cy) == 1) {
    state[2]++;
    x--;
  }
  if (x < 0) return null;
  while (x >= 0 && bits.get(x, cy) == 0) {
    state[1]++;
    x--;
  }
  if (x < 0) return null;
  while (x >= 0 && bits.get(x, cy) == 1) {
    state[0]++;
    x--;
  }
  if (state[0] == 0) return null;
  var right = startX + 1;
  while (right < w && bits.get(right, cy) == 1) {
    state[2]++;
    right++;
  }
  if (right >= w) return null;
  while (right < w && bits.get(right, cy) == 0) {
    state[3]++;
    right++;
  }
  if (right >= w) return null;
  while (right < w && bits.get(right, cy) == 1) {
    state[4]++;
    right++;
  }
  if (state[3] == 0 || state[4] == 0) return null;
  if (!_foundPatternCross(state[0], state[1], state[2], state[3], state[4])) {
    return null;
  }
  final center = right - state[4] - state[3] - state[2] / 2.0;
  return _CrossResult(center, state);
}

List<_FinderPattern> _findFinderPatterns(_BitMatrix bits) {
  final w = bits.width;
  final h = bits.height;
  final patterns = <_FinderPattern>[];
  void addPattern(double cx, double cy, double module) {
    for (final p in patterns) {
      final tol = math.max(p.moduleSize, module) * 1.3 + 1.0;
      if ((p.x - cx).abs() <= tol && (p.y - cy).abs() <= tol) {
        final n = p.count;
        p.x = (p.x * n + cx) / (n + 1);
        p.y = (p.y * n + cy) / (n + 1);
        p.moduleSize = (p.moduleSize * n + module) / (n + 1);
        p.count++;
        return;
      }
    }
    patterns.add(_FinderPattern(cx, cy, module));
  }

  final runs = <int>[];
  final starts = <int>[];
  final colors = <int>[];
  for (var y = 0; y < h; y++) {
    runs.clear();
    starts.clear();
    colors.clear();
    var prev = bits.get(0, y);
    var runStart = 0;
    for (var x = 1; x <= w; x++) {
      final cur = x < w ? bits.get(x, y) : -1;
      if (cur != prev) {
        starts.add(runStart);
        runs.add(x - runStart);
        colors.add(prev);
        runStart = x;
        prev = cur;
      }
    }
    for (var i = 0; i + 4 < runs.length; i++) {
      if (colors[i] != 1) continue;
      final r0 = runs[i];
      final r1 = runs[i + 1];
      final r2 = runs[i + 2];
      final r3 = runs[i + 3];
      final r4 = runs[i + 4];
      if (!_foundPatternCross(r0, r1, r2, r3, r4)) continue;
      final cx = starts[i + 2] + r2 / 2.0;
      final cxIndex = cx.floor().clamp(0, w - 1);
      final vert = _crossCheckVertical(bits, cxIndex, y);
      if (vert == null) continue;
      final cyIndex = vert.center.floor().clamp(0, h - 1);
      final horiz = _crossCheckHorizontal(bits, cxIndex, cyIndex);
      if (horiz == null) continue;
      final vertAgain = _crossCheckVertical(bits, horiz.center.floor().clamp(0, w - 1), cyIndex);
      if (vertAgain == null) continue;
      final vState = vertAgain.state;
      final moduleSize = (vState[0] + vState[1] + vState[2] + vState[3] + vState[4]) / 7.0;
      addPattern(horiz.center, vertAgain.center, moduleSize);
    }
  }
  patterns.sort((a, b) => b.count.compareTo(a.count));
  // 过滤极小的噪声候选，并限制数量以免三三组合爆炸。
  final filtered = patterns.where((p) => p.moduleSize >= 0.9).toList();
  if (filtered.length > 30) filtered.removeRange(30, filtered.length);
  return filtered;
}

// ---------------------------------------------------------------------------
// 透视变换与解码
// ---------------------------------------------------------------------------

abstract class _Mapper {
  _Point map(double u, double v);
}

class _Point {
  const _Point(this.x, this.y);
  final double x;
  final double y;
}

/// 由三个定位图案中心确定的仿射映射（无透视时精确）。
class _AffineMapper implements _Mapper {
  _AffineMapper(_FinderPattern tl, _FinderPattern tr, _FinderPattern bl, int dimension)
      : _tl = _Point(tl.x, tl.y),
        _tr = _Point(tr.x, tr.y),
        _bl = _Point(bl.x, bl.y),
        _span = dimension - 7.0;

  final _Point _tl;
  final _Point _tr;
  final _Point _bl;
  final double _span;

  @override
  _Point map(double u, double v) {
    final a = (u - 3.5) / _span;
    final b = (v - 3.5) / _span;
    final x = _tl.x + (_tr.x - _tl.x) * a + (_bl.x - _tl.x) * b;
    final y = _tl.y + (_tr.y - _tl.y) * a + (_bl.y - _tl.y) * b;
    return _Point(x, y);
  }
}

/// 四点单应性矩阵（模块平面 → 像素平面）。
class _HomographyMapper implements _Mapper {
  _HomographyMapper(this.h);
  final Float64List h; // a,b,c,d,e,f,g,h (h33=1)

  @override
  _Point map(double u, double v) {
    final den = h[6] * u + h[7] * v + 1.0;
    if (den.abs() < 1e-12) return const _Point(-1e9, -1e9);
    return _Point(
      (h[0] * u + h[1] * v + h[2]) / den,
      (h[3] * u + h[4] * v + h[5]) / den,
    );
  }
}

_HomographyMapper? _solveHomography(List<_Point> src, List<_Point> dst) {
  final a = List<List<double>>.generate(8, (_) => List<double>.filled(9, 0));
  for (var i = 0; i < 4; i++) {
    final u = src[i].x, v = src[i].y, x = dst[i].x, y = dst[i].y;
    final r1 = i * 2, r2 = i * 2 + 1;
    a[r1][0] = u;
    a[r1][1] = v;
    a[r1][2] = 1;
    a[r1][6] = -u * x;
    a[r1][7] = -v * x;
    a[r1][8] = x;
    a[r2][3] = u;
    a[r2][4] = v;
    a[r2][5] = 1;
    a[r2][6] = -u * y;
    a[r2][7] = -v * y;
    a[r2][8] = y;
  }
  for (var col = 0; col < 8; col++) {
    var pivot = col;
    var best = a[col][col].abs();
    for (var r = col + 1; r < 8; r++) {
      if (a[r][col].abs() > best) {
        best = a[r][col].abs();
        pivot = r;
      }
    }
    if (best < 1e-12) return null;
    if (pivot != col) {
      final tmp = a[pivot];
      a[pivot] = a[col];
      a[col] = tmp;
    }
    final pv = a[col][col];
    for (var j = col; j < 9; j++) {
      a[col][j] /= pv;
    }
    for (var r = 0; r < 8; r++) {
      if (r == col) continue;
      final factor = a[r][col];
      if (factor == 0) continue;
      for (var j = col; j < 9; j++) {
        a[r][j] -= factor * a[col][j];
      }
    }
  }
  final h = Float64List(8);
  for (var i = 0; i < 8; i++) {
    h[i] = a[i][8];
  }
  return _HomographyMapper(h);
}

/// 在预测位置附近寻找 1:1:1:1:1 的定位（alignment）图案，返回中心像素坐标。
_Point? _findAlignmentCenter(_BitMatrix bits, _Point expected, double moduleSize) {
  final w = bits.width, h = bits.height;
  final radius = math.max(2, (moduleSize * 3).round());
  final cx0 = expected.x.round();
  final cy0 = expected.y.round();
  bool runOk(int len) => len > 0 && len >= moduleSize * 0.35 && len <= moduleSize * 1.95;

  ({List<int> runs, double center})? axisRuns(int x, int y, int dx, int dy) {
    if (bits.get(x, y) != 1) return null;
    final out = List<int>.filled(5, 0);
    var px = x, py = y;
    var l = 0;
    while (px >= 0 && py >= 0 && px < w && py < h && bits.get(px, py) == 1) {
      l++;
      px -= dx;
      py -= dy;
    }
    final leftWhiteStartX = px;
    final leftWhiteStartY = py;
    var r = 0;
    px = x + dx;
    py = y + dy;
    while (px >= 0 && py >= 0 && px < w && py < h && bits.get(px, py) == 1) {
      r++;
      px += dx;
      py += dy;
    }
    out[2] = l + r;
    var n = 0;
    while (px >= 0 && py >= 0 && px < w && py < h && bits.get(px, py) == 0) {
      n++;
      px += dx;
      py += dy;
    }
    out[3] = n;
    n = 0;
    while (px >= 0 && py >= 0 && px < w && py < h && bits.get(px, py) == 1) {
      n++;
      px += dx;
      py += dy;
    }
    out[4] = n;
    px = leftWhiteStartX;
    py = leftWhiteStartY;
    n = 0;
    while (px >= 0 && py >= 0 && px < w && py < h && bits.get(px, py) == 0) {
      n++;
      px -= dx;
      py -= dy;
    }
    out[1] = n;
    n = 0;
    while (px >= 0 && py >= 0 && px < w && py < h && bits.get(px, py) == 1) {
      n++;
      px -= dx;
      py -= dy;
    }
    out[0] = n;
    // 中心黑段覆盖区间 [coord - l + 1, coord + r]，中心坐标为 ((coord - l + 1) + (coord + r) + 1) / 2。
    final baseCoord = dx != 0 ? x : y;
    final center = baseCoord + (r - l + 2) / 2.0;
    return (runs: out, center: center);
  }

  _Point? best;
  var bestDist = double.infinity;
  for (var y = math.max(0, cy0 - radius); y <= math.min(h - 1, cy0 + radius); y++) {
    for (var x = math.max(0, cx0 - radius); x <= math.min(w - 1, cx0 + radius); x++) {
      if (bits.get(x, y) != 1) continue;
      final hr = axisRuns(x, y, 1, 0);
      if (hr == null || !hr.runs.every(runOk)) continue;
      final vr = axisRuns(x, y, 0, 1);
      if (vr == null || !vr.runs.every(runOk)) continue;
      final dx = hr.center - expected.x;
      final dy = vr.center - expected.y;
      final d = dx * dx + dy * dy;
      if (d < bestDist) {
        bestDist = d;
        best = _Point(hr.center, vr.center);
      }
    }
  }
  return best;
}

class _Triple {
  _Triple(this.a, this.b, this.c, this.tl, this.tr, this.bl, this.score);
  final int a, b, c;
  final _FinderPattern tl, tr, bl;
  final double score;
}

class _DecodedInternal {
  _DecodedInternal(this.payload, this.version, this.level);
  final String payload;
  final int version;
  final QrEcLevel level;
}

(List<QrCodeHit>, bool) _decodeAll(_BitMatrix bits, List<_FinderPattern> patterns) {
  final triples = <_Triple>[];
  final n = patterns.length;
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      for (var k = j + 1; k < n; k++) {
        final t = _makeTriple(i, j, k, patterns[i], patterns[j], patterns[k]);
        if (t != null) triples.add(t);
      }
    }
  }
  triples.sort((x, y) => x.score.compareTo(y.score));
  final used = List<bool>.filled(n, false);
  final hits = <QrCodeHit>[];
  var sawQrLike = false;
  var attempts = 0;
  for (final t in triples) {
    if (used[t.a] || used[t.b] || used[t.c]) continue;
    if (attempts++ > 120) break;
    final decoded = _decodeFromFinders(bits, t.tl, t.tr, t.bl);
    if (decoded == null) continue;
    sawQrLike = true;
    used[t.a] = true;
    used[t.b] = true;
    used[t.c] = true;
    final hit = _buildHit(bits, t, decoded);
    if (!hits.any((h) => h.payload == decoded.payload && (h.left - hit.left).abs() <= 6 && (h.top - hit.top).abs() <= 6)) {
      hits.add(hit);
    }
  }
  // 如果没有任何成功，但存在几何上很像三个定位图案的组合，则报告 decodeFailed。
  if (!sawQrLike && triples.isNotEmpty) sawQrLike = true;
  return (hits, sawQrLike);
}

_Triple? _makeTriple(int i, int j, int k, _FinderPattern p0, _FinderPattern p1, _FinderPattern p2) {
  final modMin = math.min(p0.moduleSize, math.min(p1.moduleSize, p2.moduleSize));
  final modMax = math.max(p0.moduleSize, math.max(p1.moduleSize, p2.moduleSize));
  if (modMin <= 0 || modMax / modMin > 1.65) return null;
  final pts = [p0, p1, p2];
  final d01 = _dist2(p0.x, p0.y, p1.x, p1.y);
  final d02 = _dist2(p0.x, p0.y, p2.x, p2.y);
  final d12 = _dist2(p1.x, p1.y, p2.x, p2.y);
  // 最长边是斜边，对角顶点是 top-left。
  int ai, bi, ci;
  double side1, side2, hyp2;
  if (d01 >= d02 && d01 >= d12) {
    ai = 2;
    bi = 0;
    ci = 1;
    side1 = d02;
    side2 = d12;
    hyp2 = d01;
  } else if (d02 >= d01 && d02 >= d12) {
    ai = 1;
    bi = 0;
    ci = 2;
    side1 = d01;
    side2 = d12;
    hyp2 = d02;
  } else {
    ai = 0;
    bi = 1;
    ci = 2;
    side1 = d01;
    side2 = d02;
    hyp2 = d12;
  }
  if (side1 <= 0 || side2 <= 0) return null;
  final ratio = side1 > side2 ? side1 / side2 : side2 / side1;
  if (ratio > 1.6) return null;
  // 直角条件：c^2 ≈ a^2 + b^2。
  final pythag = (hyp2 - side1 - side2).abs() / hyp2;
  if (pythag > 0.22) return null;
  final tl = pts[ai];
  var tr = pts[bi];
  var bl = pts[ci];
  final cross = (tr.x - tl.x) * (bl.y - tl.y) - (tr.y - tl.y) * (bl.x - tl.x);
  if (cross.abs() < 1e-6) return null;
  if (cross < 0) {
    final tmp = tr;
    tr = bl;
    bl = tmp;
  }
  final avgMod = (tl.moduleSize + tr.moduleSize + bl.moduleSize) / 3.0;
  final d = math.sqrt(side1 < side2 ? side1 : side2);
  final modules = d / avgMod;
  if (modules < 11 || modules > 190) return null;
  final score = pythag + (ratio - 1.0) + (modMax / modMin - 1.0) * 0.5;
  final indices = [i, j, k];
  return _Triple(indices[ai], indices[bi], indices[ci], tl, tr, bl, score);
}

double _dist2(double x0, double y0, double x1, double y1) {
  final dx = x1 - x0, dy = y1 - y0;
  return dx * dx + dy * dy;
}

_DecodedInternal? _decodeFromFinders(_BitMatrix bits, _FinderPattern tl, _FinderPattern tr, _FinderPattern bl) {
  final avgMod = (tl.moduleSize + tr.moduleSize + bl.moduleSize) / 3.0;
  final dist = math.sqrt(_dist2(tl.x, tl.y, tr.x, tr.y));
  final dimEst = dist / avgMod + 7.0;
  final vEst = (((dimEst - 17) / 4).round()).clamp(1, QrVersions.maxVersion);
  final order = List<int>.generate(QrVersions.maxVersion, (i) => i + 1);
  order.sort((a, b) => (a - vEst).abs().compareTo((b - vEst).abs()));
  for (final v in order) {
    final dim = QrVersions.dimensionFor(v);
    final affine = _AffineMapper(tl, tr, bl, dim);
    final mappers = <_Mapper>[affine];
    if (v >= 2) {
      // 对齐图案中心坐标 (dim-6.5, dim-6.5)。
      final predicted = affine.map(dim - 6.5, dim - 6.5);
      final align = _findAlignmentCenter(bits, predicted, avgMod);
      if (align != null) {
        final src = <_Point>[
          const _Point(3.5, 3.5),
          _Point(dim - 3.5, 3.5),
          _Point(3.5, dim - 3.5),
          _Point(dim - 6.5, dim - 6.5),
        ];
        final dst = <_Point>[
          _Point(tl.x, tl.y),
          _Point(tr.x, tr.y),
          _Point(bl.x, bl.y),
          align,
        ];
        final h = _solveHomography(src, dst);
        if (h != null) mappers.insert(0, h);
      }
    }
    for (final mapper in mappers) {
      final grid = _sampleGrid(bits, mapper, dim);
      if (grid == null) continue;
      if (v >= 7) {
        // Version 7 及以上含 18 bit 版本信息（两份，BCH(18,6) 可纠正 3 bit）。
        // 优先读取版本信息确认；若读出的版本与当前尝试不符则跳过该 mapper。
        final viTopRight = _readVersionInfo(grid, dim, topRight: true);
        final viBottomLeft = _readVersionInfo(grid, dim, topRight: false);
        final vi = viTopRight ?? viBottomLeft;
        if (vi != null && vi != v) continue;
      }
      final formatCandidates = _readFormatCandidates(grid, dim);
      for (final fmt in formatCandidates) {
        final level = QrEcLevel.fromFormatBits(fmt >> 3);
        final mask = fmt & 7;
        if (level == null) continue;
        final payload = _decodeSampledMatrix(grid, dim, v, level, mask);
        if (payload != null) {
          return _DecodedInternal(payload, v, level);
        }
      }
    }
  }
  return null;
}

Uint8List? _sampleGrid(_BitMatrix bits, _Mapper mapper, int dim) {
  final grid = Uint8List(dim * dim);
  final w = bits.width, h = bits.height;
  for (var y = 0; y < dim; y++) {
    for (var x = 0; x < dim; x++) {
      final p = mapper.map(x + 0.5, y + 0.5);
      final ix = p.x.floor();
      final iy = p.y.floor();
      if (ix < 0 || iy < 0 || ix >= w || iy >= h) return null;
      grid[y * dim + x] = bits.get(ix, iy);
    }
  }
  return grid;
}

/// 读取 18 bit 版本信息。topRight=true 读取右上角（dim-11..dim-9, 0..5），
/// false 读取左下角（0..5, dim-11..dim-9）。位序为 LSB 在下标小处。
int? _readVersionInfo(Uint8List grid, int dim, {required bool topRight}) {
  var raw = 0;
  for (var i = 17; i >= 0; i--) {
    final a = dim - 11 + (i % 3);
    final b = i ~/ 3;
    final bit = topRight ? grid[b * dim + a] : grid[a * dim + b];
    raw = (raw << 1) | bit;
  }
  return QrBch.decodeVersion(raw);
}

List<int> _readFormatCandidates(Uint8List grid, int dim) {
  int at(int x, int y) => grid[y * dim + x];
  var raw1 = 0;
  for (var x = 0; x <= 5; x++) {
    raw1 = (raw1 << 1) | at(x, 8);
  }
  raw1 = (raw1 << 1) | at(7, 8);
  raw1 = (raw1 << 1) | at(8, 8);
  raw1 = (raw1 << 1) | at(8, 7);
  for (var y = 5; y >= 0; y--) {
    raw1 = (raw1 << 1) | at(8, y);
  }
  var raw2 = 0;
  for (var y = dim - 1; y >= dim - 7; y--) {
    raw2 = (raw2 << 1) | at(8, y);
  }
  for (var x = dim - 8; x < dim; x++) {
    raw2 = (raw2 << 1) | at(x, 8);
  }
  final f1 = QrBch.decodeFormat(raw1);
  final f2 = QrBch.decodeFormat(raw2);
  final out = <int>[];
  if (f1 != null) out.add(f1);
  if (f2 != null && !out.contains(f2)) out.add(f2);
  return out;
}

void _buildFunctionMap(Uint8List func, int dim, int version) {
  void mark(int x0, int y0, int x1, int y1) {
    for (var y = math.max(0, y0); y <= math.min(dim - 1, y1); y++) {
      for (var x = math.max(0, x0); x <= math.min(dim - 1, x1); x++) {
        func[y * dim + x] = 1;
      }
    }
  }

  // finder + separator（8x8 各角）
  mark(0, 0, 7, 7);
  mark(dim - 8, 0, dim - 1, 7);
  mark(0, dim - 8, 7, dim - 1);
  // 格式信息与暗模块
  mark(8, 0, 8, 8);
  mark(0, 8, 8, 8);
  mark(dim - 8, 8, dim - 1, 8);
  mark(8, dim - 8, 8, dim - 1);
  // timing
  mark(0, 6, dim - 1, 6);
  mark(6, 0, 6, dim - 1);
  // alignment
  final centers = QrVersions.alignmentFor(version);
  final last = dim - 7;
  for (final r in centers) {
    for (final c in centers) {
      final overlapFinder = (r == 6 && c == 6) || (r == 6 && c == last) || (r == last && c == 6);
      if (overlapFinder) continue;
      mark(c - 2, r - 2, c + 2, r + 2);
    }
  }
  // version info (>=7)
  if (version >= 7) {
    mark(dim - 11, 0, dim - 9, 5);
    mark(0, dim - 11, 5, dim - 9);
  }
}

bool _maskApplies(int mask, int x, int y) {
  switch (mask) {
    case 0:
      return (x + y) % 2 == 0;
    case 1:
      return y % 2 == 0;
    case 2:
      return x % 3 == 0;
    case 3:
      return (x + y) % 3 == 0;
    case 4:
      return ((y ~/ 2) + (x ~/ 3)) % 2 == 0;
    case 5:
      return (x * y) % 2 + (x * y) % 3 == 0;
    case 6:
      return ((x * y) % 2 + (x * y) % 3) % 2 == 0;
    case 7:
      return ((x + y) % 2 + (x * y) % 3) % 2 == 0;
    default:
      return false;
  }
}

String? _decodeSampledMatrix(Uint8List grid, int dim, int version, QrEcLevel level, int mask) {
  try {
    final blocks = QrVersions.blocks(version, level);
    if (blocks == null) return null;
    final func = Uint8List(dim * dim);
    _buildFunctionMap(func, dim, version);
    final totalCodewords = blocks.totalCodewords;
    final codewords = <int>[];
    var current = 0;
    var bitCount = 0;
    for (var right = dim - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      final upward = ((right + 1) & 2) == 0;
      for (var vert = 0; vert < dim; vert++) {
        final y = upward ? dim - 1 - vert : vert;
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          if (func[y * dim + x] != 0) continue;
          var bit = grid[y * dim + x];
          if (_maskApplies(mask, x, y)) bit ^= 1;
          current = (current << 1) | bit;
          bitCount++;
          if (bitCount == 8) {
            codewords.add(current);
            current = 0;
            bitCount = 0;
            if (codewords.length == totalCodewords) break;
          }
        }
        if (codewords.length == totalCodewords) break;
      }
      if (codewords.length == totalCodewords) break;
    }
    if (codewords.length != totalCodewords) return null;
    // 解交织
    final blockCount = blocks.totalBlocks;
    final dataLen = List<int>.generate(blockCount, (b) => b < blocks.group1Blocks ? blocks.group1Data : blocks.group2Data);
    final dataParts = List<List<int>>.generate(blockCount, (_) => <int>[]);
    var offset = 0;
    final maxData = math.max(blocks.group1Data, blocks.group2Data);
    for (var i = 0; i < maxData; i++) {
      for (var b = 0; b < blockCount; b++) {
        if (i < dataLen[b]) {
          if (offset >= codewords.length) return null;
          dataParts[b].add(codewords[offset++]);
        }
      }
    }
    final ecParts = List<List<int>>.generate(blockCount, (_) => <int>[]);
    for (var i = 0; i < blocks.ecPerBlock; i++) {
      for (var b = 0; b < blockCount; b++) {
        if (offset >= codewords.length) return null;
        ecParts[b].add(codewords[offset++]);
      }
    }
    if (offset != codewords.length) return null;
    final allData = <int>[];
    for (var b = 0; b < blockCount; b++) {
      final block = <int>[...dataParts[b], ...ecParts[b]];
      if (!_rsCorrect(block, blocks.ecPerBlock)) return null;
      allData.addAll(block.sublist(0, dataLen[b]));
    }
    return _parseDataBits(allData, version);
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// GF(256) 与 Reed-Solomon 纠错
// ---------------------------------------------------------------------------

class _Gf {
  _Gf._();
  static final Uint8List exp = _buildExp();
  static final Uint8List log = _buildLog();

  static Uint8List _buildExp() {
    final out = Uint8List(512);
    var x = 1;
    for (var i = 0; i < 255; i++) {
      out[i] = x;
      x <<= 1;
      if ((x & 0x100) != 0) x ^= 0x11D;
    }
    for (var i = 255; i < 512; i++) {
      out[i] = out[i - 255];
    }
    return out;
  }

  static Uint8List _buildLog() {
    final out = Uint8List(256);
    for (var i = 0; i < 255; i++) {
      out[exp[i]] = i;
    }
    return out;
  }

  static int mul(int a, int b) => (a == 0 || b == 0) ? 0 : exp[log[a] + log[b]];
  static int div(int a, int b) => a == 0 ? 0 : exp[(log[a] - log[b] + 255) % 255];
  static int inv(int a) => exp[255 - log[a]];
}

/// 高斯消元解 LxL 的 GF(256) 线性方程组；解写回 a[i][L]。
bool _solveGf(List<List<int>> a, int n) {
  for (var col = 0; col < n; col++) {
    var pivot = -1;
    for (var r = col; r < n; r++) {
      if (a[r][col] != 0) {
        pivot = r;
        break;
      }
    }
    if (pivot < 0) return false;
    if (pivot != col) {
      final tmp = a[pivot];
      a[pivot] = a[col];
      a[col] = tmp;
    }
    final inv = _Gf.inv(a[col][col]);
    for (var j = col; j <= n; j++) {
      a[col][j] = _Gf.mul(a[col][j], inv);
    }
    for (var r = 0; r < n; r++) {
      if (r == col) continue;
      final factor = a[r][col];
      if (factor == 0) continue;
      for (var j = col; j <= n; j++) {
        a[r][j] ^= _Gf.mul(factor, a[col][j]);
      }
    }
  }
  return true;
}

bool _rsCorrect(List<int> msg, int ecCount) {
  if (ecCount <= 0 || msg.length < ecCount) return false;
  final n = msg.length;
  List<int> syndromes() {
    final s = List<int>.filled(ecCount, 0);
    for (var i = 0; i < ecCount; i++) {
      final xi = _Gf.exp[i];
      var v = 0;
      for (var j = 0; j < n; j++) {
        v = _Gf.mul(v, xi) ^ msg[j];
      }
      s[i] = v;
    }
    return s;
  }

  final synd = syndromes();
  if (synd.every((v) => v == 0)) return true;
  // Berlekamp-Massey
  final c = List<int>.filled(ecCount + 1, 0);
  final bPoly = List<int>.filled(ecCount + 1, 0);
  c[0] = 1;
  bPoly[0] = 1;
  var l = 0;
  var m = 1;
  var b = 1;
  for (var step = 0; step < ecCount; step++) {
    var d = synd[step];
    for (var i = 1; i <= l; i++) {
      d ^= _Gf.mul(c[i], synd[step - i]);
    }
    if (d == 0) {
      m++;
      continue;
    }
    final coef = _Gf.div(d, b);
    if (2 * l <= step) {
      final t = List<int>.from(c);
      for (var i = 0; i + m <= ecCount; i++) {
        if (bPoly[i] != 0) c[i + m] ^= _Gf.mul(coef, bPoly[i]);
      }
      l = step + 1 - l;
      bPoly.setAll(0, t);
      b = d;
      m = 1;
    } else {
      for (var i = 0; i + m <= ecCount; i++) {
        if (bPoly[i] != 0) c[i + m] ^= _Gf.mul(coef, bPoly[i]);
      }
      m++;
    }
  }
  if (l == 0 || l > ecCount ~/ 2) return false;
  // Chien 搜索
  final errorPositions = <int>[];
  for (var pos = 0; pos < n; pos++) {
    final exponent = (n - 1 - pos) % 255;
    final xInv = _Gf.exp[(255 - exponent) % 255];
    var sum = 0;
    var power = 1;
    for (var i = 0; i <= l; i++) {
      sum ^= _Gf.mul(c[i], power);
      power = _Gf.mul(power, xInv);
    }
    if (sum == 0) errorPositions.add(pos);
    if (errorPositions.length > l) return false;
  }
  if (errorPositions.length != l) return false;
  // 通过前 L 个伴随式解出各位置的错误幅值（Vandermonde 线性系统）。
  final mat = List<List<int>>.generate(l, (_) => List<int>.filled(l + 1, 0));
  for (var k = 0; k < l; k++) {
    for (var i = 0; i < l; i++) {
      final e = n - 1 - errorPositions[i];
      mat[k][i] = _Gf.exp[(e * k) % 255];
    }
    mat[k][l] = synd[k];
  }
  if (!_solveGf(mat, l)) return false;
  for (var i = 0; i < l; i++) {
    msg[errorPositions[i]] ^= mat[i][l];
  }
  return syndromes().every((v) => v == 0);
}

// ---------------------------------------------------------------------------
// 数据位流解析
// ---------------------------------------------------------------------------

class _BitReader {
  _BitReader(this.bytes);
  final List<int> bytes;
  int pos = 0;
  int get remaining => bytes.length * 8 - pos;
  int read(int n) {
    if (n < 0 || n > remaining) throw const FormatException('bit stream overrun');
    var v = 0;
    for (var i = 0; i < n; i++) {
      final byte = bytes[pos >> 3];
      v = (v << 1) | ((byte >> (7 - (pos & 7))) & 1);
      pos++;
    }
    return v;
  }
}

const String _alnumChars = r'0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:';

String? _parseDataBits(List<int> data, int version) {
  final r = _BitReader(data);
  final out = StringBuffer();
  var eci = 'utf8';
  while (r.remaining >= 4) {
    final mode = r.read(4);
    if (mode == 0) break;
    switch (mode) {
      case 1: // numeric
        final countBits = version <= 9 ? 10 : (version <= 26 ? 12 : 14);
        var count = r.read(countBits);
        while (count >= 3) {
          final v = r.read(10);
          if (v > 999) return null;
          out.write(v.toString().padLeft(3, '0'));
          count -= 3;
        }
        if (count == 2) {
          final v = r.read(7);
          if (v > 99) return null;
          out.write(v.toString().padLeft(2, '0'));
        } else if (count == 1) {
          final v = r.read(4);
          if (v > 9) return null;
          out.write(v.toString());
        }
      case 2: // alphanumeric
        final countBits = version <= 9 ? 9 : (version <= 26 ? 11 : 13);
        var count = r.read(countBits);
        while (count >= 2) {
          final v = r.read(11);
          final a = v ~/ 45, b = v % 45;
          if (a >= 45) return null;
          out.write(_alnumChars[a]);
          out.write(_alnumChars[b]);
          count -= 2;
        }
        if (count == 1) {
          final v = r.read(6);
          if (v >= 45) return null;
          out.write(_alnumChars[v]);
        }
      case 4: // byte
        final countBits = version <= 9 ? 8 : 16;
        final count = r.read(countBits);
        final bytes = <int>[];
        for (var i = 0; i < count; i++) {
          bytes.add(r.read(8));
        }
        out.write(_decodeBytes(bytes, eci));
      case 7: // ECI
        final b1 = r.read(8);
        var assignment = 0;
        if ((b1 & 0x80) == 0) {
          assignment = b1 & 0x7F;
        } else if ((b1 & 0xC0) == 0x80) {
          assignment = ((b1 & 0x3F) << 8) | r.read(8);
        } else if ((b1 & 0xE0) == 0xC0) {
          assignment = ((b1 & 0x1F) << 16) | r.read(16);
        } else {
          return null;
        }
        eci = switch (assignment) {
          3 => 'latin1',
          26 => 'utf8',
          28 => 'gb18030',
          _ => 'utf8',
        };
      case 5: // FNC1 first position
        break;
      case 3: // structured append: 4 bit index + 4 bit total + 8 bit parity
        r.read(16);
      case 9: // FNC1 second: skip application indicator
        r.read(8);
      default:
        // Kanji(1000) / Hanzi(1101) 等字符集映射未内置，明确失败而不是猜。
        return null;
    }
  }
  return out.toString();
}

String _decodeBytes(List<int> bytes, String eci) {
  if (eci == 'latin1') {
    return String.fromCharCodes(bytes.map((b) => b & 0xFF));
  }
  // UTF-8 为默认；无效字节替换为 U+FFFD。若解码结果出现替换字符且原文没有显式
  // UTF-8 多字节序列，则回退 Latin-1 保留原始字节。
  final decoded = utf8.decode(bytes, allowMalformed: true);
  if (decoded.contains('\uFFFD')) {
    final hasHigh = bytes.any((b) => b >= 0x80);
    if (hasHigh) return String.fromCharCodes(bytes);
  }
  return decoded;
}

// ---------------------------------------------------------------------------
// 结果构造
// ---------------------------------------------------------------------------

QrCodeHit _buildHit(_BitMatrix bits, _Triple t, _DecodedInternal d) {
  final dim = QrVersions.dimensionFor(d.version);
  final mapper = _AffineMapper(t.tl, t.tr, t.bl, dim);
  final n = dim.toDouble();
  final cornersModule = <_Point>[
    const _Point(0, 0),
    _Point(n, 0),
    _Point(n, n),
    _Point(0, n),
  ];
  final corners = <QrPoint>[];
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final c in cornersModule) {
    final p = mapper.map(c.x, c.y);
    final x = p.x.clamp(0.0, bits.width.toDouble());
    final y = p.y.clamp(0.0, bits.height.toDouble());
    corners.add(QrPoint(x, y));
    minX = math.min(minX, x);
    minY = math.min(minY, y);
    maxX = math.max(maxX, x);
    maxY = math.max(maxY, y);
  }
  return QrCodeHit(
    payload: d.payload,
    left: minX.floor().clamp(0, bits.width),
    top: minY.floor().clamp(0, bits.height),
    right: maxX.ceil().clamp(0, bits.width),
    bottom: maxY.ceil().clamp(0, bits.height),
    corners: corners,
    version: d.version,
    ecLevel: d.level.id,
  );
}
