import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'dart:convert';
import 'dart:io';
import 'package:timezone/timezone.dart' as tz;
import 'dart:ui' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../../backend/service/schedule/schedule_widget_bridge.dart';
import '../../backend/storage/feature_gates_storage.dart';
import '../logger/app_logger.dart';
import 'android_platform_service.dart';
import 'feature_gate_service.dart';

/// 单次系统通知投递结果：
/// - [delivered]：系统通知通道确认投递成功；
/// - [failed]：投递失败（原生插件异常、未初始化、兜底失败等），可重试；
/// - [permissionDenied]：系统通知权限未开启，用户授权后可重试；
/// - [disabled]：通知能力已被远程开关主动下线，无需投递；
/// - [skipped]：平台不支持、前台重复合并等明确无需投递的情形。
enum NotificationDeliveryStatus {
  delivered,
  failed,
  permissionDenied,
  disabled,
  skipped,
}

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

  /// 测试专用：为 true 时禁止任何真实系统通知投递（未注入模拟通知时直接失败）。
  static bool blockRealDelivery = false;

  /// 测试专用：全局默认注入的模拟通知投递实现（不触碰原生通知通道）。
  static Future<void> Function(String title, String message)? testShowOverride;

  /// 测试专用：直接返回投递结果的模拟实现（用于验证调用方对失败/权限关闭的处理）。
  static Future<NotificationDeliveryStatus> Function(String title, String message)?
      testShowResultOverride;

  /// 测试专用：替换底层原生插件 `show` 调用，用于在真实结果处理逻辑下模拟插件异常。
  static Future<void> Function(
    int id,
    String title,
    String? body,
    NotificationDetails details,
    String? payload,
  )? testNativeShow;

  /// 测试专用：绕过平台初始化状态判断，仅配合 [testNativeShow] 使用。
  static bool testForceInitialized = false;

  /// 测试专用：替换 macOS osascript 兜底投递，禁止测试进程拉起真实通知脚本。
  static Future<bool> Function(String title, String message)?
      testOsascriptFallback;

  @visibleForTesting
  void debugResetInitializedForTest() {
    _initialized = false;
    _plugin = null;
    _lastIosBannerKey = null;
    _lastIosBannerAt = null;
  }

  static const String androidGradeChannelId = 'grademonitor_grade_updates';
  static const String androidGradeChannelName = '成绩更新';
  static const String androidGradeChannelDesc = '检测到新出成绩或成绩变动时以顶部横幅弹出提醒';

  static const String androidRankChannelId = 'grademonitor_rank_updates';
  static const String androidRankChannelName = '排名更新';
  static const String androidRankChannelDesc = '检测到专业排名或班级排名变动时以顶部横幅弹出提醒';

  static const String androidScheduleChannelId =
      'grademonitor_schedule_reminders';
  static const String androidScheduleChannelName = '日程提醒';
  static const String androidScheduleChannelDesc = '课程、讲座与日程开始前弹出提醒';

  static const int scheduleNotificationIdMin = 30000;
  static const int scheduleNotificationIdMax = 49999;

  final _log = AppLogger('notification');
  FlutterLocalNotificationsPlugin? _plugin;
  bool _initialized = false;
  int _nextNotificationId = 2000;
  int _nextScheduleNotificationId = scheduleNotificationIdMin;
  String? _lastIosBannerKey;
  DateTime? _lastIosBannerAt;

  /// 点击通知时执行（由 main.dart 注入：桌面激活主窗口 / 手机跳转成绩页）
  static void Function()? onNotificationTap;

  /// 带 payload 的通知点击回调（用于日程提醒直达详情）
  static void Function(String? payload)? onNotificationPayloadTap;

  static const _authId = 51001;
  static const reminderPayload = 'grademonitor://auth?route=reminder';
  Future<void> handleAuthLaunch() async {
    try {
      final details = await _plugin?.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp != true) return;
      final payload = details?.notificationResponse?.payload;
      final isAuth = const {
        reminderPayload,
        ScheduleWidgetBridge.authReauthDeepLink,
      }.contains(payload);
      final data = payload != null && payload.startsWith('{')
          ? jsonDecode(payload)
          : null;
      if (isAuth || (data is Map && data['route'] == 'exam')) {
        _onSelect(details!.notificationResponse!);
      }
    } catch (e) {
      _log.warning('读取启动通知失败: $e');
    }
  }

  Future<void> cancelAuth() async {
    if (!Platform.isAndroid && !Platform.isMacOS && !Platform.isIOS) return;
    await init();
    await _plugin?.cancel(_authId);
    await _plugin?.cancel(_authId + 1);
  }

  Future<bool> scheduleAuth(
    DateTime due,
    String title,
    String body, {
    int slot = 0,
  }) async {
    if (!Platform.isAndroid && !Platform.isMacOS && !Platform.isIOS)
      return false;
    try {
      await init();
      if (!_initialized || !due.isAfter(DateTime.now())) return false;
      await _plugin!.zonedSchedule(
        _authId + slot,
        title,
        body,
        tz.TZDateTime.from(due, tz.UTC),
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'campus_auth',
            '校园账号认证',
            importance: Importance.high,
            priority: Priority.high,
          ),
          macOS: DarwinNotificationDetails(
            presentAlert: true,
            presentSound: true,
          ),
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentBanner: true,
            presentList: true,
            presentSound: true,
          ),
        ),
        payload: reminderPayload,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
      return true;
    } catch (e) {
      _log.warning('系统认证提醒调度失败: $e');
      return false;
    }
  }

  Future<void> init() async {
    if (_initialized) return;
    if (!Platform.isMacOS && !Platform.isAndroid && !Platform.isIOS) {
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
        iOS: macOSSettings,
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
            : Platform.isIOS
            ? 'iOS 原生通知服务初始化成功（Darwin 本地通知）'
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
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        androidScheduleChannelId,
        androidScheduleChannelName,
        description: androidScheduleChannelDesc,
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
    if (Platform.isIOS) return requestIosPermission();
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

  /// iOS 仅在用户主动开启提醒/测试通知时申请权限；拒绝后查分功能不受影响。
  Future<bool> requestIosPermission() async {
    await init();
    try {
      final ios = _plugin
          ?.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      final granted = await ios?.requestPermissions(
        alert: true,
        sound: true,
        badge: false,
      );
      if (granted != null) return granted;
      final options = await ios?.checkPermissions();
      return options?.isAlertEnabled == true || options?.isEnabled == true;
    } catch (e) {
      _log.warning('申请 iOS 通知权限失败: $e');
      return false;
    }
  }

  /// 仅响应通知设置中的主动点击，不在启动时强制打开系统设置。
  Future<String> requestSchedulePermissions() async {
    if (Platform.isIOS) {
      final ok = await requestIosPermission();
      return ok ? '已允许发送通知' : '请在系统设置中允许 GradeMonitor 发送通知';
    }
    if (!await requestAndroidPermission()) return '请在系统设置中允许发送通知';
    final android = _plugin
        ?.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    try {
      if (await android?.canScheduleExactNotifications() == true ||
          await android?.requestExactAlarmsPermission() == true) {
        return '已允许发送通知和精确提醒';
      }
    } on PlatformException catch (error) {
      _log.warning('无法打开精确闹钟授权: ${error.code}');
    }
    return '已开启系统通知，未授权精确闹钟时提醒可能延迟';
  }

  /// 检查 Android 系统通知权限是否已开启；非 Android 返回 true。
  Future<bool> areAndroidNotificationsEnabled() async {
    if (Platform.isIOS) {
      await init();
      try {
        final ios = _plugin
            ?.resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >();
        final options = await ios?.checkPermissions();
        return options?.isAlertEnabled == true || options?.isEnabled == true;
      } catch (_) {
        return false;
      }
    }
    if (!Platform.isAndroid) return true;
    return AndroidPlatformService.instance.areNotificationsEnabled();
  }

  void _onSelect(NotificationResponse response) {
    _log.info('用户点击了通知 (payload=${response.payload})');
    try {
      final payload = response.payload;
      if (payload != null &&
          payload.trim().isNotEmpty &&
          onNotificationPayloadTap != null) {
        onNotificationPayloadTap!.call(payload);
        return;
      }
      onNotificationTap?.call();
    } catch (e) {
      _log.warning('通知点击回调执行失败: $e');
    }
  }

  int _allocateNotificationId({required bool isSchedule, int? preferredId}) {
    if (isSchedule) {
      if (preferredId != null) {
        if (preferredId >= scheduleNotificationIdMin &&
            preferredId <= scheduleNotificationIdMax) {
          return preferredId;
        }
        final span = scheduleNotificationIdMax - scheduleNotificationIdMin + 1;
        return scheduleNotificationIdMin + (preferredId.abs() % span);
      }
      final id = _nextScheduleNotificationId++;
      if (_nextScheduleNotificationId > scheduleNotificationIdMax) {
        _nextScheduleNotificationId = scheduleNotificationIdMin;
      }
      return id;
    }
    if (preferredId != null) return preferredId;
    final id = _nextNotificationId++;
    if (_nextNotificationId > 29999) _nextNotificationId = 2000;
    return id;
  }

  /// 取消单条系统通知（用于撤回待发送或已过期的日程提醒；禁止调用 cancelAll）。
  Future<void> cancel(int notificationId) async {
    if (!_initialized || _plugin == null) return;
    try {
      await _plugin!.cancel(notificationId);
    } catch (e) {
      _log.warning('取消系统通知失败 (id=$notificationId): $e');
    }
  }

  /// 显示原生系统通知（macOS / Android / iOS / Windows），返回明确的投递结果。
  Future<NotificationDeliveryStatus> show(
    String title,
    String message, {
    String? kind,
    int? notificationId,
    String? payload,
  }) async {
    final resultOverride = testShowResultOverride;
    if (resultOverride != null) {
      return resultOverride(title, message);
    }
    final testOverride = testShowOverride;
    if (testOverride != null) {
      await testOverride(title, message);
      return NotificationDeliveryStatus.delivered;
    }
    if (blockRealDelivery && testNativeShow == null) {
      throw StateError('测试环境禁止发送真实系统通知：$title');
    }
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
      return NotificationDeliveryStatus.disabled;
    }
    // Windows：原生托盘气泡（schedule_widget 通道），失败时退回 PowerShell Toast。
    if (Platform.isWindows) {
      final delivered = await _tryWindowsNativeNotification(
        title,
        message,
        kind: kind,
        payload: payload,
      );
      if (delivered) return NotificationDeliveryStatus.delivered;
      final fallbackOk = await _fallbackWindowsToast(title, message);
      return fallbackOk
          ? NotificationDeliveryStatus.delivered
          : NotificationDeliveryStatus.failed;
    }
    if (!Platform.isMacOS && !Platform.isAndroid && !Platform.isIOS) {
      _log.warning('当前平台跳过前端通知: $title');
      return NotificationDeliveryStatus.skipped;
    }

    if (!_isNativeReady) {
      await init();
    }

    final permission = await _checkPermissionDenied();
    if (permission != null) {
      _log.info('系统通知权限未开启，跳过投递: $title');
      return permission;
    }

    final isSchedule = kind == 'schedule_reminder';

    if (Platform.isIOS) {
      if (_isNativeReady) {
        final now = DateTime.now();
        final bannerKey = '$title|$message|${kind ?? ''}';
        if (!isSchedule &&
            notificationId == null &&
            _lastIosBannerKey == bannerKey &&
            _lastIosBannerAt != null &&
            now.difference(_lastIosBannerAt!) < const Duration(seconds: 3)) {
          _log.info('iOS 前台重复通知已合并: $title');
          return NotificationDeliveryStatus.skipped;
        }
        try {
          final id = _allocateNotificationId(
            isSchedule: isSchedule,
            preferredId: notificationId,
          );
          final bodyText = message.trim();
          await _invokeNativeShow(
            id: id,
            title: title,
            body: bodyText.isEmpty ? null : bodyText,
            details: const NotificationDetails(
              iOS: DarwinNotificationDetails(
                presentAlert: true,
                presentBanner: true,
                presentList: true,
                presentBadge: false,
                presentSound: true,
                threadIdentifier: 'GradeMonitor',
              ),
            ),
            payload: payload ?? (isSchedule ? 'schedule_reminder' : 'grades'),
          );
          _lastIosBannerKey = bannerKey;
          _lastIosBannerAt = now;
          _log.info('iOS 本地通知已发送 (id=$id): $title');
          return NotificationDeliveryStatus.delivered;
        } catch (e, stack) {
          _log.error('iOS 本地通知发送失败: $title', e, stack);
          return _mapDeliveryError(e);
        }
      } else {
        _log.warning('iOS 通知服务未初始化，无法投递: $title');
      }
      return NotificationDeliveryStatus.failed;
    }

    if (Platform.isAndroid) {
      if (_isNativeReady) {
        try {
          final id = _allocateNotificationId(
            isSchedule: isSchedule,
            preferredId: notificationId,
          );
          final bodyText = message.trim();
          final isRankOnly =
              !isSchedule &&
              (kind == 'rank' ||
                  (kind == null &&
                      title.contains('排名') &&
                      !title.contains('成绩') &&
                      !title.contains('出分')));
          final channelId = isSchedule
              ? androidScheduleChannelId
              : (isRankOnly ? androidRankChannelId : androidGradeChannelId);
          final channelName = isSchedule
              ? androidScheduleChannelName
              : (isRankOnly ? androidRankChannelName : androidGradeChannelName);
          final channelDesc = isSchedule
              ? androidScheduleChannelDesc
              : (isRankOnly ? androidRankChannelDesc : androidGradeChannelDesc);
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
            category: isSchedule
                ? AndroidNotificationCategory.reminder
                : AndroidNotificationCategory.message,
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
                    summaryText: isSchedule ? null : channelName,
                  )
                : null,
          );
          await _invokeNativeShow(
            id: id,
            title: title,
            body: bodyText.isEmpty ? null : bodyText,
            details: NotificationDetails(android: androidDetails),
            payload: payload ?? (isSchedule ? 'schedule_reminder' : 'grades'),
          );
          _log.info('Android 横幅通知已发送 (id=$id, channel=$channelId): $title');
          return NotificationDeliveryStatus.delivered;
        } catch (e, stack) {
          _log.error('Android 原生通知发送失败: $title', e, stack);
          return _mapDeliveryError(e);
        }
      } else {
        _log.warning('Android 通知服务未初始化，无法投递: $title');
      }
      return NotificationDeliveryStatus.failed;
    }

    // macOS 原生通知（每次分配递增 ID，避免新通知覆盖刚弹出的通知）
    if (_isNativeReady) {
      try {
        final id = _allocateNotificationId(
          isSchedule: isSchedule,
          preferredId: notificationId,
        );
        await _invokeNativeShow(
          id: id,
          title: title,
          body: message,
          details: const NotificationDetails(
            macOS: DarwinNotificationDetails(
              presentAlert: true,
              presentBanner: true,
              presentList: true,
              presentBadge: false,
              presentSound: true,
              threadIdentifier: 'GradeMonitor',
            ),
          ),
          payload: payload ?? (isSchedule ? 'schedule_reminder' : 'grades'),
        );
        _log.info('通知已发送（原生通道）: $title');
        return NotificationDeliveryStatus.delivered;
      } catch (e, stack) {
        final mapped = _mapDeliveryError(e);
        if (mapped == NotificationDeliveryStatus.permissionDenied ||
            testNativeShow != null) {
          _log.error('原生通知发送失败: $title', e, stack);
          return mapped;
        }
        _log.error('原生通知发送失败，回退 osascript: $title', e, stack);
      }
    } else {
      _log.warning('通知服务未初始化，回退 osascript: $title');
    }

    final fallbackOk = await _fallbackOsascript(title, message);
    return fallbackOk
        ? NotificationDeliveryStatus.delivered
        : NotificationDeliveryStatus.failed;
  }

  bool get _isNativeReady =>
      testForceInitialized || (_initialized && _plugin != null);

  /// 在真正调用原生展示前检查系统通知权限，权限关闭时返回 [permissionDenied]，
  /// 避免插件静默丢弃通知却被误判为投递成功。
  Future<NotificationDeliveryStatus?> _checkPermissionDenied() async {
    if (testForceInitialized) return null;
    final plugin = _plugin;
    if (plugin == null) return null;
    try {
      if (Platform.isAndroid) {
        final android = plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
        final enabled = await android?.areNotificationsEnabled();
        if (enabled == false) {
          return NotificationDeliveryStatus.permissionDenied;
        }
      } else if (Platform.isIOS) {
        final ios = plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
        final options = await ios?.checkPermissions();
        if (options != null &&
            !options.isAlertEnabled &&
            !options.isEnabled) {
          return NotificationDeliveryStatus.permissionDenied;
        }
      } else if (Platform.isMacOS) {
        final macos = plugin.resolvePlatformSpecificImplementation<
          MacOSFlutterLocalNotificationsPlugin
        >();
        final options = await macos?.checkPermissions();
        if (options != null &&
            !options.isAlertEnabled &&
            !options.isEnabled) {
          return NotificationDeliveryStatus.permissionDenied;
        }
      }
    } catch (_) {
      // 权限查询异常不阻塞正常投递流程，交由后续插件调用结果判定。
    }
    return null;
  }

  Future<void> _invokeNativeShow({
    required int id,
    required String title,
    required String? body,
    required NotificationDetails details,
    required String? payload,
  }) async {
    final native = testNativeShow;
    if (native != null) {
      await native(id, title, body, details, payload);
      return;
    }
    await _plugin!.show(id, title, body, details, payload: payload);
  }

  NotificationDeliveryStatus _mapDeliveryError(Object error) {
    if (error is PlatformException) {
      final text = '${error.code} ${error.message ?? ''}'.toLowerCase();
      if (text.contains('permission') ||
          text.contains('denied') ||
          text.contains('not allowed') ||
          text.contains('notifications disabled')) {
        return NotificationDeliveryStatus.permissionDenied;
      }
    }
    return NotificationDeliveryStatus.failed;
  }

  /// Windows：经 schedule_widget 原生通道投递托盘气泡。
  /// 返回 true 表示原生层确认投递，false 表示需要走 PowerShell Toast 兜底。
  Future<bool> _tryWindowsNativeNotification(
    String title,
    String message, {
    String? kind,
    String? payload,
  }) async {
    try {
      final isAuth = kind == ScheduleWidgetBridge.authReauthKind;
      final effectivePayload =
          payload ?? (isAuth ? ScheduleWidgetBridge.authReauthDeepLink : null);
      final delivered = await ScheduleWidgetBridge.instance
          .tryShowSystemNotification(
            title: title,
            body: message,
            payload: effectivePayload,
            authReauth: isAuth,
          );
      if (delivered) {
        _log.info('Windows 托盘气泡通知已发送: $title');
        return true;
      }
      _log.warning('Windows 原生通知通道不可用，回退 PowerShell Toast: $title');
    } catch (e) {
      // 不在日志里输出 payload（可能含深链参数）。
      _log.warning('Windows 原生通知投递失败，回退 PowerShell Toast: $e');
    }
    return false;
  }

  /// XML 文本节点转义（Toast 模板要求合法 XML）。
  static String _escapeXml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');

  /// 兜底：PowerShell + WinRT Toast（原生通道未注册时保证提醒可达）。
  Future<bool> _fallbackWindowsToast(String title, String message) async {
    if (!Platform.isWindows) return false;
    try {
      final trimmedTitle = title.trim();
      final safeTitle = _escapeXml(
        trimmedTitle.isEmpty ? 'GradeMonitor' : trimmedTitle,
      );
      final safeBody = _escapeXml(message.trim());
      final textNodes = StringBuffer('<text>$safeTitle</text>');
      if (safeBody.isNotEmpty) {
        textNodes.write('<text>$safeBody</text>');
      }
      final toastXml =
          '<toast><visual><binding template="ToastGeneric">'
          '$textNodes</binding></visual></toast>';
      final script = <String>[
        r'$ErrorActionPreference = "Stop"',
        '[Windows.UI.Notifications.ToastNotificationManager, '
            'Windows.UI.Notifications, ContentType = WindowsRuntime] '
            '| Out-Null',
        '[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, '
            'ContentType = WindowsRuntime] | Out-Null',
        "\$xmlText = '${toastXml.replaceAll("'", "''")}'",
        r'$xml = New-Object Windows.Data.Xml.Dom.XmlDocument',
        r'$xml.LoadXml($xmlText)',
        r'$toast = New-Object Windows.UI.Notifications.ToastNotification $xml',
        '[Windows.UI.Notifications.ToastNotificationManager]'
            "::CreateToastNotifier('GradeMonitor').Show(\$toast)",
      ].join('\n');

      final result = await Process.run('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 5));
      if (result.exitCode == 0) {
        _log.info('通知已发送（PowerShell Toast 兜底）: $title');
        return true;
      } else {
        _log.warning('PowerShell Toast 兜底失败 (exit=${result.exitCode})');
        return false;
      }
    } catch (e) {
      _log.error('PowerShell Toast 兜底失败: $title', e);
      return false;
    }
  }

  /// 兜底：osascript（图标为系统占位图，但保证提醒可达）
  Future<bool> _fallbackOsascript(String title, String message) async {
    final testFallback = testOsascriptFallback;
    if (testFallback != null) {
      return testFallback(title, message);
    }
    try {
      final t = title.replaceAll('"', '\\"');
      final m = message.replaceAll('"', '\\"');
      final result = await Process.run('osascript', [
        '-e',
        'display notification "$m" with title "$t"',
      ]);
      if (result.exitCode != 0) {
        _log.warning('osascript 兜底失败 (exit=${result.exitCode})');
        return false;
      }
      _log.info('通知已发送（osascript 兜底）: $title');
      return true;
    } catch (e) {
      _log.error('osascript 兜底也失败: $title', e);
      return false;
    }
  }
}
