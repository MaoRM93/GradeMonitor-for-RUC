import 'activity_time.dart';

/// UI 元信息分隔符：两个半角空格，禁止使用 U+00B7。
const String activityMetaSeparator = '  ';

/// 过滤空项后用双空格拼接。
String joinActivityMeta(Iterable<String?> parts) {
  final kept = parts
      .whereType<String>()
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  return kept.join(activityMetaSeparator);
}

/// 官方页面字段里出现的手机号、邮箱等联系方式在本地展示前打码。
String maskContactInfo(String input) {
  return input
      .replaceAllMapped(RegExp(r'(?<!\d)(1[3-9]\d)\d{4}(\d{4})(?!\d)'), (m) => '${m[1]}****${m[2]}')
      .replaceAllMapped(RegExp(r'([A-Za-z0-9._%+-])[A-Za-z0-9._%+-]*(@[A-Za-z0-9.-]+\.[A-Za-z]{2,})'), (m) => '${m[1]}***${m[2]}');
}

/// 活动总体状态（服务端活动生命周期）。
enum ActivityStatus {
  upcoming,
  ongoing,
  ended,
  unknown;
}

/// 报名开放/资格状态。
enum RegistrationState {
  available,
  full,
  registered,
  notOpen,
  closed,
  restricted,
  waitlisted,
  unknown;
}

/// 提醒方式。
enum ActivityReminderKind {
  openReminder,
  remainderReminder,
  deadlineReminder,
}

String registrationStateLabel(RegistrationState s) {
  switch (s) {
    case RegistrationState.available:
      return '可报名';
    case RegistrationState.full:
      return '已满';
    case RegistrationState.registered:
      return '已报名';
    case RegistrationState.notOpen:
      return '未开放';
    case RegistrationState.closed:
      return '已截止';
    case RegistrationState.restricted:
      return '资格受限';
    case RegistrationState.waitlisted:
      return '候补中';
    case RegistrationState.unknown:
      return '状态待确认';
  }
}

String activityStatusLabel(ActivityStatus s) {
  switch (s) {
    case ActivityStatus.upcoming:
      return '未开始';
    case ActivityStatus.ongoing:
      return '进行中';
    case ActivityStatus.ended:
      return '已结束';
    case ActivityStatus.unknown:
      return '时间待定';
  }
}

/// 积分明细（报名/签到/实际到账 分别记录）。
class ActivityScoreEntry {
  final String aid;
  final String title;
  final String category;
  /// 活动设定分（详情 partakescore）。
  final double? configuredScore;
  /// 实际到账分。
  final double? awardedScore;
  final String statusName;
  final DateTime? awardedAt;
  final bool pending;
  final bool registered;
  final bool signedIn;

  const ActivityScoreEntry({
    required this.aid,
    this.title = '',
    this.category = '',
    this.configuredScore,
    this.awardedScore,
    this.statusName = '',
    this.awardedAt,
    this.pending = false,
    this.registered = false,
    this.signedIn = false,
  });

  factory ActivityScoreEntry.fromJson(Map<String, dynamic> json) {
    double? toDouble(dynamic v) {
      if (v == null) return null;
      if (v is num) return v.toDouble();
      return double.tryParse(v.toString().replaceAll('分', '').trim());
    }
    final status = (json['scorestatusname'] ?? json['scoreStatusName'] ?? json['statusname'] ?? json['status'] ?? '').toString();
    final awarded = toDouble(json['awardedscore'] ?? json['awardedScore'] ?? json['score'] ?? json['actualscore']);
    final pending = json['pending'] == true || json['pending'] == 1 || status.contains('待') || status.contains('未发放') || (awarded == null && status.contains('已'));
    return ActivityScoreEntry(
      aid: (json['aid'] ?? '').toString(),
      title: (json['aname'] ?? json['name'] ?? json['title'] ?? '').toString(),
      category: (json['typelevel2str'] ?? json['category'] ?? '').toString(),
      configuredScore: toDouble(json['partakescore'] ?? json['configuredScore'] ?? json['configuredscore']),
      awardedScore: awarded,
      statusName: status,
      awardedAt: parseActivityTime(json['awardedtime'] ?? json['awardedAt'] ?? json['addtime'] ?? json['time']),
      pending: pending,
      registered: json['registered'] == true || json['registered'] == 1 || json['isjoin'] == 1,
      signedIn: json['signedIn'] == true || json['signedIn'] == 1 || json['issign'] == 1,
    );
  }

  Map<String, dynamic> toJson() => {
    'aid': aid,
    'aname': title,
    'typelevel2str': category,
    'partakescore': configuredScore,
    'awardedscore': awardedScore,
    'scorestatusname': statusName,
    'awardedtime': awardedAt?.toIso8601String(),
    'pending': pending,
    'registered': registered,
    'signedIn': signedIn,
  };

  ActivityScoreEntry copyWith({
    String? aid,
    String? title,
    String? category,
    double? configuredScore,
    double? awardedScore,
    String? statusName,
    DateTime? awardedAt,
    bool? pending,
    bool? registered,
    bool? signedIn,
  }) {
    return ActivityScoreEntry(
      aid: aid ?? this.aid,
      title: title ?? this.title,
      category: category ?? this.category,
      configuredScore: configuredScore ?? this.configuredScore,
      awardedScore: awardedScore ?? this.awardedScore,
      statusName: statusName ?? this.statusName,
      awardedAt: awardedAt ?? this.awardedAt,
      pending: pending ?? this.pending,
      registered: registered ?? this.registered,
      signedIn: signedIn ?? this.signedIn,
    );
  }
}

/// 学校活动（列表 / 详情 / 我的活动共用）。
class SchoolActivity {
  final String aid;
  final String name;
  final String posterUrl;
  final DateTime? startTime;
  final DateTime? endTime;
  final String location;
  final String campus;
  final String category;
  final String sponsors;
  final String abstractText;
  final String description;
  final double? partakeScore;
  final double? organizeScore;
  final double? prizeScore;
  final String scoreStatusName;
  final int? allowedNum;
  final int? registerCount;
  final int? remainder;
  final DateTime? registrationStart;
  final DateTime? registrationEnd;
  final ActivityStatus status;
  final RegistrationState registrationState;
  final String registrationMessage;
  final bool registered;
  final bool attended;
  final bool? checkinEligible;
  final Set<ActivityReminderKind> reminders;
  final bool hasDetail;
  /// 报名资格文案（受限时来自官方说明）。
  final String eligibilityNote;
  final String source;
  final DateTime? updatedAt;

  const SchoolActivity({
    required this.aid,
    required this.name,
    this.posterUrl = '',
    this.startTime,
    this.endTime,
    this.location = '',
    this.campus = '',
    this.category = '',
    this.sponsors = '',
    this.abstractText = '',
    this.description = '',
    this.partakeScore,
    this.organizeScore,
    this.prizeScore,
    this.scoreStatusName = '',
    this.allowedNum,
    this.registerCount,
    this.remainder,
    this.registrationStart,
    this.registrationEnd,
    this.status = ActivityStatus.unknown,
    this.registrationState = RegistrationState.unknown,
    this.registrationMessage = '',
    this.registered = false,
    this.attended = false,
    this.checkinEligible,
    this.reminders = const <ActivityReminderKind>{},
    this.hasDetail = false,
    this.eligibilityNote = '',
    this.source = '',
    this.updatedAt,
  });

  /// 是否有可靠余位数据（必须来自解析，不允许由 allowednum 推断）。
  bool get hasReliableRemainder =>
      registerCount != null && remainder != null;

  bool get isEnded => status == ActivityStatus.ended;

  bool get hasScore {
    return (partakeScore != null && partakeScore! > 0) ||
        (organizeScore != null && organizeScore! > 0) ||
        (prizeScore != null && prizeScore! > 0);
  }

  /// 列表中可确定的报名状态；无详情时无法推断开放/资格/满员。
  RegistrationState get effectiveRegistrationState {
    if (registrationState != RegistrationState.unknown) {
      return registrationState;
    }
    if (registered) return RegistrationState.registered;
    return RegistrationState.unknown;
  }

  bool get isRegistered => registered || registrationState == RegistrationState.registered;

  SchoolActivity copyWith({
    String? name,
    String? posterUrl,
    DateTime? startTime,
    DateTime? endTime,
    bool clearStartTime = false,
    bool clearEndTime = false,
    String? location,
    String? campus,
    String? category,
    String? sponsors,
    String? abstractText,
    String? description,
    double? partakeScore,
    double? organizeScore,
    double? prizeScore,
    String? scoreStatusName,
    int? allowedNum,
    int? registerCount,
    int? remainder,
    bool clearCounts = false,
    DateTime? registrationStart,
    DateTime? registrationEnd,
    bool clearRegistrationEnd = false,
    ActivityStatus? status,
    RegistrationState? registrationState,
    String? registrationMessage,
    bool? registered,
    bool? attended,
    bool? checkinEligible,
    bool clearCheckinEligible = false,
    Set<ActivityReminderKind>? reminders,
    bool? hasDetail,
    String? eligibilityNote,
    String? source,
    DateTime? updatedAt,
  }) {
    return SchoolActivity(
      aid: aid,
      name: name ?? this.name,
      posterUrl: posterUrl ?? this.posterUrl,
      startTime: clearStartTime ? null : (startTime ?? this.startTime),
      endTime: clearEndTime ? null : (endTime ?? this.endTime),
      location: location ?? this.location,
      campus: campus ?? this.campus,
      category: category ?? this.category,
      sponsors: sponsors ?? this.sponsors,
      abstractText: abstractText ?? this.abstractText,
      description: description ?? this.description,
      partakeScore: partakeScore ?? this.partakeScore,
      organizeScore: organizeScore ?? this.organizeScore,
      prizeScore: prizeScore ?? this.prizeScore,
      scoreStatusName: scoreStatusName ?? this.scoreStatusName,
      allowedNum: allowedNum ?? this.allowedNum,
      registerCount: clearCounts ? null : (registerCount ?? this.registerCount),
      remainder: clearCounts ? null : (remainder ?? this.remainder),
      registrationStart: registrationStart ?? this.registrationStart,
      registrationEnd: clearRegistrationEnd
          ? null
          : (registrationEnd ?? this.registrationEnd),
      status: status ?? this.status,
      registrationState: registrationState ?? this.registrationState,
      registrationMessage: registrationMessage ?? this.registrationMessage,
      registered: registered ?? this.registered,
      attended: attended ?? this.attended,
      checkinEligible: clearCheckinEligible
          ? null
          : (checkinEligible ?? this.checkinEligible),
      reminders: reminders ?? this.reminders,
      hasDetail: hasDetail ?? this.hasDetail,
      eligibilityNote: eligibilityNote ?? this.eligibilityNote,
      source: source ?? this.source,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'aid': aid,
    'aname': name,
    'poster': posterUrl,
    'begintime': startTime?.toIso8601String(),
    'endtime': endTime?.toIso8601String(),
    'location': location,
    'campus': campus,
    'typelevel2str': category,
    'sponsors': sponsors,
    'abstract': abstractText,
    'description': description,
    'partakescore': partakeScore,
    'organizescore': organizeScore,
    'prizescore': prizeScore,
    'scorestatusname': scoreStatusName,
    'allowednum': allowedNum,
    'registernum': registerCount,
    'remainder': remainder,
    'registbegintime': registrationStart?.toIso8601String(),
    'registendtime': registrationEnd?.toIso8601String(),
    'status': status.name,
    'registrationState': registrationState.name,
    'registrationMessage': registrationMessage,
    'registered': registered,
    'attended': attended,
    'checkinEligible': checkinEligible,
    'reminders': reminders.map((e) => e.name).toList(),
    'hasDetail': hasDetail,
    'eligibilityNote': eligibilityNote,
    'source': source,
    'updatedAt': updatedAt?.toIso8601String(),
  };

  static SchoolActivity fromCacheJson(Map<String, dynamic> json) {
    T? byName<T extends Enum>(List<T> values, dynamic raw) {
      if (raw == null) return null;
      final s = raw.toString();
      for (final v in values) {
        if (v.name == s) return v;
      }
      return null;
    }
    int? toInt(dynamic v) => v is int ? v : int.tryParse(v?.toString() ?? '');
    double? toDouble(dynamic v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
    final reminders = <ActivityReminderKind>{};
    final rawReminders = json['reminders'];
    if (rawReminders is List) {
      for (final r in rawReminders) {
        final v = byName(ActivityReminderKind.values, r);
        if (v != null) reminders.add(v);
      }
    }
    return SchoolActivity(
      aid: (json['aid'] ?? '').toString(),
      name: (json['aname'] ?? json['name'] ?? '').toString(),
      posterUrl: (json['poster'] ?? json['posterurl'] ?? '').toString(),
      startTime: parseActivityTime(json['begintime']),
      endTime: parseActivityTime(json['endtime']),
      location: (json['location'] ?? '').toString(),
      campus: (json['campus'] ?? '').toString(),
      category: (json['typelevel2str'] ?? '').toString(),
      sponsors: (json['sponsors'] ?? '').toString(),
      abstractText: (json['abstract'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      partakeScore: toDouble(json['partakescore']),
      organizeScore: toDouble(json['organizescore']),
      prizeScore: toDouble(json['prizescore']),
      scoreStatusName: (json['scorestatusname'] ?? '').toString(),
      allowedNum: toInt(json['allowednum']),
      registerCount: toInt(json['registernum']),
      remainder: toInt(json['remainder']),
      registrationStart: parseActivityTime(json['registbegintime']),
      registrationEnd: parseActivityTime(json['registendtime']),
      status: byName(ActivityStatus.values, json['status']) ?? ActivityStatus.unknown,
      registrationState:
          byName(RegistrationState.values, json['registrationState']) ?? RegistrationState.unknown,
      registrationMessage: (json['registrationMessage'] ?? '').toString(),
      registered: json['registered'] == true,
      attended: json['attended'] == true,
      checkinEligible: json['checkinEligible'] is bool ? json['checkinEligible'] as bool : null,
      reminders: reminders,
      hasDetail: json['hasDetail'] == true,
      eligibilityNote: (json['eligibilityNote'] ?? '').toString(),
      source: (json['source'] ?? '').toString(),
      updatedAt: parseActivityTime(json['updatedAt']),
    );
  }
}

/// 报名状态查询结果（POST /Regist/Info）。
class RegistrationInfo {
  /// 仅保留在内存中，退报前必须重新查询。
  final String? registrationId;
  final String aid;
  /// 原始业务 code：1 已满、2 可报名、3 已报名；其余保留文案推断。
  final int? code;
  final String msg;
  final dynamic data;
  final RegistrationState state;
  final int? registerCount;
  final int? remainder;
  final bool registered;
  final String eligibilityNote;
  final DateTime? fetchedAt;

  const RegistrationInfo({
    this.registrationId,
    required this.aid,
    this.code,
    this.msg = '',
    this.data,
    this.state = RegistrationState.unknown,
    this.registerCount,
    this.remainder,
    this.registered = false,
    this.eligibilityNote = '',
    this.fetchedAt,
  });

  bool get hasReliableRemainder => registerCount != null && remainder != null;

  Map<String, dynamic> toJson() => {
    'aid': aid,
    'code': code,
    'msg': msg,
    'state': state.name,
    'registerCount': registerCount,
    'remainder': remainder,
    'eligibilityNote': eligibilityNote,
    'fetchedAt': fetchedAt?.toIso8601String(),
  };
}

/// 我的活动条目（已报名 / 已参加 来自官方“我的参与”接口）。
class MyActivityItem {
  final String aid;
  final String name;
  final String category;
  final String posterUrl;
  final DateTime? startTime;
  final DateTime? endTime;
  final String location;
  final String statusName;
  final bool signedIn;
  final double? partakeScore;

  const MyActivityItem({
    required this.aid,
    required this.name,
    this.category = '',
    this.posterUrl = '',
    this.startTime,
    this.endTime,
    this.location = '',
    this.statusName = '',
    this.signedIn = false,
    this.partakeScore,
  });

  Map<String, dynamic> toJson() => {
    'aid': aid,
    'aname': name,
    'typelevel2str': category,
    'poster': posterUrl,
    'begintime': startTime?.toIso8601String(),
    'endtime': endTime?.toIso8601String(),
    'location': location,
    'status': statusName,
    'signedIn': signedIn,
    'partakescore': partakeScore,
  };

  static MyActivityItem fromJson(Map<String, dynamic> json) {
    double? toDouble(dynamic v) => v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
    return MyActivityItem(
      aid: (json['aid'] ?? '').toString(),
      name: (json['aname'] ?? json['name'] ?? '').toString(),
      category: (json['typelevel2str'] ?? json['category'] ?? '').toString(),
      posterUrl: (json['poster'] ?? json['posterurl'] ?? '').toString(),
      startTime: parseActivityTime(json['begintime']),
      endTime: parseActivityTime(json['endtime']),
      location: (json['location'] ?? '').toString(),
      statusName: (json['status'] ?? json['statusname'] ?? '').toString(),
      signedIn: json['signedIn'] == true ||
          json['signedin'] == true ||
          json['issign'] == 1 ||
          json['issign'] == true ||
          json['signin'] == 1,
      partakeScore: toDouble(json['partakescore']),
    );
  }
}

/// 活动列表 v2/getlist 的返回：总数与当前页。
class ActivityListPage {
  final int count;
  final List<SchoolActivity> items;
  const ActivityListPage({required this.count, required this.items});
  static const empty = ActivityListPage(count: 0, items: <SchoolActivity>[]);
}

/// 积分明细列表（/Score/*）返回。
class ActivityScoreSummary {
  final List<ActivityScoreEntry> entries;
  final double? totalAwarded;
  final bool loaded;
  const ActivityScoreSummary({
    this.entries = const <ActivityScoreEntry>[],
    this.totalAwarded,
    this.loaded = false,
  });

  Iterable<ActivityScoreEntry> get pending => entries.where((e) => e.pending);

  double get awardedSum {
    var sum = 0.0;
    for (final e in entries) {
      sum += e.awardedScore ?? 0;
    }
    return sum;
  }

  double get pendingSum {
    var sum = 0.0;
    for (final e in pending) {
      sum += e.configuredScore ?? 0;
    }
    return sum;
  }

  /// 全校累计：优先采用服务端返回的累计值，否则按明细求和。
  double get cumulative => totalAwarded ?? awardedSum;

  /// 本学期到账（只统计已有到账时间的明细）。
  double semesterSum(String semesterCode) {
    var sum = 0.0;
    for (final e in entries) {
      final t = e.awardedAt;
      if (t == null || e.awardedScore == null) continue;
      if (beijingSemesterCode(t) == semesterCode) sum += e.awardedScore!;
    }
    return sum;
  }

  Map<String, double> byCategory() {
    final map = <String, double>{};
    for (final e in entries) {
      final cat = e.category.trim().isEmpty ? '其他' : e.category.trim();
      map[cat] = (map[cat] ?? 0) + (e.awardedScore ?? 0);
    }
    return map;
  }
}
