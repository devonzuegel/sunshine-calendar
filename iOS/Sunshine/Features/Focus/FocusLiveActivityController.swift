import ActivityKit
import Combine
import Foundation

/// Mirrors the Pomodoro timer as a Live Activity on the Lock Screen and in the
/// Dynamic Island, like the Mac app's menu-bar timer.
@MainActor final class FocusLiveActivityController {
    static let shared = FocusLiveActivityController()
    private var cancellables: Set<AnyCancellable> = []
    private var activity: Activity<FocusActivityAttributes>?
    private var lastState: FocusActivityAttributes.ContentState?

    func start() {
        guard cancellables.isEmpty else { return }
        activity = Activity<FocusActivityAttributes>.activities.first
        let session = FocusSession.shared
        session.$countdown
            .combineLatest(session.$preset, session.$soundPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] countdown, preset, playing in
                self?.sync(countdown, sound: playing ? preset.rawValue : nil)
            }
            .store(in: &cancellables)
    }

    private func sync(_ countdown: FocusCountdown, sound: String?) {
        switch countdown.state {
        case .ready, .complete:
            end(immediately: countdown.state == .ready)
        case .running, .paused:
            // While running, the deadline drives the countdown on the Lock Screen,
            // so per-second ticks don't need updates.
            let state = FocusActivityAttributes.ContentState(
                mode: countdown.mode.rawValue, title: countdown.mode.title,
                endDate: countdown.deadline,
                remaining: countdown.running ? countdown.duration : countdown.remaining.rounded(),
                duration: countdown.duration, sound: sound)
            guard state != lastState else { return }
            lastState = state
            let content = ActivityContent(state: state, staleDate: countdown.deadline?.addingTimeInterval(60))
            if let activity, activity.activityState == .active || activity.activityState == .stale {
                Task { await activity.update(content) }
            } else {
                guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
                activity = try? Activity.request(attributes: FocusActivityAttributes(), content: content, pushType: nil)
            }
        }
    }

    private func end(immediately: Bool) {
        lastState = nil
        guard let activity else { return }
        self.activity = nil
        Task {
            let final = activity.content
            await activity.end(final, dismissalPolicy: immediately ? .immediate : .after(Date().addingTimeInterval(60)))
        }
    }
}
