import AVFoundation

// Native playback uses a bundled public-domain rain recording with EQ presets.
enum FocusSoundPreset: String, CaseIterable, Identifiable {
    case rain = "Gentle rain", roof = "Sheltered rain", white = "Bright rain", pink = "Soft rain", brown = "Deep rain"
    case scottishStream = "Gentle Scottish stream"
    case rainforestStream = "Rainforest stream"
    case distantStream = "Distant stream"
    case smallStream = "Small stream ambience"
    case mountainStream = "Bubbling mountain stream"
    var id: String { rawValue }
    func stepping(_ offset: Int) -> Self {
        let tracks = Self.allCases
        let index = tracks.firstIndex(of:self) ?? 0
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
        origin = value; self.target = min(1,max(0,target))
        length = max(1,Int(seconds * sampleRate)); elapsed = 0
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
            ramp.retarget(cached.gain,seconds:cached.seconds,sampleRate:buffer.format.sampleRate)
            revision = cached.revision
        }
        let data = buffer.floatChannelData!
        let channels = Int(buffer.format.channelCount)
        for frame in 0..<count {
            let gain = ramp.next()
            for (channel, output) in buffers.enumerated() {
                output.mData?.assumingMemoryBound(to:Float.self)[frame] = data[min(channel,channels-1)][position] * gain
            }
            // Hold the exact source position once the fade has reached silence.
            if gain > 0 { position = (position + 1) % Int(buffer.frameLength) }
        }
    }
}

@MainActor final class FocusAudio {
    private var engine: AVAudioEngine?
    private var renderState: FocusAudioRenderState?
    private var desiredVolume: Float = 0.4
    private var wantsPlayback = false
    private var equalizer: AVAudioUnitEQ?
    private var loop: AVAudioPCMBuffer?
    private(set) var loadedResource: String?
    static func makeLoop(url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading:url)
        guard file.length > 0, file.length < 10_000_000,
              let source = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length)) else {
            throw NSError(domain:"FocusAudio",code:2)
        }
        try file.read(into:source)
        let count = Int(source.frameLength)
        let fade = min(Int(file.processingFormat.sampleRate * 2), count / 4)
        guard fade > 0, let data = source.floatChannelData,
              let output = AVAudioPCMBuffer(pcmFormat:source.format,frameCapacity:AVAudioFrameCount(count - fade)),
              let dest = output.floatChannelData else { throw NSError(domain:"FocusAudio",code:3) }
        output.frameLength = output.frameCapacity
        for channel in 0..<Int(source.format.channelCount) {
            for i in 0..<Int(output.frameLength) {
                let index = i + fade
                if index >= count - fade {
                    let offset = index - (count - fade)
                    let mix = Float(offset) / Float(fade)
                    dest[channel][i] = data[channel][index] * (1 - mix) + data[channel][offset] * mix
                } else { dest[channel][i] = data[channel][index] }
            }
        }
        return output
    }
    func start(preset: FocusSoundPreset, tone: Double, volume: Double) throws {
        if engine?.isRunning == true, loadedResource == preset.resourceName {
            configure(preset:preset,tone:tone)
            desiredVolume = Float(min(1,max(0,volume))); wantsPlayback = true
            renderState?.setGain(desiredVolume,seconds:0.22)
            return
        }
        stop()
        if loop == nil || loadedResource != preset.resourceName {
            guard let url = Bundle.main.url(forResource:preset.resourceName,withExtension:preset.resourceExtension,subdirectory:"FocusAudio") else {
                throw NSError(domain:"FocusAudio",code:1)
            }
            loop = try Self.makeLoop(url:url)
            loadedResource = preset.resourceName
        }
        guard let loop else { throw NSError(domain:"FocusAudio",code:4) }
        let engine = AVAudioEngine()
        let state = FocusAudioRenderState(buffer:loop)
        let source = AVAudioSourceNode(format:loop.format) { _,_,frames,list in
            state.render(count:Int(frames),buffers:UnsafeMutableAudioBufferListPointer(list))
            return noErr
        }
        let eq = AVAudioUnitEQ(numberOfBands:3)
        engine.attach(source); engine.attach(eq)
        engine.connect(source,to:eq,format:loop.format)
        engine.connect(eq,to:engine.mainMixerNode,format:loop.format)
        self.engine = engine; renderState = state; equalizer = eq
        desiredVolume = Float(min(1,max(0,volume))); wantsPlayback = true
        configure(preset:preset,tone:tone)
        state.setGain(desiredVolume,seconds:0.22)
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
    }
    private func configure(preset: FocusSoundPreset,tone: Double) {
        guard let eq = equalizer else { return }
        let tilt = Float((min(1,max(0,tone)) - (preset.isStream ? 0.45 : 0.5)) * 16)
        let low: Float, high: Float
        switch preset {
        case .rain: low = 0; high = -2
        case .roof: low = 5; high = -10
        case .white: low = -4; high = 3
        case .pink: low = 2; high = -6
        case .brown: low = 7; high = -16
        case .scottishStream, .rainforestStream, .distantStream, .smallStream, .mountainStream: low = 0; high = 0
        }
        eq.bands[0].filterType = .lowShelf; eq.bands[0].frequency = 300; eq.bands[0].gain = low - tilt / 2
        eq.bands[1].filterType = .highShelf; eq.bands[1].frequency = 2500; eq.bands[1].gain = high + tilt
        eq.bands[2].filterType = .highPass; eq.bands[2].frequency = 45; eq.bands[2].bandwidth = 0.5
        for band in eq.bands { band.bypass = false }
        eq.globalGain = preset.isStream ? 0 : -8
    }
    func setVolume(_ value: Double) {
        desiredVolume = Float(min(1,max(0,value)))
        if wantsPlayback { renderState?.setGain(desiredVolume,seconds:0.04) }
    }
    func pause() {
        wantsPlayback = false
        renderState?.setGain(0,seconds:0.14)
    }
    func stop() {
        engine?.stop(); engine = nil; renderState = nil; equalizer = nil; wantsPlayback = false
    }
}
