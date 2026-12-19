import Cocoa
import FlutterMacOS
import UserNotifications
import WidgetKit

@objc public final class ScheduleWidgetChannel: NSObject {
  public static let channelName = "com.grademonitor.app/schedule_widget"
  private static let appGroupId = "group.com.grademonitor.app"
  private static let snapshotFileName = "widget_snapshot.json"
  private static let scheduleNotificationPrefix = "sched_"
  /// 认证提醒（校园账号需要重新登录）的通知标识前缀。
  public static let authNotificationPrefix = "auth_"
  private static let authReauthRoute = "reauth"
  private static let authReauthKind = "auth_reauth"
  /// 认证提醒深链，仅用于通知 Dart 弹出重新登录引导，不会自动提交登录请求。
  public static let authReauthDeepLinkURL = "grademonitor://auth?route=reauth"
  private static let maxPendingScheduleReminders = 48

  private static var channel: FlutterMethodChannel?
  /// 冷启动时暂存的深链：日程深链为 String，认证深链为 Map。
  private static var pendingDeepLink: Any?
  /// 未授权原因只记录一次，避免每次调度都刷日志。
  private static var hasLoggedNotificationAuthDenied = false

  public static func register(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel = ch
    ch.setMethodCallHandler { call, result in
      // Older bundles may lack the extension.
      if call.method == "updateWidgetSnapshot" || call.method == "clearWidgetSnapshot" {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              Bundle(url: plugins.appendingPathComponent("GradeMonitorWidget.appex")) != nil else {
          result(nil)
          return
        }
      }
      switch call.method {
      case "reloadScheduleWidget":
      reloadWidgetTimelines()
      result(true)
    case "updateWidgetSnapshot":
        handleUpdateWidgetSnapshot(arguments: call.arguments, result: result)
      case "clearWidgetSnapshot":
        handleClearWidgetSnapshot(result: result)
      case "scheduleNativeReminders":
        handleScheduleNativeReminders(arguments: call.arguments, result: result)
      case "cancelAllScheduleReminders":
        handleCancelAllScheduleReminders(result: result)
      case "showSystemNotification":
        handleShowSystemNotification(arguments: call.arguments, result: result)
      case "cancelAuthNotifications":
        handleCancelAuthNotifications(result: result)
      case "getInitialDeepLink":
        let initial = pendingDeepLink
        pendingDeepLink = nil
        result(initial)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  public static func handleDeepLink(_ urlString: String) {
    DispatchQueue.main.async {
      guard let components = URLComponents(string: urlString) else { return }
      var payload = ["route": "schedule"]
      for item in components.queryItems ?? [] {
        if let value = item.value { payload[item.name] = value }
      }
      pendingDeepLink = payload
      channel?.invokeMethod("onDeepLink", arguments: payload)
    }
  }

  /// 判断一条本地通知是否属于"校园账号需要重新登录"的认证提醒。
  public static func isAuthReauthNotification(
    identifier: String,
    userInfo: [AnyHashable: Any]
  ) -> Bool {
    if identifier.hasPrefix(authNotificationPrefix) {
      return true
    }
    if let kind = userInfo["kind"] as? String, kind == authReauthKind {
      return true
    }
    if let route = userInfo["route"] as? String, route == authReauthRoute {
      return true
    }
    return false
  }

  /// 把认证提醒深链送到 Dart 层（复用 onDeepLink 通道）。
  /// payload 为 Map，与 Dart 侧 ScheduleWidgetBridge 的 onDeepLink / getInitialDeepLink
  /// 处理逻辑（要求参数为 Map）保持一致。
  public static func handleAuthDeepLink() {
    let payload: [String: Any] = [
      "route": authReauthRoute,
      "kind": authReauthKind,
    ]
    NSLog("GradeMonitor: 收到认证提醒深链 \(authReauthDeepLinkURL)")
    DispatchQueue.main.async {
      pendingDeepLink = payload
      channel?.invokeMethod("onDeepLink", arguments: payload)
    }
  }

  public static func handleNotificationResponse(_ userInfo: [AnyHashable: Any]) {
    if let explicit = userInfo["deepLink"] as? String, !explicit.isEmpty {
      handleDeepLink(explicit)
      return
    }
    let route = (userInfo["route"] as? String) ?? "schedule"
    let id = (userInfo["instanceId"] as? String) ?? (userInfo["id"] as? String)
    let dateIso = (userInfo["dateIso"] as? String) ?? ""
    let teachingWeek = (userInfo["teachingWeek"] as? Int) ?? 0

    var components = URLComponents()
    components.scheme = "grademonitor"
    components.host = "schedule"
    var queryItems = [URLQueryItem(name: "route", value: route)]
    if let id = id, !id.isEmpty {
      queryItems.append(URLQueryItem(name: "id", value: id))
    }
    if !dateIso.isEmpty {
      queryItems.append(URLQueryItem(name: "dateIso", value: dateIso))
    }
    if teachingWeek > 0 {
      queryItems.append(URLQueryItem(name: "teachingWeek", value: String(teachingWeek)))
    }
    components.queryItems = queryItems
    if let urlString = components.url?.absoluteString {
      handleDeepLink(urlString)
    }
  }

  private static func appGroupContainerURL() -> URL {
    if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
      return url
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Containers/com.grademonitor.app.widget/Data/Library/Application Support/GradeMonitor")
  }

  private static func snapshotFileURL() -> URL {
    return appGroupContainerURL().appendingPathComponent(snapshotFileName)
  }

  private static func reloadWidgetTimelines() {
    if #available(macOS 11.0, *) {
      WidgetCenter.shared.reloadTimelines(ofKind: "GradeMonitorWidget")
    }
  }

  private static func handleUpdateWidgetSnapshot(arguments: Any?, result: @escaping FlutterResult) {
    let data: Data?
    if let jsonString = arguments as? String {
      data = jsonString.data(using: .utf8)
    } else if let dict = arguments as? [String: Any] {
      data = try? JSONSerialization.data(withJSONObject: dict, options: [])
    } else {
      data = nil
    }

    guard let payloadData = data else {
      result(FlutterError(code: "invalid_args", message: "Expected JSON string or map for widget snapshot", details: nil))
      return
    }

    DispatchQueue.global(qos: .userInitiated).async {
      let targetURL = snapshotFileURL()
      if targetURL.path.contains("/Library/Containers/") &&
          !FileManager.default.fileExists(atPath: targetURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path) {
        DispatchQueue.main.async {
          reloadWidgetTimelines()
          result(false)
        }
        return
      }
      let directoryURL = targetURL.deletingLastPathComponent()
      do {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: nil)
        try payloadData.write(to: targetURL, options: .atomic)
        DispatchQueue.main.async {
          reloadWidgetTimelines()
          result(true)
        }
      } catch {
        DispatchQueue.main.async {
          // The primary snapshot was already committed by Flutter.
          reloadWidgetTimelines()
          result(FlutterError(code: "io_error", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private static func handleClearWidgetSnapshot(result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let targetURL = snapshotFileURL()
      if FileManager.default.fileExists(atPath: targetURL.path) {
        try? FileManager.default.removeItem(at: targetURL)
      }
      DispatchQueue.main.async {
        reloadWidgetTimelines()
        result(true)
      }
    }
  }

  // MARK: - UNUserNotificationCenter Reminders

  private struct ReminderSpec {
    let instanceId: String
    let title: String
    let body: String
    let triggerDate: Date
    let userInfo: [String: Any]
  }

  private static func handleScheduleNativeReminders(arguments: Any?, result: @escaping FlutterResult) {
    let rawList: [[String: Any]]
    if let list = arguments as? [[String: Any]] {
      rawList = list
    } else if let map = arguments as? [String: Any],
              let list = (map["reminders"] as? [[String: Any]]) ?? (map["items"] as? [[String: Any]]) {
      rawList = list
    } else {
      result(FlutterError(code: "invalid_args", message: "Expected list or map with reminders/items", details: nil))
      return
    }

    let now = Date()
    var specs: [ReminderSpec] = []
    for item in rawList {
      guard let instanceId = (item["instanceId"] as? String) ?? (item["id"] as? String),
            !instanceId.isEmpty,
            let title = item["title"] as? String,
            !title.isEmpty else {
        continue
      }

      let rawMs = (item["scheduledAtUtcMs"] as? NSNumber)?.int64Value
        ?? (item["triggerUtcMs"] as? NSNumber)?.int64Value
        ?? (item["fireAtUtcMs"] as? NSNumber)?.int64Value
        ?? (item["notifyAtUtcMs"] as? NSNumber)?.int64Value
        ?? (item["triggerAtUtcMs"] as? NSNumber)?.int64Value
        ?? (item["startUtcMs"] as? NSNumber)?.int64Value
      guard let utcMs = rawMs else { continue }

      let triggerDate = Date(timeIntervalSince1970: Double(utcMs) / 1000.0)
      guard triggerDate > now else { continue }

      let body = buildNotificationBody(from: item)
      var userInfo: [String: Any] = [
        "instanceId": instanceId,
        "route": (item["route"] as? String) ?? "schedule",
      ]
      if let dateIso = item["dateIso"] as? String {
        userInfo["dateIso"] = dateIso
      }
      if let week = (item["teachingWeek"] as? NSNumber)?.intValue {
        userInfo["teachingWeek"] = week
      }
      if let deepLink = item["deepLink"] as? String {
        userInfo["deepLink"] = deepLink
      }

      specs.append(
        ReminderSpec(
          instanceId: instanceId,
          title: title,
          body: body,
          triggerDate: triggerDate,
          userInfo: userInfo
        )
      )
    }

    // Rolling window: keep the nearest 48 reminders to stay well under macOS 64-notification limit.
    let nearest = Array(
      specs
        .sorted { $0.triggerDate < $1.triggerDate }
        .prefix(maxPendingScheduleReminders)
    )

    let center = UNUserNotificationCenter.current()
    // 先确认授权：未授权时 center.add 会静默失败，导致提醒彻底丢失。
    ensureNotificationAuthorization(center: center) { authorized in
      guard authorized else {
        NSLog("GradeMonitor: 通知未授权，跳过 \(nearest.count) 条日程提醒调度")
        DispatchQueue.main.async {
          result(0)
        }
        return
      }
      scheduleReminders(nearest, center: center, result: result)
    }
  }

  private static func scheduleReminders(
    _ nearest: [ReminderSpec],
    center: UNUserNotificationCenter,
    result: @escaping FlutterResult
  ) {
    removePendingScheduleNotifications(center: center) {
      let calendar = Calendar.current
      let group = DispatchGroup()
      var scheduledIDs: [String] = []
      let lock = NSLock()

      for spec in nearest {
        let content = UNMutableNotificationContent()
        content.title = spec.title
        if !spec.body.isEmpty {
          content.body = spec.body
        }
        content.sound = .default
        content.userInfo = spec.userInfo

        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: spec.triggerDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let identifier = "\(scheduleNotificationPrefix)\(spec.instanceId)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

        group.enter()
        center.add(request) { error in
          if error == nil {
            lock.lock()
            scheduledIDs.append(spec.instanceId)
            lock.unlock()
          }
          group.leave()
        }
      }

      group.notify(queue: .main) {
        result(scheduledIDs)
      }
    }
  }

  private static func handleCancelAllScheduleReminders(result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    removePendingScheduleNotifications(center: center) {
      DispatchQueue.main.async {
        result(true)
      }
    }
  }

  private static func removePendingScheduleNotifications(
    center: UNUserNotificationCenter,
    completion: @escaping () -> Void
  ) {
    center.getPendingNotificationRequests { requests in
      let idsToRemove = requests
        .map(\.identifier)
        .filter { $0.hasPrefix(scheduleNotificationPrefix) }
      if !idsToRemove.isEmpty {
        center.removePendingNotificationRequests(withIdentifiers: idsToRemove)
        // 已投递但用户尚未点击的旧提醒同样移除，避免重新调度后出现重复卡片。
        center.removeDeliveredNotifications(withIdentifiers: idsToRemove)
      }
      completion()
    }
  }

  /// 查询通知授权状态；未决定时静默请求一次，供调度/投递前判断。
  private static func ensureNotificationAuthorization(
    center: UNUserNotificationCenter,
    completion: @escaping (Bool) -> Void
  ) {
    center.getNotificationSettings { settings in
      switch settings.authorizationStatus {
      case .authorized, .provisional:
        completion(true)
      case .notDetermined:
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
          if let error = error {
            NSLog("GradeMonitor: 通知授权请求失败: \(error.localizedDescription)")
          }
          if !granted && !hasLoggedNotificationAuthDenied {
            hasLoggedNotificationAuthDenied = true
            NSLog("GradeMonitor: 用户未授予通知权限，认证提醒与日程提醒将无法投递")
          }
          completion(granted)
        }
      case .denied:
        if !hasLoggedNotificationAuthDenied {
          hasLoggedNotificationAuthDenied = true
          NSLog("GradeMonitor: 通知权限被拒绝，请在系统设置中重新开启")
        }
        completion(false)
      @unknown default:
        completion(false)
      }
    }
  }

  private static func handleShowSystemNotification(
    arguments: Any?,
    result: @escaping FlutterResult
  ) {
    let args = arguments as? [String: Any] ?? [:]
    let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let body = (args["body"] as? String) ?? ""
    let payload = (args["payload"] as? String) ?? ""
    let rawId = (args["id"] as? String) ?? ""
    let kind = (args["kind"] as? String) ?? ""
    let isAuth = kind == authReauthKind

    guard !title.isEmpty || !body.isEmpty else {
      result(FlutterError(code: "invalid_args", message: "title 与 body 不能同时为空", details: nil))
      return
    }

    let center = UNUserNotificationCenter.current()
    ensureNotificationAuthorization(center: center) { authorized in
      guard authorized else {
        NSLog("GradeMonitor: 通知未授权，跳过系统通知投递")
        DispatchQueue.main.async {
          result(false)
        }
        return
      }

      let content = UNMutableNotificationContent()
      content.title = title
      if !body.isEmpty {
        content.body = body
      }
      content.sound = .default
      if isAuth {
        // 认证提醒：带上 route/kind/deepLink，点击后由 AppDelegate 交给 handleAuthDeepLink()。
        var info: [String: Any] = [
          "kind": authReauthKind,
          "route": authReauthRoute,
          "deepLink": authReauthDeepLinkURL,
        ]
        if !payload.isEmpty {
          info["payload"] = payload
        }
        content.userInfo = info
      } else {
        var info: [String: Any] = ["kind": kind.isEmpty ? "system" : kind]
        if !payload.isEmpty {
          info["payload"] = payload
        }
        content.userInfo = info
      }

      let baseId = rawId.isEmpty ? UUID().uuidString : rawId
      let prefix = isAuth ? authNotificationPrefix : "sys_"
      let identifier = "\(prefix)\(baseId)"
      // trigger 为 nil 表示立即投递。
      let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
      center.add(request) { error in
        if let error = error {
          NSLog("GradeMonitor: 系统通知投递失败: \(error.localizedDescription)")
        }
        DispatchQueue.main.async {
          result(error == nil)
        }
      }
    }
  }

  private static func handleCancelAuthNotifications(result: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    center.getPendingNotificationRequests { requests in
      let pendingIds = requests
        .map(\.identifier)
        .filter { $0.hasPrefix(authNotificationPrefix) }
      if !pendingIds.isEmpty {
        center.removePendingNotificationRequests(withIdentifiers: pendingIds)
      }
      center.getDeliveredNotifications { delivered in
        let deliveredIds = delivered
          .map(\.request.identifier)
          .filter { $0.hasPrefix(authNotificationPrefix) }
        if !deliveredIds.isEmpty {
          center.removeDeliveredNotifications(withIdentifiers: deliveredIds)
        }
        DispatchQueue.main.async {
          result(true)
        }
      }
    }
  }

  private static func buildNotificationBody(from item: [String: Any]) -> String {
    if let explicitBody = item["body"] as? String, !explicitBody.isEmpty {
      return explicitBody
    }
    var parts: [String] = []
    if let startText = item["startTimeText"] as? String, !startText.isEmpty {
      parts.append(startText)
    }
    if let location = item["location"] as? String, !location.isEmpty {
      parts.append(location)
    }
    if let teacher = item["teacher"] as? String, !teacher.isEmpty {
      parts.append(teacher)
    }
    return parts.joined(separator: " · ")
  }
}
