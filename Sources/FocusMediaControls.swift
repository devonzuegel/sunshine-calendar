import MediaPlayer

/// Registers only after Focus audio is first played, so launching a calendar
/// does not take the media keys away from another player.
@MainActor final class FocusMediaControls {
    private weak var session: FocusSession?
    private var targets: [(MPRemoteCommand, Any)] = []
    init(session: FocusSession) {
        self.session = session
        let commands = MPRemoteCommandCenter.shared()
        bind(commands.togglePlayPauseCommand,action:.toggle)
        bind(commands.playCommand,action:.play)
        bind(commands.pauseCommand,action:.pause)
        bind(commands.stopCommand,action:.pause)
    }
    enum Action { case toggle, play, pause }
    private func bind(_ command: MPRemoteCommand, action: Action) {
        command.isEnabled = true
        let target = command.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.handle(action) }
            return .success
        }
        targets.append((command,target))
    }
    func handle(_ action: Action) {
        guard let session else { return }
        switch action {
        case .toggle: session.toggleSound()
        case .play: if !session.soundPlaying { session.toggleSound() }
        case .pause: if session.soundPlaying { session.toggleSound() }
        }
    }
    func update() {
        guard let session else { return }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: session.preset.rawValue,
            MPMediaItemPropertyArtist: "Sunshine Calendar · Focus",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: session.soundPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: true
        ]
        center.playbackState = session.soundPlaying ? .playing : .paused
    }
    deinit { for (command,target) in targets { command.removeTarget(target) } }
}
