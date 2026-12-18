import 'dart:math' as math;

/// 语义化版本号：支持 1、1.2、1.2.3、1.2.3.4 四段以及 -pre / +build 后缀。
///
/// 比较规则遵循 semver：逐段数值比较（4.10.0 > 4.9.0）；核心段缺省视为 0；
/// 预发布版本低于同核心版本正式版；正式版高于任何预发布版；
/// 构建元数据不参与比较。无法解析时抛 [FormatException]。
class OobeVersion implements Comparable<OobeVersion> {
  OobeVersion._(this.core, this.prerelease, this.raw);
  final List<int> core;
  final List<String> prerelease;
  final String raw;

  static final RegExp _pattern = RegExp(
    r'^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?$',
  );

  static OobeVersion parse(String input) {
    final text = input.trim();
    final match = _pattern.firstMatch(text);
    if (match == null) {
      throw FormatException('无效版本号', input);
    }
    final core = <int>[];
    for (var i = 1; i <= 4; i++) {
      final part = match.group(i);
      final value = part == null ? 0 : int.tryParse(part);
      if (value == null || value < 0) {
        throw FormatException('无效版本号数值', input);
      }
      core.add(value);
    }
    while (core.length > 3 && core.last == 0) {
      core.removeLast();
    }
    final pre = match.group(5);
    if (pre != null) {
      for (final identifier in pre.split('.')) {
        if (identifier.isEmpty) throw FormatException('空预发布标识', input);
        if (identifier.length > 1 &&
            identifier.startsWith('0') &&
            int.tryParse(identifier) != null) {
          throw FormatException('数字预发布标识不允许前导零', input);
        }
      }
    }
    return OobeVersion._(
      List<int>.unmodifiable(core),
      pre == null ? const [] : pre.split('.'),
      text,
    );
  }

  static OobeVersion? tryParse(String input) {
    try {
      return parse(input);
    } on FormatException {
      return null;
    }
  }

  bool get isPrerelease => prerelease.isNotEmpty;

  @override
  int compareTo(OobeVersion other) {
    final length = math.max(core.length, other.core.length);
    for (var i = 0; i < length; i++) {
      final a = i < core.length ? core[i] : 0;
      final b = i < other.core.length ? other.core[i] : 0;
      if (a != b) return a.compareTo(b);
    }
    if (prerelease.isEmpty && other.prerelease.isEmpty) return 0;
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;
    final n = math.min(prerelease.length, other.prerelease.length);
    for (var i = 0; i < n; i++) {
      final a = prerelease[i];
      final b = other.prerelease[i];
      final aNum = int.tryParse(a);
      final bNum = int.tryParse(b);
      if (aNum != null && bNum != null) {
        if (aNum != bNum) return aNum.compareTo(bNum);
      } else if (aNum != null) {
        return -1;
      } else if (bNum != null) {
        return 1;
      } else {
        final c = a.compareTo(b);
        if (c != 0) return c;
      }
    }
    return prerelease.length.compareTo(other.prerelease.length);
  }

  bool operator <(OobeVersion other) => compareTo(other) < 0;
  bool operator >(OobeVersion other) => compareTo(other) > 0;
  bool operator <=(OobeVersion other) => compareTo(other) <= 0;
  bool operator >=(OobeVersion other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      other is OobeVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hashAll(core) ^ Object.hashAll(prerelease);

  @override
  String toString() => raw;
}
