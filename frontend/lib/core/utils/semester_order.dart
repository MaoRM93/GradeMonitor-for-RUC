/// 统一学期排序工具：
/// 展示顺序为：新学年在上、老学年在下；同一学年内【国际小学期（7月）在上、
/// 春季学期其次（3–6月）、秋季学期最后（前一年9月–新一年1月）】。
library;

/// 解析后的学年与学期位次。
typedef SemesterOrderKey = ({int year, int termRank});

class SemesterOrder {
  SemesterOrder._();

  static final RegExp _rangeCodeRe = RegExp(r'(\d{4})\s*[-–—]\s*(\d{4})(?:\s*[-–—]\s*(\d+))?');
  static final RegExp _singleYearRe = RegExp(r'(\d{4})');

  /// 解析单个学期文本或代码（如 `2025-2026学年国际小学期`、`2025-2026-3`、`2025-2026 学年 第2学期`）。
  static SemesterOrderKey parse(String raw, {String? fallbackText}) {
    final text = raw.trim();
    final combined = fallbackText == null || fallbackText.trim().isEmpty
        ? text
        : '$text ${fallbackText.trim()}';

    var year = -1;
    var numericTerm = -1;

    final rangeMatch = _rangeCodeRe.firstMatch(combined);
    if (rangeMatch != null) {
      year = int.tryParse(rangeMatch.group(1) ?? '') ?? -1;
      final g3 = rangeMatch.group(3);
      if (g3 != null) {
        numericTerm = int.tryParse(g3) ?? -1;
      }
    } else {
      final yearMatch = _singleYearRe.firstMatch(combined);
      if (yearMatch != null) {
        year = int.tryParse(yearMatch.group(1) ?? '') ?? -1;
      }
    }

    final termRank = _detectTermRank(combined, numericTerm);
    return (year: year, termRank: termRank);
  }

  static int _detectTermRank(String text, int numericTerm) {
    if (text.contains('暑假')) return 35;
    if (text.contains('国际小学期') ||
        text.contains('小学期') ||
        text.contains('夏季') ||
        text.contains('暑期') ||
        text.contains('第3学期') ||
        text.contains('第三学期')) {
      return 30;
    }
    if (text.contains('春季') ||
        text.contains('第2学期') ||
        text.contains('第二学期')) {
      return 20;
    }
    if (text.contains('寒假')) return 15;
    if (text.contains('秋季') ||
        text.contains('第1学期') ||
        text.contains('第一学期')) {
      return 10;
    }
    if (numericTerm == 3) return 30;
    if (numericTerm == 2) return 20;
    if (numericTerm == 1) return 10;
    if (numericTerm > 0) return numericTerm * 10;
    return 0;
  }

  /// 数值化排序键（越大代表越新的学期）。
  static int orderKey(String raw, {String? fallbackText}) {
    final parsed = parse(raw, fallbackText: fallbackText);
    if (parsed.year < 0) return -1;
    return parsed.year * 100 + parsed.termRank;
  }

  /// 按时间升序比较（老学年/老学期在前：秋季 < 春季 < 国际小学期）。
  static int compareAsc(String a, String b) {
    final ka = parse(a);
    final kb = parse(b);
    final byYear = ka.year.compareTo(kb.year);
    if (byYear != 0) return byYear;
    final byTerm = ka.termRank.compareTo(kb.termRank);
    if (byTerm != 0) return byTerm;
    return a.compareTo(b);
  }

  /// 按展示顺序降序比较（新学年在上、老学年在下；同学年：国际小学期 > 春季 > 秋季）。
  static int compareDesc(String a, String b) => compareAsc(b, a);

  /// 结合 id 与 name 按展示顺序降序比较。
  static int comparePairDesc(String idA, String nameA, String idB, String nameB) {
    final ka = parse(idA, fallbackText: nameA);
    final kb = parse(idB, fallbackText: nameB);
    final byYear = kb.year.compareTo(ka.year);
    if (byYear != 0) return byYear;
    final byTerm = kb.termRank.compareTo(ka.termRank);
    if (byTerm != 0) return byTerm;
    final byId = idB.compareTo(idA);
    return byId != 0 ? byId : nameB.compareTo(nameA);
  }

  /// 返回按展示顺序降序排列的新列表。
  static List<String> sortDesc(Iterable<String> items) {
    final list = items.toList();
    list.sort(compareDesc);
    return list;
  }
}
