import 'package:flutter/foundation.dart';

/// 跨页面导航请求（例：仪表板“查看完整成绩 →”跳转到成绩单页）。
/// AppNavigation 监听 [navRequest]，收到后切换当前目的地。
enum AppNavTarget {
  dashboard,
  grades,
  scheme,
  planning,
  planningProgress,
  activities,
  forwarders,
  settings,
  careerPractice,
  reauth,
}

/// 当前待处理的导航请求；AppNavigation 消费后会置回 null。
final ValueNotifier<AppNavTarget?> navRequest = ValueNotifier<AppNavTarget?>(
  null,
);

/// 学业规划页内部子标签请求：'progress' 或 'scheme'。
/// 跨页导航指向学业规划的某一子页时，由 [AppNavigation] 写入，规划页消费后置空。
final ValueNotifier<String?> academicPlanningTabRequest = ValueNotifier<String?>(
  null,
);

/// 已在本次后端会话解锁开发者选项；设置页据此显示开发者分区。
final ValueNotifier<bool> developerOptionsEnabled = ValueNotifier<bool>(false);

/// 请求切换到某个页面。先置 null 再置目标，保证同一目标连续点击也能触发。
void requestNav(AppNavTarget target) {
  navRequest.value = null;
  navRequest.value = target;
}

/// 请求打开学业规划的指定子页（'progress' / 'scheme'）。
void requestAcademicPlanningTab(String tab) {
  academicPlanningTabRequest.value = null;
  academicPlanningTabRequest.value = tab;
  requestNav(tab == 'scheme' ? AppNavTarget.scheme : AppNavTarget.planningProgress);
}

/// 日程深链跳转目标（来自桌面小组件或本地/系统通知点击）。
class ScheduleDeepLinkTarget {
  /// 'timetable' | 'exam'（id 为学期） | 'course' | 'lecture' | 'activity' | 'custom'
  final String route;
  final String? id;
  final String? dateIso;
  final int? teachingWeek;
  final String? accountHash;

  const ScheduleDeepLinkTarget({
    required this.route,
    this.id,
    this.dateIso,
    this.teachingWeek,
    this.accountHash,
  });
}

/// 当前待处理的日程深链请求；消费后会置回 null。
final ValueNotifier<ScheduleDeepLinkTarget?> scheduleDeepLinkSignal =
    ValueNotifier<ScheduleDeepLinkTarget?>(null);

/// 请求按深链跳转到课表或对应日程详情。
void requestScheduleDeepLink(ScheduleDeepLinkTarget target) {
  scheduleDeepLinkSignal.value = null;
  scheduleDeepLinkSignal.value = target;
  requestNav(AppNavTarget.dashboard);
}

/// 认证深链请求：来自系统重新登录通知（`grademonitor://auth?route=reauth`）。
class AuthDeepLinkTarget {
  /// 目前只有 'reauth'。
  final String route;

  /// 可选平台：'my' / 'v'；为空表示需要重新认证数智人大。
  final String? platform;

  const AuthDeepLinkTarget({required this.route, this.platform});
}

/// 当前待处理的认证深链请求；消费后会置回 null。
final ValueNotifier<AuthDeepLinkTarget?> authDeepLinkSignal =
    ValueNotifier<AuthDeepLinkTarget?>(null);

/// 请求跳转到统一重新认证页面。
void requestAuthDeepLink(AuthDeepLinkTarget target) {
  // 兼容旧版本的微账号通知，不触发全局认证门禁。
  if (target.route == 'reminder' || target.platform == 'v') {
    requestNav(AppNavTarget.settings);
    return;
  }
  authDeepLinkSignal.value = null;
  authDeepLinkSignal.value = target;
  requestNav(AppNavTarget.reauth);
}

/// 解析通知/深链携带的认证载荷；不是认证载荷时返回 null。
///
/// 支持三种形态：`grademonitor://auth?route=reauth`、裸字符串 `auth_reauth`、
/// 以及 Map 形式 `{'route': 'reauth', 'kind': 'auth_reauth', 'platform': 'v'}`。
AuthDeepLinkTarget? parseAuthDeepLink(Object? raw) {
  if (raw == null) return null;
  if (raw is Map) {
    final route = raw['route']?.toString();
    final kind = raw['kind']?.toString();
    if (route == 'reauth' || kind == 'auth_reauth') {
      final platform = raw['platform']?.toString();
      return AuthDeepLinkTarget(
        route: 'reauth',
        platform: (platform == null || platform.isEmpty) ? null : platform,
      );
    }
    return null;
  }
  final text = raw.toString().trim();
  if (text.isEmpty) return null;
  if (text == 'auth_reauth') return const AuthDeepLinkTarget(route: 'reauth');
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  final isAuth =
      uri.scheme == 'grademonitor' && uri.host == 'auth' ||
      uri.path == '/auth' ||
      uri.path.endsWith('/auth');
  if (!isAuth) return null;
  final platform = uri.queryParameters['platform'];
  return AuthDeepLinkTarget(
    route: uri.queryParameters['route'] ?? 'reauth',
    platform: (platform == null || platform.isEmpty) ? null : platform,
  );
}
