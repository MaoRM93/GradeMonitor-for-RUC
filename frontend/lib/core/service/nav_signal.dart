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
  /// 'timetable' | 'course' | 'lecture' | 'activity' | 'custom'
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
