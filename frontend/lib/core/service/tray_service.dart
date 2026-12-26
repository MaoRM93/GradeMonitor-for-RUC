import 'dart:async';
import 'dart:io';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import '../logger/app_logger.dart';
import '../../backend/service/schedule/schedule_coordinator.dart';
import '../../backend/service/schedule/schedule_widget_bridge.dart';
import '../../backend/storage/settings_storage.dart';
import 'backend_service.dart';
import 'platform_info.dart';

/// 系统托盘（菜单栏图标）服务
///
/// 提供托盘初始化、销毁、事件处理，供 main.dart 和设置页共用。
class TrayService {
  static final TrayService _instance = TrayService._();
  factory TrayService() => _instance;
  TrayService._();

  final _log = AppLogger('tray_svc');
  bool _initialized = false;

  /// 初始化系统托盘
  Future<void> init() async {
    if (!isDesktopPlatform) return;
    if (_initialized) return;
    _initialized = true;

    try {
      // setIcon 内部会自动拼接 <exeDir>/data/flutter_assets/ 前缀，
      // 因此必须传相对 assets 的路径，不能传绝对路径（否则托盘图标失效、
      // 右键菜单也不可用）。Windows 托盘对 PNG 支持不稳，优先用 ICO。
      final String iconPath = Platform.isWindows
          ? 'assets/app_icon.ico'
          : 'assets/tray_icon.png';

      // macOS：黑白剪影 + isTemplate 模板图，随系统深浅色自动黑/白切换
      // （与微信托盘一致）；Windows 保持彩色 ICO。
      await trayManager.setIcon(iconPath, isTemplate: Platform.isMacOS);
      await trayManager.setToolTip('GradeMonitor');

      final menu = Menu(
        items: [
          MenuItem(key: 'show', label: '开启主界面'),
          MenuItem.separator(),
          if (Platform.isWindows) ...[
            MenuItem(key: 'quit_close_widget', label: '退出并关闭小组件'),
            MenuItem(key: 'quit_keep_widget', label: '退出但保留小组件'),
            MenuItem(key: 'close_widget_keep_app', label: '退出小组件不退出程序'),
            MenuItem(key: 'close_widget_never_show', label: '关闭小组件且不再展示'),
          ] else
            MenuItem(key: 'quit', label: '退出程序'),
        ],
      );
      await trayManager.setContextMenu(menu);

      trayManager.addListener(_TrayHandler(_log));
      _log.info('系统托盘已初始化（图标 + 右键菜单）');
    } catch (e) {
      _initialized = false;
      _log.warning('系统托盘初始化失败: $e');
    }
  }

  /// 销毁系统托盘
  Future<void> destroy() async {
    if (!isDesktopPlatform) return;
    if (!_initialized) return;
    try {
      await trayManager.destroy();
    } catch (_) {}
    _initialized = false;
    _log.info('系统托盘已销毁');
  }

  bool get initialized => _initialized;
}

class _TrayHandler implements TrayListener {
  final AppLogger _log;
  _TrayHandler(this._log);

  @override
  void onTrayIconMouseDown() {
    // 左键也弹菜单：用户只需要右键菜单，不需要左键直接显示主界面
    trayManager.popUpContextMenu();
    _log.info('托盘图标左键点击 -> 弹出菜单');
  }

  @override
  void onTrayIconMouseUp() {}

  @override
  void onTrayIconRightMouseDown() {
    // Windows 原生端右键抬起只回调本方法，需手动调用 popUpContextMenu 弹出菜单
    trayManager.popUpContextMenu();
    _log.info('托盘图标右键点击 -> 弹出菜单');
  }

  @override
  void onTrayIconRightMouseUp() {}

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    unawaited(_handleMenuItem(menuItem));
  }

  Future<void> _handleMenuItem(MenuItem menuItem) async {
    if (menuItem.key == 'show') {
      await windowManager.show();
      await windowManager.focus();
      _log.info('托盘菜单: 显示主窗口');
      return;
    }
    if (menuItem.key == 'quit') {
      _log.info('退出程序');
      await _exitApp();
      return;
    }
    if (menuItem.key == 'quit_close_widget') {
      _log.info('托盘菜单: 退出并关闭小组件');
      SettingsStorage.updateSettings({'desktop_widget_enabled': false});
      await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(false);
      await _exitApp();
      return;
    }
    if (menuItem.key == 'quit_keep_widget') {
      _log.info('托盘菜单: 退出但保留小组件');
      SettingsStorage.updateSettings({'desktop_widget_enabled': true});
      try {
        await ScheduleCoordinator.instance.syncSnapshotOnly();
      } catch (_) {}
      final ok = await ScheduleWidgetBridge.instance.detachWidgetToStandalone();
      if (!ok) {
        _log.warning('移交小组件到独立宿主失败，仍继续退出程序');
      }
      await _exitApp();
      return;
    }
    if (menuItem.key == 'close_widget_keep_app') {
      _log.info('托盘菜单: 退出小组件不退出程序');
      await ScheduleWidgetBridge.instance.hideDesktopWidget();
      return;
    }
    if (menuItem.key == 'close_widget_never_show') {
      _log.info('托盘菜单: 关闭小组件且不再展示');
      SettingsStorage.updateSettings({'desktop_widget_enabled': false});
      await ScheduleWidgetBridge.instance.setDesktopWidgetEnabled(false);
      return;
    }
  }

  Future<void> _exitApp() async {
    BackendService().stop();
    await trayManager.destroy();
    exit(0);
  }
}
