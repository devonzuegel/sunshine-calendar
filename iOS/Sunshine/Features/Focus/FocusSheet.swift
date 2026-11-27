import SwiftUI

// Focus: a Pomodoro timer and ambient sounds, ported from the Mac app's Focus panel.

struct FocusSheet: View {
    let store: CalendarStore
    @ObservedObject private var session = FocusSession.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showingHistory = false
    @State private var collapsed: Set<FocusSoundPreset.Group> = []
    /// A pending reset (nil mode) or mode switch that would cancel focus progress.
    @State private var pendingCancel: PendingCancel?
    private struct PendingCancel: Identifiable { let id = UUID(); let mode: FocusMode? }

    init(store: CalendarStore) {
        self.store = store
        // Like the Mac panel, show the group that holds the current track.
        _collapsed = State(initialValue: Set(FocusSoundPreset.Group.allCases.filter { $0 != FocusSession.shared.preset.group }))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    timerCard
                    todayCard
                    soundCard
                    Text("Sounds keep playing when your iPhone is locked; pause them from the Lock Screen or Control Center. Recordings: public domain and CC0 (Wikimedia Commons, Freesound).")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(16)
            }
            .background(Color(uiColor: SunshinePalette.chrome).ignoresSafeArea())
            .navigationTitle("Focus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { showingHistory = true } label: { Image(systemName: "chart.bar") }
                        .accessibilityLabel("Pomodoro history")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
            .sheet(isPresented: $showingHistory) { FocusHistoryView(session: session) }
            .confirmationDialog("End this focus session?", isPresented: Binding(get: { pendingCancel != nil }, set: { if !$0 { pendingCancel = nil } }), titleVisibility: .visible, presenting: pendingCancel) { pending in
                Button(pending.mode.map { "Switch to \($0.title)" } ?? "Reset Timer", role: .destructive) {
                    if let mode = pending.mode { session.select(mode) } else { session.resetTimer() }
                }
                Button("Keep Focusing", role: .cancel) {}
            } message: { _ in
                Text("\(session.countdown.text) remains. An unfinished focus session counts as cancelled in your history.")
            }
            .onAppear { session.refresh(); session.refreshNotificationStatus() }
        }
    }

    private func requestMode(_ mode: FocusMode) {
        guard mode != session.countdown.mode else { session.select(mode); return }
        if session.wouldCancelFocus { pendingCancel = PendingCancel(mode: mode) } else { session.select(mode) }
    }
    private func requestReset() {
        if session.wouldCancelFocus { pendingCancel = PendingCancel(mode: nil) } else { session.resetTimer(); Haptics.tick() }
    }

    // MARK: Timer

    private var mode: FocusMode { session.countdown.mode }

    private var timerCard: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                ForEach(FocusMode.allCases) { option in modeChip(option) }
            }

            FocusRing(countdown: session.countdown)
                .frame(width: 236, height: 236)
                .padding(.vertical, 4)

            if session.countdown.state == .complete {
                completionPrompt
            } else {
                controls
            }
            if session.notificationsDenied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Label("Turn on notifications to hear when a timer ends", systemImage: "bell.slash")
                        .font(.caption).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
        }
        .padding(18)
        .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 18))
    }

    private func modeChip(_ option: FocusMode) -> some View {
        let selected = session.countdown.mode == option
        return Button { requestMode(option) } label: {
            VStack(spacing: 2) {
                Text(option.title).font(.system(size: 13, weight: .semibold))
                Text("\(option.minutes) min").font(.system(size: 11)).monospacedDigit().opacity(0.8)
            }
            .foregroundStyle(selected ? option.color : .secondary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(selected ? option.color.opacity(0.14) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? option.color.opacity(0.45) : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.title), \(option.minutes) minutes")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var controls: some View {
        HStack(spacing: 22) {
            Button { requestReset() } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 56, height: 56)
                    .background(Color.primary.opacity(0.07), in: Circle())
                    .foregroundStyle(.primary.opacity(session.countdown.state == .ready ? 0.3 : 0.8))
            }
            .buttonStyle(.plain)
            .disabled(session.countdown.state == .ready)
            .accessibilityLabel("Reset timer")

            Button { session.toggleTimer() } label: {
                Label(primaryTitle, systemImage: session.countdown.running ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 168, height: 56)
                    .background(mode.color, in: Capsule())
                    .shadow(color: mode.color.opacity(0.35), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(primaryTitle + " timer")
        }
    }

    private var primaryTitle: String {
        switch session.countdown.state {
        case .running: return "Pause"
        case .paused: return "Resume"
        default: return "Start"
        }
    }

    private var completionPrompt: some View {
        let next = session.suggestedNextMode
        return VStack(spacing: 12) {
            Text(mode == .focus ? "Nice work — that’s a Pomodoro 🍅" : "Break complete")
                .font(.headline)
            HStack(spacing: 10) {
                Button { session.startSuggested() } label: {
                    Label("Start \(next.minutes)-min \(next == .focus ? "focus" : "break")", systemImage: next == .focus ? "brain.head.profile" : "cup.and.saucer.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 46)
                        .background(next.color, in: Capsule())
                }.buttonStyle(.plain)
                Button { session.resetTimer() } label: {
                    Text("Done").font(.system(size: 15, weight: .medium))
                        .padding(.horizontal, 16).frame(height: 46)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }.buttonStyle(.plain)
            }
        }
    }

    // MARK: Today

    private var todayCard: some View {
        let completed = session.completedToday.count
        let cancelled = session.cancelledToday.count
        return Button { showingHistory = true } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Today").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    if completed == 0 {
                        Text(cancelled == 0 ? "Completed Pomodoros appear here." : "\(cancelled) cancelled").font(.caption).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(0..<min(completed, 10), id: \.self) { _ in
                                PomodoroTomatoGlyph()
                                    .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                                    .frame(width: 16, height: 16)
                                    .foregroundStyle(Color.sunshine)
                            }
                            if completed > 10 { Text("+\(completed - 10)").font(.caption.weight(.semibold)).foregroundStyle(Color.sunshine) }
                        }
                        Text("\(completed) completed · \(Self.focusTime(session.focusMinutesToday)) focused" + (cancelled > 0 ? " · \(cancelled) cancelled" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Today: \(completed) completed, \(cancelled) cancelled. Show history.")
    }

    static func focusTime(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m" : (minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m")
    }

    // MARK: Sound

    private var soundCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                FocusSoundWaveform(playing: session.soundPlaying, size: 17)
                    .foregroundStyle(session.soundPlaying ? Color.sunshine : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sound").font(.headline)
                    Text(session.preset.rawValue).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { session.toggleSound() } label: {
                    HStack(spacing: 6) {
                        if session.soundLoading { ProgressView().controlSize(.small).tint(.white) }
                        else { Image(systemName: session.soundPlaying ? "pause.fill" : "play.fill") }
                        Text(session.soundPlaying || session.soundLoading ? "Pause" : "Play")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(Color.sunshine, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(session.soundPlaying ? "Pause sound" : "Play sound")
            }

            VStack(spacing: 0) {
                ForEach(FocusSoundPreset.Group.allCases) { group in
                    groupHeader(group)
                    if !collapsed.contains(group) {
                        ForEach(group.presets) { preset in trackRow(preset) }
                    }
                }
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
            .animation(.easeInOut(duration: 0.22), value: collapsed)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Volume")
                    Spacer()
                    Text("\(Int((session.volume * 100).rounded()))%").monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
                Slider(value: $session.volume, in: 0...1) {
                    Text("Sound volume")
                } minimumValueLabel: { Image(systemName: "speaker.fill").font(.caption2).foregroundStyle(.secondary) }
                  maximumValueLabel: { Image(systemName: "speaker.wave.3.fill").font(.caption2).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Tone")
                    Spacer()
                    Text("Deep → Bright")
                }.font(.caption).foregroundStyle(.secondary)
                Slider(value: $session.tone, in: 0...1) { Text("Sound tone") }
            }
            Toggle(isOn: $session.mixWithOthers) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Play alongside other audio").font(.subheadline)
                    Text("Mixes with music or podcasts. Lock Screen controls are available only when this is off.").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let error = session.error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(Color(uiColor: SunshinePalette.background), in: RoundedRectangle(cornerRadius: 18))
    }

    private func groupHeader(_ group: FocusSoundPreset.Group) -> some View {
        Button {
            if collapsed.contains(group) { collapsed.remove(group) } else { collapsed.insert(group) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed.contains(group) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .bold)).frame(width: 12)
                Text(group.rawValue.uppercased()).font(.caption.weight(.semibold)).tracking(0.5)
                Spacer()
                if collapsed.contains(group) && session.preset.group == group {
                    Text(session.preset.rawValue).font(.caption).lineLimit(1)
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12).frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group.rawValue + (collapsed.contains(group) ? ", collapsed" : ", expanded"))
    }

    private func trackRow(_ preset: FocusSoundPreset) -> some View {
        let selected = session.preset == preset
        return Button { session.select(preset) } label: {
            HStack(spacing: 12) {
                Image(systemName: preset.group.symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.sunshine : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.rawValue).font(.subheadline.weight(selected ? .semibold : .regular)).foregroundStyle(.primary)
                    if let detail = preset.detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected && session.soundLoading {
                    ProgressView().controlSize(.small)
                } else if selected && session.soundPlaying {
                    FocusSoundWaveform(playing: true, size: 14).foregroundStyle(Color.sunshine)
                } else if selected {
                    Image(systemName: "checkmark").font(.subheadline.weight(.semibold)).foregroundStyle(Color.sunshine)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(selected ? Color.sunshine.opacity(0.08) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.rawValue + (selected ? (session.soundPlaying ? ", playing" : ", selected") : ""))
        .accessibilityHint("Plays this recording")
    }
}

// MARK: - Ring

private struct FocusRing: View {
    let countdown: FocusCountdown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let color = countdown.mode.color
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 12)
            Circle()
                .trim(from: 0, to: countdown.progress)
                .stroke(color, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 1), value: countdown.progress)
            VStack(spacing: 6) {
                PomodoroTomatoGlyph()
                    .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 24, height: 24)
                    .foregroundStyle(color)
                Text(countdown.text)
                    .font(.system(size: 58, weight: .light))
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .animation(reduceMotion ? nil : .default, value: countdown.text)
                Text(countdown.mode.title + " · " + countdown.stateLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(countdown.mode.title) timer: \(countdown.text) remaining, \(countdown.stateLabel)")
    }
}

// MARK: - Bottom bar button

struct FocusBarButton: View {
    let store: CalendarStore
    var action: () -> Void
    @ObservedObject private var session = FocusSession.shared

    init(store: CalendarStore, action: @escaping () -> Void) {
        self.store = store
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    if session.countdown.state == .running || session.countdown.state == .paused {
                        ZStack {
                            Circle().stroke(Color.primary.opacity(0.14), lineWidth: 2)
                            Circle().trim(from: 0, to: session.countdown.progress)
                                .stroke(session.countdown.mode.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            if session.countdown.running {
                                PomodoroTomatoGlyph()
                                    .stroke(style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                                    .frame(width: 11, height: 11)
                                    .foregroundStyle(session.countdown.mode.color)
                            } else {
                                Image(systemName: "pause.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 21, height: 21)
                    } else {
                        Image(systemName: "timer").font(.system(size: 19)).foregroundStyle(.primary.opacity(0.75))
                    }
                }
                .frame(height: 24)
                .overlay(alignment: .topTrailing) {
                    if session.soundPlaying {
                        Image(systemName: "waveform").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color.sunshine).offset(x: 11, y: -3)
                    }
                }
                label
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder private var label: some View {
        switch session.countdown.state {
        case .running:
            Text(session.countdown.text).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                .foregroundStyle(session.countdown.mode.color)
        case .paused:
            Text(session.countdown.text).font(.system(size: 10, weight: .medium)).monospacedDigit()
                .foregroundStyle(.secondary)
        default:
            Text("Focus").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private var accessibilityText: String {
        switch session.countdown.state {
        case .running: return "Focus, \(session.countdown.mode.title) running, \(session.countdown.text) remaining"
        case .paused: return "Focus, paused with \(session.countdown.text) remaining"
        case .complete: return "Focus, \(session.countdown.mode.title) complete"
        case .ready: return "Focus" + (session.soundPlaying ? ", sound playing" : "")
        }
    }
}

// MARK: - Glyphs

/// Optical-size tomato drawn for small sizes (from the Mac app).
struct PomodoroTomatoGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width / 16, y: rect.minY + y * rect.height / 16)
        }
        var path = Path()
        path.move(to: p(5, 4.2))
        path.addCurve(to: p(1.1, 8.3), control1: p(2.8, 3.9), control2: p(1.1, 5.7))
        path.addCurve(to: p(8, 14.6), control1: p(1.1, 12.1), control2: p(3.9, 14.6))
        path.addCurve(to: p(14.9, 8.3), control1: p(12.1, 14.6), control2: p(14.9, 12.1))
        path.addCurve(to: p(11, 4.2), control1: p(14.9, 5.7), control2: p(13.2, 3.9))
        path.move(to: p(8, 3.9))
        path.addLine(to: p(4.5, 2.8))
        path.addLine(to: p(6, 5.5))
        path.addLine(to: p(8, 7.1))
        path.addLine(to: p(10, 5.5))
        path.addLine(to: p(11.5, 2.8))
        path.closeSubpath()
        path.move(to: p(8, 3.8))
        path.addLine(to: p(8.4, 1.1))
        return path
    }
}

/// Animates only the symbol, without a display timer.
struct FocusSoundWaveform: View {
    let playing: Bool
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: size))
            .symbolEffect(.variableColor.iterative, options: .repeating.speed(0.6), isActive: playing && !reduceMotion)
            .accessibilityHidden(true)
    }
}

// MARK: - History (ported from the Mac app)

struct FocusHistoryView: View {
    @ObservedObject var session: FocusSession
    @Environment(\.dismiss) private var dismiss
    private var days: [Date] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    }
    private struct Entry: Identifiable {
        var id: UUID
        var endedAt: Date
        var duration: String
        var cancelled: Bool
    }
    private var entries: [Entry] {
        let completed = session.completedPomodoros.map { Entry(id: $0.id, endedAt: $0.endedAt, duration: "\($0.minutes)m", cancelled: false) }
        let cancelled = session.cancelledPomodoros.map { record in
            let seconds = Int(record.elapsedSeconds)
            return Entry(id: record.id, endedAt: record.endedAt, duration: String(format: "%d:%02d elapsed", seconds / 60, seconds % 60), cancelled: true)
        }
        return (completed + cancelled).sorted { $0.endedAt > $1.endedAt }
    }
    private func count(on day: Date, cancelled: Bool) -> Int {
        entries.filter { $0.cancelled == cancelled && Calendar.current.isDate($0.endedAt, inSameDayAs: day) }.count
    }
    private var peak: Int { max(1, days.map { max(count(on: $0, cancelled: false), count(on: $0, cancelled: true)) }.max() ?? 1) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(session.completedPomodoros.count) completed · \(session.cancelledPomodoros.count) cancelled").font(.headline)
                        Text("\((Double(session.completedPomodoros.reduce(0) { $0 + $1.minutes }) / 60).formatted(.number.precision(.fractionLength(0...1)))) completed focus hours")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                Section {
                    HStack(alignment: .bottom, spacing: 8) {
                        ForEach(days, id: \.self) { day in
                            let completed = count(on: day, cancelled: false)
                            let cancelled = count(on: day, cancelled: true)
                            VStack(spacing: 5) {
                                HStack(alignment: .bottom, spacing: 3) {
                                    bar(count: completed, cancelled: false)
                                    bar(count: cancelled, cancelled: true)
                                }
                                Text(day, format: .dateTime.weekday(.abbreviated)).font(.caption2)
                                    .foregroundStyle(Calendar.current.isDateInToday(day) ? Color.sunshine : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(day.formatted(date: .abbreviated, time: .omitted)): \(completed) completed, \(cancelled) cancelled")
                        }
                    }
                    .frame(height: 150, alignment: .bottom)
                    .padding(.vertical, 6)
                } header: {
                    HStack {
                        Text("Last 7 days")
                        Spacer()
                        Label("Completed", systemImage: "circle.fill").foregroundStyle(Color.sunshine)
                        Label("Cancelled", systemImage: "circle.fill").foregroundStyle(.secondary)
                    }
                    .labelStyle(DotLabelStyle())
                }
                Section("Sessions") {
                    if entries.isEmpty {
                        Text("Completed and cancelled focus sessions will appear here.").foregroundStyle(.secondary)
                    }
                    ForEach(entries.prefix(200)) { record in
                        HStack(spacing: 10) {
                            Image(systemName: record.cancelled ? "xmark.circle" : "checkmark.circle.fill")
                                .foregroundStyle(record.cancelled ? Color.secondary : Color.sunshine)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.endedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                                Text(record.cancelled ? "Cancelled" : "Completed").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(record.duration).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                Section {
                    Text("Resetting or switching away from an unfinished 25-minute focus session counts as cancelled. Pausing and breaks don’t.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Pomodoro History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) } }
        }
    }

    private func bar(count: Int, cancelled: Bool) -> some View {
        VStack(spacing: 4) {
            Text("\(count)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            RoundedRectangle(cornerRadius: 3)
                .fill(count == 0 ? Color.primary.opacity(0.06) : (cancelled ? Color.primary.opacity(0.22) : Color.sunshine))
                .frame(width: 10, height: count == 0 ? 3 : max(8, 100 * CGFloat(count) / CGFloat(peak)))
        }
    }
}

private struct DotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 6))
            configuration.title.foregroundStyle(.secondary)
        }
    }
}
