/// 全局统一的元信息分隔符：两个空格。
///
/// UI 文案中出现课程名、类别、学期、学分等元信息拼接时必须使用本常量，
/// 禁止使用圆点等其他分隔符。
const String metaSeparator = '  ';

/// 过滤空白项后使用 [metaSeparator] 连接，避免出现孤立的连续分隔符。
String joinMeta(Iterable<String?> items) {
  final kept = <String>[];
  for (final item in items) {
    final text = item?.trim() ?? '';
    if (text.isNotEmpty) kept.add(text);
  }
  return kept.join(metaSeparator);
}
