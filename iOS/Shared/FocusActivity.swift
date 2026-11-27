import ActivityKit
import SwiftUI
import WidgetKit

/// Live Activity for the Pomodoro timer: Lock Screen and Dynamic Island,
/// the iPhone counterpart of the Mac app's menu-bar timer.
struct FocusActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var mode: String          // FocusMode raw value
        var title: String         // "Focus", "Short break", …
        var endDate: Date?        // set while running
        var remaining: TimeInterval
        var duration: TimeInterval
        var sound: String?
        var running: Bool { endDate != nil }
    }
}

enum FocusActivityStyle {
    static func color(_ mode: String) -> Color {
        switch mode {
        case "shortBreak": return Color(red: 0.20, green: 0.62, blue: 0.52)
        case "longBreak": return Color(red: 0.30, green: 0.50, blue: 0.80)
        default: return Color(red: 0.95, green: 0.58, blue: 0.04)
        }
    }
    static func symbol(_ mode: String) -> String { mode == "focus" ? "timer" : "cup.and.saucer.fill" }
    static func clock(_ seconds: TimeInterval) -> String {
        let value = Int(ceil(max(0, seconds)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct FocusCountdownText: View {
    let state: FocusActivityAttributes.ContentState
    var body: some View {
        if let end = state.endDate, end > Date() {
            Text(timerInterval: Date()...end, countsDown: true, showsHours: false)
                .monospacedDigit()
        } else {
            Text(FocusActivityStyle.clock(state.remaining)).monospacedDigit()
        }
    }
}

struct FocusActivityProgress: View {
    let state: FocusActivityAttributes.ContentState
    var body: some View {
        if let end = state.endDate, end > Date() {
            ProgressView(timerInterval: end.addingTimeInterval(-state.duration)...end, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(FocusActivityStyle.color(state.mode))
        } else {
            ProgressView(value: state.duration > 0 ? state.remaining / state.duration : 0)
                .tint(FocusActivityStyle.color(state.mode))
        }
    }
}

struct FocusLockScreenView: View {
    let state: FocusActivityAttributes.ContentState
    var body: some View {
        let tint = FocusActivityStyle.color(state.mode)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: FocusActivityStyle.symbol(state.mode))
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(tint.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.title).font(.system(size: 15, weight: .semibold))
                    Text(state.running ? (state.sound.map { "♪ " + $0 } ?? "Sunshine Focus") : "Paused")
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                FocusCountdownText(state: state)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .frame(maxWidth: 110, alignment: .trailing)
            }
            FocusActivityProgress(state: state)
        }
        .padding(14)
    }
}
