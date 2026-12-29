import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import 'backend/service/monitor_service.dart';
import 'backend/service/new_background_scheduler.dart';
import 'backend/service/new_background_tasks.dart';
import 'backend/service/notification_service.dart';
import 'backend/service/schedule/schedule_coordinator.dart';
import 'backend/service/schedule/schedule_widget_bridge.dart';
import 'backend/service/timetable/exam_schedule_service.dart';
import 'backend/storage/cache_storage.dart';
import 'backend/storage/remote_gates_storage.dart';
import 'backend/storage/settings_storage.dart';
import 'core/theme/app_theme.dart';
import 'core/logger/app_logger.dart';
import 'core/service/android_platform_service.dart';
import 'core/service/backend_service.dart';
import 'core/service/feature_gate_service.dart';
import 'core/service/foreground_lifecycle_coordinator.dart';
import 'core/service/ios_platform_service.dart';
import 'core/service/ohos_platform_service.dart';
import 'core/service/ui_prefs_service.dart';
import 'widgets/ios_preview_notice.dart';
import 'core/service/nav_signal.dart';
import 'backend/auth/auth_auto_refresh.dart';
import 'backend/auth/unified_auth_service.dart';
import 'backend/service/auth_reminder_service.dart';
import 'core/service/platform_info.dart';
import 'backend/auth/legacy_auth_migration.dart';
import 'core/service/tray_service.dart';
import 'core/service/notification_service.dart';
import 'core/network/websocket_service.dart';
import 'views/navigation/app_navigation.dart';
import 'views/disabled/disabled_page.dart';
import 'views/disabled/developer_notice_page.dart';
import 'views/notice/broadcast_toast.dart';
import 'core/service/update_service.dart';
import 'widgets/exam_failure_toast_listener.dart';
import 'widgets/toast_host.dart';
import 'widgets/window_controls.dart';

/// 全局 WebSocket — 用于通知监听，独立于 UI 生命周期
final _globalWs = WebSocketService();

/// 全局导航器 — 更新弹窗与全局 Toast 等无 BuildContext 场景使用
final navigatorKey = toastNavigatorKey;

const _launchChannel = MethodChannel('com.grademonitor.app/launch');

/// Android WorkManager 无头后台任务入口（由 `GradeMonitorWorker.kt` 拉起）。
@pragma('vm:entry-point')
Future<void> androidBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  var ok = true;
  try {
    await AndroidPlatformService.instance.init();
    await AppLogger.init(minLevel: LogLevel.info);
    final log = AppLogger('android_bg');
    await CacheStorage.initializeAcademicCache();
    log.info('=== Android WorkManager 后台单次检测启动 ===');

    // 无头后台检测前同步远端功能遥测开关，确保 Flag-1090/1091/1092/1053 实时生效
    try {
      final gateResult = await RemoteGatesStorage.refresh();
      if (gateResult['applied'] == true) {
        ExamScheduleService.instance.onFlagsChanged();
      }
    } catch (e) {
      log.warning('后台同步远端功能开关失败（沿用本地缓存）: $e');
    }

    await NotificationService().init();
    BackendNotificationService.onEmitEvent = (event) {
      if (event['type'] == 'show_notification') {
        final title = event['title'] as String? ?? '';
        final message = event['message'] as String? ?? '';
        final kind = event['kind'] as String?;
        unawaited(NotificationService().show(title, message, kind: kind));
      }
    };

    ok = await MonitorService.instance.runOnceForBackground();
    // 新业务（课表/活动监控）在无头后台同样按开关独立执行一轮，失败不影响成绩检测结果。
    try {
      if (NewMonitorScheduler.instance.eligible) {
        await NewBackgroundTasks.runOnce();
      }
    } catch (e) {
      log.warning('后台新业务任务执行失败: ${e.runtimeType}');
    }
    try {
      // 无头引擎可能没有运行检测任务，先恢复账号，避免误清空系统队列。
      CacheStorage.setActiveAccount(
        SettingsStorage.publicSettings()['username']?.toString(),
      );
      await ScheduleCoordinator.instance.syncAll(syncSucceeded: true);
    } catch (e) {
      log.warning('后台同步日程快照与提醒失败: ${e.runtimeType}');
    }
    await AndroidPlatformService.instance.flushSecureWrites();
    log.info('=== Android WorkManager 后台单次检测结束 (ok=$ok) ===');
  } catch (e, stack) {
    ok = false;
    debugPrint('[androidBackgroundMain] 后台检测失败: $e\n$stack');
  } finally {
    await AndroidPlatformService.instance.notifyBackgroundCheckComplete(ok: ok);
  }
}

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Android 端需优先获取应用私有目录与 Keystore 密钥缓存，再初始化主题与日志。
  if (Platform.isAndroid) {
    await AndroidPlatformService.instance.init();
  }
  // iOS 端需先解析沙盒目录与 Keychain 镜像，再进行主题、日志与后端初始化。
  if (Platform.isIOS) {
    await IosPlatformService.instance.init();
    await UiPrefsService.ensureLoaded();
  }
  // HarmonyOS (OHOS) 端需先解析沙箱目录与设备形态，再进行主题、日志与后端初始化。
  if (isOhosPlatform) {
    await OhosPlatformService.instance.init();
    await UiPrefsService.ensureLoaded();
  }

  // 主题在启动阶段先从本机偏好恢复，避免首帧显示默认蓝色后再跳变。
  await ThemeController.instance.load();

  await AppLogger.init(minLevel: LogLevel.debug);
  final log = AppLogger('main');
  await CacheStorage.initializeAcademicCache();

  // 148 版本起的一次性强制重新登录清理（全新安装与增量更新均执行一次）：
  // 清除全部旧登录状态与保存凭据，绝不删除成绩、排名、课表与常规设置。
  await ForceReloginMigration.runIfNeeded();

  // 全局错误捕获：写入日志文件，避免 debug 断言错误只闪现在终端无法回溯
  FlutterError.onError = (details) {
    log.error(
      'FlutterError: ${details.exception}',
      details.exception,
      details.stack,
    );
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    log.error('未捕获异常: $error', error, stack);
    return true;
  };

  if (isDesktopPlatform) {
    await windowManager.ensureInitialized();

    // 必须在 main() 中、ensureInitialized 之后立即调用，
    // 确保原生层在窗口创建前就注册好关闭拦截
    await windowManager.setPreventClose(true);

    // 恢复 waitUntilReadyToShow，确保 NSWindowDelegate 正确挂载，
    // 使 WindowListener.onWindowClose 能被触发
    final windowSize = await _resolveInitialWindowSize(log);
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        title: 'GradeMonitor',
        size: windowSize.size,
        minimumSize: windowSize.minimum,
        center: true,
        titleBarStyle: TitleBarStyle.hidden,
        // Windows 不设置透明窗口背景，避免触发窗口插件的背景模糊效果。
        backgroundColor: Platform.isWindows ? null : Colors.transparent,
      ),
      // 回调中不调用 show()，等首帧渲染后再显示，避免黑屏
      () async {},
    );
  }

  runApp(const ProviderScope(child: GradeMonitorApp()));

  var isSilentLaunch = args.contains('--autostart');
  if (isDesktopPlatform) {
    // 首帧真正落盘前不显示原生主窗口，避免 Dock 重开路径出现黑窗口。
    await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
    if (Platform.isMacOS) {
      if (!isSilentLaunch) {
        try {
          isSilentLaunch =
              await _launchChannel.invokeMethod<bool>('shouldStartHidden') ==
              true;
        } on PlatformException catch (e) {
          log.warning('查询 macOS 静默启动状态失败: $e');
        }
      }
      try {
        await _launchChannel.invokeMethod<void>(
          'firstFrameRendered',
          <String, dynamic>{'silent': isSilentLaunch},
        );
      } on PlatformException catch (e) {
        log.warning('通知原生层首帧已就绪失败: $e');
      }
    }
    if (isSilentLaunch) {
      await windowManager.hide();
      log.info('静默自启动完成，主窗口保持隐藏');
      if (Platform.isWindows) {
        try {
          final enabled =
              await ScheduleWidgetBridge.instance.isDesktopWidgetEnabled();
          if (enabled) {
            await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(true);
            log.info('静默自启动：已显示桌面小组件');
          }
        } catch (e) {
          log.warning('静默自启动显示桌面小组件失败: $e');
        }
      }
    } else {
      await windowManager.show();
      await windowManager.focus();
      log.info('窗口已显示');
    }
  }

  // 后端与远程服务可能等待进程或网络，不能阻塞首个界面。
  unawaited(_initializeBackgroundServices(log));
}

Future<void> _initializeBackgroundServices(AppLogger log) async {
  try {
    await UpdateService().init();
    await BackendService().start();
    await FeatureGateService.instance.ensureLoaded();
    final gates = FeatureGateService.instance;

    if (Platform.isWindows &&
        !gates.isEnabled(FeatureGateService.flag1050TitleBar)) {
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    }

    await NotificationService().init();
    NotificationService.onNotificationTap = () async {
      if (!gates.isEnabled(FeatureGateService.flag1054NotificationTap)) return;
      if (isMobilePlatform) {
        requestNav(AppNavTarget.grades);
        log.info('通过通知点击跳转到成绩单');
        return;
      }
      if (!isDesktopPlatform) return;
      try {
        if (!await windowManager.isVisible()) await windowManager.show();
        await windowManager.focus();
        log.info('通过通知点击激活主窗口');
      } catch (e) {
        log.warning('通知点击激活窗口失败: $e');
      }
    };

    if (gates.isEnabled(FeatureGateService.flag1074WebSocket)) {
      _globalWs.connect();
      _globalWs.eventStream.listen((event) {
        if (event.type == WsEventType.showNotification) {
          final title = event.data['title'] as String? ?? '';
          final message = event.data['message'] as String? ?? '';
          final kind = event.data['kind'] as String?;
          NotificationService().show(title, message, kind: kind);
        }
      });
    }

    if (isDesktopPlatform &&
        gates.isEnabled(FeatureGateService.flag1052Tray) &&
        await _shouldShowTray(log)) {
      await TrayService().init();
    }

    NotificationService.onNotificationPayloadTap = (rawPayload) async {
      // 认证重新登录通知：直接跳到重新认证页，不重复创建窗口、不自动提交登录。
      final authTarget = parseAuthDeepLink(rawPayload);
      if (authTarget != null) {
        requestAuthDeepLink(authTarget);
        if (isDesktopPlatform) {
          try {
            if (!await windowManager.isVisible()) await windowManager.show();
            await windowManager.focus();
          } catch (e) {
            log.warning('认证提醒激活主窗口失败: $e');
          }
        }
        return;
      }
      if (!gates.isEnabled(FeatureGateService.flag1054NotificationTap)) return;
      if (rawPayload != null && rawPayload.trim().startsWith('{')) {
        try {
          final decoded = jsonDecode(rawPayload);
          if (decoded is Map) {
            final map = Map<String, dynamic>.from(decoded);
            final route = (map['route'] ?? '').toString();
            if (route.isNotEmpty) {
              final weekRaw = map['teachingWeek'];
              final week = weekRaw is int
                  ? weekRaw
                  : int.tryParse(weekRaw?.toString() ?? '');
              requestScheduleDeepLink(
                ScheduleDeepLinkTarget(
                  route: route,
                  id: map['id']?.toString(),
                  dateIso: map['dateIso']?.toString(),
                  teachingWeek: week,
                  accountHash: map['accountHash']?.toString(),
                ),
              );
              if (isDesktopPlatform) {
                if (!await windowManager.isVisible())
                  await windowManager.show();
                await windowManager.focus();
              }
              return;
            }
          }
        } catch (_) {}
      }
      NotificationService.onNotificationTap?.call();
    };

    await NotificationService().handleAuthLaunch();
    await ScheduleCoordinator.instance.initDeepLinks((payload) async {
      // macOS 通知中心点击“校园账号需要重新登录”也会走 onDeepLink；
      // 必须优先拦截 auth 深链，避免被误路由到课表。
      final authTarget = parseAuthDeepLink(payload);
      if (authTarget != null) {
        requestAuthDeepLink(authTarget);
        if (isDesktopPlatform) {
          try {
            if (!await windowManager.isVisible()) await windowManager.show();
            await windowManager.focus();
          } catch (e) {
            log.warning('认证提醒激活主窗口失败: $e');
          }
        }
        return;
      }
      final route = (payload['route'] ?? '').toString();
      final id = (payload['id'] ?? '').toString();
      final dateIso = (payload['dateIso'] ?? '').toString();
      final teachingWeekRaw = payload['teachingWeek'];
      final teachingWeek = teachingWeekRaw is int
          ? teachingWeekRaw
          : int.tryParse(teachingWeekRaw?.toString() ?? '');
      final accountHash = (payload['accountHash'] ?? '').toString();
      log.info(
        '收到日程深链: route=$route, id=$id, dateIso=$dateIso, '
        'teachingWeek=$teachingWeek, accountHash=$accountHash',
      );
      if (Platform.isMacOS && route == 'schedule') {
        unawaited(
          ScheduleCoordinator.instance.syncSnapshotOnly().catchError((
            Object error,
          ) {
            log.warning('刷新课表小组件失败: $error');
          }),
        );
      }
      requestScheduleDeepLink(
        ScheduleDeepLinkTarget(
          route: route.isEmpty ? 'timetable' : route,
          id: id.isEmpty ? null : id,
          dateIso: dateIso.isEmpty ? null : dateIso,
          teachingWeek: teachingWeek,
          accountHash: accountHash.isEmpty ? null : accountHash,
        ),
      );
      if (isDesktopPlatform) {
        try {
          if (!await windowManager.isVisible()) await windowManager.show();
          await windowManager.focus();
        } catch (e) {
          log.warning('日程深链激活主窗口失败: $e');
        }
      }
    });

    if (Platform.isWindows) {
      final settings = SettingsStorage.loadSettings();
      final desktopWidgetEnabled =
          settings['desktop_widget_enabled'] as bool? ?? false;
      await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(
        desktopWidgetEnabled,
      );
    }
    if (ForegroundLifecycleCoordinator.instance.enabled) {
      // iOS 冷启动走统一前台恢复链：等存储 → 日程对账 → 认证刷新/提醒 → 调度器按到期恢复。
      unawaited(
        ForegroundLifecycleCoordinator.instance.handleState(
          AppLifecycleState.resumed,
          onResume: () => _onAppResumed(log, scene: '启动'),
        ),
      );
    } else {
      unawaited(
        ScheduleCoordinator.instance.syncAll().catchError((Object e) {
          log.warning('启动同步日程快照与提醒失败: ${e.runtimeType}');
        }),
      );
      ScheduleCoordinator.instance.startForegroundReminderTimer();

      // 启动时按统一顺序执行：先补偿 120 小时主动刷新，再按最新周期检查提醒。
      unawaited(_checkAuthRefreshAndReminder(log, scene: '启动'));
    }
  } catch (e, stack) {
    log.error('后台服务初始化失败', e, stack);
  }
}

/// 初始窗口尺寸的计算结果。
class _InitialWindowSize {
  const _InitialWindowSize(this.size, this.minimum);

  final Size size;
  final Size minimum;
}

/// 设计基准尺寸：这是布局调优时假定的窗口大小。
const Size _designWindowSize = Size(1100, 720);

/// 设计基准最小尺寸：低于此值布局会明显拥挤，但为了适配小屏仍需继续下探。
const Size _designMinimumSize = Size(900, 600);

/// 计算把窗口完整放进屏幕所需的初始尺寸与最小尺寸。
Future<_InitialWindowSize> _resolveInitialWindowSize(AppLogger log) async {
  try {
    final display = await screenRetriever.getPrimaryDisplay();
    final area = display.visibleSize ?? display.size;
    if (area.width <= 0 || area.height <= 0) {
      return const _InitialWindowSize(_designWindowSize, _designMinimumSize);
    }

    final maxW = area.width - 24;
    final maxH = area.height - 24;

    final width = _designWindowSize.width < maxW
        ? _designWindowSize.width
        : maxW;
    final height = _designWindowSize.height < maxH
        ? _designWindowSize.height
        : maxH;

    final minW = _designMinimumSize.width < width
        ? _designMinimumSize.width
        : width;
    final minH = _designMinimumSize.height < height
        ? _designMinimumSize.height
        : height;

    log.info(
      '显示器工作区 ${area.width.toInt()}x${area.height.toInt()}'
      '（缩放 ${display.scaleFactor ?? '-'}），'
      '初始窗口 ${width.toInt()}x${height.toInt()}，'
      '最小窗口 ${minW.toInt()}x${minH.toInt()}',
    );

    return _InitialWindowSize(
      Size(width.floorToDouble(), height.floorToDouble()),
      Size(minW.floorToDouble(), minH.floorToDouble()),
    );
  } catch (e) {
    log.warning('读取显示器尺寸失败，使用默认窗口尺寸: $e');
    return const _InitialWindowSize(_designWindowSize, _designMinimumSize);
  }
}

/// 回到前台/冷启动的统一恢复工作：只执行一次日程对账与认证刷新，不额外触发强制查询。
Future<void> _onAppResumed(AppLogger log, {required String scene}) async {
  // 后台无头 Isolate 可能已更新考试缓存，切回前台时触发课表重新读取。
  ExamScheduleService.instance.revision.value++;
  try {
    await ScheduleCoordinator.instance.syncAll();
  } catch (e) {
    log.warning('$scene同步日程快照与提醒失败: ${e.runtimeType}');
  }
  await _checkAuthRefreshAndReminder(log, scene: scene);
}

/// 统一执行顺序：先检查 120 小时主动刷新，再按最新周期校验 6 / 6.5 / 7 天提醒。
Future<void> _checkAuthRefreshAndReminder(
  AppLogger log, {
  required String scene,
}) async {
  if (!UnifiedAuthService.reauthRequired()) {
    try {
      final refresh = await UnifiedAuthService.instance.autoRefreshIfDue();
      // 其他实例正在主动刷新时，跳过本次检查以免按旧周期误弹提醒。
      if (refresh.status == AutoRefreshStatus.skipped &&
          refresh.reason == 'locked') {
        log.info('$scene检测到其他实例正在主动刷新，跳过旧周期提醒检查');
        return;
      }
    } catch (e) {
      log.warning('$scene主动续期失败: ${e.runtimeType}');
    }
  }
  try {
    await AuthReminderService.instance.check();
  } catch (e) {
    log.warning('$scene校验认证提醒失败: ${e.runtimeType}');
  }
}

/// 从本地设置读取，决定是否显示托盘图标
Future<bool> _shouldShowTray(AppLogger log) async {
  try {
    final data = SettingsStorage.loadSettings();
    final show = data['show_menubar_icon'] as bool? ?? true;
    log.info('托盘图标设置: $show');
    return show;
  } catch (e) {
    log.warning('读取托盘设置失败，默认开启: $e');
  }
  return true;
}

class GradeMonitorApp extends StatefulWidget {
  const GradeMonitorApp({super.key});

  @override
  State<GradeMonitorApp> createState() => _GradeMonitorAppState();
}

class _GradeMonitorAppState extends State<GradeMonitorApp>
    with WindowListener, WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ThemeController.instance.addListener(_onThemeChanged);
    if (isDesktopPlatform) {
      windowManager.addListener(this);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ThemeController.instance.removeListener(_onThemeChanged);
    ScheduleCoordinator.instance.stopForegroundReminderTimer();
    if (isDesktopPlatform) {
      windowManager.removeListener(this);
    }
    BackendService().stop();
    super.dispose();
  }

  void _onThemeChanged() {
    unawaited(
      ScheduleCoordinator.instance.syncSnapshotOnly().catchError((Object _) {}),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (ForegroundLifecycleCoordinator.instance.enabled) {
      unawaited(
        ForegroundLifecycleCoordinator.instance.handleState(
          state,
          onResume: () => _onAppResumed(AppLogger('main'), scene: '恢复前台'),
        ),
      );
      return;
    }
    if (state == AppLifecycleState.resumed) {
      if (Platform.isAndroid) {
        unawaited(ThemeController.instance.refreshDynamicPalette());
      }
      unawaited(
        ScheduleCoordinator.instance.syncAll().catchError((Object _) {}),
      );
      // 恢复前台：先补偿错过的主动刷新窗口，再按最新周期检查提醒。
      unawaited(_checkAuthRefreshAndReminder(AppLogger('main'), scene: '恢复前台'));
      // 后台无头任务可能已写入新考试缓存，恢复前台先触发界面重读。
      ExamScheduleService.instance.revision.value++;
      // 恢复前台时统一判断到期的新业务（含考试日程，受节流限制）。
      unawaited(NewMonitorScheduler.instance.triggerNow());
    }
  }

  @override
  void didChangePlatformBrightness() {
    if (Platform.isAndroid) {
      unawaited(ThemeController.instance.refreshDynamicPalette());
    }
  }

  @override
  void onWindowClose() {
    if (isDesktopPlatform) {
      windowManager.hide();
    }
  }

  static const _iosPreviewKey = 'ios_preview_notice_v1';

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ThemeController.instance,
      builder: (context, _) {
        final controller = ThemeController.instance;
        return MaterialApp(
          title: 'GradeMonitor',
          debugShowCheckedModeBanner: false,
          navigatorKey: navigatorKey,
          theme: AppTheme.lightThemeFor(controller.preset),
          darkTheme: AppTheme.darkThemeFor(controller.preset),
          themeMode: controller.mode,
          themeAnimationDuration: const Duration(milliseconds: 280),
          themeAnimationCurve: Curves.easeInOutCubic,
          home: AnimatedBuilder(
            animation: Listenable.merge([
              UpdateService.disabled,
              UpdateService.releaseNotice,
            ]),
            builder: (context, child) {
              final notice = UpdateService.releaseNotice.value;
              if (UpdateService.disabled.value) {
                return DisabledScreen(
                  notice: notice?.kind == NoticeKind.killSwitch ? notice : null,
                );
              }
              if (notice != null && notice.kind == NoticeKind.developerNotice) {
                return DeveloperNoticeScreen(notice: notice);
              }
              if (Platform.isIOS && !UiPrefsService.readBoolPref(_iosPreviewKey)) {
                return IosPreviewNotice(
                  onAcknowledged: () {
                    unawaited(UiPrefsService.writeBoolPref(_iosPreviewKey, true));
                    setState(() {});
                  },
                );
              }
              final compact = isCompactLayout(context);
              final topInset = MediaQuery.paddingOf(context).top;
              final toastTop = Platform.isWindows
                  ? kWindowControlsReservedHeight + 12
                  : compact
                  ? topInset + 12
                  : 30.0;
              return Stack(
                children: [
                  const ExamFailureToastListener(child: AppNavigation()),
                  Positioned(
                    top: toastTop,
                    left: compact ? 16 : null,
                    right: compact ? 16 : 26,
                    child: const BroadcastToast(),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
