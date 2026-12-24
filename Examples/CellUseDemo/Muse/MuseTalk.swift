import AVFoundation
import Observation

/// Talking with Muse out loud. The microphone is on only between `start` and `stop`.
@MainActor @Observable final class MuseTalk {
    enum State: Equatable { case off, connecting, listening, thinking, speaking }

    private(set) var state = State.off {
        didSet { if state != oldValue { ring(after: oldValue) } }
    }
    /// The call worked before and is coming back.
    private(set) var isReconnecting = false
    @ObservationIgnored private var wasConnected = false
    /// What Muse is saying.
    private(set) var caption = ""
    /// Muse is saying it, or only just did. Old words never come back.
    private(set) var isCaptionFresh = false
    /// How often the user has spoken. Only ever goes up.
    @ObservationIgnored private(set) var timesHeard = 0
    private(set) var problem = ""
    /// The call goes on, but Muse cannot hear the user.
    private(set) var isMuted = false
    /// The user has to allow the microphone in Settings.
    private(set) var needsMicrophone = false
    @ObservationIgnored var onHeard: (() -> Void)?
    @ObservationIgnored let sound = MuseSound()
    #if os(macOS)
    @ObservationIgnored private let squeeze = MacMute()
    #else
    @ObservationIgnored private let squeeze = PhoneMute()
    @ObservationIgnored private let ringer = MuseRinger()
    #endif
    @ObservationIgnored private var call: MuseCall?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var early = [Data]()
    @ObservationIgnored private var isThinking = false
    /// Stays true through the short gaps in Muse's voice.
    @ObservationIgnored private var isSpeaking = false
    @ObservationIgnored private var isNewReply = false
    @ObservationIgnored private var fading: Task<Void, Never>?
    @ObservationIgnored private var lastActivity = Date()

    /// Speech from before the call is ready is kept, so the user can start talking right away.
    private static let earlyFrames = 200
    private static let quietLimit = 300.0
    private static let linkLimit = 25.0
    private static let retries = [0.3, 1, 2, 4]
    private static let captionLimit = 600
    /// Muse's voice arrives in pieces, with gaps shorter than this.
    private static let voiceGap = 0.6
    /// Long enough to finish reading the last words.
    private static let captionLinger = 2.0
    #if os(macOS)
    private static let retryHint = "Press \(MacHotKey.Kind.talk.label) to try again."
    #else
    private static let retryHint = "Tap the microphone to try again."
    #endif

    var isOn: Bool { state != .off }

    init() {
        sound.onFrame = { [weak self] in self?.speak($0) }
        sound.onInterrupt = { [weak self] in self?.interrupt(byVoice: true) }
        sound.onPlaying = { [weak self] in self?.voiceChanged($0) }
        sound.onTrouble = { [weak self] in self?.end($0) }
    }

    func start(_ link: MuseLink) {
        guard !isOn else { return }
        turn += 1
        let turn = turn
        wasConnected = false; isReconnecting = false
        state = .connecting
        caption = ""; problem = ""; needsMicrophone = false
        early = []; isThinking = false; lastActivity = Date()
        silence()
        mute(false)
        squeeze.start { [weak self] in self?.mute($0) }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                if turn == self.turn { needsMicrophone = true; end("Allow the microphone so Muse can hear you.") }
                return
            }
            guard turn == self.turn else { return }
            do throws(MuseSound.Failure) { try await sound.start() } catch {
                if turn == self.turn { end(error.message) }
                return
            }
            guard turn == self.turn else { return }
            await keepCalling(link, turn)
        }
        Task { await watchQuiet(turn) }
    }

    func stop() { end("") }

    /// Only ever called when the user presses the button.
    func toggleMute() { setMuted(!isMuted) }

    /// The call and whatever Muse is doing go on. Muse only stops hearing the user.
    func setMuted(_ muted: Bool) {
        mute(muted)
        squeeze.tell(isMuted)
        #if os(iOS)
        // iOS kept the microphone silent, so never show that Muse can hear the user.
        if !isMuted, squeeze.isMuted { mute(true) }
        #endif
    }

    private func mute(_ muted: Bool) {
        guard isOn, muted != isMuted else { return }
        lastActivity = Date()
        isMuted = muted
        sound.isMuted = muted
    }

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
        // Every call starts with the microphone on.
        mute(false)
        squeeze.stop()
        call?.hangUp(); call = nil
        early = []
        silence()
        problem = reason
        isReconnecting = false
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
            guard let now = lease ?? link.lease else {
                let isDown = link.state == .waiting(MuseLink.downNotice)
                return end(isDown ? "Muse has a problem on its side. Try again in a few minutes." : "Could not reach Muse. Check the internet and try again.")
            }
            lease = nil
            var chat = await link.sideChat()
            if chat == nil, turn == self.turn { chat = await link.sideChat() }
            guard turn == self.turn else { return }
            guard let chat else { return end("Could not open the Skydive chat in Muse. Try again in a moment.") }
            let next = MuseCall(lease: now, chat: chat) { [weak self] action in
                guard let self, turn == self.turn else { return }
                self.carryOut(action)
            }
            call = next
            let began = Date(), outcome = await next.run()
            guard turn == self.turn else { return }
            call = nil
            isThinking = false
            if Date().timeIntervalSince(began) > 30 { attempt = 0; isFresh = false }
            // Say so at once. Until now the user believes Muse is listening.
            if outcome == .lost || outcome == .refused { isReconnecting = wasConnected; state = .connecting }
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
                link.forgetSideChat()
                lease = await link.freshLease()
            case .wrongChat:
                link.forgetSideChat()
                return end("Muse opened the wrong chat, so the call was stopped. Try again.")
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
            wasConnected = true; isReconnecting = false
            state = .listening
        case .play(let voice): lastActivity = Date(); isThinking = false; sound.play(voice)
        case .flush: sound.flush(); silence()
        // The last words stay until there are new ones, so the text does not blink.
        case .reply: isNewReply = true
        case .words(let words):
            caption = String(((isNewReply ? "" : caption) + words).suffix(Self.captionLimit))
            isNewReply = false
        case .heard: lastActivity = Date(); timesHeard += 1; isThinking = false; onHeard?()
        case .thinking(let thinking): isThinking = thinking
        case .hold, .goodbye, .wrongChat: break
        }
        refresh()
    }

    /// Lets the user hear whether the call is connecting, connected or lost.
    private func ring(after old: State) {
        #if os(iOS)
        switch state {
        case .connecting: ringer.play(isReconnecting ? .reconnecting : .calling)
        case .off: if problem.isEmpty { ringer.stop() } else { ringer.play(.failed) }
        case .listening, .thinking, .speaking: if old == .connecting { ringer.play(.connected) }
        }
        #endif
    }

    private func refresh() {
        guard isOn, call?.isReady == true else { return }
        let next: State = isSpeaking ? .speaking : isThinking ? .thinking : .listening
        if state != next { state = next }
    }

    private func voiceChanged(_ isPlaying: Bool) {
        fading?.cancel(); fading = nil
        if isPlaying {
            isSpeaking = true
            isCaptionFresh = true
            return refresh()
        }
        fading = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.voiceGap)) } catch { return }
            self?.isSpeaking = false
            self?.refresh()
            do { try await Task.sleep(for: .seconds(Self.captionLinger)) } catch { return }
            self?.isCaptionFresh = false
        }
    }

    /// Muse was cut off, or the call is over.
    private func silence() {
        fading?.cancel(); fading = nil
        isSpeaking = false; isNewReply = false
        isCaptionFresh = false
        caption = ""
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
