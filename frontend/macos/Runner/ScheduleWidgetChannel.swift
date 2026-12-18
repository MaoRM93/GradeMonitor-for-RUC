import Cocoa
import FlutterMacOS
import UserNotifications
import WidgetKit

@objc public final class ScheduleWidgetChannel: NSObject {
  public static let channelName = "com.grademonitor.app/schedule_widget"
  private static let appGroupId = "group.com.grademonitor.app"
  private static let snapshotFileName = "widget_snapshot.json"
  private static let scheduleNotificationPrefix = "sched_"
  private static let maxPendingScheduleReminders = 48

  private static var channel: FlutterMethodChannel?
  private static var pendingDeepLink: String?

  public static func register(messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: channelName, binaryMessenger: messenger)
    channel = ch
    ch.setMethodCallHandler { call, result in
      // Local builds omit the extension and its shared App Group.
      if call.method == "updateWidgetSnapshot" || call.method == "clearWidgetSnapshot" {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              Bundle(url: plugins.appendingPathComponent("GradeMonitorWidget.appex")) != nil else {
          result(nil)
          return
        }
      }
      switch call.method {
      case "updateWidgetSnapshot":
        handleUpdateWidgetSnapshot(arguments: call.arguments, result: result)
      case "clearWidgetSnapshot":
        handleClearWidgetSnapshot(result: result)
      case "scheduleNativeReminders":
        handleScheduleNativeReminders(arguments: call.arguments, result: result)
      case "cancelAllScheduleReminders":
        handleCancelAllScheduleReminders(result: result)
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
      pendingDeepLink = urlString
      channel?.invokeMethod("onDeepLink", arguments: urlString)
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

  // MARK: - Snapshot Storage

  private static func appGroupContainerURL() -> URL {
    if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId) {
      return url
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Group Containers")
      .appendingPathComponent(appGroupId)
  }

  private static func snapshotFileURL() -> URL {
    return appGroupContainerURL().appendingPathComponent(snapshotFileName)
  }

  private static func reloadWidgetTimelines() {
    if #available(macOS 11.0, *) {
      WidgetCenter.shared.reloadAllTimelines()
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
    let nearest = specs
      .sorted { $0.triggerDate < $1.triggerDate }
      .prefix(maxPendingScheduleReminders)

    let center = UNUserNotificationCenter.current()
    removePendingScheduleNotifications(center: center) {
      let calendar = Calendar.current
      let group = DispatchGroup()
      var scheduledCount = 0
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
            scheduledCount += 1
            lock.unlock()
          }
          group.leave()
        }
      }

      group.notify(queue: .main) {
        result(scheduledCount)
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
      }
      completion()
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
