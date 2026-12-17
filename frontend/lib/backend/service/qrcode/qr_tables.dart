/// QR 码版本与纠错分块表（覆盖 Version 1-10，纠错等级 L/M/Q/H）。
///
/// 版本容量来自 ISO/IEC 18004 标准表格；运行时只做查表，不访问网络。
library;

/// 纠错等级。
enum QrEcLevel {
  low('L'),
  medium('M'),
  quartile('Q'),
  high('H');

  const QrEcLevel(this.id);
  final String id;

  /// ISO 格式信息中的 2 bit 级别编码（L=01, M=00, Q=11, H=10）。
  int get formatBits => switch (this) {
        QrEcLevel.low => 1,
        QrEcLevel.medium => 0,
        QrEcLevel.quartile => 3,
        QrEcLevel.high => 2,
      };

  static QrEcLevel? fromFormatBits(int bits) => switch (bits & 3) {
        1 => QrEcLevel.low,
        0 => QrEcLevel.medium,
        3 => QrEcLevel.quartile,
        _ => QrEcLevel.high,
      };
}

/// 某个版本与纠错等级下的分块规则。
class QrBlocks {
  const QrBlocks({
    required this.version,
    required this.level,
    required this.ecPerBlock,
    required this.group1Blocks,
    required this.group1Data,
    required this.group2Blocks,
    required this.group2Data,
  });

  final int version;
  final QrEcLevel level;
  final int ecPerBlock;
  final int group1Blocks;
  final int group1Data;
  final int group2Blocks;
  final int group2Data;

  int get totalBlocks => group1Blocks + group2Blocks;
  int get dataCodewords => group1Blocks * group1Data + group2Blocks * group2Data;
  int get ecCodewords => totalBlocks * ecPerBlock;
  int get totalCodewords => dataCodewords + ecCodewords;
  int get maxDataBytes => dataCodewords;
}

/// 版本表。
class QrVersions {
  QrVersions._();

  static const int minVersion = 1;
  static const int maxVersion = 10;

  static const List<int> _raw = <int>[
    // version, level(0=L,1=M,2=Q,3=H), ecPerBlock, g1Blocks, g1Data, g2Blocks, g2Data
    1, 0, 7, 1, 19, 0, 0,
    1, 1, 10, 1, 16, 0, 0,
    1, 2, 13, 1, 13, 0, 0,
    1, 3, 17, 1, 9, 0, 0,
    2, 0, 10, 1, 34, 0, 0,
    2, 1, 16, 1, 28, 0, 0,
    2, 2, 22, 1, 22, 0, 0,
    2, 3, 28, 1, 16, 0, 0,
    3, 0, 15, 1, 55, 0, 0,
    3, 1, 26, 1, 44, 0, 0,
    3, 2, 18, 2, 17, 0, 0,
    3, 3, 22, 2, 13, 0, 0,
    4, 0, 20, 1, 80, 0, 0,
    4, 1, 18, 2, 32, 0, 0,
    4, 2, 26, 2, 24, 0, 0,
    4, 3, 16, 4, 9, 0, 0,
    5, 0, 26, 1, 108, 0, 0,
    5, 1, 24, 2, 43, 0, 0,
    5, 2, 18, 2, 15, 2, 16,
    5, 3, 22, 2, 11, 2, 12,
    6, 0, 18, 2, 68, 0, 0,
    6, 1, 16, 4, 27, 0, 0,
    6, 2, 24, 4, 19, 0, 0,
    6, 3, 28, 4, 15, 0, 0,
    7, 0, 20, 2, 78, 0, 0,
    7, 1, 18, 4, 31, 0, 0,
    7, 2, 18, 2, 14, 4, 15,
    7, 3, 26, 4, 13, 1, 14,
    8, 0, 24, 2, 97, 0, 0,
    8, 1, 22, 2, 38, 2, 39,
    8, 2, 22, 4, 18, 2, 19,
    8, 3, 26, 4, 14, 2, 15,
    9, 0, 30, 2, 116, 0, 0,
    9, 1, 22, 3, 36, 2, 37,
    9, 2, 20, 4, 16, 4, 17,
    9, 3, 24, 4, 12, 4, 13,
    10, 0, 18, 2, 68, 2, 69,
    10, 1, 26, 4, 43, 1, 44,
    10, 2, 24, 6, 19, 2, 20,
    10, 3, 28, 6, 15, 2, 16,
  ];

  static final List<QrBlocks> _blocks = _buildBlocks();

  static List<QrBlocks> _buildBlocks() {
    final out = <QrBlocks>[];
    for (var i = 0; i < _raw.length; i += 7) {
      final levelIndex = _raw[i + 1];
      out.add(
        QrBlocks(
          version: _raw[i],
          level: QrEcLevel.values[levelIndex],
          ecPerBlock: _raw[i + 2],
          group1Blocks: _raw[i + 3],
          group1Data: _raw[i + 4],
          group2Blocks: _raw[i + 5],
          group2Data: _raw[i + 6],
        ),
      );
    }
    return out;
  }

  /// 查表；不支持的版本或等级返回 null。
  static QrBlocks? blocks(int version, QrEcLevel level) {
    if (version < minVersion || version > maxVersion) return null;
    for (final b in _blocks) {
      if (b.version == version && b.level == level) return b;
    }
    return null;
  }

  /// 模块数：17 + 4 * version。
  static int dimensionFor(int version) => 17 + 4 * version;

  /// 由模块数推导版本（必须是合法尺寸）。
  static int? versionForDimension(int dimension) {
    if (dimension < 21 || dimension > 17 + 4 * maxVersion) return null;
    if ((dimension - 17) % 4 != 0) return null;
    return (dimension - 17) ~/ 4;
  }

  /// 对齐图案中心坐标（模块索引）。
  static const List<List<int>> alignmentCenters = <List<int>>[
    <int>[], // version 1（不使用）
    <int>[6, 18],
    <int>[6, 22],
    <int>[6, 26],
    <int>[6, 30],
    <int>[6, 34],
    <int>[6, 22, 38],
    <int>[6, 24, 42],
    <int>[6, 26, 46],
    <int>[6, 28, 50],
  ];

  static List<int> alignmentFor(int version) {
    if (version < 1 || version > maxVersion) return const <int>[];
    return alignmentCenters[version - 1];
  }
}

/// 格式信息（15 bit BCH(15,5)）与版本信息（18 bit BCH(18,6)）编解码。
class QrBch {
  QrBch._();

  static const int _formatMask = 0x5412;
  static const int _formatGenerator = 0x537;
  static const int _versionGenerator = 0x1F25;

  static final List<int> _formatCodewords = List<int>.generate(32, (int data) {
    final d = data & 0x1F;
    return ((d << 10) | _bchRemainder(d << 10, _formatGenerator, 15)) ^
        _formatMask;
  });

  static final List<int> _versionCodewords = List<int>.generate(41, (int v) {
    if (v < 7) return 0;
    return (v << 12) | _bchRemainder(v << 12, _versionGenerator, 18);
  });

  static int _bchRemainder(int value, int generator, int bitLength) {
    final genDegree = _degree(generator);
    var rem = value;
    for (var i = bitLength - 1; i >= genDegree; i--) {
      if (((rem >> i) & 1) != 0) {
        rem ^= generator << (i - genDegree);
      }
    }
    return rem;
  }

  static int _degree(int v) {
    var d = 0;
    var x = v;
    while (x > 1) {
      x >>= 1;
      d++;
    }
    return d;
  }

  static int _bitCount(int v) {
    var x = v;
    var c = 0;
    while (x != 0) {
      x &= x - 1;
      c++;
    }
    return c;
  }

  /// 由纠错等级与掩码生成 15 bit 格式信息（已与 0x5412 异或）。
  static int formatCodeword(QrEcLevel level, int mask) =>
      _formatCodewords[((level.formatBits & 3) << 3) | (mask & 7)];

  /// 解码 15 bit 格式信息：最多容忍 3 bit 错误，返回 5 bit 数据（ecBits<<3 | mask）。
  static int? decodeFormat(int raw15) {
    var best = -1;
    var bestDistance = 4;
    for (var i = 0; i < 32; i++) {
      final d = _bitCount(_formatCodewords[i] ^ (raw15 & 0x7FFF));
      if (d < bestDistance) {
        bestDistance = d;
        best = i;
      }
    }
    return bestDistance <= 3 ? best : null;
  }

  /// 版本信息编码（仅 version >= 7）。
  static int versionCodeword(int version) =>
      (version >= 7 && version <= 40) ? _versionCodewords[version] : 0;

  /// 解码 18 bit 版本信息，返回版本号或 null。
  static int? decodeVersion(int raw18) {
    var best = -1;
    var bestDistance = 5;
    for (var v = 7; v <= 40; v++) {
      final d = _bitCount(_versionCodewords[v] ^ (raw18 & 0x3FFFF));
      if (d < bestDistance) {
        bestDistance = d;
        best = v;
      }
    }
    // BCH(18,6) 距离为 8，可纠正 3 bit。
    return bestDistance <= 3 ? best : null;
  }
}
