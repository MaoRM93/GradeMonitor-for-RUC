import '../activities/activity_time.dart';

/// 职业发展平台的活动。ID 始终是字符串，不能把官网 ID 转成整数。
class CareerLecture {
  const CareerLecture({
    required this.id,
    required this.title,
    this.startTime,
    this.endTime,
    this.location = '',
    this.period,
    this.coverImage = '',
    this.briefIntroduction = '',
    this.enrollStartTime,
    this.enrollEndTime,
    this.description = '',
    this.typeName = '',
  });

  final String id;
  final String title;
  final DateTime? startTime;
  final DateTime? endTime;
  final String location;

  /// 官网的原始学时数；不参与学务中心的积分统计。
  final int? period;

  /// 原站给出的地址（可能为站内相对路径）；真正加载时使用 [posterUrl]。
  final String coverImage;
  final String briefIntroduction;
  final DateTime? enrollStartTime;
  final DateTime? enrollEndTime;

  /// 已使用现有学务中心的白名单方式清洗。
  final String description;
  final String typeName;

  String get posterUrl => careerLecturePosterUrl(coverImage);

  /// 缺失或非正数学时不显示。
  String get periodLabel {
    final value = period;
    if (value == null || value <= 0) return '';
    return '$value 学时';
  }

  /// 详情只补充列表没有的字段；详情中缺少的基础展示信息沿用本次会话的列表项。
  CareerLecture withFallback(CareerLecture fallback) {
    String pick(String value, String old) =>
        value.trim().isNotEmpty ? value : old;
    return CareerLecture(
      id: id,
      title: pick(title, fallback.title),
      startTime: startTime ?? fallback.startTime,
      endTime: endTime ?? fallback.endTime,
      location: pick(location, fallback.location),
      period: period ?? fallback.period,
      coverImage: pick(coverImage, fallback.coverImage),
      briefIntroduction: pick(briefIntroduction, fallback.briefIntroduction),
      enrollStartTime: enrollStartTime,
      enrollEndTime: enrollEndTime,
      description: description,
      typeName: pick(typeName, fallback.typeName),
    );
  }
}

const String careerLecturesOrigin = 'https://career.ruc.edu.cn';
const String careerLoginUrl = '$careerLecturesOrigin/oauth/authorization';
const String careerLecturesStudentBase = '$careerLecturesOrigin/stu/';
const String careerLecturesOfficialBase =
    '$careerLecturesStudentBase#/competency-act-page';

/// 官网详情页；用于交给系统浏览器，不在 App 内发起登录。
Uri careerLectureOfficialUri(String? id) {
  final clean = id?.trim() ?? '';
  if (clean.isEmpty) {
    return Uri.parse(careerLoginUrl);
  }
  return Uri.parse(
    '$careerLecturesOfficialBase?id=${Uri.encodeQueryComponent(clean)}',
  );
}

/// 将职业平台的海报地址解析到固定官方域名。空值或第三方地址不发起请求。
String careerLecturePosterUrl(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return '';
  try {
    final uri = Uri.parse(careerLecturesOrigin).resolve(value);
    if (uri.scheme != 'https' ||
        uri.host != 'career.ruc.edu.cn' ||
        uri.hasAuthority && uri.hasPort && uri.port != 443) {
      return '';
    }
    return uri.toString();
  } on FormatException {
    return '';
  }
}

/// 官方活动状态不映射成学务中心的报名状态，也不推断剩余名额。
class CareerLectureListPage {
  const CareerLectureListPage({required this.records, required this.total});
  final List<CareerLecture> records;
  final int total;
}

int _requiredTotal(dynamic raw) {
  if (raw is! num ||
      !raw.isFinite ||
      raw < 0 ||
      raw != raw.truncateToDouble()) {
    throw const FormatException('职业平台列表 total 异常');
  }
  return raw.toInt();
}

int? _optionalPeriod(dynamic raw) {
  if (raw == null) return null;
  if (raw is String && raw.trim().isEmpty) return null;
  final num? value = raw is num
      ? raw
      : (raw is String ? num.tryParse(raw.trim()) : null);
  if (value == null ||
      !value.isFinite ||
      value <= 0 ||
      value != value.truncateToDouble()) {
    return null;
  }
  return value.toInt();
}

String? _optionalText(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is String) return value;
  if (value is num) return value.toString();
  throw FormatException('职业平台 $key 结构异常');
}

String _id(Map<String, dynamic> json) {
  final raw = json['id'];
  // 不接受数字、也不调用 toString()：大于 JS 安全整数的 ID 必须由服务端以字符串传回。
  if (raw is! String || raw.trim().isEmpty) {
    throw const FormatException('职业平台活动 id 不是字符串');
  }
  return raw.trim();
}

CareerLecture parseCareerLecture(dynamic raw) {
  if (raw is! Map) throw const FormatException('职业平台活动不是对象');
  final json = Map<String, dynamic>.from(raw);
  final id = _id(json);
  final title = _optionalText(json, 'title')?.trim() ?? '';
  if (title.isEmpty) throw const FormatException('职业平台活动缺少标题');
  return CareerLecture(
    id: id,
    title: title,
    startTime: parseActivityTime(json['startTime']),
    endTime: parseActivityTime(json['endTime']),
    location: _optionalText(json, 'location')?.trim() ?? '',
    period: _optionalPeriod(json['period']),
    coverImage: _optionalText(json, 'coverImage')?.trim() ?? '',
    briefIntroduction: _optionalText(json, 'briefIntroduction') ?? '',
    enrollStartTime: json.containsKey('enrollStartTime')
        ? parseActivityTime(json['enrollStartTime'])
        : null,
    enrollEndTime: json.containsKey('enrollEndTime')
        ? parseActivityTime(json['enrollEndTime'])
        : null,
    description: _optionalText(json, 'description') ?? '',
    typeName: _typeLabel(json),
  );
}

CareerLectureListPage parseCareerLectureList(dynamic raw) {
  if (raw is! Map) throw const FormatException('职业平台列表 data 不是对象');
  final records = raw['records'];
  if (records is! List) throw const FormatException('职业平台列表 records 不是数组');
  return CareerLectureListPage(
    total: _requiredTotal(raw['total']),
    records: List<CareerLecture>.unmodifiable(records.map(parseCareerLecture)),
  );
}

/// 类型名称在不同接口版本中可能为可读字符串或带 name 的对象；不把无名称的类型 ID 当作名称。
String _typeLabel(Map<String, dynamic> json) {
  final raw = json['typeStr'] ?? json['typeName'];
  if (raw is String) return raw.trim();
  final value = raw ?? json['type'];
  if (value is Map) {
    final named = value['name'] ?? value['label'] ?? value['title'];
    return named is String ? named.trim() : '';
  }
  if (value is String &&
      RegExp(r'[\u4e00-\u9fffA-Za-z]').hasMatch(value) &&
      !RegExp(r'^\d+$').hasMatch(value)) {
    return value.trim();
  }
  return '';
}
