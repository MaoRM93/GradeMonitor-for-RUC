import AppIntents
import Foundation

enum PaginationStateStore {
  static func currentOffset(firstInstanceId: String, totalCount: Int) -> Int {
    guard totalCount > 2,
          let defaults = UserDefaults(suiteName: ScheduleConstants.appGroupId) else {
      return 0
    }
    let storedFirstId = defaults.string(forKey: ScheduleConstants.paginationFirstIdKey)
    if storedFirstId != firstInstanceId {
      defaults.set(firstInstanceId, forKey: ScheduleConstants.paginationFirstIdKey)
      defaults.set(0, forKey: ScheduleConstants.paginationOffsetKey)
      return 0
    }
    let rawOffset = defaults.integer(forKey: ScheduleConstants.paginationOffsetKey)
    let maxOffset = max(0, totalCount - 2)
    return min(maxOffset, max(0, rawOffset))
  }

  static func applyDelta(_ delta: Int, firstInstanceId: String, totalCount: Int) {
    guard let defaults = UserDefaults(suiteName: ScheduleConstants.appGroupId) else {
      return
    }
    let maxOffset = max(0, totalCount - 2)
    let storedFirstId = defaults.string(forKey: ScheduleConstants.paginationFirstIdKey)
    let baseOffset: Int
    if storedFirstId != firstInstanceId {
      baseOffset = 0
    } else {
      baseOffset = min(maxOffset, max(0, defaults.integer(forKey: ScheduleConstants.paginationOffsetKey)))
    }
    let nextOffset = min(maxOffset, max(0, baseOffset + delta))
    defaults.set(firstInstanceId, forKey: ScheduleConstants.paginationFirstIdKey)
    defaults.set(nextOffset, forKey: ScheduleConstants.paginationOffsetKey)
  }
}

struct PaginationIntent: AppIntent {
  static var title: LocalizedStringResource = "翻页日程"
  static var description = IntentDescription("切换桌面课表组件显示的日程页码")

  @Parameter(title: "Delta")
  var delta: Int

  @Parameter(title: "First Instance ID")
  var firstInstanceId: String

  @Parameter(title: "Total Count")
  var totalCount: Int

  init() {
    self.delta = 0
    self.firstInstanceId = ""
    self.totalCount = 0
  }

  init(delta: Int, firstInstanceId: String, totalCount: Int) {
    self.delta = delta
    self.firstInstanceId = firstInstanceId
    self.totalCount = totalCount
  }

  func perform() async throws -> some IntentResult {
    PaginationStateStore.applyDelta(
      delta,
      firstInstanceId: firstInstanceId,
      totalCount: totalCount
    )
    return .result()
  }
}
