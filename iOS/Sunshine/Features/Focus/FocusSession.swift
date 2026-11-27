import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import UIKit
@preconcurrency import UserNotifications

extension Notification.Name {
    /// Posted when the user opens a Focus notification; RootView can present the Focus sheet.
    static let openFocusSheet = Notification.Name("SunshineOpenFocusSheet")
}

enum FocusMode: String, Codable, CaseIterable, Identifiable {
    case focus, shortBreak, longBreak
    var id: String { rawValue }
    /// The Mac app's Pomodoro choices: 25m focus, 5m and 15m breaks.
    var minutes: Int {
        switch self { case .focus: return 25; case .shortBreak: return 5; case .longBreak: return 15 }
    }
    var title: String {
        switch self { case .focus: return "Focus"; case .shortBreak: return "Short break"; case .longBreak: return "Long break" }
    }
    var color: Color {
        switch self {
        case .focus: return .sunshine
        case .shortBreak: return Color(red: 0.20, green: 0.62, blue: 0.52)
        case .longBreak: return Color(red: 0.30, green: 0.50, blue: 0.80)
        }
    }
}

/// Deadline-based so a locked iPhone or a suspended app cannot slow the countdown.
struct FocusCountdown: Codable, Equatable {
    enum State { case ready, running, paused, complete }
    private(set) var mode: FocusMode = .focus
    private(set) var duration: TimeInterval = 25 * 60
    private(set) var remaining: TimeInterval = 25 * 60
    private(set) var deadline: Date?
    private(set) var hasStarted = false
    var running: Bool { deadline != nil }
    var state: State {
        if running { return .running }
        if remaining == 0 { return .complete }
        return hasStarted ? .paused : .ready
    }
    var stateLabel: String {
        switch state { case .ready: return "Ready"; case .running: return "Running"; case .paused: return "Paused"; case .complete: return "Complete" }
    }
    mutating func update(now: Date) {
        guard let deadline else { return }
        remaining = max(0, deadline.timeIntervalSince(now))
        if remaining == 0 { self.deadline = nil }
    }
    mutating func toggle(now: Date) {
        update(now: now)
        if running { deadline = nil }
        else {
            if remaining == 0 { remaining = duration }
            hasStarted = true
            deadline = now.addingTimeInterval(remaining)
        }
    }
    mutating func reset(mode: FocusMode? = nil) {
        if let mode { self.mode = mode; duration = TimeInterval(mode.minutes * 60) }
        remaining = duration; deadline = nil; hasStarted = false
    }
    var text: String { Self.format(remaining) }
    static func format(_ value: TimeInterval) -> String {
        let seconds = Int(ceil(max(0, value)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
    /// Remaining fraction, as drawn by the Mac app's ring.
    var progress: Double { duration > 0 ? min(1, max(0, remaining / duration)) : 0 }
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

    @Published private(set) var countdown = FocusCountdown()
    @Published private(set) var completedPomodoros: [CompletedPomodoro] = []
    @Published private(set) var cancelledPomodoros: [CancelledPomodoro] = []
    @Published private(set) var lastCompletedMode: FocusMode?
    @Published private(set) var soundPlaying = false
    @Published private(set) var soundLoading = false
    @Published private(set) var error: String?
    @Published private(set) var notificationsDenied = false
    @Published var preset: FocusSoundPreset {
        didSet { defaults.set(preset.rawValue, forKey: Keys.preset) }
    }
    @Published var volume: Double {
        didSet { audio.setVolume(volume); defaults.set(volume, forKey: Keys.volume) }
    }
    @Published var tone: Double {
        didSet { audio.setTone(tone, preset: preset); defaults.set(tone, forKey: Keys.tone) }
    }
    @Published var mixWithOthers: Bool {
        didSet {
            defaults.set(mixWithOthers, forKey: Keys.mix)
            audio.mixWithOthers = mixWithOthers
            if soundPlaying { try? audio.activateSession() }
            mediaControls?.update()
        }
    }

    private enum Keys {
        static let completed = "SunshineCompletedPomodoros.v1"
        static let cancelled = "SunshineCancelledPomodoros.v1"
        static let countdown = "SunshineFocusCountdown.v1"
        static let lastMode = "SunshineFocusLastCompletedMode.v1"
        static let preset = "focusSoundPreset"
        static let volume = "focusSoundVolume"
        static let tone = "focusSoundTone"
        static let mix = "focusSoundMixWithOthers"
    }
    private static let notificationID = "sunshine.focus.timer"

    private let defaults: UserDefaults
    private let audio = FocusAudio()
    private var mediaControls: FocusMediaControls?
    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []
    private var resumeAfterInterruption = false
    private var lastNowPlayingMinute = -1

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preset = FocusSoundPreset(rawValue: defaults.string(forKey: Keys.preset) ?? "") ?? .mountainStream
        volume = defaults.object(forKey: Keys.volume) as? Double ?? 0.4
        tone = defaults.object(forKey: Keys.tone) as? Double ?? 0.45
        mixWithOthers = defaults.bool(forKey: Keys.mix)
        audio.mixWithOthers = mixWithOthers
        if let data = defaults.data(forKey: Keys.completed), let saved = try? JSONDecoder().decode([CompletedPomodoro].self, from: data) { completedPomodoros = saved }
        if let data = defaults.data(forKey: Keys.cancelled), let saved = try? JSONDecoder().decode([CancelledPomodoro].self, from: data) { cancelledPomodoros = saved }
        if let raw = defaults.string(forKey: Keys.lastMode) { lastCompletedMode = FocusMode(rawValue: raw) }
        if let data = defaults.data(forKey: Keys.countdown), let saved = try? JSONDecoder().decode(FocusCountdown.self, from: data) { countdown = saved }
        UNUserNotificationCenter.current().delegate = FocusNotificationDelegate.shared
        observeSystem()
        // A timer that finished while the app was closed is settled (and logged) now.
        updateCountdown(now: Date())
        if countdown.running { startTicker() }
    }

    // MARK: - Timer

    var completedToday: [CompletedPomodoro] { completedPomodoros.filter { Calendar.current.isDateInToday($0.endedAt) } }
    var cancelledToday: [CancelledPomodoro] { cancelledPomodoros.filter { Calendar.current.isDateInToday($0.endedAt) } }
    var focusMinutesToday: Int { completedToday.reduce(0) { $0 + $1.minutes } }

    /// What to start after a session completes: a break after focus (long after
    /// every fourth Pomodoro today), and focus after a break.
    var suggestedNextMode: FocusMode {
        guard countdown.state == .complete else { return countdown.mode }
        if countdown.mode == .focus {
            let count = completedToday.count
            return count > 0 && count % 4 == 0 ? .longBreak : .shortBreak
        }
        return .focus
    }

    func startTimer() {
        guard !countdown.running else { return }
        toggleTimer()
    }
    func toggleTimer() {
        updateCountdown(now: Date())
        countdown.toggle(now: Date())
        if countdown.running {
            startTicker()
            scheduleCompletionNotification()
        } else {
            stopTicker()
            cancelCompletionNotification()
        }
        persistCountdown()
        mediaControls?.update()
        Haptics.tap()
    }
    func resetTimer(mode: FocusMode? = nil) {
        // Settle an elapsed deadline first so a finished timer is never cancelled.
        updateCountdown(now: Date())
        if countdown.mode == .focus && countdown.hasStarted && countdown.remaining > 0 {
            cancelledPomodoros.append(CancelledPomodoro(id: UUID(), endedAt: Date(), elapsedSeconds: max(0, countdown.duration - countdown.remaining)))
            if let data = try? JSONEncoder().encode(cancelledPomodoros) { defaults.set(data, forKey: Keys.cancelled) }
        }
        countdown.reset(mode: mode)
        stopTicker()
        cancelCompletionNotification()
        persistCountdown()
        mediaControls?.update()
    }
    func select(_ mode: FocusMode) {
        guard mode != countdown.mode else {
            if countdown.state == .complete { resetTimer() }
            return
        }
        resetTimer(mode: mode)
        Haptics.tick()
    }
    /// True when resetting or switching modes would cancel real focus progress.
    var wouldCancelFocus: Bool {
        countdown.mode == .focus && countdown.hasStarted && countdown.remaining > 0 && countdown.duration - countdown.remaining >= 60
    }
    func startSuggested() {
        resetTimer(mode: suggestedNextMode)
        startTimer()
    }

    /// Re-reads the clock, e.g. when the app returns to the foreground.
    func refresh() {
        updateCountdown(now: Date())
        if countdown.running { startTicker() }
    }

    private func updateCountdown(now: Date) {
        var next = countdown
        let deadline = next.deadline
        next.update(now: now)
        let finished = deadline != nil && !next.running && next.remaining == 0
        // Publish at most once per displayed second.
        if next.text != countdown.text || next.running != countdown.running || finished { countdown = next }
        guard finished, let deadline else { return }
        if next.mode == .focus { logCompletion(at: deadline, minutes: next.mode.minutes) }
        lastCompletedMode = next.mode
        defaults.set(next.mode.rawValue, forKey: Keys.lastMode)
        stopTicker()
        persistCountdown()
        mediaControls?.update()
        if UIApplication.shared.applicationState == .active { Haptics.success() }
    }
    private func logCompletion(at date: Date, minutes: Int) {
        completedPomodoros.append(CompletedPomodoro(id: UUID(), endedAt: date, minutes: minutes))
        if let data = try? JSONEncoder().encode(completedPomodoros) { defaults.set(data, forKey: Keys.completed) }
    }
    private func persistCountdown() {
        if let data = try? JSONEncoder().encode(countdown) { defaults.set(data, forKey: Keys.countdown) }
    }
    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateCountdown(now: Date())
                if !self.countdown.running { self.stopTicker() }
                let minute = Int(ceil(self.countdown.remaining / 60))
                if minute != self.lastNowPlayingMinute { self.lastNowPlayingMinute = minute; self.mediaControls?.update() }
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }
    private func stopTicker() { ticker?.invalidate(); ticker = nil }

    // MARK: - Notifications

    /// Asks for permission the first time a timer starts, then schedules the alert.
    private func scheduleCompletionNotification() {
        let mode = countdown.mode
        guard countdown.remaining > 1 else { return }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
                status = granted ? .authorized : .denied
            }
            notificationsDenied = status == .denied
            // The timer may have been paused or changed while permission was pending.
            guard status != .denied, countdown.running, countdown.mode == mode, let deadline = countdown.deadline else { return }
            addNotification(remaining: deadline.timeIntervalSinceNow, mode: mode)
        }
    }
    private func addNotification(remaining: TimeInterval, mode: FocusMode) {
        guard remaining > 1 else { return }
        let content = UNMutableNotificationContent()
        switch mode {
        case .focus:
            content.title = "Focus session complete 🍅"
            content.body = "\(mode.minutes) minutes of focus. Time for a break."
        case .shortBreak, .longBreak:
            content.title = "Break’s over"
            content.body = "Ready for another focus session?"
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: remaining, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }
    private func cancelCompletionNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
    }
    func refreshNotificationStatus() {
        Task { @MainActor in
            notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
    }

    // MARK: - Sound

    func toggleSound() {
        if soundPlaying || soundLoading { pauseSound() } else { playSound() }
    }
    func playSound() {
        soundLoading = true
        error = nil
        let preset = self.preset
        Task { @MainActor in
            do {
                try await audio.play(preset: preset, tone: tone, volume: volume)
                guard audio.wantsPlayback else { return }
                soundPlaying = true
                soundLoading = false
                if mediaControls == nil { mediaControls = FocusMediaControls(session: self) }
                mediaControls?.update()
            } catch {
                soundLoading = false
                soundPlaying = false
                self.error = "Couldn’t play sound. Check your audio output and try again."
                mediaControls?.update()
            }
        }
    }
    func pauseSound() {
        audio.pause()
        soundPlaying = false
        soundLoading = false
        mediaControls?.update()
    }
    /// Choosing a track plays it, crossfading from the current one.
    func select(_ preset: FocusSoundPreset) {
        let changed = preset != self.preset
        self.preset = preset
        Haptics.tick()
        if changed || !soundPlaying { playSound() }
    }
    func stepPreset(_ offset: Int) { select(preset.stepping(offset)) }

    // MARK: - System events

    private func observeSystem() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            Task { @MainActor in self?.handleInterruption(type, options: options) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor in
                // Unplugging headphones pauses, as in other audio apps.
                if reason == .oldDeviceUnavailable, self?.soundPlaying == true { self?.pauseSound() }
            }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.audio.restartIfWanted() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let wasPlaying = self.soundPlaying
                self.audio.reset()
                self.soundPlaying = false
                if wasPlaying { self.playSound() }
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh(); self?.refreshNotificationStatus() }
        })
    }
    private func handleInterruption(_ type: AVAudioSession.InterruptionType?, options: AVAudioSession.InterruptionOptions) {
        switch type {
        case .began:
            resumeAfterInterruption = soundPlaying
            if soundPlaying {
                audio.engineWasStopped()
                audio.pause()
                soundPlaying = false
                mediaControls?.update()
            }
        case .ended:
            if resumeAfterInterruption && options.contains(.shouldResume) { playSound() }
            resumeAfterInterruption = false
        default: break
        }
    }
}

/// Lock Screen and Control Center controls. Registers only after Focus audio is
/// first played, so opening the calendar never takes over another player's controls.
@MainActor final class FocusMediaControls {
    private weak var session: FocusSession?
    private var targets: [(MPRemoteCommand, Any)] = []
    private static let artwork: MPMediaItemArtwork = {
        let size = CGSize(width: 600, height: 600)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(red: 1, green: 0.78, blue: 0.32, alpha: 1).cgColor, SunshinePalette.sun.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let configuration = UIImage.SymbolConfiguration(pointSize: 250, weight: .regular)
            if let symbol = UIImage(systemName: "sun.max.fill", withConfiguration: configuration)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let symbolSize = symbol.size
                symbol.draw(in: CGRect(x: (size.width - symbolSize.width) / 2, y: (size.height - symbolSize.height) / 2, width: symbolSize.width, height: symbolSize.height))
            }
        }
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }()

    init(session: FocusSession) {
        self.session = session
        let commands = MPRemoteCommandCenter.shared()
        bind(commands.togglePlayPauseCommand) { $0.toggleSound() }
        bind(commands.playCommand) { if !$0.soundPlaying { $0.playSound() } }
        bind(commands.pauseCommand) { if $0.soundPlaying { $0.pauseSound() } }
        bind(commands.stopCommand) { if $0.soundPlaying { $0.pauseSound() } }
        bind(commands.nextTrackCommand) { $0.stepPreset(1) }
        bind(commands.previousTrackCommand) { $0.stepPreset(-1) }
    }
    private func bind(_ command: MPRemoteCommand, action: @escaping @MainActor (FocusSession) -> Void) {
        command.isEnabled = true
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let session = self?.session else { return }
                action(session)
            }
            return .success
        }
        targets.append((command, target))
    }
    func update() {
        guard let session else { return }
        let countdown = session.countdown
        let status: String
        switch countdown.state {
        case .running:
            let minutes = Int(ceil(countdown.remaining / 60))
            status = "\(countdown.mode.title) · \(minutes) min left"
        case .paused: status = "\(countdown.mode.title) paused · \(countdown.text) left"
        case .complete: status = "\(countdown.mode.title) complete"
        case .ready: status = "Sunshine Focus"
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: session.preset.rawValue,
            MPMediaItemPropertyArtist: status,
            MPMediaItemPropertyAlbumTitle: "Sunshine Calendar",
            MPMediaItemPropertyArtwork: Self.artwork,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: session.soundPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: true
        ]
        center.playbackState = session.soundPlaying ? .playing : .paused
    }
    deinit {
        for (command, target) in targets { command.removeTarget(target) }
    }
}

/// Shows Focus alerts while the app is open, and routes taps back to the Focus sheet.
final class FocusNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = FocusNotificationDelegate()
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.identifier.hasPrefix("sunshine.focus") {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .openFocusSheet, object: nil) }
        }
        completionHandler()
    }
}
