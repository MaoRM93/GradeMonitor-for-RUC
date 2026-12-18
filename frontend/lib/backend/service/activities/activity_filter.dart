import 'activity_models.dart';
import 'activity_time.dart';

/// 活动时间范围筛选（按活动开始时间，北京时间自然日）。
enum ActivityTimeScope {
  /// 不限
  all,

  /// 今天（活动开始时间落在北京时间今天）
  today,

  /// 近七天内（从北京时间今天 00:00 起 7×24 小时）
  nextSevenDays,
}

/// 活动是否匹配时间范围筛选。
/// - [ActivityTimeScope.all]：始终匹配。
/// - 今天 / 近七天：按开始时间判断；开始时间未知的活动不匹配（不猜测）。
/// - 跨天进行中的活动在 [ActivityTimeScope.today] 下也算今天。
bool activityMatchesTimeScope(SchoolActivity a, ActivityTimeScope scope, DateTime nowUtc) {
  if (scope == ActivityTimeScope.all) return true;
  final start = a.startTime;
  if (start == null) return false;
  final now = nowUtc.toUtc();
  final startUtc = start.toUtc();
  switch (scope) {
    case ActivityTimeScope.all:
      return true;
    case ActivityTimeScope.today:
      if (isSameBeijingDay(startUtc, now)) return true;
      final end = a.endTime;
      return end != null && startUtc.isBefore(now) && end.toUtc().isAfter(now);
    case ActivityTimeScope.nextSevenDays:
      final dayStart = beijingDayStart(now);
      final endOfWindow = dayStart.add(const Duration(days: 7));
      return !startUtc.isBefore(dayStart) && startUtc.isBefore(endOfWindow);
  }
}

/// 活动筛选与订阅配置（纯数据，可 JSON 序列化）。
class ActivityFilter {
  final String keyword;
  final String? category;
  final String? campus;
  final String? sponsor;
  final double? minScore;
  final bool availableOnly;
  final bool withScore;
  final bool conflictFree;
  final RegistrationState? registrationState;
  final ActivitySortOrder sort;
  final bool includeEnded;
  /// 剩余名额筛选：null 不限，true 仅看有余位。
  final bool? hasRemainder;

  /// 时间范围筛选（今天 / 近七天）。
  final ActivityTimeScope timeScope;

  const ActivityFilter({
    this.keyword = '',
    this.category,
    this.campus,
    this.sponsor,
    this.minScore,
    this.availableOnly = false,
    this.withScore = false,
    this.conflictFree = false,
    this.registrationState,
    this.sort = ActivitySortOrder.defaultOrder,
    this.includeEnded = false,
    this.hasRemainder,
    this.timeScope = ActivityTimeScope.all,
  });

  static const empty = ActivityFilter();

  bool get isEmpty =>
      keyword.trim().isEmpty &&
      category == null &&
      campus == null &&
      sponsor == null &&
      minScore == null &&
      !availableOnly &&
      !withScore &&
      !conflictFree &&
      registrationState == null &&
      !includeEnded &&
      hasRemainder == null &&
      timeScope == ActivityTimeScope.all;

  ActivityFilter copyWith({
    String? keyword,
    Object? category = _unset,
    Object? campus = _unset,
    Object? sponsor = _unset,
    Object? minScore = _unset,
    bool? availableOnly,
    bool? withScore,
    bool? conflictFree,
    Object? registrationState = _unset,
    ActivitySortOrder? sort,
    bool? includeEnded,
    Object? hasRemainder = _unset,
    ActivityTimeScope? timeScope,
  }) {
    return ActivityFilter(
      keyword: keyword ?? this.keyword,
      category: identical(category, _unset) ? this.category : category as String?,
      campus: identical(campus, _unset) ? this.campus : campus as String?,
      sponsor: identical(sponsor, _unset) ? this.sponsor : sponsor as String?,
      minScore: identical(minScore, _unset) ? this.minScore : minScore as double?,
      availableOnly: availableOnly ?? this.availableOnly,
      withScore: withScore ?? this.withScore,
      conflictFree: conflictFree ?? this.conflictFree,
      registrationState: identical(registrationState, _unset)
          ? this.registrationState
          : registrationState as RegistrationState?,
      sort: sort ?? this.sort,
      includeEnded: includeEnded ?? this.includeEnded,
      hasRemainder: identical(hasRemainder, _unset)
          ? this.hasRemainder
          : hasRemainder as bool?,
      timeScope: timeScope ?? this.timeScope,
    );
  }

  Map<String, dynamic> toJson() => {
    'keyword': keyword,
    'category': category,
    'campus': campus,
    'sponsor': sponsor,
    'minScore': minScore,
    'availableOnly': availableOnly,
    'withScore': withScore,
    'conflictFree': conflictFree,
    'registrationState': registrationState?.name,
    'sort': sort.name,
    'includeEnded': includeEnded,
    'hasRemainder': hasRemainder,
    'timeScope': timeScope.name,
  };

  static ActivityFilter fromJson(Map<String, dynamic> json) {
    T? byName<T extends Enum>(List<T> values, dynamic raw) {
      if (raw == null) return null;
      for (final v in values) {
        if (v.name == raw.toString()) return v;
      }
      return null;
    }
    double? toDouble(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');
    return ActivityFilter(
      keyword: (json['keyword'] ?? '').toString(),
      category: json['category'] as String?,
      campus: json['campus'] as String?,
      sponsor: json['sponsor'] as String?,
      minScore: toDouble(json['minScore']),
      availableOnly: json['availableOnly'] == true,
      withScore: json['withScore'] == true,
      conflictFree: json['conflictFree'] == true,
      registrationState: byName(RegistrationState.values, json['registrationState']),
      sort: byName(ActivitySortOrder.values, json['sort']) ?? ActivitySortOrder.defaultOrder,
      includeEnded: json['includeEnded'] == true,
      hasRemainder: json['hasRemainder'] is bool ? json['hasRemainder'] as bool : null,
      timeScope: byName(ActivityTimeScope.values, json['timeScope']) ?? ActivityTimeScope.all,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ActivityFilter &&
      other.keyword == keyword &&
      other.category == category &&
      other.campus == campus &&
      other.sponsor == sponsor &&
      other.minScore == minScore &&
      other.availableOnly == availableOnly &&
      other.withScore == withScore &&
      other.conflictFree == conflictFree &&
      other.registrationState == registrationState &&
      other.sort == sort &&
      other.includeEnded == includeEnded &&
      other.hasRemainder == hasRemainder &&
      other.timeScope == timeScope;

  @override
  int get hashCode => Object.hash(
        keyword, category, campus, sponsor, minScore, availableOnly, withScore,
        conflictFree, registrationState, sort, includeEnded, hasRemainder, timeScope,
      );
}

const Object _unset = Object();

enum ActivitySortOrder { defaultOrder, startAsc, startDesc, deadlineAsc, remainderDesc, scoreDesc }

String activitySortLabel(ActivitySortOrder order) {
  switch (order) {
    case ActivitySortOrder.defaultOrder:
      return '默认排序';
    case ActivitySortOrder.startAsc:
      return '活动时间从近到远';
    case ActivitySortOrder.startDesc:
      return '活动时间从远到近';
    case ActivitySortOrder.deadlineAsc:
      return '报名截止最早';
    case ActivitySortOrder.remainderDesc:
      return '余位最多';
    case ActivitySortOrder.scoreDesc:
      return '积分从高到低';
  }
}

/// 某账号的活动订阅（提醒和报名状态持久化）。
class ActivitySubscription {
  final Set<String> reminderAids;
  final Set<String> joinedAids;
  final ActivityFilter filter;
  final bool newLectureEnabled;
  const ActivitySubscription({
    this.reminderAids = const <String>{},
    this.joinedAids = const <String>{},
    this.filter = ActivityFilter.empty,
    this.newLectureEnabled = false,
  });

  Map<String, dynamic> toJson() => {
    'reminderAids': reminderAids.toList(),
    'joinedAids': joinedAids.toList(),
    'filter': filter.toJson(),
    'newLectureEnabled': newLectureEnabled,
  };

  static ActivitySubscription fromJson(Map<String, dynamic> json) {
    Set<String> toSet(dynamic v) => v is List ? v.map((e) => e.toString()).where((e) => e.isNotEmpty).toSet() : <String>{};
    final f = json['filter'];
    return ActivitySubscription(
      reminderAids: toSet(json['reminderAids']),
      joinedAids: toSet(json['joinedAids']),
      filter: f is Map ? ActivityFilter.fromJson(Map<String, dynamic>.from(f)) : ActivityFilter.empty,
      newLectureEnabled: json['newLectureEnabled'] == true,
    );
  }
}
