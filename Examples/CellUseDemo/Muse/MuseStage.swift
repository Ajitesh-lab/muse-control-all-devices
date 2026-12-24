import SwiftUI

/// Everything the main screen shows, as plain values.
struct MuseFace: Equatable {
    enum Step { case link, phone, ready, starting, running }
    var step: Step
    var talk = MuseTalk.State.off
    var isReconnecting = false
    var isConnected = true
    var isWorking = false
    /// The call goes on, but Muse cannot hear the user.
    var isMuted = false
    var waiting = ""
    var caption = ""
    /// Something still going on beside the call.
    var note = ""
    /// The user has not started Muse here yet, so the screen says how.
    var isNew = false
    var problem = ""
    var needsMicrophone = false

    var title: String {
        switch step {
        case .link: return "Link Muse"
        case .phone: return "Connect iPhone"
        case .ready: return "Ready"
        case .starting: return "Getting ready"
        case .running:
            if talk == .off, !isConnected || !waiting.isEmpty { return "Connecting" }
            if isWorking, talk != .speaking { return "Working" }
            return switch talk {
            case .off: "Muse is on"
            case .connecting: isReconnecting ? "Reconnecting" : "Calling"
            case .listening: isMuted ? "Muted" : "Listening"
            case .thinking: "Thinking"
            case .speaking: "Talking"
            }
        }
    }
    /// Only what the user needs at this moment.
    var detail: String {
        switch step {
        case .link: return "A one-time setup with your Mac."
        case .phone: return "Let Skydive see the screen and tap for you."
        case .ready: return isNew ? "Tap the microphone, then just speak." : ""
        case .starting: return "Keep your iPhone upright."
        case .running:
            if !waiting.isEmpty { return waiting }
            if !caption.isEmpty { return caption }
            if isMuted { return "Muse can’t hear you until you unmute." }
            if !note.isEmpty { return note }
            return talk == .off ? "Ask in the Muse app. Keep your iPhone unlocked, with the screen on." : ""
        }
    }
    var tone: MuseTone {
        switch step {
        case .link, .phone, .ready: return .rest
        case .starting: return .wait
        case .running:
            if talk == .speaking { return .speak }
            if isWorking || talk == .thinking { return .work }
            if talk == .connecting || !isConnected { return .wait }
            return talk == .listening && !isMuted ? .listen : .rest
        }
    }
}

struct MuseStage: View {
    let face: MuseFace
    var meter: MuseMeter?
    var act: () -> Void = {}
    var mute: () -> Void = {}
    var stop: () -> Void = {}
    var interrupt: () -> Void = {}
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 0) {
            // Very large text scrolls, so the buttons never leave the screen.
            ViewThatFits(in: .vertical) {
                middle
                ScrollView { middle }.scrollIndicators(.hidden)
            }
            .frame(maxHeight: .infinity)
            controls.padding(.vertical, 24)
        }
        .padding(.top, 60)
        .multilineTextAlignment(.center).padding(.horizontal, 28).frame(maxWidth: .infinity)
        .background { backdrop }
        .animation(still ? nil : .smooth(duration: 0.35), value: face)
        .sensoryFeedback(.impact(weight: .light), trigger: face.talk == .listening) { _, isListening in isListening }
        .sensoryFeedback(.impact(weight: .light), trigger: face.isMuted)
    }

    private var middle: some View {
        VStack(spacing: 0) {
            orb
            Text(face.title).font(.largeTitle.weight(.semibold)).contentTransition(.opacity)
                .padding(.top, 32).accessibilityAddTraits(.isHeader)
            words.padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
    }

    private var orb: some View {
        let isSpeaking = face.talk == .speaking
        return Button(action: interrupt) {
            MuseWave(tone: face.tone, meter: meter, height: 72).frame(width: 176, height: 176)
                .contentShape(.circle).glassEffect(.regular.interactive(isSpeaking), in: .circle)
        }
        .buttonStyle(.plain).allowsHitTesting(isSpeaking)
        .accessibilityHidden(!isSpeaking).accessibilityLabel("Interrupt Muse")
    }

    private var words: some View {
        VStack(spacing: 12) {
            if !face.detail.isEmpty {
                Text(face.detail).font(.body).foregroundStyle(.secondary).lineLimit(6).truncationMode(.head).transition(.opacity)
            }
            if face.talk == .speaking { Text("Tap the wave to interrupt").font(.footnote).foregroundStyle(.secondary) }
            if !face.problem.isEmpty { Text(face.problem).font(.callout).foregroundStyle(.red) }
            if face.needsMicrophone, let settings = URL(string: UIApplication.openSettingsURLString) {
                Link("Open Settings", destination: settings).font(.headline)
            }
        }
        .frame(maxWidth: 320, minHeight: 130, alignment: .top)
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 20) {
            HStack(spacing: 24) {
                switch face.step {
                case .link, .phone:
                    Button(action: act) { Text(face.step == .link ? "Link Muse" : "Set up").font(.headline).padding(.horizontal, 36).frame(minHeight: 56) }
                        .buttonStyle(.plain).foregroundStyle(.white).glassEffect(.regular.tint(.blue).interactive(), in: .capsule)
                        .glassEffectID("main", in: glass)
                case .ready: round("mic.fill", "Talk to Muse", tint: .blue, action: act).glassEffectID("main", in: glass)
                case .starting: round("xmark", "Cancel", action: act).glassEffectID("main", in: glass)
                case .running:
                    if face.talk == .off {
                        round("mic.fill", "Talk to Muse", tint: .blue, action: act).glassEffectID("main", in: glass)
                    } else {
                        round(face.isMuted ? "mic.slash.fill" : "mic.fill", face.isMuted ? "Unmute" : "Mute", tint: face.isMuted ? .orange : nil, action: mute)
                            .glassEffectID("mute", in: glass)
                        round("phone.down.fill", "End call", action: act).glassEffectID("main", in: glass)
                    }
                    round("stop.fill", "Stop session", tint: .red, action: stop).glassEffectID("stop", in: glass)
                }
            }
        }
    }

    private func round(_ symbol: String, _ label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 28, weight: .medium)).foregroundStyle(tint == nil ? Color.primary : .white)
                .contentTransition(.symbolEffect(.replace)).frame(width: 76, height: 76).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.tint(tint).interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    /// Something for the glass to bend, in the colour of the moment.
    private var backdrop: some View {
        ZStack {
            Color(.systemBackground)
            RadialGradient(colors: [(face.tone == .rest || face.tone == .wait ? Color.blue : face.tone.colour).opacity(0.28), .clear],
                           center: UnitPoint(x: 0.5, y: 0.36), startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}
