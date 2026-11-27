import ActivityKit
import SwiftUI
import WidgetKit

@main struct SunshineWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgendaWidget()
        FocusLiveActivity()
    }
}

struct AgendaEntry: TimelineEntry {
    let date: Date
    let snapshot: AgendaSnapshot
}

struct AgendaProvider: TimelineProvider {
    func placeholder(in context: Context) -> AgendaEntry {
        AgendaEntry(date: Date(), snapshot: AgendaLoader.sample())
    }
    func getSnapshot(in context: Context, completion: @escaping (AgendaEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        let now = Date()
        let loaded = AgendaLoader.events(from: now, days: 3, calendar: Calendar.current)
        completion(AgendaEntry(date: now, snapshot: AgendaLoader.snapshot(at: now, events: loaded.events, authorized: loaded.authorized)))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<AgendaEntry>) -> Void) {
        let now = Date()
        var calendar = Calendar.current
        calendar.timeZone = SharedSettings.timeZone
        let loaded = AgendaLoader.events(from: now, days: 3, calendar: calendar)
        // Refresh at each upcoming start/end so "next" stays accurate, plus every 15 minutes.
        var moments: Set<Date> = [now]
        let horizon = now.addingTimeInterval(6 * 3600)
        for event in loaded.events where !event.allDay {
            if event.start > now && event.start < horizon { moments.insert(event.start) }
            if event.end > now && event.end < horizon { moments.insert(event.end) }
        }
        var step = now
        while step < horizon { step = step.addingTimeInterval(15 * 60); moments.insert(step) }
        let midnight = calendar.startOfNextDayShared(now)
        if midnight < horizon { moments.insert(midnight) }
        let entries = moments.sorted().prefix(40).map { AgendaEntry(date: $0, snapshot: AgendaLoader.snapshot(at: $0, events: loaded.events, authorized: loaded.authorized)) }
        completion(Timeline(entries: Array(entries), policy: .after(min(horizon, now.addingTimeInterval(3600)))))
    }
}

struct AgendaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SunshineAgenda", provider: AgendaProvider()) { entry in
            AgendaEntryView(entry: entry)
        }
        .configurationDisplayName("Sunshine Agenda")
        .description("What’s next today, with the day’s daylight.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}

struct AgendaEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: AgendaEntry
    var body: some View {
        AgendaWidgetView(snapshot: entry.snapshot, family: family)
            .containerBackground(for: .widget) {
                if family == .systemSmall || family == .systemMedium || family == .systemLarge {
                    Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.12, alpha: 1) : UIColor(red: 0.995, green: 0.985, blue: 0.965, alpha: 1) })
                } else {
                    Color.clear
                }
            }
    }
}

struct FocusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivityAttributes.self) { context in
            FocusLockScreenView(state: context.state)
                .activityBackgroundTint(Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.1, alpha: 0.9) : UIColor(red: 1, green: 0.985, blue: 0.955, alpha: 0.95) }))
                .widgetURL(URL(string: "sunshine://focus"))
        } dynamicIsland: { context in
            let tint = FocusActivityStyle.color(context.state.mode)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.title, systemImage: FocusActivityStyle.symbol(context.state.mode))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    FocusCountdownText(state: context.state)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .frame(maxWidth: 90, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        FocusActivityProgress(state: context.state)
                        Text(context.state.running ? (context.state.sound.map { "♪ " + $0 } ?? "Sunshine Focus") : "Paused")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: FocusActivityStyle.symbol(context.state.mode)).foregroundStyle(tint)
            } compactTrailing: {
                FocusCountdownText(state: context.state)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
                    .frame(maxWidth: 52)
            } minimal: {
                Image(systemName: FocusActivityStyle.symbol(context.state.mode)).foregroundStyle(tint)
            }
            .widgetURL(URL(string: "sunshine://focus"))
            .keylineTint(tint)
        }
    }
}
