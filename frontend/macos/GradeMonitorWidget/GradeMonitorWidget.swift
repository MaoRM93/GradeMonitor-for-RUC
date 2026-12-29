import AppIntents
import SwiftUI
import WidgetKit

struct ScheduleTimelineEntry: TimelineEntry {
  let date: Date
  let viewModel: ResolvedScheduleViewModel
  let offset: Int
}

struct ScheduleTimelineProvider: TimelineProvider {
  func placeholder(in context: Context) -> ScheduleTimelineEntry {
    let now = Date()
    let sampleItems = [
      WidgetScheduleItem(
        instanceId: "placeholder-1",
        route: "schedule",
        title: "高等数学（上）",
        location: "教1-201",
        teacher: "张老师",
        dateIso: "2026-12-18",
        startTimeText: "08:00",
        endTimeText: "09:40",
        startUtcMs: Int64(now.timeIntervalSince1970 * 1000) + 3_600_000,
        endUtcMs: Int64(now.timeIntervalSince1970 * 1000) + 7_200_000,
        isAllDay: false,
        teachingWeek: 15
      ),
      WidgetScheduleItem(
        instanceId: "placeholder-2",
        route: "schedule",
        title: "数据结构与算法",
        location: "信1-104",
        teacher: "李老师",
        dateIso: "2026-12-18",
        startTimeText: "10:00",
        endTimeText: "11:40",
        startUtcMs: Int64(now.timeIntervalSince1970 * 1000) + 10_800_000,
        endUtcMs: Int64(now.timeIntervalSince1970 * 1000) + 14_400_000,
        isAllDay: false,
        teachingWeek: 15
      ),
    ]
    let header = ScheduleSnapshotLoader.formatHeader(date: now, teachingWeek: 15)
    let vm = ResolvedScheduleViewModel(
      dateAndWeekText: header.dateAndWeek,
      weekdayText: header.weekday,
      items: sampleItems,
      emptyStateMessage: nil,
      primaryColor: Color(red: 0.23, green: 0.51, blue: 0.96),
      defaultDeepLink: ScheduleSnapshotLoader.buildDeepLink(route: "schedule", id: nil, dateIso: "", teachingWeek: 15)
    )
    return ScheduleTimelineEntry(date: now, viewModel: vm, offset: 0)
  }

  func getSnapshot(in context: Context, completion: @escaping (ScheduleTimelineEntry) -> Void) {
    let now = Date()
    let snapshot = ScheduleSnapshotLoader.loadSnapshot()
    let vm = ScheduleSnapshotLoader.resolve(snapshot: snapshot, at: now)
    let offset = PaginationStateStore.currentOffset(
      firstInstanceId: vm.items.first?.instanceId ?? "",
      totalCount: vm.items.count
    )
    completion(ScheduleTimelineEntry(date: now, viewModel: vm, offset: offset))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<ScheduleTimelineEntry>) -> Void) {
    let now = Date()
    let snapshot = ScheduleSnapshotLoader.loadSnapshot()
    let transitionDates = ScheduleSnapshotLoader.timelineTransitionDates(snapshot: snapshot, from: now)

    var entries: [ScheduleTimelineEntry] = []
    for entryDate in transitionDates {
      let vm = ScheduleSnapshotLoader.resolve(snapshot: snapshot, at: entryDate)
      let offset = entries.isEmpty ? PaginationStateStore.currentOffset(
        firstInstanceId: vm.items.first?.instanceId ?? "",
        totalCount: vm.items.count
      ) : 0
      entries.append(ScheduleTimelineEntry(date: entryDate, viewModel: vm, offset: offset))
    }

    if entries.isEmpty {
      let vm = ScheduleSnapshotLoader.resolve(snapshot: snapshot, at: now)
      entries.append(ScheduleTimelineEntry(date: now, viewModel: vm, offset: 0))
    }

    let timeline = Timeline(entries: entries, policy: .after(min(transitionDates.last ?? now, now.addingTimeInterval(3600))))
    completion(timeline)
  }
}

struct GradeMonitorWidgetEntryView: View {
  @Environment(\.colorScheme) private var colorScheme
  let entry: ScheduleTimelineEntry

  private var surfaceColor: Color {
    colorScheme == .dark
      ? Color(red: 0.118, green: 0.122, blue: 0.141)
      : Color(red: 0.980, green: 0.984, blue: 0.992)
  }

  private var onSurfaceColor: Color {
    colorScheme == .dark
      ? Color(red: 0.937, green: 0.945, blue: 0.965)
      : Color(red: 0.094, green: 0.114, blue: 0.149)
  }

  private var cardBackgroundColor: Color {
    entry.viewModel.primaryColor.opacity(colorScheme == .dark ? 0.20 : 0.10)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      headerBar

      if let emptyMessage = entry.viewModel.emptyStateMessage {
        Spacer(minLength: 0)
        HStack {
          Spacer()
          VStack(spacing: 4) {
            Image("empty_schedule")
              .resizable()
              .scaledToFit()
              .frame(width: 56, height: 54)
            Text(emptyMessage == "暂无后续日程" ? "今天似乎没有日程安排" : emptyMessage)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
          }
          Spacer()
        }
        Spacer(minLength: 0)
      } else {
        cardsSection
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .containerBackground(for: .widget) {
      surfaceColor
    }
    .widgetURL(entry.viewModel.defaultDeepLink)
  }

  private var headerBar: some View {
    HStack(alignment: .center, spacing: 8) {
      (
        Text(entry.viewModel.dateAndWeekText)
          .foregroundColor(onSurfaceColor)
        + Text("  ")
        + Text(entry.viewModel.weekdayText)
          .foregroundColor(entry.viewModel.primaryColor)
      )
      .font(.system(size: 13, weight: .semibold))
      .lineLimit(1)

      Spacer(minLength: 4)

      if entry.viewModel.items.count > 2 {
        paginationControls
      }
    }
  }

  private var paginationControls: some View {
    let total = entry.viewModel.items.count
    let firstId = entry.viewModel.items.first?.instanceId ?? ""
    let maxOffset = max(0, total - 2)
    let canGoUp = entry.offset > 0
    let canGoDown = entry.offset < maxOffset

    return HStack(spacing: 6) {
      Button(intent: PaginationIntent(delta: -1, firstInstanceId: firstId, totalCount: total)) {
        Image(systemName: "chevron.up")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(canGoUp ? AnyShapeStyle(entry.viewModel.primaryColor) : AnyShapeStyle(.tertiary))
          .frame(width: 18, height: 18)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!canGoUp)

      Button(intent: PaginationIntent(delta: 1, firstInstanceId: firstId, totalCount: total)) {
        Image(systemName: "chevron.down")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(canGoDown ? AnyShapeStyle(entry.viewModel.primaryColor) : AnyShapeStyle(.tertiary))
          .frame(width: 18, height: 18)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!canGoDown)
    }
  }

  private var cardsSection: some View {
    let items = entry.viewModel.items
    let start = min(entry.offset, max(0, items.count - 1))
    let end = min(start + 2, items.count)
    let visible = Array(items[start..<end])

    return GeometryReader { geometry in
      let rowHeight = max(0, (geometry.size.height - 6) / 2)
      VStack(alignment: .leading, spacing: 6) {
        ForEach(visible) { item in
          Link(destination: item.deepLinkURL) {
            scheduleCard(item).frame(height: rowHeight)
          }
        }
      }
    }
  }

  private func scheduleCard(_ item: WidgetScheduleItem) -> some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(item.title)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(onSurfaceColor)
          .lineLimit(1)
          .truncationMode(.tail)

        let subtitle = item.subtitleText
        if !subtitle.isEmpty {
          Text(subtitle)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }

      Spacer(minLength: 6)

      VStack(alignment: .trailing, spacing: 2) {
        if item.isAllDay {
          Text("全天")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(onSurfaceColor)
            .lineLimit(1)
        } else {
          Text(item.startTimeText)
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(onSurfaceColor)
            .lineLimit(1)
          Text(item.endTimeText)
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(cardBackgroundColor)
    )
  }
}

@main
struct GradeMonitorWidget: Widget {
  let kind: String = "GradeMonitorWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: ScheduleTimelineProvider()) { entry in
      GradeMonitorWidgetEntryView(entry: entry)
    }
    .configurationDisplayName("今日课表")
    .description("查看接下来的课程与日程安排")
    .supportedFamilies([.systemMedium])
    .contentMarginsDisabled()
  }
}
