import Foundation
import SwiftUI

enum ScheduleConstants {
  static let appGroupId = "group.com.grademonitor.app"
  static let snapshotFileName = "widget_snapshot.json"
  static let paginationOffsetKey = "widget_pagination_offset"
  static let paginationFirstIdKey = "widget_pagination_first_id"
}

struct WidgetScheduleItem: Codable, Identifiable, Equatable {
  let instanceId: String
  let route: String
  let title: String
  let location: String
  let teacher: String
  let dateIso: String
  let startTimeText: String
  let endTimeText: String
  let startUtcMs: Int64
  let endUtcMs: Int64
  let isAllDay: Bool
  let teachingWeek: Int

  var id: String { instanceId }

  enum CodingKeys: String, CodingKey {
    case instanceId
    case id
    case route
    case title
    case location
    case teacher
    case dateIso
    case startTimeText
    case endTimeText
    case startUtcMs
    case endUtcMs
    case isAllDay
    case teachingWeek
  }

  init(
    instanceId: String,
    route: String = "schedule",
    title: String,
    location: String = "",
    teacher: String = "",
    dateIso: String,
    startTimeText: String,
    endTimeText: String,
    startUtcMs: Int64,
    endUtcMs: Int64,
    isAllDay: Bool = false,
    teachingWeek: Int = 0
  ) {
    self.instanceId = instanceId
    self.route = route
    self.title = title
    self.location = location
    self.teacher = teacher
    self.dateIso = dateIso
    self.startTimeText = startTimeText
    self.endTimeText = endTimeText
    self.startUtcMs = startUtcMs
    self.endUtcMs = endUtcMs
    self.isAllDay = isAllDay
    self.teachingWeek = teachingWeek
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let rawInstanceId = try container.decodeIfPresent(String.self, forKey: .instanceId)
    let rawId = try container.decodeIfPresent(String.self, forKey: .id)
    self.instanceId = rawInstanceId ?? rawId ?? UUID().uuidString
    self.route = try container.decodeIfPresent(String.self, forKey: .route) ?? "schedule"
    self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
    self.location = try container.decodeIfPresent(String.self, forKey: .location) ?? ""
    self.teacher = try container.decodeIfPresent(String.self, forKey: .teacher) ?? ""
    self.dateIso = try container.decodeIfPresent(String.self, forKey: .dateIso) ?? ""
    self.startTimeText = try container.decodeIfPresent(String.self, forKey: .startTimeText) ?? ""
    self.endTimeText = try container.decodeIfPresent(String.self, forKey: .endTimeText) ?? ""
    self.startUtcMs = try container.decodeIfPresent(Int64.self, forKey: .startUtcMs) ?? 0
    self.endUtcMs = try container.decodeIfPresent(Int64.self, forKey: .endUtcMs) ?? 0
    self.isAllDay = try container.decodeIfPresent(Bool.self, forKey: .isAllDay) ?? false
    self.teachingWeek = try container.decodeIfPresent(Int.self, forKey: .teachingWeek) ?? 0
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(instanceId, forKey: .instanceId)
    try container.encode(route, forKey: .route)
    try container.encode(title, forKey: .title)
    try container.encode(location, forKey: .location)
    try container.encode(teacher, forKey: .teacher)
    try container.encode(dateIso, forKey: .dateIso)
    try container.encode(startTimeText, forKey: .startTimeText)
    try container.encode(endTimeText, forKey: .endTimeText)
    try container.encode(startUtcMs, forKey: .startUtcMs)
    try container.encode(endUtcMs, forKey: .endUtcMs)
    try container.encode(isAllDay, forKey: .isAllDay)
    try container.encode(teachingWeek, forKey: .teachingWeek)
  }

  var subtitleText: String {
    let loc = location.trimmingCharacters(in: .whitespacesAndNewlines)
    let tch = teacher.trimmingCharacters(in: .whitespacesAndNewlines)
    if !loc.isEmpty && !tch.isEmpty {
      return "\(loc)  \(tch)"
    }
    return !loc.isEmpty ? loc : tch
  }

  var deepLinkURL: URL {
    ScheduleSnapshotLoader.buildDeepLink(
      route: route,
      id: instanceId,
      dateIso: dateIso,
      teachingWeek: teachingWeek
    )
  }
}

struct WidgetSnapshot: Decodable {
  let state: String?
  let isLoggedIn: Bool?
  let hasSynced: Bool?
  let needsResync: Bool?
  let emptyMessage: String?
  let primaryColorHex: String?
  let themeColorHex: String?
  let items: [WidgetScheduleItem]

  enum CodingKeys: String, CodingKey {
    case state
    case status
    case isLoggedIn
    case hasSynced
    case needsResync
    case emptyMessage
    case primaryColorHex
    case themeColorHex
    case items
    case events
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.state = try container.decodeIfPresent(String.self, forKey: .state)
      ?? container.decodeIfPresent(String.self, forKey: .status)
    self.isLoggedIn = try container.decodeIfPresent(Bool.self, forKey: .isLoggedIn)
    self.hasSynced = try container.decodeIfPresent(Bool.self, forKey: .hasSynced)
    self.needsResync = try container.decodeIfPresent(Bool.self, forKey: .needsResync)
    self.emptyMessage = try container.decodeIfPresent(String.self, forKey: .emptyMessage)
    self.primaryColorHex = try container.decodeIfPresent(String.self, forKey: .primaryColorHex)
    self.themeColorHex = try container.decodeIfPresent(String.self, forKey: .themeColorHex)
    let decodedItems = try container.decodeIfPresent([WidgetScheduleItem].self, forKey: .items)
    let decodedEvents = try container.decodeIfPresent([WidgetScheduleItem].self, forKey: .events)
    self.items = decodedItems ?? decodedEvents ?? []
  }
}

struct ResolvedScheduleViewModel {
  let dateAndWeekText: String
  let weekdayText: String
  let items: [WidgetScheduleItem]
  let emptyStateMessage: String?
  let primaryColor: Color
  let defaultDeepLink: URL
}

enum ScheduleSnapshotLoader {
  static func loadSnapshot() -> WidgetSnapshot? {
    for url in candidateSnapshotURLs() {
      guard FileManager.default.isReadableFile(atPath: url.path),
            let data = try? Data(contentsOf: url),
            !data.isEmpty,
            let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else {
        continue
      }
      return snapshot
    }
    return nil
  }

  static func candidateSnapshotURLs() -> [URL] {
    var urls: [URL] = []
    // Local builds have read-only access to this one file outside the sandbox.
    if let directory = getpwuid(getuid())?.pointee.pw_dir {
      let primary = URL(fileURLWithPath: String(cString: directory))
        .appendingPathComponent("Library/Application Support/GradeMonitor")
        .appendingPathComponent(ScheduleConstants.snapshotFileName)
      if FileManager.default.isReadableFile(atPath: primary.path) { return [primary] }
    }
    if let groupURL = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: ScheduleConstants.appGroupId
    ) {
      urls.append(groupURL.appendingPathComponent(ScheduleConstants.snapshotFileName))
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    urls.append(
      home.appendingPathComponent("Library/Group Containers")
        .appendingPathComponent(ScheduleConstants.appGroupId)
        .appendingPathComponent(ScheduleConstants.snapshotFileName)
    )
    urls.append(
      home.appendingPathComponent("Library/Application Support/GradeMonitor")
        .appendingPathComponent(ScheduleConstants.snapshotFileName)
    )
    return urls
  }

  static func resolve(snapshot: WidgetSnapshot?, at date: Date) -> ResolvedScheduleViewModel {
    let primaryColor = resolvePrimaryColor(from: snapshot)

    guard let snapshot = snapshot else {
      let header = formatHeader(date: date, teachingWeek: 0)
      return ResolvedScheduleViewModel(
        dateAndWeekText: header.dateAndWeek,
        weekdayText: header.weekday,
        items: [],
        emptyStateMessage: "点击同步课表",
        primaryColor: primaryColor,
        defaultDeepLink: buildDeepLink(route: "schedule", id: nil, dateIso: isoDateString(from: date), teachingWeek: 0)
      )
    }

    if let explicitEmpty = resolveEmptyState(snapshot: snapshot) {
      let header = formatHeader(date: date, teachingWeek: 0)
      let route = explicitEmpty == "点击登录" ? "login" : "schedule"
      return ResolvedScheduleViewModel(
        dateAndWeekText: header.dateAndWeek,
        weekdayText: header.weekday,
        items: [],
        emptyStateMessage: explicitEmpty,
        primaryColor: primaryColor,
        defaultDeepLink: buildDeepLink(route: route, id: nil, dateIso: isoDateString(from: date), teachingWeek: 0)
      )
    }

    let nowUtcMs = Int64(date.timeIntervalSince1970 * 1000)
    let upcoming = snapshot.items
      .filter { $0.endUtcMs > nowUtcMs }
      .sorted { lhs, rhs in
        if lhs.startUtcMs != rhs.startUtcMs { return lhs.startUtcMs < rhs.startUtcMs }
        if lhs.endUtcMs != rhs.endUtcMs { return lhs.endUtcMs < rhs.endUtcMs }
        return lhs.instanceId < rhs.instanceId
      }

    guard let first = upcoming.first else {
      let header = formatHeader(date: date, teachingWeek: 0)
      return ResolvedScheduleViewModel(
        dateAndWeekText: header.dateAndWeek,
        weekdayText: header.weekday,
        items: [],
        emptyStateMessage: "暂无后续日程",
        primaryColor: primaryColor,
        defaultDeepLink: buildDeepLink(route: "schedule", id: nil, dateIso: isoDateString(from: date), teachingWeek: 0)
      )
    }

    let targetDateIso = first.dateIso
    let dayItems = upcoming.filter { $0.dateIso == targetDateIso }
    let header = formatHeader(dateIso: targetDateIso, fallbackDate: date, teachingWeek: first.teachingWeek)

    return ResolvedScheduleViewModel(
      dateAndWeekText: header.dateAndWeek,
      weekdayText: header.weekday,
      items: dayItems,
      emptyStateMessage: nil,
      primaryColor: primaryColor,
      defaultDeepLink: buildDeepLink(
        route: first.route,
        id: nil,
        dateIso: targetDateIso,
        teachingWeek: first.teachingWeek
      )
    )
  }

  static func timelineTransitionDates(snapshot: WidgetSnapshot?, from now: Date) -> [Date] {
    var dates: [Date] = [now]
    let nowUtcMs = Int64(now.timeIntervalSince1970 * 1000)
    let calendar = Calendar(identifier: .gregorian)

    if let items = snapshot?.items {
      let futureEnds = items
        .filter { $0.endUtcMs > nowUtcMs }
        .map { Date(timeIntervalSince1970: Double($0.endUtcMs) / 1000.0 + 0.25) }
      dates.append(contentsOf: futureEnds)

      // Add local midnight boundaries for upcoming days that have items.
      let uniqueDateIsos = Set(items.filter { $0.endUtcMs > nowUtcMs }.map { $0.dateIso })
      for iso in uniqueDateIsos {
        if let dayStart = parseIsoDate(iso), dayStart > now {
          dates.append(dayStart)
        }
      }
    }

    if let nextMidnight = calendar.nextDate(
      after: now,
      matching: DateComponents(hour: 0, minute: 0, second: 0),
      matchingPolicy: .nextTime
    ) {
      dates.append(nextMidnight)
    }

    // Sort and deduplicate exact timestamps, capped at 48 entries.
    let sorted = dates.sorted()
    var result: [Date] = []
    for candidate in sorted {
      if let last = result.last, candidate == last {
        continue
      }
      result.append(candidate)
      if result.count >= 48 {
        break
      }
    }
    return result
  }

  private static func resolveEmptyState(snapshot: WidgetSnapshot) -> String? {
    if snapshot.isLoggedIn == false {
      return "点击登录"
    }
    if snapshot.needsResync == true {
      return "点击重新同步"
    }
    if snapshot.hasSynced == false {
      return "点击同步课表"
    }
    if let state = snapshot.state?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      switch state {
      case "logged_out", "not_logged_in", "unauthenticated", "login_required":
        return "点击登录"
      case "not_synced", "needs_sync", "uninitialized", "unsynced":
        return "点击同步课表"
      case "needs_resync", "resync", "resync_required", "error", "expired":
        return "点击重新同步"
      case "no_upcoming", "empty":
        if snapshot.items.isEmpty {
          return snapshot.emptyMessage?.isEmpty == false ? snapshot.emptyMessage : "暂无后续日程"
        }
      default:
        break
      }
    }
    return nil
  }

  static func formatHeader(dateIso: String, fallbackDate: Date, teachingWeek: Int) -> (dateAndWeek: String, weekday: String) {
    let date = parseIsoDate(dateIso) ?? fallbackDate
    return formatHeader(date: date, teachingWeek: teachingWeek)
  }

  static func formatHeader(date: Date, teachingWeek: Int) -> (dateAndWeek: String, weekday: String) {
    let calendar = Calendar(identifier: .gregorian)
    let comps = calendar.dateComponents([.month, .day, .weekday], from: date)
    let month = comps.month ?? 1
    let day = comps.day ?? 1
    let weekdayIndex = comps.weekday ?? 1
    let weekdayText = chineseWeekday(for: weekdayIndex)
    if (17...18).contains(teachingWeek) {
      return ("\(month)月\(day)日  K\(teachingWeek - 16)", weekdayText)
    }
    if teachingWeek > 0 {
      return ("\(month)月\(day)日  第\(teachingWeek)周", weekdayText)
    } else {
      return ("\(month)月\(day)日", weekdayText)
    }
  }

  private static func chineseWeekday(for calendarWeekday: Int) -> String {
    switch calendarWeekday {
    case 1: return "星期日"
    case 2: return "星期一"
    case 3: return "星期二"
    case 4: return "星期三"
    case 5: return "星期四"
    case 6: return "星期五"
    case 7: return "星期六"
    default: return "星期一"
    }
  }

  private static func parseIsoDate(_ iso: String) -> Date? {
    let parts = iso.split(separator: "-")
    guard parts.count == 3,
          let year = Int(parts[0]),
          let month = Int(parts[1]),
          let day = Int(parts[2]) else {
      return nil
    }
    var comps = DateComponents()
    comps.year = year
    comps.month = month
    comps.day = day
    comps.hour = 0
    comps.minute = 0
    comps.second = 0
    return Calendar(identifier: .gregorian).date(from: comps)
  }

  private static func isoDateString(from date: Date) -> String {
    let comps = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    let y = comps.year ?? 2026
    let m = comps.month ?? 1
    let d = comps.day ?? 1
    return String(format: "%04d-%02d-%02d", y, m, d)
  }

  static func buildDeepLink(route: String, id: String?, dateIso: String, teachingWeek: Int) -> URL {
    var components = URLComponents()
    components.scheme = "grademonitor"
    components.host = "schedule"
    var queryItems: [URLQueryItem] = [
      URLQueryItem(name: "route", value: route.isEmpty ? "schedule" : route),
    ]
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
    return components.url ?? URL(string: "grademonitor://schedule")!
  }

  private static func resolvePrimaryColor(from snapshot: WidgetSnapshot?) -> Color {
    let hex = snapshot?.primaryColorHex ?? snapshot?.themeColorHex
    if let hex = hex, let parsed = Color(hex: hex) {
      return parsed
    }
    return Color(red: 0.23, green: 0.51, blue: 0.96)
  }
}

extension Color {
  init?(hex: String) {
    var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.hasPrefix("#") {
      cleaned.removeFirst()
    }
    guard cleaned.count == 6 || cleaned.count == 8,
          let value = UInt64(cleaned, radix: 16) else {
      return nil
    }
    if cleaned.count == 6 {
      let r = Double((value >> 16) & 0xFF) / 255.0
      let g = Double((value >> 8) & 0xFF) / 255.0
      let b = Double(value & 0xFF) / 255.0
      self.init(red: r, green: g, blue: b)
    } else {
      let a = Double((value >> 24) & 0xFF) / 255.0
      let r = Double((value >> 16) & 0xFF) / 255.0
      let g = Double((value >> 8) & 0xFF) / 255.0
      let b = Double(value & 0xFF) / 255.0
      self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
  }
}
