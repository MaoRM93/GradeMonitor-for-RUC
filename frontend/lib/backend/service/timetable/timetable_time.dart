/// 课表时间工具：所有展示与比较使用固定的北京时间（UTC+8）墙上时钟，
/// 字段以 UTC 标记的 DateTime 表示，不依赖运行设备本地时区。
library;

const Duration kBeijingOffset = Duration(hours: 8);

/// 将绝对时刻转换为北京时间墙上时钟（返回 UTC 标记的 DateTime）。
DateTime beijingWallClock(DateTime instant) =>
    instant.toUtc().add(kBeijingOffset);

/// 当前北京时间的墙上时钟，供 [clock] 返回绝对时刻时使用。
DateTime beijingNow(DateTime Function() clock) => beijingWallClock(clock());

/// 将毫秒时间戳按北京时间解析为墙上时钟。
DateTime beijingFromMilliseconds(int milliseconds) =>
    DateTime.fromMillisecondsSinceEpoch(milliseconds, isUtc: true)
        .add(kBeijingOffset);

DateTime wallDate(DateTime wall) =>
    DateTime.utc(wall.year, wall.month, wall.day);

DateTime wallDateTime(
  int year,
  int month,
  int day,
  int hour,
  int minute, [
  int second = 0,
]) =>
    DateTime.utc(year, month, day, hour, minute, second);

/// 解析为北京时间墙上时钟。支持毫秒时间戳、含时区 ISO 字符串、无时区日期时间。
DateTime? parseBeijingDateTime(dynamic raw) {
  if (raw == null) return null;
  if (raw is DateTime) {
    // 传入 DateTime 视为绝对时刻。
    return beijingWallClock(raw);
  }
  if (raw is num) {
    final v = raw.toInt();
    if (v <= 0) return null;
    return beijingFromMilliseconds(v);
  }
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  if (RegExp(r'^\d{8}$').hasMatch(text)) {
    final y = int.parse(text.substring(0, 4));
    final m = int.parse(text.substring(4, 6));
    final d = int.parse(text.substring(6, 8));
    return DateTime.utc(y, m, d);
  }
  if (RegExp(r'^\d{10}$').hasMatch(text)) {
    return beijingFromMilliseconds(int.parse(text) * 1000);
  }
  if (RegExp(r'^\d{12,14}$').hasMatch(text)) {
    return beijingFromMilliseconds(int.parse(text));
  }
  final hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false)
      .hasMatch(text);
  if (hasZone) {
    final parsed = DateTime.tryParse(text.replaceFirst(' ', 'T'));
    if (parsed != null) return beijingWallClock(parsed);
  }
  final m = RegExp(
    r'^(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})日?(?:[ T](\d{1,2})[:：](\d{1,2})(?:[:：](\d{1,2}))?)?',
  ).firstMatch(text);
  if (m != null) {
    final y = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final d = int.parse(m.group(3)!);
    final h = int.tryParse(m.group(4) ?? '') ?? 0;
    final mi = int.tryParse(m.group(5) ?? '') ?? 0;
    final s = int.tryParse(m.group(6) ?? '') ?? 0;
    return DateTime.utc(y, mo, d, h, mi, s);
  }
  final parsed = DateTime.tryParse(text);
  if (parsed != null) return beijingWallClock(parsed);
  return null;
}

/// 解析 "HH:mm" 时钟。
({int hour, int minute})? parseClock(dynamic raw) {
  if (raw == null) return null;
  if (raw is DateTime) return (hour: raw.hour, minute: raw.minute);
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  final m = RegExp(r'(\d{1,2})[:：](\d{2})').firstMatch(text);
  if (m != null) {
    final h = int.parse(m.group(1)!);
    final mi = int.parse(m.group(2)!);
    if (h >= 0 && h < 24 && mi >= 0 && mi < 60) return (hour: h, minute: mi);
  }
  final digits = RegExp(r'^(\d{3,4})$').firstMatch(text);
  if (digits != null) {
    final v = int.parse(digits.group(1)!);
    final h = v ~/ 100;
    final mi = v % 100;
    if (h >= 0 && h < 24 && mi >= 0 && mi < 60) return (hour: h, minute: mi);
  }
  return null;
}

String formatHm(DateTime wall) =>
    '${wall.hour.toString().padLeft(2, '0')}:${wall.minute.toString().padLeft(2, '0')}';

String _four(int v) => v.toString().padLeft(4, '0');
String _two(int v) => v.toString().padLeft(2, '0');

String formatYmd(DateTime wall) =>
    '${_four(wall.year)}${_two(wall.month)}${_two(wall.day)}';

String formatYmdDash(DateTime wall) =>
    '${_four(wall.year)}-${_two(wall.month)}-${_two(wall.day)}';

/// iCalendar 本地时间（配合 TZID=Asia/Shanghai）。
String formatIcsWall(DateTime wall) =>
    '${formatYmd(wall)}T${_two(wall.hour)}${_two(wall.minute)}${_two(wall.second)}';

/// iCalendar UTC 时间（以 Z 结尾）。
String formatIcsUtc(DateTime instant) {
  final u = instant.toUtc();
  return '${formatYmd(u)}T${_two(u.hour)}${_two(u.minute)}${_two(u.second)}Z';
}

/// 把 UTC 墙上时钟转换为绝对时刻（便于与 clock 值比较）。
DateTime wallClockToInstant(DateTime wall) =>
    DateTime.utc(
      wall.year,
      wall.month,
      wall.day,
      wall.hour,
      wall.minute,
      wall.second,
      wall.millisecond,
      wall.microsecond,
    ).subtract(kBeijingOffset);

bool sameWallDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

DateTime addDays(DateTime date, int days) {
  final d = wallDate(date);
  return DateTime.utc(d.year, d.month, d.day + days);
}

int weekNumberForDate(DateTime date, DateTime weekStartDate) {
  final diff = wallDate(date).difference(wallDate(weekStartDate)).inDays;
  return (diff < 0 ? -((-diff + 6) ~/ 7) : diff ~/ 7) + 1;
}
