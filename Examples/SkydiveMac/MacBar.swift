import SwiftUI

/// What the pill shows, worked out from the session. It says nothing while there is nothing the user has to know.
struct MacMood: Equatable {
    /// For VoiceOver and the tooltip.
    let name: String
    /// Shown in the pill.
    let words: String
    let tone: MuseTone
    /// Muse's own words, which grow while it talks.
    let isCaption: Bool
    /// What a click on the wave does.
    let click: String

    init(_ face: MacFace) {
        let isWorking = face.isWorking
        click = face.talk == .off ? "Click to talk (Control-Space)" : "Click to end the call (Control-Space)"
        isCaption = !face.caption.isEmpty && face.step == .running && !face.yours && face.talk != .connecting && (face.talk != .off || face.connected)
        (name, words, tone) = if face.step == .ready {
            if !face.canRead { ("Getting ready", "Getting ready…", .wait) }
            else { ("Talk to Muse", face.isNew ? "Control-Space to talk" : "", .rest) }
        } else if face.yours {
            ("Paused. You have the mouse.", "Paused", .yours)
        } else if face.talk == .connecting || (face.talk == .off && !face.connected) {
            ("Connecting to Muse", face.detail, .wait)
        } else if isCaption {
            (face.caption, face.caption, face.talk == .speaking ? .speak : isWorking || face.talk == .thinking ? .work : face.isMuted ? .rest : .listen)
        } else if isWorking || face.talk == .thinking {
            ("Muse is working", "", .work)
        } else {
            switch face.talk {
            case .speaking: ("Muse is talking", "", .speak)
            case .listening where face.isMuted: ("Muted. Muse cannot hear you.", "Muted", .rest)
            case .listening: ("Listening", "", .listen)
            case .thinking, .connecting, .off: ("Muse can use this Mac. Its microphone is off.", "", .rest)
            }
        }
    }
}

/// The pill at the top of the screen. Each control does one thing: the wave starts and ends a call, the microphone mutes, the square stops, the dots show more.
struct MacBar: View {
    let face: MacFace
    let act: MacActions
    let expanded: Bool
    /// The pill has opened into a card with more below it.
    let isCard: Bool
    /// The pointer is over the pill, or the user cannot be expected to point.
    let showsControls: Bool
    let toggle: () -> Void

    private static let captionWidth = 260.0
    private var isRunning: Bool { face.step == .running }
    private var canTalk: Bool { isRunning || face.canRead }
    @State private var isWavePointed = false
    private var showsIcons: Bool { face.question == nil && (showsControls || isCard) }
    private var hasButtons: Bool { isRunning || face.yours || showsIcons }

    var body: some View {
        let mood = MacMood(face)
        HStack(spacing: 10) {
            // A tap, not a button, so the pill can also be dragged by it.
            MuseWave(tone: mood.tone, meter: act.meter)
                // Lights up under the pointer, so it is clear that it can be clicked. Takes no room of its own.
                .background { Capsule().fill(.primary.opacity(isWavePointed && canTalk ? 0.16 : 0)).padding(.horizontal, -6).padding(.vertical, -3) }
                .contentShape(Rectangle().inset(by: -4))
                .onHover { isWavePointed = $0 }
                .animation(.easeOut(duration: 0.12), value: isWavePointed)
                .onTapGesture { if canTalk { act.talk() } }
                .help(canTalk ? "\(mood.name). \(mood.click)" : mood.name)
                .accessibilityElement().accessibilityLabel(mood.name).accessibilityHint(canTalk ? mood.click : "").accessibilityAddTraits(.isButton)
                .accessibilityAction { if canTalk { act.talk() } }
            if !mood.words.isEmpty {
                Text(mood.words).font(.system(size: 13, weight: .medium)).lineLimit(2).truncationMode(.head)
                    // A fixed width for speech, or the pill would grow with every word.
                    .frame(minWidth: mood.isCaption ? Self.captionWidth : nil, maxWidth: mood.isCaption ? Self.captionWidth : 280, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity).transition(.blurReplace)
            }
            if isCard { Spacer(minLength: 0) }
            // An empty row would still take its gap and push the wave off centre.
            if hasButtons { HStack(spacing: 6) {
                if face.yours {
                    Button("Carry on", action: act.carryOn).buttonStyle(MacButtonStyle(fill: .orange)).font(.system(size: 12, weight: .semibold)).fixedSize()
                }
                if showsIcons {
                    MacIcon(name: expanded ? "chevron.up" : "ellipsis", label: expanded ? "Show less" : "More", action: toggle).transition(.blurReplace)
                }
                // Never hidden during a call, so the user always sees whether Muse can hear them.
                if face.talk != .off {
                    MacIcon(name: face.isMuted ? "mic.slash.fill" : "mic.fill", label: face.isMuted ? "Unmute (or squeeze your AirPods)" : "Mute (or squeeze your AirPods)",
                            tint: face.isMuted ? .orange : .primary, action: act.mute)
                }
                // Never hidden while Muse can use the Mac.
                if isRunning { MacIcon(name: "stop.fill", label: "Stop everything (Escape twice)", tint: .red, action: act.stop) }
            } }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A round button that answers the moment it is pressed.
struct MacIcon: View {
    let name: String, label: String
    var tint = Color.primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint).contentTransition(.symbolEffect(.replace)).frame(width: 18, height: 18)
        }
        .buttonStyle(MacButtonStyle(isRound: true)).help(label).accessibilityLabel(label)
    }
}
