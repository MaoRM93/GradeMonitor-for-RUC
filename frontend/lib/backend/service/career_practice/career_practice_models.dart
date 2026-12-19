import 'dart:convert';

import '../activities/activity_time.dart';

/// 职业指导活动（career.ruc.edu.cn，活动类型 `guiding`）的报名状态。
///
/// 只映射官网真实返回过的 `enroll.processStatus`：
/// - `enroll == null` 或 `processStatus == ''` → [notEnrolled]
/// - `passed` → [passed]
/// - `rejected` → [rejected]
///
/// 其它取值（例如尚未实测到的待审核文案）一律 [unknown]，不猜测、不编造状态码。
/// [submitted] 与 [pendingAudit] 保留给后续实测确认的取值。
enum CareerEnrollState {
  notEnrolled,
  submitted,
  pendingAudit,
  passed,
  rejected,
  unknown,
}

/// 宽松取字符串：数字、布尔等标量转字符串，对象/数组按空字符串处理。
String _text(dynamic value) {
  if (value == null) return '';
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  return '';
}

/// 宽松取布尔：兼容 `true` / `1` / `'yes'` 等官网写法。
bool _flag(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final s = value.trim().toLowerCase();
    return s == 'true' || s == '1' || s == 'yes' || s == 'y';
  }
  return false;
}

int? _intOrNull(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : null;
  if (value is String) {
    final s = value.trim();
    if (s.isEmpty) return null;
    return int.tryParse(s) ?? num.tryParse(s)?.toInt();
  }
  return null;
}

double? _doubleOrNull(dynamic value) {
  if (value is double) return value.isFinite ? value : null;
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is String) {
    final s = value.trim();
    if (s.isEmpty) return null;
    final parsed = double.tryParse(s);
    return parsed != null && parsed.isFinite ? parsed : null;
  }
  return null;
}

/// 动态报名表单的一项。
///
/// [raw] 是服务端返回的原始字段 Map（含所有未知字段），[toJson] 原样回传，
/// 保证提交时字段顺序、未知字段和 [value] 的原始数据类型都不被改写。
class CareerFormField {
  const CareerFormField({
    required this.question,
    required this.title,
    required this.type,
    required this.formatType,
    required this.isNumber,
    required this.required,
    required this.isExplain,
    required this.explain,
    required this.error,
    required this.point,
    required this.fieldType,
    required this.width,
    required this.value,
    required this.raw,
  });

  final String question;
  final String title;
  final String type;
  final String formatType;
  final bool isNumber;
  final bool required;
  final bool isExplain;
  final String explain;
  final String error;
  final String point;
  final String fieldType;
  final double? width;

  /// 原始类型：String / num / null / 其它。绝不统一转成字符串。
  final dynamic value;

  /// 服务端原始字段 Map，保留全部未知字段，用于原样回传。
  final Map<String, dynamic> raw;

  /// 目前支持的文本类型（官网未给出类型时按纯文本处理）。
  static const Set<String> _textTypes = <String>{
    'text',
    'textarea',
    'input',
    'string',
    'plain',
  };

  static const Set<String> _numberTypes = <String>{
    'number',
    'numeric',
    'digit',
    'int',
    'integer',
    'decimal',
    'float',
    'double',
  };

  String get _normalizedType => type.trim().toLowerCase();

  String get _normalizedFormatType => formatType.trim().toLowerCase();

  /// 是否按数字处理（`isNumber` 或类型/格式声明为数字）。
  bool get isNumericField =>
      isNumber ||
      _numberTypes.contains(_normalizedType) ||
      _numberTypes.contains(_normalizedFormatType);

  /// 目前只支持 text/textarea/数字；未知控件类型返回 false，由上层拒绝提交。
  bool get supported {
    if (isNumericField) return true;
    final t = _normalizedType;
    return t.isEmpty || _textTypes.contains(t);
  }

  /// 展示用标签：优先 `question`，回退 `title`。
  String get label {
    final q = question.trim();
    if (q.isNotEmpty) return q;
    final t = title.trim();
    return t.isNotEmpty ? t : '此项';
  }

  /// 生成新字段并把 `raw['value']` 一起更新，其余原始字段保持不变。
  CareerFormField copyWithValue(dynamic v) {
    final next = Map<String, dynamic>.from(raw)..['value'] = v;
    return CareerFormField(
      question: question,
      title: title,
      type: type,
      formatType: formatType,
      isNumber: isNumber,
      required: required,
      isExplain: isExplain,
      explain: explain,
      error: error,
      point: point,
      fieldType: fieldType,
      width: width,
      value: v,
      raw: next,
    );
  }

  /// 必填与数字格式校验；返回中文错误文案，通过时返回 null。
  String? validate() {
    final name = label;
    final isBlank = value == null ||
        (value is String && value.trim().isEmpty) ||
        (value is Iterable && value.isEmpty);
    if (required && isBlank) return '请填写“$name”';
    if (isBlank) return null;
    if (isNumericField) {
      final num? parsed = value is num
          ? value as num
          : (value is String ? num.tryParse(value.trim()) : null);
      if (parsed == null || !parsed.isFinite) return '“$name”需要填写数字';
    }
    return null;
  }

  /// 原样回传：原始字段 + 当前 [value]（保持原始数据类型）。
  Map<String, dynamic> toJson() {
    final out = Map<String, dynamic>.from(raw);
    if (out.isEmpty) {
      out.addAll(<String, dynamic>{
        'question': question,
        'title': title,
        'type': type,
        'formatType': formatType,
        'isNumber': isNumber,
        'require': required,
        'isExplain': isExplain,
        'explain': explain,
        'error': error,
        'point': point,
        'fieldType': fieldType,
        'width': width,
      });
    }
    out['value'] = value;
    return out;
  }

  factory CareerFormField.fromJson(Map<String, dynamic> json) {
    final raw = Map<String, dynamic>.from(json);
    return CareerFormField(
      question: _text(raw['question']).trim(),
      title: _text(raw['title']).trim(),
      type: _text(raw['type']).trim(),
      formatType: _text(raw['formatType']).trim(),
      isNumber: _flag(raw['isNumber']),
      required: _flag(raw['require']) || _flag(raw['required']),
      isExplain: _flag(raw['isExplain']),
      explain: _text(raw['explain']),
      error: _text(raw['error']),
      point: _text(raw['point']),
      fieldType: _text(raw['fieldType']).trim(),
      width: _doubleOrNull(raw['width']),
      value: raw['value'],
      raw: raw,
    );
  }
}

/// `data.enroll` 的原始报名记录。未报名时该对象可能为 null。
class CareerEnrollInfo {
  const CareerEnrollInfo({
    required this.processStatus,
    required this.rejectReason,
    required this.rejectTime,
  });

  final String processStatus;
  final String rejectReason;
  final String rejectTime;

  factory CareerEnrollInfo.fromJson(Map<String, dynamic> json) =>
      CareerEnrollInfo(
        processStatus: _text(json['processStatus']).trim(),
        rejectReason: _text(json['rejectReason']).trim(),
        rejectTime: _text(json['rejectTime']).trim(),
      );
}

/// 职业指导活动详情（`/open/api/activity/guiding/show`）。
class CareerActivityDetail {
  const CareerActivityDetail({
    required this.id,
    required this.title,
    required this.startTime,
    required this.endTime,
    required this.location,
    required this.period,
    required this.coverImage,
    required this.briefIntroduction,
    required this.description,
    required this.typeName,
    required this.enrollState,
    required this.enrollStartTime,
    required this.enrollEndTime,
    required this.enrollQuantity,
    required this.enrollFlag,
    required this.enrollLimitFlag,
    required this.hasEnrollAudit,
    required this.enroll,
    required this.form,
    required this.raw,
  });

  final String id;
  final String title;
  final String startTime;
  final String endTime;
  final String location;
  final String period;
  final String coverImage;
  final String briefIntroduction;
  final String description;
  final String typeName;
  final String enrollState;
  final String enrollStartTime;
  final String enrollEndTime;
  final int? enrollQuantity;

  /// 官网的报名开关标记。报名前后都可能保持不变，禁止单独用它判断是否已报名。
  final String enrollFlag;
  final bool enrollLimitFlag;
  final bool hasEnrollAudit;
  final CareerEnrollInfo? enroll;

  /// 来自 `formJson`，顺序与官网一致。
  final List<CareerFormField> form;

  /// 详情接口的原始 data，保留未知字段。
  final Map<String, dynamic> raw;

  /// 当前时间的注入点（测试可替换）。默认取本机时间。
  static DateTime Function() clock = DateTime.now;

  /// 恢复默认时钟。
  static void resetClock() {
    clock = DateTime.now;
  }

  /// 依据 `enroll.processStatus` 与 `enroll` 是否为 null 判断，不看 `enrollFlag`。
  CareerEnrollState get enrollStateKind {
    final status = (enroll?.processStatus ?? '').trim().toLowerCase();
    if (status.isEmpty) return CareerEnrollState.notEnrolled;
    switch (status) {
      case 'passed':
        return CareerEnrollState.passed;
      case 'rejected':
        return CareerEnrollState.rejected;
      default:
        return CareerEnrollState.unknown;
    }
  }

  bool get hasForm => form.isNotEmpty;

  /// 报名窗口是否开放：依据 `enrollStartTime` / `enrollEndTime` 与 [clock]。
  /// 起止时间都缺失时无法确认，返回 false。
  bool get enrollWindowOpen {
    final start = parseActivityTime(enrollStartTime);
    final end = parseActivityTime(enrollEndTime);
    if (start == null && end == null) return false;
    final now = clock().toUtc();
    if (start != null && now.isBefore(start)) return false;
    if (end != null && now.isAfter(end)) return false;
    return true;
  }

  factory CareerActivityDetail.fromJson(Map<String, dynamic> json) {
    final raw = Map<String, dynamic>.from(json);
    final enrollRaw = raw['enroll'];
    return CareerActivityDetail(
      id: _text(raw['id']).trim(),
      title: _text(raw['title']).trim(),
      startTime: _text(raw['startTime']).trim(),
      endTime: _text(raw['endTime']).trim(),
      location: _text(raw['location']).trim(),
      period: _text(raw['period']).trim(),
      coverImage: _text(raw['coverImage']).trim(),
      briefIntroduction: _text(raw['briefIntroduction']),
      description: _text(raw['description']),
      typeName: _text(raw['typeName'] ?? raw['typeStr']).trim(),
      enrollState: _text(raw['enrollState']).trim(),
      enrollStartTime: _text(raw['enrollStartTime']).trim(),
      enrollEndTime: _text(raw['enrollEndTime']).trim(),
      enrollQuantity: _intOrNull(raw['enrollQuantity']),
      enrollFlag: _text(raw['enrollFlag']).trim(),
      enrollLimitFlag: _flag(raw['enrollLimitFlag']),
      hasEnrollAudit: _flag(raw['hasEnrollAudit']),
      enroll: enrollRaw is Map
          ? CareerEnrollInfo.fromJson(Map<String, dynamic>.from(enrollRaw))
          : null,
      form: _parseCareerForm(raw['formJson'] ?? raw['form']),
      raw: raw,
    );
  }
}

/// `formJson` 可能是数组，也可能是序列化后的字符串；顺序必须原样保留。
List<CareerFormField> _parseCareerForm(dynamic value) {
  var decoded = value;
  if (decoded is String) {
    final text = decoded.trim();
    if (text.isEmpty) return const <CareerFormField>[];
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const FormatException('职业平台报名表单结构异常');
    }
  }
  if (decoded == null) return const <CareerFormField>[];
  if (decoded is! List) throw const FormatException('职业平台报名表单不是数组');
  final fields = <CareerFormField>[];
  for (final item in decoded) {
    if (item is! Map) continue;
    fields.add(CareerFormField.fromJson(Map<String, dynamic>.from(item)));
  }
  return List<CareerFormField>.unmodifiable(fields);
}

/// 学生资料里报名需要的字段。不持久化完整响应，也不打日志输出。
class CareerStudentProfile {
  const CareerStudentProfile({
    required this.userNumber,
    required this.userName,
    required this.userDepartment,
    required this.userClass,
    required this.userEducation,
    required this.userGender,
  });

  final String userNumber;
  final String userName;
  final String userDepartment;
  final String userClass;
  final String userEducation;
  final String userGender;

  /// 学号与姓名是报名的硬性前提。
  bool get hasIdentity =>
      userNumber.trim().isNotEmpty && userName.trim().isNotEmpty;

  static const List<String> _numberKeys = <String>[
    'userNumber',
    'studentNumber',
    'userNo',
    'studentNo',
    'stuNumber',
    'number',
    'username',
    'account',
    'sno',
    'xh',
  ];

  static const List<String> _nameKeys = <String>[
    'userName',
    'realName',
    'userRealName',
    'name',
    'xm',
  ];

  static const List<String> _departmentKeys = <String>[
    'userDepartment',
    'department',
    'departmentName',
    'deptName',
    'college',
    'userDept',
  ];

  static const List<String> _classKeys = <String>[
    'userClass',
    'className',
    'userClassName',
    'class',
    'bj',
  ];

  static const List<String> _educationKeys = <String>[
    'userEducation',
    'education',
    'educationName',
    'degree',
  ];

  static const List<String> _genderKeys = <String>[
    'userGender',
    'gender',
    'sex',
  ];

  /// 宽松取值：按候选键顺序取第一个非空标量，兼容字段改名。
  static String _pick(Map<String, dynamic> json, List<String> keys) {
    for (final key in keys) {
      final text = _text(json[key]).trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  factory CareerStudentProfile.fromJson(Map<String, dynamic> json) =>
      CareerStudentProfile(
        userNumber: _pick(json, _numberKeys),
        userName: _pick(json, _nameKeys),
        userDepartment: _pick(json, _departmentKeys),
        userClass: _pick(json, _classKeys),
        userEducation: _pick(json, _educationKeys),
        userGender: _pick(json, _genderKeys),
      );
}

/// 失败分类。文案一律中文，且不包含个人资料或表单答案。
enum CareerPracticeFailureKind {
  network,
  auth,
  unavailable,
  unsupportedForm,
  business,
}

class CareerPracticeFailure implements Exception {
  const CareerPracticeFailure(
    this.kind, {
    this.statusCode,
    this.timedOut = false,
    this.serverMessage,
  });

  final CareerPracticeFailureKind kind;
  final int? statusCode;
  final bool timedOut;
  final String? serverMessage;

  String get message {
    switch (kind) {
      case CareerPracticeFailureKind.network:
        return timedOut
            ? '职业发展平台响应超时，请稍后重试'
            : '无法连接职业发展平台，请确认已连接校园网';
      case CareerPracticeFailureKind.auth:
        return '职业发展平台授权已失效，请重新授权后再试';
      case CareerPracticeFailureKind.unavailable:
        final msg = serverMessage?.trim() ?? '';
        return msg.isNotEmpty ? msg : '职业发展平台暂时不可用';
      case CareerPracticeFailureKind.unsupportedForm:
        final msg = serverMessage?.trim() ?? '';
        return msg.isNotEmpty ? msg : '报名表单包含暂不支持的字段类型';
      case CareerPracticeFailureKind.business:
        final msg = serverMessage?.trim() ?? '';
        return msg.isNotEmpty ? msg : '请求未被职业发展平台接受';
    }
  }

  @override
  String toString() =>
      'CareerPracticeFailure($kind, status: $statusCode, timedOut: $timedOut)';
}

/// 报名/退报结果。写操作只发一次请求，失败时由 UI 提示用户自行确认状态。
class CareerEnrollOutcome {
  const CareerEnrollOutcome({
    required this.submitted,
    required this.message,
    this.failure,
  });

  /// HTTP 与业务都成功时为 true。
  final bool submitted;
  final String message;
  final CareerPracticeFailure? failure;

  factory CareerEnrollOutcome.success(String message) =>
      CareerEnrollOutcome(submitted: true, message: message);

  factory CareerEnrollOutcome.failed(
    CareerPracticeFailure failure, {
    String? message,
  }) => CareerEnrollOutcome(
    submitted: false,
    message: message?.trim().isNotEmpty == true ? message! : failure.message,
    failure: failure,
  );
}
