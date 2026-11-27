import SwiftUI
import AppKit
import Combine

/// Deadline-based so a closed popover or a sleeping Mac cannot slow the countdown.
struct FocusCountdown {
    private(set) var duration: TimeInterval = 25 * 60
    private(set) var remaining: TimeInterval = 25 * 60
    private(set) var deadline: Date?
    private(set) var hasStarted = false
    var menuBarVisible: Bool { true }
    var menuBarState: String { running ? "Running" : (remaining == 0 ? "Completed" : (hasStarted ? "Paused" : "Ready")) }
    var menuBarAction: String { running ? "Pause Pomodoro" : (hasStarted && remaining > 0 ? "Resume Pomodoro" : "Start Pomodoro") }
    var running: Bool { deadline != nil }
    mutating func update(now: Date) {
        guard let deadline else { return }
        remaining = max(0, deadline.timeIntervalSince(now))
        if remaining == 0 { self.deadline = nil }
    }
    mutating func toggle(now: Date) {
        update(now: now)
        if running { deadline = nil }
        else { if remaining == 0 { remaining = duration }; hasStarted = true; deadline = now.addingTimeInterval(remaining) }
    }
    mutating func reset(minutes: Int? = nil) {
        if let minutes { duration = TimeInterval(max(1,minutes) * 60) }
        remaining = duration; deadline = nil; hasStarted = false
    }
    var text: String {
        let seconds = Int(ceil(remaining))
        return String(format:"%02d:%02d",seconds / 60,seconds % 60)
    }
    var progress: Double { min(1,max(0,remaining / duration)) }
}

@MainActor final class FocusSession: ObservableObject {
    static let shared = FocusSession()
    struct CompletedPomodoro: Codable, Identifiable {
        var id: UUID
        var endedAt: Date
        var minutes: Int
    }
    struct CancelledPomodoro: Codable, Identifiable {
        var id: UUID
        var endedAt: Date
        var elapsedSeconds: TimeInterval
    }
    @Published private(set) var cancelledPomodoros: [CancelledPomodoro] = []
    private let cancellationKey = "SunshineCancelledPomodoros.v1"
    private let defaults: UserDefaults
    @Published private(set) var completedPomodoros: [CompletedPomodoro] = []
    private let historyKey = "SunshineCompletedPomodoros.v1"
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey:historyKey),
           let saved = try? JSONDecoder().decode([CompletedPomodoro].self,from:data) { completedPomodoros = saved }
        if let data = defaults.data(forKey:cancellationKey),
           let saved = try? JSONDecoder().decode([CancelledPomodoro].self,from:data) { cancelledPomodoros = saved }
    }
    private func logCompletion(at date:Date,minutes:Int) {
        completedPomodoros.append(CompletedPomodoro(id:UUID(),endedAt:date,minutes:minutes))
        if let data = try? JSONEncoder().encode(completedPomodoros) { defaults.set(data,forKey:historyKey) }
    }
    func updateCountdown(now:Date) {
        let deadline = countdown.deadline
        countdown.update(now:now)
        if let deadline, !countdown.running, countdown.remaining == 0, countdown.duration == 25*60 {
            logCompletion(at:deadline,minutes:25)
        }
    }
    @Published private(set) var countdown = FocusCountdown()
    @Published private(set) var soundPlaying = false
    @Published var preset = FocusSoundPreset.mountainStream
    @Published var volume: Double = 0.4
    @Published var tone: Double = 0.45
    @Published private(set) var error: String?
    private let audio = FocusAudio()
    private var mediaControls: FocusMediaControls?
    private var ticker: Timer?
    func startTimer() {
        guard !countdown.running else { return }
        toggleTimer()
    }
    func toggleTimer() {
        FocusMenuBarController.shared.start()
        updateCountdown(now:Date())
        countdown.toggle(now:Date())
        if countdown.running { startTicker() } else { stopTicker() }
    }
    func resetTimer(minutes: Int? = nil) {
        // Settle an elapsed deadline first so a finished timer is never cancelled.
        updateCountdown(now:Date())
        if countdown.hasStarted && countdown.remaining > 0 && countdown.duration == 25*60 {
            cancelledPomodoros.append(CancelledPomodoro(id:UUID(),endedAt:Date(),elapsedSeconds:max(0,countdown.duration-countdown.remaining)))
            if let data = try? JSONEncoder().encode(cancelledPomodoros) { defaults.set(data,forKey:cancellationKey) }
        }
        countdown.reset(minutes:minutes); stopTicker()
    }
    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval:0.5,repeats:true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasRunning = self.countdown.running
                self.updateCountdown(now:Date())
                if !self.countdown.running {
                    self.stopTicker()
                    if wasRunning { NSSound.beep() }
                }
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer,forMode:.common); ticker = timer
    }
    private func stopTicker() { ticker?.invalidate(); ticker = nil }
    func toggleSound() {
        if soundPlaying { audio.pause(); soundPlaying = false; mediaControls?.update() }
        else { startSound() }
    }
    private func startSound() {
        do {
            try audio.start(preset:preset,tone:tone,volume:volume)
            soundPlaying = true; error = nil
            if mediaControls == nil { mediaControls = FocusMediaControls(session:self) }
            mediaControls?.update()
        }
        catch { soundPlaying = false; mediaControls?.update(); self.error = "Couldn’t play sound. Check your audio output and try again." }
    }
    func changeSound() { if soundPlaying { startSound() } }
    func changeVolume() { audio.setVolume(volume) }
}

/// One lightweight AppKit item observes the existing countdown; it never starts
/// a second clock or invalidates the calendar window's SwiftUI scene each second.
@MainActor final class FocusMenuBarController: NSObject {
    static let shared = FocusMenuBarController(session:.shared)
    private let session: FocusSession
    private var observation: AnyCancellable?
    private var item: NSStatusItem?
    private var timerIsActive = false
    private var statusLabel: NSMenuItem?
    private var toggleItem: NSMenuItem?
    init(session: FocusSession) { self.session = session; super.init() }
    func start() {
        guard observation == nil else { return }
        observation = session.$countdown.removeDuplicates { before,after in
            before.text == after.text && before.running == after.running && before.menuBarState == after.menuBarState
        }.receive(on:RunLoop.main).sink { [weak self] countdown in self?.render(countdown) }
    }
    private func render(_ countdown: FocusCountdown) {
        guard countdown.menuBarVisible else {
            if timerIsActive { item?.isVisible = false; timerIsActive = false }
            return
        }
        if item == nil {
            let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
            status.isVisible = false
            status.autosaveName = "com.devon.calendarstudio.pomodoro"
            status.button?.setAccessibilityIdentifier("com.devon.calendarstudio.pomodoro")
            status.button?.setAccessibilityLabel("Sunshine Pomodoro")
            let menu = NSMenu(); menu.autoenablesItems = false
            let label = NSMenuItem(title:"",action:nil,keyEquivalent:""); label.isEnabled = false
            menu.addItem(label); statusLabel = label
            let toggle = NSMenuItem(title:"",action:#selector(toggleTimer),keyEquivalent:""); toggle.target = self
            menu.addItem(toggle); toggleItem = toggle
            let reset = NSMenuItem(title:"Reset Pomodoro",action:#selector(resetTimer),keyEquivalent:""); reset.target = self
            menu.addItem(reset)
            menu.addItem(.separator())
            let open = NSMenuItem(title:"Open Sunshine Calendar",action:#selector(openCalendar),keyEquivalent:""); open.target = self
            menu.addItem(open)
            status.menu = menu
            status.button?.title = ""
            status.button?.imagePosition = .imageOnly
            item = status
        }
        let state = countdown.menuBarState
        statusLabel?.title = "Pomodoro · "+state
        toggleItem?.title = countdown.menuBarAction
        item?.button?.image = Self.statusImage(countdown)
        item?.button?.setAccessibilityValue(state+", "+countdown.text+" remaining")
        item?.button?.toolTip = "Pomodoro · "+state+" · "+countdown.text+" remaining"
        if !timerIsActive {
            item?.isVisible = true; timerIsActive = true
        }
    }
    // Keep live text out of the accessibility title: menu bar managers use
    // that title as identity. Template pixels and the AX value may change.
    private static func statusImage(_ countdown: FocusCountdown) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize:13,weight:.regular)
        let attributes: [NSAttributedString.Key:Any] = [.font:font,.foregroundColor:NSColor.black]
        let text = countdown.text as NSString
        let textSize = text.size(withAttributes:attributes)
        let image = NSImage(size:NSSize(width:19+ceil(textSize.width),height:18),flipped:false) { _ in
            if countdown.running {
                NSColor.black.withAlphaComponent(0.2).setStroke()
                let track = NSBezierPath(ovalIn:NSRect(x:1.5,y:3.5,width:11,height:11)); track.lineWidth = 1.5; track.stroke()
                NSColor.black.setStroke()
                let arc = NSBezierPath(); arc.lineWidth = 1.5; arc.lineCapStyle = .round
                arc.appendArc(withCenter:NSPoint(x:7,y:9),radius:5.5,startAngle:90,endAngle:90-360*countdown.progress,clockwise:true); arc.stroke()
            } else if countdown.hasStarted && countdown.remaining > 0 {
                NSColor.black.setFill()
                NSBezierPath(roundedRect:NSRect(x:2,y:4,width:3,height:10),xRadius:0.6,yRadius:0.6).fill()
                NSBezierPath(roundedRect:NSRect(x:8,y:4,width:3,height:10),xRadius:0.6,yRadius:0.6).fill()
            }
            if !countdown.running && (!countdown.hasStarted || countdown.remaining == 0) {
                NSColor.black.setStroke()
                let clock = NSBezierPath(ovalIn:NSRect(x:1.5,y:3.5,width:11,height:11)); clock.lineWidth = 1.3; clock.stroke()
                let hands = NSBezierPath(); hands.lineWidth = 1.2; hands.lineCapStyle = .round
                hands.move(to:NSPoint(x:7,y:12)); hands.line(to:NSPoint(x:7,y:9)); hands.line(to:NSPoint(x:9.5,y:9)); hands.stroke()
            }
            text.draw(at:NSPoint(x:19,y:floor((18-textSize.height)/2)),withAttributes:attributes)
            return true
        }
        image.isTemplate = true
        return image
    }
    @objc private func toggleTimer() { session.toggleTimer() }
    @objc private func resetTimer() { session.resetTimer() }
    @objc private func openCalendar() {
        NSApp.activate(ignoringOtherApps:true)
        (NSApp.mainWindow ?? NSApp.windows.first(where:{ $0.canBecomeMain }))?.makeKeyAndOrderFront(nil)
    }
}

enum FocusShortcutAction: Equatable {
    case toggleTimer, toggleSound
    static func resolve(key: String, modifiers: NSEvent.ModifierFlags) -> Self? {
        guard key.lowercased() == "f" else { return nil }
        switch modifiers.intersection([.command,.control,.option,.shift]) {
        case .command: return .toggleTimer
        case .shift: return .toggleSound
        default: return nil
        }
    }
}

extension Notification.Name { static let openFocusPanel = Notification.Name("SunshineOpenFocusPanel") }

struct FocusToolbarButton: View {
    let model: CalendarModel
    @ObservedObject private var session = FocusSession.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing:AppTextSize.points(7)) {
                ToolbarControlLabel(symbol:"headphones",title:"Focus",horizontalPadding:0)
                if session.countdown.running {
                    HStack(spacing:5) {
                        ZStack {
                            Circle().stroke(Color.primary.opacity(0.15),lineWidth:1.5)
                            Circle().trim(from:0,to:session.countdown.progress)
                                .stroke(Color.primary.opacity(0.75),style:StrokeStyle(lineWidth:1.5,lineCap:.round))
                                .rotationEffect(.degrees(-90))
                        }.frame(width:AppTextSize.points(11),height:AppTextSize.points(11)).accessibilityHidden(true)
                        Text(session.countdown.text).appFont(size:11).monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Pomodoro running, \(session.countdown.text) remaining")
                    .transition(.opacity.combined(with:.scale(scale:0.92,anchor:.leading)))
                }
                if session.soundPlaying {
                    FocusSoundWaveform(playing:session.soundPlaying,size:12).foregroundStyle(.secondary)

                        .accessibilityLabel("Sound playing")
                        .transition(.opacity.combined(with:.scale(scale:0.92,anchor:.leading)))
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration:0.22),value:session.countdown.running)
            .animation(reduceMotion ? nil : .easeInOut(duration:0.22),value:session.soundPlaying)
        }
            .appHelp("Focus (F) · Start/pause Pomodoro (⌘F) · Play/pause sound (⇧F)")
            .onReceive(NotificationCenter.default.publisher(for:.openFocusPanel)) { note in
                if note.object as? CalendarModel === model { showing.toggle() }
            }
            .popover(isPresented:$showing,arrowEdge:.bottom) {
                FocusPanel(session:.shared).background(FocusPopoverWindowTag().frame(width:0,height:0))
            }
    }
}

struct FocusPanel: View {
    @State private var showingHistory = false
    @State private var collapsedSoundGroups: Set<String> = ["rain"]
    @ObservedObject var session: FocusSession
    var body: some View {
        HStack(alignment:.top,spacing:0) {
            VStack(spacing:12) {
                HStack { HStack(spacing:5) { PomodoroTomatoGlyph().stroke(style:StrokeStyle(lineWidth:AppTextSize.points(1.25),lineCap:.round,lineJoin:.round)).frame(width:AppTextSize.points(14),height:AppTextSize.points(14)).foregroundStyle(.primary.opacity(0.78)).accessibilityHidden(true); Text("Pomodoro").appFont(size:12,weight:.semibold) }; Spacer(); Text(timerStatus).appFont(size:10).foregroundStyle(.secondary) }
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.09),lineWidth:3)
                    Circle().trim(from:0,to:session.countdown.progress)
                        .stroke(Color.primary.opacity(0.75),style:StrokeStyle(lineWidth:3,lineCap:.round))
                        .rotationEffect(.degrees(-90))
                    Text(session.countdown.text).appFont(size:30,weight:.light).monospacedDigit()
                }.frame(width:112,height:112).padding(.vertical,2)
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel("Timer: \(session.countdown.text), \(timerStatus)")
                HStack(spacing:7) {
                    Button { session.toggleTimer() } label: {
                        Label(session.countdown.running ? "Pause" : "Start",systemImage:session.countdown.running ? "pause.fill" : "play.fill")
                            .foregroundStyle(.white)
                    }
                        .buttonStyle(.borderedProminent).tint(Color(white:0.18))
                        .environment(\.controlActiveState,.active)
                    Button { session.resetTimer() } label: { Image(systemName:"arrow.counterclockwise") }.accessibilityLabel("Reset timer")
                }.controlSize(.small)
                HStack(spacing:4) {
                    mode("25m",minutes:25)
                    mode("5m break",minutes:5)
                    mode("15m break",minutes:15)
                }
                Button { showingHistory = true } label: {
                    Label("History · \(session.completedPomodoros.filter { Calendar.current.isDateInToday($0.endedAt) }.count) completed · \(session.cancelledPomodoros.filter { Calendar.current.isDateInToday($0.endedAt) }.count) cancelled",systemImage:"chart.bar")
                        .appFont(size:10)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                .sheet(isPresented:$showingHistory) { FocusHistoryView(session:session) }
            }.frame(width:178).padding(16)
            Rectangle().fill(Color.primary.opacity(0.1)).frame(width:1)
            VStack(alignment:.leading,spacing:14) {
                HStack { HStack(spacing:5) { FocusSoundWaveform(playing:session.soundPlaying,size:13).foregroundStyle(.primary.opacity(0.78)).accessibilityHidden(true); Text("Sound").appFont(size:12,weight:.semibold) }; Spacer() }
                FocusTrackList(selection:$session.preset,collapsedGroups:$collapsedSoundGroups)
                    .frame(height:AppTextSize.points(CGFloat(48 + (collapsedSoundGroups.contains("rain") ? 0 : 120) + (collapsedSoundGroups.contains("water") ? 0 : 120))))
                    .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration:0.24),value:collapsedSoundGroups)
                    .onChange(of:session.preset) { _,_ in session.changeSound() }
                Text("↑ ↓ Switch tracks").appFont(size:10).foregroundStyle(.secondary)
                VStack(spacing:3) {
                    HStack { Text("Volume"); Spacer(); Text("\(Int(session.volume * 100))%").monospacedDigit() }.appFont(size:10).foregroundStyle(.secondary)
                    Slider(value:$session.volume,in:0...1).accessibilityLabel("Sound volume")
                        .onChange(of:session.volume) { _,_ in session.changeVolume() }
                }
                VStack(spacing:3) {
                    HStack { Text("Tone"); Spacer(); Text("Deep → Bright") }.appFont(size:10).foregroundStyle(.secondary)
                    Slider(value:$session.tone,in:0...1,onEditingChanged:{ editing in if !editing { session.changeSound() } }).accessibilityLabel("Sound tone")
                }
                Button { session.toggleSound() } label: {
                    Label(session.soundPlaying ? "Pause sound" : "Play sound",systemImage:session.soundPlaying ? "pause.fill" : "play.fill").frame(maxWidth:.infinity)
                }.controlSize(.small)
                if let error = session.error { Text(error).appFont(size:10).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            }.frame(width:220).padding(16)
        }.fixedSize(horizontal:true,vertical:true)
            .background(Color(nsColor:.windowBackgroundColor))
    }
    private var timerStatus: String { session.countdown.running ? "Running" : session.countdown.remaining == 0 ? "Complete" : session.countdown.remaining < session.countdown.duration ? "Paused" : "Ready" }
    private func mode(_ title: String, minutes: Int) -> some View {
        Button { session.resetTimer(minutes:minutes) } label: {
            Text(title).appFont(size:9).padding(.horizontal,5).padding(.vertical,4)
                .background(session.countdown.duration == Double(minutes * 60) ? Color.primary.opacity(0.08) : .clear,in:RoundedRectangle(cornerRadius:4))
        }.buttonStyle(.plain).accessibilityLabel("Set timer to \(minutes) minutes")
    }
}

/// Optical-size drawing for a 14-point header, rather than a reduced illustration.
/// The open body contour avoids stacking strokes beneath the simple leaf crown.
struct PomodoroTomatoGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x:rect.minX + x * rect.width / 16,y:rect.minY + y * rect.height / 16)
        }
        var path = Path()
        path.move(to:p(5,4.2))
        path.addCurve(to:p(1.1,8.3),control1:p(2.8,3.9),control2:p(1.1,5.7))
        path.addCurve(to:p(8,14.6),control1:p(1.1,12.1),control2:p(3.9,14.6))
        path.addCurve(to:p(14.9,8.3),control1:p(12.1,14.6),control2:p(14.9,12.1))
        path.addCurve(to:p(11,4.2),control1:p(14.9,5.7),control2:p(13.2,3.9))
        // Three broad leaves; no tiny highlight marks or overlapping star detail.
        path.move(to:p(8,3.9))
        path.addLine(to:p(4.5,2.8))
        path.addLine(to:p(6,5.5))
        path.addLine(to:p(8,7.1))
        path.addLine(to:p(10,5.5))
        path.addLine(to:p(11.5,2.8))
        path.closeSubpath()
        path.move(to:p(8,3.8))
        path.addLine(to:p(8.4,1.1))
        return path
    }
}

private struct FocusPopoverWindowTag: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TagView() }
    func updateNSView(_ view: NSView, context: Context) {}
    private final class TagView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.identifier = NSUserInterfaceItemIdentifier("SunshineFocusPopover")
        }
    }
}

/// Animate only the symbol, without a display timer or calendar-wide updates.
private struct FocusSoundWaveform: View {
    let playing: Bool
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image(systemName:"waveform").appFont(size:size)
            .symbolEffect(.variableColor.iterative,options:.repeating.speed(0.6),isActive:playing && !reduceMotion)
    }
}

struct FocusHistoryView: View {
    @ObservedObject var session: FocusSession
    @Environment(\.dismiss) private var dismiss
    private var days:[Date] { let calendar = Calendar.current; let today = calendar.startOfDay(for:Date()); return (-6...0).compactMap { calendar.date(byAdding:.day,value:$0,to:today) } }
    private struct Entry: Identifiable {
        var id: UUID
        var endedAt: Date
        var duration: String
        var cancelled: Bool
    }
    private var entries: [Entry] {
        let completed = session.completedPomodoros.map { Entry(id:$0.id,endedAt:$0.endedAt,duration:"\($0.minutes)m",cancelled:false) }
        let cancelled = session.cancelledPomodoros.map { record in
            let seconds = Int(record.elapsedSeconds)
            return Entry(id:record.id,endedAt:record.endedAt,duration:String(format:"%d:%02d elapsed",seconds/60,seconds%60),cancelled:true)
        }
        return (completed+cancelled).sorted { $0.endedAt > $1.endedAt }
    }
    private func count(on day:Date,cancelled:Bool) -> Int {
        entries.filter { $0.cancelled == cancelled && Calendar.current.isDate($0.endedAt,inSameDayAs:day) }.count
    }
    private var peak: Int { max(1,days.map { max(count(on:$0,cancelled:false),count(on:$0,cancelled:true)) }.max() ?? 1) }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack { Text("Pomodoro history").font(.headline); Spacer(); Button("Done") { dismiss() } }
            Text("\(session.completedPomodoros.count) completed · \(session.cancelledPomodoros.count) cancelled").font(.subheadline)
            Text("\((Double(session.completedPomodoros.reduce(0) { $0+$1.minutes })/60).formatted(.number.precision(.fractionLength(0...1)))) completed focus hours").foregroundStyle(.secondary)
            HStack { Text("Last 7 days"); Spacer(); Label("Completed",systemImage:"checkmark.circle.fill"); Label("Cancelled",systemImage:"xmark.circle") }.font(.caption).foregroundStyle(.secondary)
            HStack(alignment:.bottom,spacing:12) {
                ForEach(days,id:\.self) { day in
                    let completed = count(on:day,cancelled:false)
                    let cancelled = count(on:day,cancelled:true)
                    VStack(spacing:5) {
                        HStack(alignment:.bottom,spacing:3) {
                            bar(count:completed,cancelled:false)
                            bar(count:cancelled,cancelled:true)
                        }
                        Text(day,format:.dateTime.weekday(.abbreviated)).font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity).accessibilityElement(children:.ignore)
                    .accessibilityLabel("\(day.formatted(date:.abbreviated,time:.omitted)): \(completed) completed, \(cancelled) cancelled")
                }
            }.frame(height:140,alignment:.bottom)
            Divider()
            ScrollView {
                LazyVStack(spacing:12) {
                    ForEach(entries) { record in
                        HStack(spacing:8) {
                            Image(systemName:record.cancelled ? "xmark.circle" : "checkmark.circle.fill").foregroundStyle(.secondary)
                            VStack(alignment:.leading,spacing:2) {
                                Text(record.endedAt,format:.dateTime.month(.abbreviated).day().hour().minute())
                                Text(record.cancelled ? "Cancelled" : "Completed").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(record.duration).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if entries.isEmpty { Text("Completed and cancelled focus sessions will appear here.").foregroundStyle(.secondary) }
                }
            }.frame(height:180)
            Text("Resetting or changing an unfinished 25-minute session counts as cancelled. Pausing and breaks don’t.").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width:470)
    }
    private func bar(count:Int,cancelled:Bool) -> some View {
        VStack(spacing:4) {
            Text("\(count)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            RoundedRectangle(cornerRadius:3)
                .fill(Color.primary.opacity(count == 0 ? 0.06 : (cancelled ? 0.2 : 0.55)))
                .frame(height:count == 0 ? 3 : max(8,90*CGFloat(count)/CGFloat(peak)))
        }
    }
}
