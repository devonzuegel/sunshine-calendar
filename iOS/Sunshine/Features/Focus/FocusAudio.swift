import AVFoundation
import Foundation

// Ported from the Mac app's FocusAudio.swift. Native playback loops bundled
// public-domain / CC0 recordings with a crossfaded seam and EQ presets.

enum FocusSoundPreset: String, CaseIterable, Identifiable, Codable {
    case rain = "Gentle rain", roof = "Sheltered rain", white = "Bright rain", pink = "Soft rain", brown = "Deep rain"
    case scottishStream = "Gentle Scottish stream"
    case rainforestStream = "Rainforest stream"
    case distantStream = "Distant stream"
    case smallStream = "Small stream ambience"
    case mountainStream = "Bubbling mountain stream"

    enum Group: String, CaseIterable, Identifiable {
        case rain = "Rain", water = "Flowing water"
        var id: String { rawValue }
        var symbol: String { self == .rain ? "cloud.rain" : "water.waves" }
        var presets: [FocusSoundPreset] { FocusSoundPreset.allCases.filter { $0.group == self } }
    }

    var id: String { rawValue }
    var group: Group { isStream ? .water : .rain }
    func stepping(_ offset: Int) -> Self {
        let tracks = Self.allCases
        let index = tracks.firstIndex(of: self) ?? 0
        return tracks[((index + offset) % tracks.count + tracks.count) % tracks.count]
    }
    var resourceName: String {
        switch self {
        case .scottishStream: return "ScottishStream"
        case .rainforestStream: return "RainforestStream"
        case .distantStream: return "DistantStream"
        case .smallStream: return "SmallStream"
        case .mountainStream: return "MountainStream"
        default: return "Rain"
        }
    }
    var isStream: Bool { resourceName != "Rain" }
    var resourceExtension: String { isStream ? "m4a" : "wav" }
    /// The rain presets share one recording; these describe their EQ character.
    var detail: String? {
        switch self {
        case .rain: return "Balanced"
        case .roof: return "Muffled, as if under shelter"
        case .white: return "Crisp, brighter highs"
        case .pink: return "Mellow, softened highs"
        case .brown: return "Deep, low rumble"
        default: return nil
        }
    }
}

/// Sample-rate gain ramp. Retargeting starts at the current gain, including
/// during an unfinished fade, so rapid toggles never jump to an endpoint.
struct FocusGainRamp {
    private(set) var value: Float = 0
    private var origin: Float = 0
    private var target: Float = 0
    private var length = 1
    private var elapsed = 1
    mutating func retarget(_ target: Float, seconds: Double, sampleRate: Double) {
        origin = value; self.target = min(1, max(0, target))
        length = max(1, Int(seconds * sampleRate)); elapsed = 0
    }
    mutating func next() -> Float {
        guard elapsed < length else { return value }
        elapsed += 1
        let t = Float(elapsed) / Float(length)
        let eased = t * t * (3 - 2 * t)
        value = origin + (target - origin) * eased
        return value
    }
}

/// Main-thread commands are copied once per render block. The render thread
/// never waits for a lock; if a command is being written it uses the last one.
final class FocusAudioRenderState {
    struct Command { var gain: Float = 0; var seconds: Double = 0.22; var revision: UInt64 = 0 }
    private let lock = NSLock()
    private var command = Command()
    private var cached = Command()
    private var revision: UInt64 = 0
    private var ramp = FocusGainRamp()
    private(set) var position = 0
    let buffer: AVAudioPCMBuffer
    init(buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func setGain(_ gain: Float, seconds: Double) {
        lock.lock()
        command.gain = gain; command.seconds = seconds; command.revision &+= 1
        lock.unlock()
    }
    func render(count: Int, buffers: UnsafeMutableAudioBufferListPointer) {
        if lock.try() { cached = command; lock.unlock() }
        if cached.revision != revision {
            ramp.retarget(cached.gain, seconds: cached.seconds, sampleRate: buffer.format.sampleRate)
            revision = cached.revision
        }
        let data = buffer.floatChannelData!
        let channels = Int(buffer.format.channelCount)
        let length = max(1, Int(buffer.frameLength))
        for frame in 0..<count {
            let gain = ramp.next()
            for (channel, output) in buffers.enumerated() {
                output.mData?.assumingMemoryBound(to: Float.self)[frame] = data[min(channel, channels - 1)][position] * gain
            }
            // Hold the exact source position once the fade has reached silence.
            if gain > 0 { position = (position + 1) % length }
        }
    }
}

@MainActor final class FocusAudio {
    private final class Player {
        let engine: AVAudioEngine
        let state: FocusAudioRenderState
        let equalizer: AVAudioUnitEQ
        let resource: String
        init(engine: AVAudioEngine, state: FocusAudioRenderState, equalizer: AVAudioUnitEQ, resource: String) {
            self.engine = engine; self.state = state; self.equalizer = equalizer; self.resource = resource
        }
    }
    private var player: Player?
    private var fading: [Player] = []
    private var loops: [String: AVAudioPCMBuffer] = [:]
    private var desiredVolume: Float = 0.4
    private var request = UUID()
    private var pauseWork: DispatchWorkItem?
    private(set) var wantsPlayback = false
    var mixWithOthers = false

    /// Reads the recording once and crossfades its tail into its head so the
    /// loop has no seam. Works in place to keep only one copy in memory.
    nonisolated static func makeLoop(url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0, file.length < 10_000_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "FocusAudio", code: 2)
        }
        try file.read(into: buffer)
        let count = Int(buffer.frameLength)
        let fade = min(Int(file.processingFormat.sampleRate * 2), count / 4)
        guard fade > 0, let data = buffer.floatChannelData else { throw NSError(domain: "FocusAudio", code: 3) }
        let outputCount = count - fade
        for channel in 0..<Int(buffer.format.channelCount) {
            let samples = data[channel]
            let head = Array(UnsafeBufferPointer(start: samples, count: fade))
            for i in 0..<outputCount {
                let index = i + fade
                if index >= count - fade {
                    let offset = index - (count - fade)
                    let mix = Float(offset) / Float(fade)
                    samples[i] = samples[index] * (1 - mix) + head[offset] * mix
                } else {
                    samples[i] = samples[index]
                }
            }
        }
        buffer.frameLength = AVAudioFrameCount(outputCount)
        return buffer
    }

    func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: mixWithOthers ? [.mixWithOthers] : [])
        try session.setActive(true)
    }
    private func deactivateSessionIfIdle() {
        guard !wantsPlayback, fading.isEmpty, player?.engine.isRunning != true else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Starts or resumes a preset. Switching recordings crossfades between them.
    func play(preset: FocusSoundPreset, tone: Double, volume: Double) async throws {
        pauseWork?.cancel(); pauseWork = nil
        desiredVolume = Float(min(1, max(0, volume)))
        wantsPlayback = true
        let token = UUID(); request = token
        try activateSession()
        if let player, player.resource == preset.resourceName {
            configure(player.equalizer, preset: preset, tone: tone)
            if !player.engine.isRunning {
                player.engine.prepare()
                try player.engine.start()
            }
            player.state.setGain(desiredVolume, seconds: 0.25)
            return
        }
        let loop: AVAudioPCMBuffer
        if let cached = loops[preset.resourceName] { loop = cached }
        else {
            guard let url = Bundle.main.url(forResource: preset.resourceName, withExtension: preset.resourceExtension, subdirectory: "FocusAudio") else {
                throw NSError(domain: "FocusAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "The recording isn’t in this build."])
            }
            loop = try await Task.detached(priority: .userInitiated) { try FocusAudio.makeLoop(url: url) }.value
            // A newer request (another track, or pause) wins.
            guard request == token, wantsPlayback else { return }
            loops[preset.resourceName] = loop
        }
        let engine = AVAudioEngine()
        let state = FocusAudioRenderState(buffer: loop)
        let source = AVAudioSourceNode(format: loop.format) { _, _, frames, list in
            state.render(count: Int(frames), buffers: UnsafeMutableAudioBufferListPointer(list))
            return noErr
        }
        let equalizer = AVAudioUnitEQ(numberOfBands: 3)
        engine.attach(source); engine.attach(equalizer)
        engine.connect(source, to: equalizer, format: loop.format)
        engine.connect(equalizer, to: engine.mainMixerNode, format: loop.format)
        configure(equalizer, preset: preset, tone: tone)
        engine.prepare()
        try engine.start()
        let next = Player(engine: engine, state: state, equalizer: equalizer, resource: preset.resourceName)
        if let previous = player { crossfadeOut(previous) }
        player = next
        state.setGain(desiredVolume, seconds: fading.isEmpty ? 0.25 : 0.6)
    }

    private func crossfadeOut(_ previous: Player) {
        fading.append(previous)
        previous.state.setGain(0, seconds: 0.6)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            previous.engine.stop()
            self.fading.removeAll { $0 === previous }
            // Keep only the recording that is playing; streams decode to ~30 MB.
            if self.player?.resource != previous.resource { self.loops.removeValue(forKey: previous.resource) }
            self.deactivateSessionIfIdle()
        }
    }

    private func configure(_ equalizer: AVAudioUnitEQ, preset: FocusSoundPreset, tone: Double) {
        let tilt = Float((min(1, max(0, tone)) - (preset.isStream ? 0.45 : 0.5)) * 16)
        let low: Float, high: Float
        switch preset {
        case .rain: low = 0; high = -2
        case .roof: low = 5; high = -10
        case .white: low = -4; high = 3
        case .pink: low = 2; high = -6
        case .brown: low = 7; high = -16
        case .scottishStream, .rainforestStream, .distantStream, .smallStream, .mountainStream: low = 0; high = 0
        }
        let bands = equalizer.bands
        bands[0].filterType = .lowShelf; bands[0].frequency = 300; bands[0].gain = low - tilt / 2
        bands[1].filterType = .highShelf; bands[1].frequency = 2500; bands[1].gain = high + tilt
        bands[2].filterType = .highPass; bands[2].frequency = 45; bands[2].bandwidth = 0.5
        for band in bands { band.bypass = false }
        equalizer.globalGain = preset.isStream ? 0 : -8
    }

    func setTone(_ tone: Double, preset: FocusSoundPreset) {
        guard let player, player.resource == preset.resourceName else { return }
        configure(player.equalizer, preset: preset, tone: tone)
    }

    func setVolume(_ value: Double) {
        desiredVolume = Float(min(1, max(0, value)))
        if wantsPlayback { player?.state.setGain(desiredVolume, seconds: 0.05) }
    }

    /// Fades out, then pauses the engine (keeping the loop position) and
    /// releases the audio session so other apps can resume.
    func pause() {
        wantsPlayback = false
        request = UUID()
        player?.state.setGain(0, seconds: 0.18)
        pauseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.wantsPlayback else { return }
            self.player?.engine.pause()
            self.deactivateSessionIfIdle()
        }
        pauseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// The system stopped the engine (interruption, route or configuration change).
    func engineWasStopped() {
        pauseWork?.cancel(); pauseWork = nil
        player?.state.setGain(0, seconds: 0.01)
    }

    /// Restarts after a configuration change, if playback is still wanted.
    func restartIfWanted() {
        guard wantsPlayback, let player else { return }
        do {
            try activateSession()
            if !player.engine.isRunning { player.engine.prepare(); try player.engine.start() }
            player.state.setGain(desiredVolume, seconds: 0.25)
        } catch {
            wantsPlayback = false
        }
    }

    /// Drops every engine, e.g. after the media services were reset.
    func reset() {
        pauseWork?.cancel(); pauseWork = nil
        player?.engine.stop(); player = nil
        for item in fading { item.engine.stop() }
        fading = []
        wantsPlayback = false
    }
}
