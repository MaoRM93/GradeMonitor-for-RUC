/// 活动时间统一按北京时间解释，内部一律保存 UTC [DateTime]。

const Duration beijingOffset = Duration(hours: 8);

DateTime? _fromEpoch(num value) {
  final n = value.toInt();
  if (n <= 0) return null;
  // 10 位按秒，13 位按毫秒。
  if (n < 100000000000) {
    return DateTime.fromMillisecondsSinceEpoch(n * 1000, isUtc: true);
  }
  return DateTime.fromMillisecondsSinceEpoch(n, isUtc: true);
}

/// 解析服务端时间：秒/毫秒时间戳、ISO 8601、无时区的北京时间字符串。
/// 无法解析返回 null，不猜测。
DateTime? parseActivityTime(dynamic raw) {
  if (raw == null) return null;
  if (raw is DateTime) return raw.toUtc();
  if (raw is num) return _fromEpoch(raw);
  final s = raw.toString().trim();
  if (s.isEmpty || s == '0' || s.toLowerCase() == 'null') return null;
  if (RegExp(r'^\d{10}$').hasMatch(s) || RegExp(r'^\d{13}$').hasMatch(s)) {
    return _fromEpoch(int.parse(s));
  }
  final hasZone = RegExp(r'(?:Z|[+-]\d{2}:?\d{2})$', caseSensitive: false).hasMatch(s);
  if (!hasZone) {
    final m = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?')
        .firstMatch(s);
    if (m != null) {
      final beijing = DateTime.utc(
        int.parse(m[1]!),
        int.parse(m[2]!),
        int.parse(m[3]!),
        int.parse(m[4] ?? '0'),
        int.parse(m[5] ?? '0'),
        int.parse(m[6] ?? '0'),
      );
      return beijing.subtract(beijingOffset);
    }
  }
  return DateTime.tryParse(s)?.toUtc();
}

String _two(int n) => n.toString().padLeft(2, '0');

String _beijingString(DateTime utc) {
  final b = utc.toUtc().add(beijingOffset);
  return '${b.year}-${_two(b.month)}-${_two(b.day)} ${_two(b.hour)}:${_two(b.minute)}';
}

/// `2026-12-18 19:00`（北京时间）。
String formatBeijingDateTime(DateTime? utc) =>
    utc == null ? '' : _beijingString(utc);

String formatBeijingDate(DateTime? utc) {
  if (utc == null) return '';
  final b = utc.toUtc().add(beijingOffset);
  return '${b.year}-${_two(b.month)}-${_two(b.day)}';
}

String formatBeijingClock(DateTime? utc) {
  if (utc == null) return '';
  final b = utc.toUtc().add(beijingOffset);
  return '${_two(b.hour)}:${_two(b.minute)}';
}

/// 活动起止时间：同一天合并日期，跨天分别显示完整时间。
String formatBeijingRange(DateTime? start, DateTime? end) {
  if (start == null && end == null) return '';
  if (start == null) return '至 ${_beijingString(end!)}';
  if (end == null) return _beijingString(start);
  final sb = start.toUtc().add(beijingOffset);
  final eb = end.toUtc().add(beijingOffset);
  final sameDay =
      sb.year == eb.year && sb.month == eb.month && sb.day == eb.day;
  if (sameDay) {
    return '${_beijingString(start)}–${_two(eb.hour)}:${_two(eb.minute)}';
  }
  return '${_beijingString(start)} – ${_beijingString(end)}';
}

/// 活动卡片用的起止时间：年月日与时刻换行展示，避免窄卡片截断时间。
String formatBeijingCardRange(DateTime? start, DateTime? end) {
  if (start == null && end == null) return '';
  if (start == null) {
    return '至 ${formatBeijingDate(end)}\n${formatBeijingClock(end)}';
  }
  if (end == null) {
    return '${formatBeijingDate(start)}\n${formatBeijingClock(start)}';
  }
  final sb = start.toUtc().add(beijingOffset);
  final eb = end.toUtc().add(beijingOffset);
  final sameDay =
      sb.year == eb.year && sb.month == eb.month && sb.day == eb.day;
  if (sameDay) {
    return '${formatBeijingDate(start)}\n${formatBeijingClock(start)}–${formatBeijingClock(end)}';
  }
  return '${_beijingString(start)}\n至 ${_beijingString(end)}';
}

/// 报名截止时间（北京时间）。
String formatBeijingDeadline(DateTime? utc) =>
    utc == null ? '' : _beijingString(utc);

/// 2026-12-17 这类时间是否落在北京时间的同一天。
bool isSameBeijingDay(DateTime aUtc, DateTime bUtc) {
  final a = aUtc.toUtc().add(beijingOffset);
  final b = bUtc.toUtc().add(beijingOffset);
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

/// 该 UTC 时刻对应的北京时间日初（返回 UTC）。
DateTime beijingDayStart(DateTime utc) {
  final b = utc.toUtc().add(beijingOffset);
  return DateTime.utc(b.year, b.month, b.day).subtract(beijingOffset);
}

/// 北半球常用校历学期代码：9–1 月第一学期，2–8 月第二学期。
String beijingSemesterCode(DateTime utc) {
  final b = utc.toUtc().add(beijingOffset);
  if (b.month >= 9) return '${b.year}-${b.year + 1}-1';
  if (b.month == 1) return '${b.year - 1}-${b.year}-1';
  return '${b.year - 1}-${b.year}-2';
}

/// iCalendar 的 UTC 时间格式：yyyyMMddTHHmmssZ。
String formatIcsUtc(DateTime utc) {
  final u = utc.toUtc();
  return '${u.year}${_two(u.month)}${_two(u.day)}T${_two(u.hour)}${_two(u.minute)}${_two(u.second)}Z';
}

String formatIcsDate(DateTime utc) {
  final b = utc.toUtc().add(beijingOffset);
  return '${b.year}${_two(b.month)}${_two(b.day)}';
}

String formatSignedScore(double value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  final fixed = value.toStringAsFixed(2);
  return fixed.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}
