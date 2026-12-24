import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  private var flutterHasRenderedFirstFrame = false
  private var startupAttentionRequest: Int?
  private var launchedSilently = false

  override func applicationDidFinishLaunching(_ notification: Notification) {
    launchedSilently = Self.detectLaunchedAsHiddenLoginItem()
    configureLaunchChannel()
    if !launchedSilently {
      requestStartupAttention()
    }
    // FlutterViewController 在 viewWillAppear 启动引擎。先挂载透明窗口，
    // 让引擎开始绘制，等 Dart 确认首帧后再恢复可见性或保持静默隐藏。
    mainFlutterWindow?.alphaValue = 0
    if launchedSilently {
      mainFlutterWindow?.orderBack(nil)
    } else {
      mainFlutterWindow?.orderFront(nil)
    }

    // 请求 macOS 通知权限（仅一次，用户拒绝也不影响 App 运行）
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
      if let error = error {
        NSLog("GradeMonitor: 通知权限请求失败: \(error.localizedDescription)")
      } else if granted {
        NSLog("GradeMonitor: 通知权限已授予")
      } else {
        NSLog("GradeMonitor: 用户拒绝了通知权限")
      }
    }
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      if flutterHasRenderedFirstFrame, let window = mainFlutterWindow {
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
      } else {
        // Flutter 首帧完成前保持窗口隐藏，避免显示未绘制的黑色内容区。
        requestStartupAttention()
      }
    }
    return flutterHasRenderedFirstFrame
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    guard let url = urls.first(where: { $0.scheme?.lowercased() == "grademonitor" }) else {
      return
    }
    if url.host?.lowercased() == "auth" {
      // 认证提醒深链：只把 route=reauth 交给 Dart 层引导重新登录。
      ScheduleWidgetChannel.handleAuthDeepLink()
    } else {
      ScheduleWidgetChannel.handleDeepLink(url.absoluteString)
    }
    bringMainWindowToFront()
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // 日程提醒与认证提醒（identifier 前缀 "auth_"）在前台都展示 banner + 声音，
    // 这里不区分通知类型，统一返回 [.banner, .sound] 即可。
    if #available(macOS 11.0, *) {
      completionHandler([.banner, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let request = response.notification.request
    let userInfo = request.content.userInfo
    if ScheduleWidgetChannel.isAuthReauthNotification(identifier: request.identifier, userInfo: userInfo) {
      // 校园账号需要重新登录：只把 grademonitor://auth?route=reauth 对应的深链
      // 送到 Dart 层并前置主窗口，绝不自动提交任何登录请求。
      ScheduleWidgetChannel.handleAuthDeepLink()
      bringMainWindowToFront()
    } else if request.identifier.hasPrefix("sched_") || userInfo["deepLink"] != nil || userInfo["route"] != nil {
      ScheduleWidgetChannel.handleNotificationResponse(userInfo)
      bringMainWindowToFront()
    }
    completionHandler()
  }

  private func bringMainWindowToFront() {
    DispatchQueue.main.async { [weak self] in
      if let window = self?.mainFlutterWindow {
        if window.isMiniaturized {
          window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
      }
      NSApplication.shared.activate(ignoringOtherApps: true)
    }
  }

  private func configureLaunchChannel() {
    guard let controller = mainFlutterWindow?.contentViewController as? FlutterViewController else {
      return
    }

    let channel = FlutterMethodChannel(
      name: "com.grademonitor.app/launch",
      binaryMessenger: controller.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "shouldStartHidden":
        result(self?.launchedSilently ?? false)
      case "firstFrameRendered":
        let args = call.arguments as? [String: Any]
        let silent = (args?["silent"] as? Bool) ?? false
        self?.flutterHasRenderedFirstFrame = true
        self?.finishStartupAttention()
        if silent {
          self?.mainFlutterWindow?.orderOut(nil)
          self?.mainFlutterWindow?.alphaValue = 1
        } else {
          self?.mainFlutterWindow?.alphaValue = 1
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func detectLaunchedAsHiddenLoginItem() -> Bool {
    if NSApplication.shared.isHidden {
      return true
    }
    if let event = NSAppleEventManager.shared().currentAppleEvent,
       event.eventID == kAEOpenApplication,
       let propData = event.paramDescriptor(forKeyword: keyAEPropData) {
      return propData.enumCodeValue == keyAELaunchedAsLogInItem
    }
    return false
  }

  private func requestStartupAttention() {
    NSApplication.shared.dockTile.badgeLabel = "…"
    if !NSApplication.shared.isActive, startupAttentionRequest == nil {
      startupAttentionRequest = NSApplication.shared.requestUserAttention(.informationalRequest)
    }
  }

  private func finishStartupAttention() {
    NSApplication.shared.dockTile.badgeLabel = nil
    if let request = startupAttentionRequest {
      NSApplication.shared.cancelUserAttentionRequest(request)
      startupAttentionRequest = nil
    }
  }
}
