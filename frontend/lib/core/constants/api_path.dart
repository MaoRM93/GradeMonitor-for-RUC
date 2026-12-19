/// 后端 API 端点定义
class ApiPath {
  ApiPath._();

  static const String baseUrl = 'http://127.0.0.1:18923';
  static const String wsUrl = 'ws://127.0.0.1:18923/ws/events';

  // Auth
  static const String login = '/api/login';
  static const String loginCaptcha = '/api/login/captcha';
  static const String loginModes = '/api/login/modes';
  static const String sessionStatus = '/api/session/status';
  static const String logout = '/api/logout';

  // 统一认证（数智人大 + 微人大 双平台）
  static const String unifiedStatus = '/api/auth/unified/status';
  static const String unifiedCaptcha = '/api/auth/unified/captcha';
  static const String unifiedLogin = '/api/auth/unified/login';
  static const String unifiedReauth = '/api/auth/unified/reauth';
  static const String unifiedPlatform = '/api/auth/unified/platform';
  static const String unifiedCredentials = '/api/auth/unified/credentials';
  static const String unifiedReminder = '/api/auth/unified/reminder';

  // 职业实践（career.ruc.edu.cn，与形策讲座业务接口独立）
  static const String careerPracticeDetail = '/api/career/practice/detail';
  static const String careerPracticeEnrollRecord =
      '/api/career/practice/enroll-record';
  static const String careerPracticeProfile = '/api/career/practice/profile';
  static const String careerPracticeEnroll = '/api/career/practice/enroll';
  static const String careerPracticeRemove = '/api/career/practice/remove';
  static const String careerPracticeStatus = '/api/career/practice/status';

  // Data
  static const String grades = '/api/grades';
  static const String gradesLatestChange = '/api/grades/latest-change';
  static const String rank = '/api/rank';

  // Settings
  static const String settings = '/api/settings';

  // Monitor
  static const String monitorStatus = '/api/monitor/status';
  static const String monitorStart = '/api/monitor/start';
  static const String monitorStop = '/api/monitor/stop';
  static const String monitorRestart = '/api/monitor/restart';

  // Notification
  static const String notifications = '/api/notifications';
  static const String notificationsRead = '/api/notifications/read';
  static const String notificationTest = '/api/notification/test';
  static const String notificationPreview = '/api/notification/preview';
  static const String notificationForwarders = '/api/notification/forwarders';
  static const String developerStatus = '/api/developer/status';
  static const String developerLogin = '/api/developer/login';
  static const String developerLogout = '/api/developer/logout';
  static const String developerFlags = '/api/developer/flags';
  static const String curriculumOpen = '/api/curriculum/open';
  static const String features = '/api/features';
  static const String featuresSetLocal = '/api/features/set';
  static const String developerFeatures = '/api/developer/features';
  static const String developerGatesPublish = '/api/developer/gates/publish';
  static const String developerMirrorToken = '/api/developer/mirror-token';
  static const String developerNoticePublish = '/api/developer/notices/publish';
  static const String developerNotices = '/api/developer/notices';

  // Dev Tools
  static const String devQueryOnce = '/api/dev/query-once';
  static const String devClearCache = '/api/dev/clear-cache';
  static const String devClearAllData = '/api/dev/clear-all-data';
  static const String devOpenLogDir = '/api/dev/open-log-dir';

  // Welcome
  static const String welcomeStatus = '/api/welcome/status';
  static const String welcomeComplete = '/api/welcome/complete';
}
