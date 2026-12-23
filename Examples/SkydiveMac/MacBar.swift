import SwiftUI

/// What the bar says and which colour it has, worked out from the session.
struct MacMood: Equatable {
    enum Tone { case rest, wait, listen, speak, work, yours }
    let title: String, detail: String, tone: Tone

    init(_ face: MacFace) {
        let isWorking = face.history.first?.result == .running
        (title, detail, tone) = if face.step == .ready {
            face.canRead ? ("Talk to Muse", "Control-Space, then just speak", .rest) : ("Getting ready", "Up to a minute, the first time only", .wait)
        } else if face.yours {
            ("You have the mouse", face.talk == .off ? "Muse waits until you let go" : "Say what you want next", .yours)
        } else if face.talk == .connecting {
            ("Go ahead, I’m connecting", face.detail.isEmpty ? "You can already talk" : face.detail, .wait)
        } else if !face.caption.isEmpty, face.talk == .speaking || face.talk == .listening && !isWorking {
            (face.caption, "", face.talk == .speaking ? .speak : .listen)
        } else if isWorking {
            ("On it", face.talk == .off ? "Muse is using your Mac" : "Keep talking if you like", .work)
        } else {
            switch face.talk {
            case .listening: ("Listening", Self.last(face) ?? "Say what you want done", .listen)
            case .thinking: ("Thinking", Self.last(face) ?? "One moment", .work)
            case .speaking: ("Muse", "", .speak)
            case .connecting, .off:
                face.connected ? ("Muse has your Mac", Self.last(face) ?? "Press Control-Space to talk", .rest)
                    : ("Connecting to Muse", face.detail.isEmpty ? "One moment" : face.detail, .wait)
            }
        }
    }

    private static func last(_ face: MacFace) -> String? {
        face.history.first.map { $0.title + ($0.result == .refused ? ", not done" : "") }
    }

    var colour: Color {
        switch tone {
        case .rest: .blue
        case .wait: .gray
        case .listen: .green
        case .speak: .indigo
        case .work: .blue
        case .yours: .orange
        }
    }
}

/// Bars that move with the user's voice, or with Muse's.
struct MacWave: View {
    let mood: MacMood
    let isLive: Bool
    let meter: MuseMeter?
    @Environment(\.accessibilityReduceMotion) private var still

    private static let shape: [Double] = [0.55, 0.85, 1, 0.8, 0.5]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !isLive || still)) { time in
            let level = isLive ? meter?.next() ?? 0 : 0
            Canvas { context, size in draw(in: context, size, time.date.timeIntervalSinceReferenceDate, level) }
        }
        .frame(width: 38, height: 38)
        .background(mood.colour.gradient, in: .circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.75))
        .accessibilityHidden(true)
    }

    private func draw(in context: GraphicsContext, _ size: CGSize, _ time: Double, _ level: Double) {
        let width = 3.0, gap = 2.6, count = Self.shape.count
        let left = (size.width - Double(count) * width - Double(count - 1) * gap) / 2
        for index in 0..<count {
            let phase = Double(index)
            // Thinking runs a wave through the bars. A voice makes them jump.
            let idle = mood.tone == .work || mood.tone == .wait ? 5 * (0.5 + 0.5 * sin(time * 5 - phase * 0.9)) : 1.2 * (1 + sin(time * 2 + phase))
            let voice = level * 17 * Self.shape[index] * (0.82 + 0.18 * sin(time * 13 + phase * 1.7))
            let height = 4 + (isLive && !still ? max(idle, voice) : 6 * Self.shape[index])
            let box = CGRect(x: left + phase * (width + gap), y: (size.height - height) / 2, width: width, height: height)
            context.fill(Path(roundedRect: box, cornerRadius: width / 2), with: .color(.white))
        }
    }
}

/// The slim bar at the top of the screen. Everything here works without a keyboard.
struct MacBar: View {
    let face: MacFace
    let act: MacActions
    let expanded: Bool
    let toggle: () -> Void
    let soft: Color

    private var mood: MacMood { MacMood(face) }
    private var isTalking: Bool { face.talk != .off }

    var body: some View {
        let mood = mood
        HStack(spacing: 12) {
            MacWave(mood: mood, isLive: face.step == .running && (isTalking || mood.tone == .work || mood.tone == .wait), meter: act.meter)
            VStack(alignment: .leading, spacing: 1) {
                Text(mood.title).font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(mood.detail.isEmpty ? 2 : 1).truncationMode(.head)
                    .contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                if !mood.detail.isEmpty { Text(mood.detail).font(.system(size: 12)).foregroundStyle(soft).lineLimit(1).contentTransition(.opacity) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if face.step == .running { running } else { resting }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var running: some View {
        if face.yours { Button("Carry on", action: act.carryOn).buttonStyle(MacButtonStyle(fill: .orange)).font(.system(size: 12, weight: .semibold)) }
        round(isTalking ? "mic.fill" : "mic.slash.fill", isTalking ? "Stop listening (Control-Space)" : "Talk to Muse (Control-Space)", isTalking ? .green : nil, act.talk)
        MacIcon(name: expanded ? "chevron.up" : "chevron.down", label: expanded ? "Show less" : "Show what Muse did", soft: soft, action: toggle)
        round("stop.fill", "Stop everything (Escape twice)", .red, act.stop)
    }

    @ViewBuilder private var resting: some View {
        round("mic.fill", "Talk to Muse (Control-Space)", .blue, act.talk).disabled(!face.canRead)
        MacIcon(name: expanded ? "chevron.up" : "ellipsis", label: expanded ? "Show less" : "More", soft: soft, action: toggle)
        MacIcon(name: "xmark", label: "Hide. Control-Space brings it back.", soft: soft, action: act.close)
    }

    private func round(_ symbol: String, _ label: String, _ fill: Color?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13, weight: .bold)).contentTransition(.symbolEffect(.replace)).frame(width: 22, height: 22) }
            .buttonStyle(MacButtonStyle(fill: fill, isRound: true)).help(label).accessibilityLabel(label)
    }
}

struct MacIcon: View {
    let name: String, label: String
    let soft: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 11, weight: .bold)).frame(width: 24, height: 24).contentShape(.circle) }
            .buttonStyle(.plain).foregroundStyle(soft).help(label).accessibilityLabel(label)
    }
}
