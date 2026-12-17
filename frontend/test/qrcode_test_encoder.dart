/// 测试用纯 Dart QR 编码器（Byte 模式，Version 1-10，纠错 L/M/Q/H，可选掩码）。
///
/// 仅用于生成合成二维码矩阵与 PNG，不进入生产代码。功能图形、格式/版本信息
/// BCH、GF(256) Reed-Solomon 纠错码均在此独立实现，与解码器互为验证。
library;

import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../lib/backend/service/qrcode/qr_tables.dart';

/// 编码后的二维码矩阵（不含静区）。modules[y][x] 为 true 表示深色模块。
class QrTestMatrix {
  QrTestMatrix(this.size, this.modules, {this.version = 1, this.mask = 0, this.level = 'M'});
  final int size;
  final List<List<bool>> modules;
  final int version;
  final int mask;
  final String level;
}

class QrTestEncoder {
  QrTestEncoder._();

  static const Map<String, QrEcLevel> _levels = {
    'L': QrEcLevel.low,
    'M': QrEcLevel.medium,
    'Q': QrEcLevel.quartile,
    'H': QrEcLevel.high,
  };

  /// 自动选择版本的最小编码。超过 Version 10 容量时抛出 ArgumentError。
  static QrTestMatrix encode(
    String text, {
    String level = 'M',
    int? version,
    int? mask,
    bool forceMask = false,
  }) {
    final ec = _levels[level.toUpperCase()];
    if (ec == null) throw ArgumentError('level must be L/M/Q/H');
    final bytes = utf8.encode(text);
    final chosenVersion = version ?? _pickVersion(bytes.length, ec);
    final blocks = QrVersions.blocks(chosenVersion, ec);
    if (blocks == null) throw ArgumentError('unsupported version/level');
    final countBits = chosenVersion <= 9 ? 8 : 16;
    final payloadBits = 4 + countBits + bytes.length * 8;
    if (payloadBits > blocks.dataCodewords * 8) {
      throw ArgumentError('data too long for version ' + chosenVersion.toString());
    }
    // 1. 数据码字
    final bits = <int>[];
    void append(int value, int n) {
      for (var i = n - 1; i >= 0; i--) {
        bits.add((value >> i) & 1);
      }
    }

    append(4, 4); // Byte mode
    append(bytes.length, countBits);
    for (final b in bytes) {
      append(b, 8);
    }
    final dataCapacityBits = blocks.dataCodewords * 8;
    final terminator = dataCapacityBits - bits.length < 4 ? dataCapacityBits - bits.length : 4;
    for (var i = 0; i < terminator; i++) {
      bits.add(0);
    }
    while (bits.length % 8 != 0) {
      bits.add(0);
    }
    final dataCodewords = <int>[];
    for (var i = 0; i < bits.length; i += 8) {
      var v = 0;
      for (var j = 0; j < 8; j++) {
        v = (v << 1) | bits[i + j];
      }
      dataCodewords.add(v);
    }
    var padToggle = 0;
    while (dataCodewords.length < blocks.dataCodewords) {
      dataCodewords.add(padToggle.isEven ? 0xEC : 0x11);
      padToggle++;
    }
    // 2. 分块 + RS 纠错
    final dataBlocks = <List<int>>[];
    final ecBlocks = <List<int>>[];
    var offset = 0;
    for (var b = 0; b < blocks.totalBlocks; b++) {
      final len = b < blocks.group1Blocks ? blocks.group1Data : blocks.group2Data;
      final blk = dataCodewords.sublist(offset, offset + len);
      offset += len;
      dataBlocks.add(blk);
      ecBlocks.add(_rsCompute(blk, blocks.ecPerBlock));
    }
    // 3. 交织
    final all = <int>[];
    final maxData = blocks.group1Data > blocks.group2Data ? blocks.group1Data : blocks.group2Data;
    for (var i = 0; i < maxData; i++) {
      for (final blk in dataBlocks) {
        if (i < blk.length) all.add(blk[i]);
      }
    }
    for (var i = 0; i < blocks.ecPerBlock; i++) {
      for (final blk in ecBlocks) {
        all.add(blk[i]);
      }
    }
    if (all.length != blocks.totalCodewords) {
      throw StateError('codeword count mismatch');
    }
    // 4. 构建矩阵
    final size = QrVersions.dimensionFor(chosenVersion);
    final grid = List<List<bool>>.generate(size, (_) => List<bool>.filled(size, false));
    final isFunc = List<List<bool>>.generate(size, (_) => List<bool>.filled(size, false));
    void setFunc(int x, int y, bool dark) {
      if (x < 0 || y < 0 || x >= size || y >= size) return;
      grid[y][x] = dark;
      isFunc[y][x] = true;
    }

    // timing
    for (var i = 0; i < size; i++) {
      setFunc(6, i, i % 2 == 0);
      setFunc(i, 6, i % 2 == 0);
    }
    // finders + separators
    void drawFinder(int cx, int cy) {
      for (var dy = -4; dy <= 4; dy++) {
        for (var dx = -4; dx <= 4; dx++) {
          final d = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          final dark = d != 2 && d != 4;
          setFunc(cx + dx, cy + dy, dark);
        }
      }
    }

    drawFinder(3, 3);
    drawFinder(size - 4, 3);
    drawFinder(3, size - 4);
    // alignment
    final centers = QrVersions.alignmentFor(chosenVersion);
    for (final cy in centers) {
      for (final cx in centers) {
        // 只跳过与三个定位图案重叠的对齐图案；其余（含位于 timing 行/列的）都要画。
        final last = size - 7;
        final overlapsFinder = (cy == 6 && cx == 6) || (cy == 6 && cx == last) || (cy == last && cx == 6);
        if (overlapsFinder) continue;
        for (var dy = -2; dy <= 2; dy++) {
          for (var dx = -2; dx <= 2; dx++) {
            final d = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
            setFunc(cx + dx, cy + dy, d != 1);
          }
        }
      }
    }
    // format reserve
    for (var i = 0; i <= 8; i++) {
      if (i != 6) {
        setFunc(8, i, false);
        setFunc(i, 8, false);
      }
    }
    for (var i = 0; i < 8; i++) {
      setFunc(size - 1 - i, 8, false);
      setFunc(8, size - 1 - i, false);
    }
    setFunc(8, size - 8, true);
    // version info
    if (chosenVersion >= 7) {
      final vbits = _versionBits(chosenVersion);
      for (var i = 0; i < 18; i++) {
        final bit = ((vbits >> i) & 1) != 0;
        final a = size - 11 + (i % 3);
        final b = i ~/ 3;
        setFunc(a, b, bit);
        setFunc(b, a, bit);
      }
    }
    // data placement
    final dataBits = <int>[];
    for (final cw in all) {
      for (var i = 7; i >= 0; i--) {
        dataBits.add((cw >> i) & 1);
      }
    }
    final chosenMask = mask ?? _pickMask(dataBits, isFunc, size, chosenVersion, ec);
    var bitIndex = 0;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      final upward = ((right + 1) & 2) == 0;
      for (var vert = 0; vert < size; vert++) {
        final y = upward ? size - 1 - vert : vert;
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          if (isFunc[y][x]) continue;
          var bit = 0;
          if (bitIndex < dataBits.length) {
            bit = dataBits[bitIndex];
            bitIndex++;
          }
          if (_maskBit(chosenMask, x, y)) bit ^= 1;
          grid[y][x] = bit == 1;
        }
      }
    }
    if (bitIndex != dataBits.length) {
      throw StateError('data bits not fully placed: ' + bitIndex.toString() + ' vs ' + dataBits.length.toString());
    }
    // format info
    final fmt = _formatBits(ec.formatBits, chosenMask);
    void setFmt(int x, int y, int bitIndex0) {
      grid[y][x] = ((fmt >> bitIndex0) & 1) != 0;
    }

    for (var i = 0; i <= 5; i++) {
      setFmt(8, i, i);
    }
    setFmt(8, 7, 6);
    setFmt(8, 8, 7);
    setFmt(7, 8, 8);
    for (var i = 9; i < 15; i++) {
      setFmt(14 - i, 8, i);
    }
    for (var i = 0; i < 8; i++) {
      setFmt(size - 1 - i, 8, i);
    }
    for (var i = 8; i < 15; i++) {
      setFmt(8, size - 15 + i, i);
    }
    setFmt(8, size - 8, 0);
    grid[size - 8][8] = true;
    return QrTestMatrix(size, grid, version: chosenVersion, mask: chosenMask, level: level.toUpperCase());
  }

  static int _pickVersion(int byteLength, QrEcLevel ec) {
    for (var v = 1; v <= QrVersions.maxVersion; v++) {
      final b = QrVersions.blocks(v, ec)!;
      final countBits = v <= 9 ? 8 : 16;
      final needBits = 4 + countBits + byteLength * 8;
      if (needBits <= b.dataCodewords * 8) return v;
    }
    throw ArgumentError('data too long for version 1-10 byte mode');
  }

  static int _pickMask(List<int> dataBits, List<List<bool>> isFunc, int size, int version, QrEcLevel ec) {
    // 试全部 8 个掩码，按标准罚分规则选最低；对测试更接近真实编码器。
    var bestMask = 0;
    var bestPenalty = 1 << 30;
    for (var m = 0; m < 8; m++) {
      final grid = List<List<bool>>.generate(size, (_) => List<bool>.filled(size, false));
      var bi = 0;
      for (var right = size - 1; right >= 1; right -= 2) {
        if (right == 6) right = 5;
        final upward = ((right + 1) & 2) == 0;
        for (var vert = 0; vert < size; vert++) {
          final y = upward ? size - 1 - vert : vert;
          for (var j = 0; j < 2; j++) {
            final x = right - j;
            if (isFunc[y][x]) continue;
            var bit = bi < dataBits.length ? dataBits[bi++] : 0;
            if (_maskBit(m, x, y)) bit ^= 1;
            grid[y][x] = bit == 1;
          }
        }
      }
      final penalty = _penalty(grid, size);
      if (penalty < bestPenalty) {
        bestPenalty = penalty;
        bestMask = m;
      }
    }
    return bestMask;
  }

  static int _penalty(List<List<bool>> g, int n) {
    var p = 0;
    // 行/列同色连续
    for (var y = 0; y < n; y++) {
      var run = 1;
      for (var x = 1; x < n; x++) {
        if (g[y][x] == g[y][x - 1]) {
          run++;
          if (run == 5) p += 3;
          if (run > 5) p += 1;
        } else {
          run = 1;
        }
      }
    }
    for (var x = 0; x < n; x++) {
      var run = 1;
      for (var y = 1; y < n; y++) {
        if (g[y][x] == g[y - 1][x]) {
          run++;
          if (run == 5) p += 3;
          if (run > 5) p += 1;
        } else {
          run = 1;
        }
      }
    }
    // 2x2 同色
    for (var y = 0; y < n - 1; y++) {
      for (var x = 0; x < n - 1; x++) {
        final c = g[y][x];
        if (c == g[y][x + 1] && c == g[y + 1][x] && c == g[y + 1][x + 1]) p += 3;
      }
    }
    // 3x3 统计
    var dark = 0;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (g[y][x]) dark++;
      }
    }
    final k = (dark * 100).abs() ~/ (n * n);
    p += ((k - 50).abs() ~/ 5) * 10;
    return p;
  }

  static bool _maskBit(int mask, int x, int y) {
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
    }
    return false;
  }

  static int _bchRemainder(int value, int generator, int bits) {
    var rem = value;
    var genDeg = 0;
    var x = generator;
    while (x > 1) {
      x >>= 1;
      genDeg++;
    }
    for (var i = bits - 1; i >= genDeg; i--) {
      if (((rem >> i) & 1) != 0) rem ^= generator << (i - genDeg);
    }
    return rem;
  }

  static int _formatBits(int ecBits, int mask) {
    final data = ((ecBits & 3) << 3) | (mask & 7);
    return ((data << 10) | _bchRemainder(data << 10, 0x537, 15)) ^ 0x5412;
  }

  static int _versionBits(int version) {
    return (version << 12) | _bchRemainder(version << 12, 0x1F25, 18);
  }

  // GF(256) 0x11D
  static final List<int> _exp = _buildExp();
  static final List<int> _log = _buildLog();

  static List<int> _buildExp() {
    final e = List<int>.filled(512, 0);
    var v = 1;
    for (var i = 0; i < 255; i++) {
      e[i] = v;
      v <<= 1;
      if (v & 0x100 != 0) v ^= 0x11D;
    }
    for (var i = 255; i < 512; i++) {
      e[i] = e[i - 255];
    }
    return e;
  }

  static List<int> _buildLog() {
    final l = List<int>.filled(256, 0);
    for (var i = 0; i < 255; i++) {
      l[_exp[i]] = i;
    }
    return l;
  }

  static int _gmul(int a, int b) => (a == 0 || b == 0) ? 0 : _exp[_log[a] + _log[b]];

  /// 计算 ecCount 个纠错码字：多项式除法 (msg * x^ecCount) mod g(x)。
  static List<int> _rsCompute(List<int> msg, int ecCount) {
    // 生成多项式 prod_{i=0}^{ecCount-1} (x - alpha^i)
    var gen = <int>[1];
    for (var i = 0; i < ecCount; i++) {
      final next = List<int>.filled(gen.length + 1, 0);
      final root = _exp[i];
      for (var j = 0; j < gen.length; j++) {
        next[j] ^= gen[j];
        next[j + 1] ^= _gmul(gen[j], root);
      }
      gen = next;
    }
    final rem = List<int>.filled(ecCount, 0);
    for (final byte in msg) {
      final factor = byte ^ rem[0];
      for (var i = 0; i < ecCount - 1; i++) {
        rem[i] = rem[i + 1];
      }
      rem[ecCount - 1] = 0;
      for (var i = 0; i < ecCount; i++) {
        rem[i] ^= _gmul(gen[i + 1], factor);
      }
    }
    return rem;
  }

  /// 把矩阵渲染为灰度/黑白 PNG。scale 为每模块像素数，quiet 为静区模块数。
  /// invert 输出反色（白码黑底）以测试稳健性。
  static Uint8List renderPng(
    QrTestMatrix m, {
    int scale = 4,
    int quiet = 4,
    bool invert = false,
    int rotate = 0,
    int marginRight = 0,
    int marginBottom = 0,
  }) {
    final n = (m.size + quiet * 2) * scale;
    final w = n + marginRight * scale;
    final h = n + marginBottom * scale;
    final image = img.Image(width: w, height: h);
    img.fill(image, color: invert ? img.ColorRgb8(20, 20, 20) : img.ColorRgb8(255, 255, 255));
    for (var y = 0; y < m.size; y++) {
      for (var x = 0; x < m.size; x++) {
        final dark = m.modules[y][x] ^ invert;
        if (!dark) continue;
        final px = (quiet + x) * scale;
        final py = (quiet + y) * scale;
        for (var dy = 0; dy < scale; dy++) {
          for (var dx = 0; dx < scale; dx++) {
            final xx = px + dx;
            final yy = py + dy;
            if (rotate == 90) {
              image.setPixelRgb(py + dy, w - 1 - (px + dx), 15, 15, 15);
            } else if (rotate == 180) {
              image.setPixelRgb(w - 1 - xx, h - 1 - yy, 15, 15, 15);
            } else if (rotate == 270) {
              image.setPixelRgb(h - 1 - (py + dy), xx, 15, 15, 15);
            } else {
              image.setPixelRgb(xx, yy, 15, 15, 15);
            }
          }
        }
      }
    }
    if (rotate == 90 || rotate == 270) {
      final rotated = img.Image(width: h, height: w);
      img.fill(rotated, color: invert ? img.ColorRgb8(20, 20, 20) : img.ColorRgb8(255, 255, 255));
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final p = image.getPixel(x, y);
          if (rotate == 90) {
            rotated.setPixelRgb(h - 1 - y, x, p.r.toInt(), p.g.toInt(), p.b.toInt());
          } else {
            rotated.setPixelRgb(y, w - 1 - x, p.r.toInt(), p.g.toInt(), p.b.toInt());
          }
        }
      }
      // rotated 背景已在 fill 里设为白色/深灰；只覆盖码点（背景像素与 fill 同色不破坏）。
      return img.encodePng(rotated);
    }
    return img.encodePng(image);
  }
}
