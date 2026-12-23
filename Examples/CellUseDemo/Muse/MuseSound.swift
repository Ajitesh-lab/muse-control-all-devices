@preconcurrency import AVFoundation

/// How loud it is right now, for the moving bars. Read while drawing, so it is not observed.
@MainActor final class MuseMeter {
    private var target = 0.0, shown = 0.0

    func hear(_ level: Double) { target = max(level, target * 0.6) }
    func rest() { target = 0 }
    /// Rises fast and falls slowly, like a voice.
    func next() -> Double {
        shown += (target - shown) * (target > shown ? 0.45 : 0.12)
        target *= 0.94
        return shown
    }
}

#if os(iOS)
/// The one place that decides how Skydive uses the iPhone's sound. Two places would switch each other's microphone off.
@MainActor enum MuseAudioSession {
    static var isTalking = false

    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        // Mixing lets music or a video start without ending the call.
        if isTalking {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        } else {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try session.setActive(true)
    }
}
#endif

/// The microphone and the speaker for a call. Echo cancellation lets the user talk over Muse.
@MainActor final class MuseSound {
    struct Failure: Error { let message: String }

    /// 40 ms of 24 kHz sound from the microphone.
    var onFrame: ((Data) -> Void)?
    var onPlaying: ((Bool) -> Void)?
    /// The user started talking while Muse was.
    var onInterrupt: (() -> Void)?
    var onTrouble: ((String) -> Void)?
    let meter = MuseMeter()
    private(set) var isPlaying = false { didSet { if isPlaying != oldValue { onPlaying?(isPlaying) } } }

    private nonisolated static let rate = Double(MuseCallRules.sampleRate)
    /// A short cushion, so a brief network delay does not chop up Muse's voice.
    private static let cushion = 0.09
    /// Without echo cancellation, the microphone rests this long after Muse was last heard.
    private static let echoTail = 0.25
    /// What was said just before the interruption was noticed, so Muse does not miss the first word.
    private static let recentFrames = 14
    private static let upgrades = [0.8, 2, 5]
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var frames: Task<Void, Never>?
    private var changes: (any NSObjectProtocol)?
    private var interruptions = [any NSObjectProtocol]()
    private var cancelsEcho = false
    private var ear = MuseEar()
    private var recent = [Data]()
    private var upgrade: Task<Void, Never>?
    private var report = MuseSoundReport()
    private var waiting = 0, generation = 0, lastHeard = Date.distantPast

    func start() throws(Failure) {
        close()
        #if os(iOS)
        MuseAudioSession.isTalking = true
        do { try MuseAudioSession.activate() } catch { throw Failure(message: "Another app is using the microphone. End that call and try again.") }
        watchInterruptions()
        #endif
        do { try open(cancelEcho: true) } catch {
            close()
            report.echoProblem = "\((error as NSError).domain) \((error as NSError).code)"
            // Some microphones and speakers cannot be combined for it.
            do { try open(cancelEcho: false) } catch {
                close()
                throw error as? Failure ?? Failure(message: "The microphone could not be started. Check it in Settings and try again.")
            }
        }
        report.cancelsEcho = cancelsEcho
        report.usesHeadphones = Self.usesHeadphones
        #if os(iOS)
        if !cancelsEcho { retryEcho() }
        #endif
    }

    /// Echo cancellation can fail while the iPhone is still switching its sound over. Without it Muse is hard to interrupt.
    private func retryEcho() {
        guard upgrade == nil else { return }
        upgrade = Task { [weak self] in
            for delay in Self.upgrades {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                while self?.isPlaying == true { do { try await Task.sleep(for: .seconds(0.2)) } catch { return } }
                guard let self, self.engine != nil else { return }
                do throws(Failure) { try self.start() } catch { self.onTrouble?(error.message); return }
                if self.cancelsEcho { break }
            }
            self?.upgrade = nil
        }
    }

    /// Muse's voice cannot come back through the microphone.
    private static var usesHeadphones: Bool {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        return !outputs.isEmpty && outputs.allSatisfy { [.headphones, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE].contains($0) }
        #else
        return false
        #endif
    }

    /// Muse heard nobody after an interruption.
    func wasNoise() { ear.wasWrong(); report.noises += 1 }

    func stop() {
        upgrade?.cancel(); upgrade = nil
        if engine != nil { report.save() }
        report = MuseSoundReport()
        ear = MuseEar()
        close()
        meter.rest()
        #if os(iOS)
        interruptions.forEach(NotificationCenter.default.removeObserver)
        interruptions = []
        guard MuseAudioSession.isTalking else { return }
        MuseAudioSession.isTalking = false
        // This fails during a phone call. The keep-alive sound tries again after it.
        try? MuseAudioSession.activate()
        #endif
    }

    #if os(iOS)
    /// A phone call or Siri takes the microphone. iOS may not give it back in the background, so say so.
    private func watchInterruptions() {
        guard interruptions.isEmpty else { return }
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            interruptions.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard kind == nil || kind == AVAudioSession.InterruptionType.began.rawValue else { return }
                MainActor.assumeIsolated { self?.onTrouble?("A phone call or another app took the microphone.") }
            })
        }
    }
    #endif

    private func close() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        frames?.cancel(); frames = nil
        generation += 1
        waiting = 0
        recent = []
        engine?.inputNode.removeTap(onBus: 0)
        player?.stop()
        engine?.stop()
        engine = nil; player = nil
        isPlaying = false
    }

    private func open(cancelEcho: Bool) throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw Failure(message: "No microphone found. Connect your AirPods or a headset.") }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        self.engine = engine
        self.player = player
        let input = engine.inputNode
        if cancelEcho {
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
        }
        cancelsEcho = cancelEcho
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let tap = MuseMicrophone(from: format),
              let voice = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false) else {
            throw Failure(message: "The microphone is not ready. Reconnect it and try again.")
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: voice)
        let (sound, feed) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(150))
        Self.listen(input, format, tap, feed)
        engine.prepare()
        try engine.start()
        player.play()
        frames = Task { [weak self] in for await frame in sound { self?.hear(frame) } }
        changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reopen() }
        }
    }

    /// The sound system calls this on its own thread, so nothing here may belong to the main one.
    private nonisolated static func listen(_ input: AVAudioInputNode, _ format: AVAudioFormat, _ microphone: MuseMicrophone, _ feed: AsyncStream<Data>.Continuation) {
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.04), format: format) { buffer, _ in
            for frame in microphone.frames(buffer) { feed.yield(frame) }
        }
    }

    /// AirPods were put in or taken out.
    private var reopening: Task<Void, Never>?
    private func reopen() {
        reopening?.cancel()
        reopening = Task { [weak self] in
            // Several changes arrive together.
            do { try await Task.sleep(for: .seconds(0.4)) } catch { return }
            guard let self, let engine = self.engine, !engine.isRunning else { return }
            do throws(Failure) { try self.start() } catch { self.onTrouble?(error.message) }
        }
    }

    private func hear(_ frame: Data) {
        let level = Self.level(frame)
        if isPlaying {
            report.hear(level)
            if ear.hears(level) { heardOver(); if isPlaying { onFrame?(Data(count: frame.count)) } else { onFrame?(frame) }; return }
        } else { ear.rest() }
        let resting = !cancelsEcho && !Self.usesHeadphones && (isPlaying || Date().timeIntervalSince(lastHeard) < Self.echoTail)
        recent = resting ? Array((recent + [frame]).suffix(Self.recentFrames)) : []
        if !isPlaying { meter.hear(resting ? 0 : level) }
        // Quiet frames keep the call open and tell Muse that nobody is speaking.
        onFrame?(resting ? Data(count: frame.count) : frame)
    }

    /// Lets the user in. What the microphone held back goes to Muse first.
    private func heardOver() {
        report.interruptions += 1
        let missed = recent
        recent = []
        onInterrupt?()
        guard !isPlaying else { return }
        lastHeard = .distantPast
        missed.forEach { onFrame?($0) }
    }

    func play(_ sound: Data) {
        guard let player, let engine, engine.isRunning else { return }
        if waiting == 0, let pause = Self.buffer(Data(count: Int(Self.rate * Self.cushion) * 2)) { player.scheduleBuffer(pause, completionHandler: nil) }
        // Small pieces, so the bars follow the voice.
        let size = MuseCallRules.frameBytes
        for start in stride(from: 0, to: sound.count, by: size) {
            let piece = Data(sound.dropFirst(start).prefix(size)), level = Self.level(piece), turn = generation
            guard let buffer = Self.buffer(piece) else { continue }
            waiting += 1
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.played(level, turn) }
            }
        }
        if waiting > 0 { isPlaying = true }
    }

    private func played(_ level: Double, _ turn: Int) {
        guard turn == generation else { return }
        waiting -= 1
        meter.hear(level)
        lastHeard = Date()
        if waiting == 0 { isPlaying = false }
    }

    /// Silences Muse at once, because the user started talking.
    func flush() {
        generation += 1
        waiting = 0
        player?.stop()
        if engine?.isRunning == true { player?.play() }
        isPlaying = false
    }

    private static func buffer(_ sound: Data) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false), sound.count >= 2,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sound.count / 2)), let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = buffer.frameCapacity
        sound.withUnsafeBytes { bytes in
            for index in 0..<sound.count / 2 { samples[index] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768 }
        }
        return buffer
    }

    /// 0 for silence, about 1 for a loud voice.
    static func level(_ sound: Data) -> Double {
        guard sound.count >= 2 else { return 0 }
        let sum = sound.withUnsafeBytes { bytes in
            (0..<sound.count / 2).reduce(0.0) { total, index in
                let value = Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
                return total + value * value
            }
        }
        let decibels = 10 * log10(max(sum / Double(sound.count / 2), 1e-9))
        return min(max((decibels + 52) / 40, 0), 1)
    }
}

/// Numbers about the last call's sound, for finding out why Muse could not be interrupted. No sound and no words.
struct MuseSoundReport: Codable {
    var cancelsEcho = false, usesHeadphones = false
    var echoProblem = ""
    var interruptions = 0, noises = 0
    /// How loud the microphone was while Muse talked: how often each tenth from 0 to 1 came up.
    var levels = [Int](repeating: 0, count: 11)

    mutating func hear(_ level: Double) { levels[min(max(Int(level * 10), 0), 10)] += 1 }

    func save() {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: folder.appendingPathComponent("muse-sound.json"), options: .atomic)
    }
}

/// Turns whatever the microphone gives into the sound Muse expects. Used only from the microphone's own thread.
final class MuseMicrophone: @unchecked Sendable {
    private let converter: AVAudioConverter, mono: AVAudioFormat, target: AVAudioFormat
    private var rest = Data()

    init?(from format: AVAudioFormat) {
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(MuseCallRules.sampleRate), channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: mono, to: target) else { return nil }
        self.mono = mono; self.target = target; self.converter = converter
    }

    func frames(_ buffer: AVAudioPCMBuffer) -> [Data] {
        // With echo cancellation there can be many channels. The first one is the cleaned voice.
        guard buffer.frameLength > 0, let source = buffer.floatChannelData?[0], let single = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
              let copy = single.floatChannelData?[0] else { return [] }
        single.frameLength = buffer.frameLength
        for index in 0..<Int(buffer.frameLength) { copy[index] = source[index * buffer.stride] }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / mono.sampleRate) + 32
        guard let result = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return [] }
        nonisolated(unsafe) var next: AVAudioPCMBuffer? = single
        var problem: NSError?
        converter.convert(to: result, error: &problem) { _, status in
            defer { next = nil }
            status.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard problem == nil, let samples = result.int16ChannelData?[0] else { return [] }
        rest.append(Data(bytes: samples, count: Int(result.frameLength) * 2))
        var found = [Data]()
        while rest.count >= MuseCallRules.frameBytes {
            found.append(Data(rest.prefix(MuseCallRules.frameBytes)))
            rest = Data(rest.dropFirst(MuseCallRules.frameBytes))
        }
        return found
    }
}
