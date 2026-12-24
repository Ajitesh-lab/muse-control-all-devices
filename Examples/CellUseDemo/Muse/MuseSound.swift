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
        let isTalking = isTalking
        try MuseSoundQueue.shared.sync { try apply(isTalking: isTalking) }
    }

    /// Call this only on `MuseSoundQueue`.
    nonisolated static func apply(isTalking: Bool) throws {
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
    struct Failure: Error {
        let message: String
        static let notReady = Failure(message: "The microphone is not ready. Reconnect it and try again.")
    }

    /// 40 ms of 24 kHz sound from the microphone.
    var onFrame: ((Data) -> Void)?
    var onPlaying: ((Bool) -> Void)?
    /// The user started talking while Muse was.
    var onInterrupt: (() -> Void)?
    var onTrouble: ((String) -> Void)?
    let meter = MuseMeter()
    /// The call goes on, but Muse gets silence instead of the microphone.
    var isMuted = false
    private(set) var isPlaying = false { didSet { if isPlaying != oldValue { onPlaying?(isPlaying) } } }

    private nonisolated static let rate = Double(MuseCallRules.sampleRate)
    /// A short cushion, so a brief network delay does not chop up Muse's voice.
    private static let cushion = 0.09
    /// Without echo cancellation, the microphone rests this long after Muse was last heard.
    private static let echoTail = 0.25
    /// What was said just before the interruption was noticed, so Muse does not miss the first word.
    private static let recentFrames = 14
    /// Seconds before each try to open the microphone.
    private static let waits = [0, 0.3, 0.6, 1, 1.5, 2]
    /// The first tries use echo cancellation. Some microphones and speakers cannot be combined for it.
    #if os(iOS)
    private static let echoTries = 4
    #else
    private static let echoTries = 1
    #endif
    /// Several changes arrive together when the sound switches over.
    private static let settleDelay = 0.3
    /// Siri lets go of the microphone a moment after it starts a call.
    private static let siriTail = 10.0
    private static let notStarted = "The microphone could not be started. Check it in Settings and try again."
    /// Up to 10 seconds of Muse's voice, kept while the sound is switching over.
    private static let heldLimit = Int(rate) * 2 * 10
    private var engine: MuseEngine?
    private var frames: Task<Void, Never>?
    private var changes: (any NSObjectProtocol)?
    private var interruptions = [any NSObjectProtocol]()
    private var cancelsEcho = false
    private var ear = MuseEar()
    private var recent = [Data]()
    private var resuming: Task<Void, Never>?
    private var report = MuseSoundReport()
    private var held = Data()
    private var opening = 0, waiting = 0, generation = 0, lastHeard = Date.distantPast
    private var began = Date.distantPast

    /// Headphones need a moment to switch their microphone on. Until then iOS reports none, or refuses to start it.
    func start() async throws(Failure) {
        began = Date()
        try await reopen()
    }

    private func reopen() async throws(Failure) {
        close()
        opening += 1
        let turn = opening
        #if os(iOS)
        MuseAudioSession.isTalking = true
        watchInterruptions()
        #endif
        var problem = Failure(message: Self.notStarted)
        for (attempt, wait) in Self.waits.enumerated() {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            // Stopped, or started again, while waiting.
            guard turn == opening else { return }
            do throws(Failure) { try await open(cancelEcho: attempt < Self.echoTries, turn); break } catch { problem = error }
        }
        guard turn == opening else { return }
        guard engine != nil else {
            report.save()
            throw problem
        }
        report.cancelsEcho = cancelsEcho
        report.usesHeadphones = Self.usesHeadphones
        playHeld()
        // iOS may have switched the sound over in the meantime.
        keepRunning()
    }

    private func open(cancelEcho: Bool, _ turn: Int) async throws(Failure) {
        #if os(iOS)
        do { try await MuseSoundQueue.run { try MuseAudioSession.apply(isTalking: true) } } catch {
            report.note(error)
            throw Failure(message: "Another app is using the microphone. End that call and try again.")
        }
        guard turn == opening else { return }
        #endif
        guard AVCaptureDevice.default(for: .audio) != nil else { throw Failure(message: "No microphone found. Connect your AirPods or a headset.") }
        let (sound, feed) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(150))
        let next = MuseEngine(feed: feed)
        do { try await next.open(cancelEcho: cancelEcho) } catch {
            next.close()
            if turn == opening { report.note(error) }
            throw error as? Failure ?? Failure(message: Self.notStarted)
        }
        guard turn == opening else { next.close(); return }
        engine = next
        cancelsEcho = cancelEcho
        frames = Task { [weak self] in for await frame in sound { self?.hear(frame) } }
        changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: next.engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepRunning() }
        }
    }

    /// Headphones were put in or taken out, or iOS switched the sound over for the call.
    private func keepRunning() {
        resuming?.cancel()
        let turn = opening
        resuming = Task { [weak self] in
            for wait in [Self.settleDelay] + Self.waits.dropFirst() {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                guard let self, turn == self.opening, let engine = self.engine else { return }
                if engine.isRunning { return }
                self.dropPlaying()
                do {
                    try await engine.resume()
                    guard turn == self.opening else { return }
                    self.report.resumes += 1
                    self.report.usesHeadphones = Self.usesHeadphones
                    self.playHeld()
                    return
                } catch { if turn == self.opening { self.report.note(error) } }
            }
            // This one cannot go on. A new one may.
            guard let self, turn == self.opening else { return }
            self.resuming = nil
            do throws(Failure) { try await self.reopen() } catch { self.onTrouble?(error.message) }
        }
    }

    private func playHeld() {
        let missed = held
        held = Data()
        if !missed.isEmpty { play(missed) }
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
        opening += 1
        held = Data()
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
        MuseSoundQueue.shared.async { try? MuseAudioSession.apply(isTalking: false) }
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
                MainActor.assumeIsolated { self?.interrupted() }
            })
        }
    }

    /// "Hey Siri, hand off to Skydive" starts the call while Siri is still finishing. Take the microphone back then.
    /// During a real phone call this fails, and says so.
    private func interrupted() {
        guard Date().timeIntervalSince(began) < Self.siriTail else {
            onTrouble?("A phone call or another app took the microphone.")
            return
        }
        let turn = opening
        Task { [weak self] in
            // Stopped, or already opened again.
            guard let self, turn == self.opening else { return }
            do throws(Failure) { try await self.reopen() } catch { self.onTrouble?(error.message) }
        }
    }
    #endif

    private func close() {
        if let changes { NotificationCenter.default.removeObserver(changes) }
        changes = nil
        resuming?.cancel(); resuming = nil
        frames?.cancel(); frames = nil
        recent = []
        engine?.close()
        engine = nil
        dropPlaying()
    }

    /// Forgets what was about to be heard.
    private func dropPlaying() {
        generation += 1
        waiting = 0
        isPlaying = false
    }

    func hear(_ frame: Data) {
        if isMuted {
            recent = []
            ear.rest()
            if !isPlaying { meter.rest() }
            onFrame?(Data(count: frame.count))
            return
        }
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
        guard let engine, engine.isRunning else {
            held = Data((held + sound).suffix(Self.heldLimit))
            return
        }
        let player = engine.player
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
        held = Data()
        if let engine, engine.isRunning {
            engine.player.stop()
            engine.player.play()
        }
        dropPlaying()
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
    /// The iPhone's own error codes from opening the microphone, oldest first.
    var problems = [String]()
    var interruptions = 0, noises = 0
    /// How often the sound carried on after iOS switched it over.
    var resumes = 0
    /// How loud the microphone was while Muse talked: how often each tenth from 0 to 1 came up.
    var levels = [Int](repeating: 0, count: 11)

    mutating func note(_ error: any Error) {
        let text = (error as? MuseSound.Failure)?.message ?? "\((error as NSError).domain) \((error as NSError).code)"
        problems = Array((problems + [text]).suffix(20))
    }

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
