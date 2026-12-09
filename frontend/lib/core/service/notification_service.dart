import 'dart:io';
import 'dart:ui' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../../backend/storage/feature_gates_storage.dart';
import '../logger/app_logger.dart';
import 'android_platform_service.dart';
import 'feature_gate_service.dart';

/// 跨平台原生通知服务（macOS UNUserNotification + Android NotificationChannel）
///
/// - macOS：通过 App 自身进程投递原生通知（图标=App 图标，点击激活主窗口），
///   原生通道异常时兜底 `osascript`。
/// - Android：创建高优先级成绩提醒通知渠道（`grademonitor_alerts`），支持
///   BigTextStyle 长文本完整展开、Android 13+ 通知权限申请与点击直达 App。
class NotificationService {
  static final NotificationService _instance = NotificationService._();
  factory NotificationService() => _instance;
  NotificationService._();

  static const String androidGradeChannelId = 'grademonitor_grade_updates';
  static const String androidGradeChannelName = '成绩更新';
  static const String androidGradeChannelDesc =
      '检测到新出成绩或成绩变动时以顶部横幅弹出提醒';

  static const String androidRankChannelId = 'grademonitor_rank_updates';
  static const String androidRankChannelName = '排名更新';
  static const String androidRankChannelDesc =
      '检测到专业排名或班级排名变动时以顶部横幅弹出提醒';

  final _log = AppLogger('notification');
  FlutterLocalNotificationsPlugin? _plugin;
  bool _initialized = false;
  int _nextNotificationId = 2000;

  /// 点击通知时执行（由 main.dart 注入：桌面激活主窗口 / 手机跳转成绩页）
  static void Function()? onNotificationTap;

  Future<void> init() async {
    if (_initialized) return;
    if (!Platform.isMacOS && !Platform.isAndroid) {
      _log.info('当前平台无需前端本地通知初始化');
      return;
    }
    try {
      _plugin = FlutterLocalNotificationsPlugin();

      const macOSSettings = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );

      const androidSettings = AndroidInitializationSettings(
        '@drawable/ic_notification',
      );

      const initSettings = InitializationSettings(
        macOS: macOSSettings,
        android: androidSettings,
      );

      await _plugin!.initialize(
        initSettings,
        onDidReceiveNotificationResponse: _onSelect,
      );

      if (Platform.isAndroid) {
        await _registerAndroidBannerChannels();
      }

      _initialized = true;
      _log.info(
        Platform.isAndroid
            ? 'Android 原生通知服务初始化成功（横幅渠道=$androidGradeChannelId,$androidRankChannelId）'
            : '通知服务初始化成功（原生通道，图标=App 图标）',
      );
    } catch (e, stack) {
      _log.error('通知服务初始化失败', e, stack);
      _initialized = false;
    }
  }

  /// 注册“成绩更新”和“排名更新”两个支持顶部横幅弹出（IMPORTANCE_HIGH/MAX）的系统通知渠道。
  Future<void> _registerAndroidBannerChannels() async {
    if (!Platform.isAndroid) return;
    await AndroidPlatformService.instance.ensureBannerNotificationChannels();
    final androidPlugin = _plugin
        ?.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        androidGradeChannelId,
        androidGradeChannelName,
        description: androidGradeChannelDesc,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        enableLights: true,
        showBadge: true,
      ),
    );
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        androidRankChannelId,
        androidRankChannelName,
        description: androidRankChannelDesc,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        enableLights: true,
        showBadge: true,
      ),
    );
  }

  /// Android 13+ 运行时通知权限申请，并立即注册“成绩更新”和“排名更新”横幅通知渠道；
  /// 非 Android 返回 true。
  Future<bool> requestAndroidPermission() async {
    if (!Platform.isAndroid) return true;
    await init();
    await _registerAndroidBannerChannels();
    try {
      final androidPlugin = _plugin
          ?.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      final granted = await androidPlugin?.requestNotificationsPermission();
      await _registerAndroidBannerChannels();
      if (granted != null) return granted;
    } catch (e) {
      _log.warning('申请 Android 通知权限失败: $e');
    }
    return AndroidPlatformService.instance.areNotificationsEnabled();
  }

  /// 检查 Android 系统通知权限是否已开启；非 Android 返回 true。
  Future<bool> areAndroidNotificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    return AndroidPlatformService.instance.areNotificationsEnabled();
  }

  void _onSelect(NotificationResponse response) {
    _log.info('用户点击了通知 (payload=${response.payload})');
    try {
      onNotificationTap?.call();
    } catch (e) {
      _log.warning('通知点击回调执行失败: $e');
    }
  }

  /// 显示原生系统通知（macOS / Android）。
  Future<void> show(String title, String message, {String? kind}) async {
    // Flag-1053：原生系统通知可被远程静默下线（兼容前台 UI 引擎与无头后台 Isolate）。
    final notificationEnabled = FeatureGateService.instance.loaded
        ? FeatureGateService.instance.isEnabled(
            FeatureGateService.flag1053Notification,
          )
        : FeatureGatesStorage.gateEnabled(
            FeatureGateService.flag1053Notification,
          );
    if (!notificationEnabled) {
      _log.info('系统通知已被远程下线，跳过投递: $title');
      return;
    }
    if (!Platform.isMacOS && !Platform.isAndroid) {
      _log.warning('当前平台跳过前端通知: $title');
      return;
    }

    if (!_initialized) {
      await init();
    }

    if (Platform.isAndroid) {
      if (_initialized && _plugin != null) {
        try {
          final id = _nextNotificationId++;
          if (_nextNotificationId > 29999) _nextNotificationId = 2000;
          final bodyText = message.trim();
          final isRankOnly =
              kind == 'rank' ||
              (kind == null &&
                  title.contains('排名') &&
                  !title.contains('成绩') &&
                  !title.contains('出分'));
          final channelId = isRankOnly
              ? androidRankChannelId
              : androidGradeChannelId;
          final channelName = isRankOnly
              ? androidRankChannelName
              : androidGradeChannelName;
          final channelDesc = isRankOnly
              ? androidRankChannelDesc
              : androidGradeChannelDesc;
          final androidDetails = AndroidNotificationDetails(
            channelId,
            channelName,
            channelDescription: channelDesc,
            importance: Importance.max,
            priority: Priority.max,
            playSound: true,
            enableVibration: true,
            enableLights: true,
            visibility: NotificationVisibility.public,
            category: AndroidNotificationCategory.message,
            ticker: title,
            icon: '@drawable/ic_notification',
            largeIcon: const DrawableResourceAndroidBitmap(
              '@drawable/ic_notification_large',
            ),
            color: const Color(0xFF2563EB),
            autoCancel: true,
            styleInformation: bodyText.isNotEmpty
                ? BigTextStyleInformation(
                    bodyText,
                    contentTitle: title,
                    summaryText: channelName,
                  )
                : null,
          );
          await _plugin!.show(
            id,
            title,
            bodyText.isEmpty ? null : bodyText,
            NotificationDetails(android: androidDetails),
            payload: 'grades',
          );
          _log.info('Android 横幅通知已发送 (id=$id, channel=$channelId): $title');
          return;
        } catch (e, stack) {
          _log.error('Android 原生通知发送失败: $title', e, stack);
        }
      } else {
        _log.warning('Android 通知服务未初始化，无法投递: $title');
      }
      return;
    }

    // macOS 原生通知（每次分配递增 ID，避免新排名通知覆盖刚弹出的出分通知）
    if (_initialized && _plugin != null) {
      try {
        final id = _nextNotificationId++;
        if (_nextNotificationId > 29999) _nextNotificationId = 2000;
        await _plugin!.show(
          id,
          title,
          message,
          const NotificationDetails(
            macOS: DarwinNotificationDetails(
              presentAlert: true,
              presentBanner: true,
              presentList: true,
              presentBadge: false,
              presentSound: true,
              threadIdentifier: 'GradeMonitor',
            ),
          ),
        );
        _log.info('通知已发送（原生通道）: $title');
        return;
      } catch (e, stack) {
        _log.error('原生通知发送失败，回退 osascript: $title', e, stack);
      }
    } else {
      _log.warning('通知服务未初始化，回退 osascript: $title');
    }

    await _fallbackOsascript(title, message);
  }

  /// 兜底：osascript（图标为系统占位图，但保证提醒可达）
  Future<void> _fallbackOsascript(String title, String message) async {
    try {
      final t = title.replaceAll('"', '\\"');
      final m = message.replaceAll('"', '\\"');
      await Process.run('osascript', [
        '-e',
        'display notification "$m" with title "$t"',
      ]);
      _log.info('通知已发送（osascript 兜底）: $title');
    } catch (e) {
      _log.error('osascript 兜底也失败: $title', e);
    }
  }
}
