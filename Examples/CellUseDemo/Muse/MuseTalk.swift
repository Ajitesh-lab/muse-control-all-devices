import AVFoundation
import Observation

/// Talking with Muse out loud. The microphone is on only between `start` and `stop`.
@MainActor @Observable final class MuseTalk {
    enum State: Equatable { case off, connecting, listening, thinking, speaking }

    private(set) var state = State.off
    /// What Muse is saying.
    private(set) var caption = ""
    private(set) var problem = ""
    /// The user has to allow the microphone in Settings.
    private(set) var needsMicrophone = false
    @ObservationIgnored var onHeard: (() -> Void)?
    @ObservationIgnored let sound = MuseSound()
    @ObservationIgnored private var call: MuseCall?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var early = [Data]()
    @ObservationIgnored private var isThinking = false
    @ObservationIgnored private var lastActivity = Date()

    /// Speech from before the call is ready is kept, so the user can start talking right away.
    private static let earlyFrames = 200
    private static let quietLimit = 300.0
    private static let linkLimit = 25.0
    private static let retries = [0.3, 1, 2, 4]
    private static let captionLimit = 600
    #if os(macOS)
    private static let retryHint = "Press \(MacHotKey.Kind.talk.label) to try again."
    #else
    private static let retryHint = "Tap Talk to Muse to try again."
    #endif

    var isOn: Bool { state != .off }

    init() {
        sound.onFrame = { [weak self] in self?.speak($0) }
        sound.onInterrupt = { [weak self] in self?.interrupt(byVoice: true) }
        sound.onPlaying = { [weak self] _ in self?.refresh() }
        sound.onTrouble = { [weak self] in self?.end($0) }
    }

    func start(_ link: MuseLink) {
        guard !isOn else { return }
        turn += 1
        let turn = turn
        state = .connecting
        caption = ""; problem = ""; needsMicrophone = false
        early = []; isThinking = false; lastActivity = Date()
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                if turn == self.turn { needsMicrophone = true; end("Allow the microphone so Muse can hear you.") }
                return
            }
            guard turn == self.turn else { return }
            do throws(MuseSound.Failure) { try sound.start() } catch { end(error.message); return }
            await keepCalling(link, turn)
        }
        Task { await watchQuiet(turn) }
    }

    func stop() { end("") }

    /// Silences Muse at once and lets the user speak.
    func interrupt(byVoice: Bool = false) {
        guard sound.isPlaying else { return }
        lastActivity = Date()
        call?.interrupt { [weak self] in if byVoice { self?.sound.wasNoise() } }
    }

    /// Muse did something on this device, so the user is still there.
    func noteActivity() { lastActivity = Date() }

    private func end(_ reason: String) {
        guard isOn else { return }
        turn += 1
        sound.stop()
        call?.hangUp(); call = nil
        early = []
        caption = ""
        problem = reason
        state = .off
    }

    private func keepCalling(_ link: MuseLink, _ turn: Int) async {
        var attempt = 0, isFresh = false
        var lease: MuseLease?
        while turn == self.turn {
            state = .connecting
            let deadline = Date().addingTimeInterval(Self.linkLimit)
            while link.state != .ready, Date() < deadline {
                try? await Task.sleep(for: .seconds(0.05))
                guard turn == self.turn else { return }
            }
            guard let now = lease ?? link.lease else { return end("Could not reach Muse. Check the internet and try again.") }
            lease = nil
            let next = MuseCall(lease: now) { [weak self] action in
                guard let self, turn == self.turn else { return }
                self.carryOut(action)
            }
            call = next
            let began = Date(), outcome = await next.run()
            guard turn == self.turn else { return }
            call = nil
            isThinking = false
            if Date().timeIntervalSince(began) > 30 { attempt = 0; isFresh = false }
            switch outcome {
            case .hungUp: return end("")
            case .goodbye:
                let limit = Date().addingTimeInterval(8)
                while sound.isPlaying, Date() < limit, turn == self.turn { try? await Task.sleep(for: .seconds(0.05)) }
                if turn == self.turn { end("") }
                return
            case .refused:
                // The permission to connect does not last long, so ask for a new one once.
                guard !isFresh else { return end("Muse did not accept the call. You can still ask in the Muse app.") }
                isFresh = true
                lease = await link.freshLease()
            case .lost:
                guard attempt < Self.retries.count else { return end("The call dropped. \(Self.retryHint)") }
                sound.flush()
                try? await Task.sleep(for: .seconds(Self.retries[attempt]))
                attempt += 1
            }
        }
    }

    private func speak(_ frame: Data) {
        if let call, call.isReady { call.speak(frame) } else { early = Array((early + [frame]).suffix(Self.earlyFrames)) }
    }

    private func carryOut(_ action: MuseCallRules.Action) {
        switch action {
        case .ready:
            early.forEach { call?.speak($0) }
            early = []
            state = .listening
        case .play(let voice): lastActivity = Date(); isThinking = false; sound.play(voice)
        case .flush: sound.flush(); caption = ""
        case .reply: caption = ""
        case .words(let words): caption = String((caption + words).suffix(Self.captionLimit))
        case .heard: lastActivity = Date(); isThinking = false; onHeard?()
        case .thinking(let thinking): isThinking = thinking
        case .hold, .goodbye: break
        }
        refresh()
    }

    private func refresh() {
        guard isOn, call?.isReady == true else { return }
        state = sound.isPlaying ? .speaking : isThinking ? .thinking : .listening
    }

    /// Nobody wants a microphone that stays on by accident.
    private func watchQuiet(_ turn: Int) async {
        while turn == self.turn {
            try? await Task.sleep(for: .seconds(2))
            guard turn == self.turn else { return }
            #if os(macOS)
            if MacPermissions.isLocked { return end("Stopped listening because the Mac was locked.") }
            #endif
            if Date().timeIntervalSince(lastActivity) > Self.quietLimit { return end("Stopped listening after 5 quiet minutes.") }
        }
    }
}
