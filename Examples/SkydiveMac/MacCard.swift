import SwiftUI

/// Everything the panel shows. Plain values, so every state can be looked at without Muse.
struct MacFace: Equatable {
    enum Step: Equatable { case link, permissions, ready, running }
    enum Question: Equatable { case start, use(account: String), unlink }

    var step = Step.link
    var connected = false
    var canRead = true
    var canSee = false
    var canControl = false
    var detail = ""
    var problem = ""
    var question: Question?
    var lesson = MacSession.Lesson.idle
    var taught = false
    var history = [MacSession.Entry]()
}

struct MacActions {
    var start = {}, stop = {}, close = {}, cancel = {}, agree = {}, unlink = {}, teach = {}, copyCommand = {}, reopen = {}, askToSee = {}, askToControl = {}
}

/// The floating panel: a glass card for setting up, and a small glass pill while Muse is working.
struct MacCard: View {
    let face: MacFace
    let act: MacActions
    @State var expanded = false
    @State private var copied = false
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var still

    private let soft = Color.primary.opacity(0.78)
    private var isPill: Bool { face.step == .running && !expanded && face.question == nil }
    private var last: MacSession.Entry? { face.history.first }
    private var isWorking: Bool { last?.result == .running }

    var body: some View {
        GlassEffectContainer {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !isPill { content.transition(.opacity) }
            }
            .padding(isPill ? 10 : 18)
            .frame(width: isPill ? 324 : 348)
            .glassEffect(.regular, in: .rect(cornerRadius: isPill ? 27 : 30))
            .glassEffectID("card", in: glass)
        }
        .padding(18)
        .fixedSize()
        .animation(still ? nil : .spring(duration: 0.38, bounce: 0.18), value: isPill)
        .animation(still ? nil : .smooth(duration: 0.25), value: face)
        // Until Muse has been taught, show the offer once it is there to hear it.
        .onChange(of: face.connected) { if face.connected, !face.taught { expanded = true } }
        .onChange(of: face.step) { if face.step != .running { expanded = false } }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: isWorking ? "cursorarrow.rays" : "cursorarrow")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: isWorking && !still)
                .frame(width: 34, height: 34)
                .background(light.gradient, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: isPill ? 13 : 16, weight: .semibold, design: .rounded)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(soft).monospacedDigit().lineLimit(isPill ? 1 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if face.step == .running {
                icon(expanded ? "chevron.up" : "chevron.down", expanded ? "Show less" : "Show what Muse did") { expanded.toggle() }
                Button(action: act.stop) { Image(systemName: "stop.fill").font(.system(size: 12, weight: .bold)).frame(width: 20, height: 20) }
                    .buttonStyle(MacButtonStyle(fill: .red, isRound: true))
                    .help("Stop (\(MacStopKey.label))").accessibilityLabel("Stop")
            } else {
                icon("xmark", "Hide. Open it again from the menu bar.", act.close)
            }
        }
    }

    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 11, weight: .bold)).frame(width: 24, height: 24).contentShape(.circle) }
            .buttonStyle(.plain).foregroundStyle(soft).help(label).accessibilityLabel(label)
    }

    private var light: Color {
        switch face.step {
        case .link, .permissions: .gray
        case .ready: .blue
        case .running: face.connected ? .green : .orange
        }
    }
    private var title: String {
        switch face.step {
        case .link: "Link your Muse account"
        case .permissions: "Allow two things"
        case .ready: "Ready for Muse"
        case .running: !face.connected ? "Connecting to Muse…" : isWorking ? "Muse is working" : "Muse has your Mac"
        }
    }
    private var subtitle: String {
        switch face.step {
        case .link: return "Once only. Your iPhone stays linked."
        case .permissions: return "macOS wants you to allow these yourself."
        case .ready: return "Press Start, then just ask Muse."
        case .running:
            guard face.connected else { return face.detail.isEmpty ? "One moment" : face.detail }
            guard let last, !isWorking else { return isWorking ? "On your Mac right now" : "Ask in the Muse app or on a call" }
            return "\(last.title)\(last.result == .refused ? ", not done" : "")" + (last.seconds.map { String(format: " · %.1f s", $0) } ?? "")
        }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if let question = face.question { ask(question) } else {
            if !face.problem.isEmpty { warning(face.problem) }
            switch face.step {
            case .link: link
            case .permissions: permissions
            case .ready: ready
            case .running: activity
            }
        }
    }

    private var link: some View {
        VStack(alignment: .leading, spacing: 13) {
            step(1, "Get a token", "gadgets.muse.ai/settings/sdk-tokens. Treat it like a password.")
            step(2, "Run the linking command", "Paste it in Terminal, then paste the token when it asks.")
            wide(copied ? "Copied" : "Copy linking command", copied ? "checkmark" : "doc.on.doc") { act.copyCommand(); copied = true }
            step(3, "Add the device", "In the Muse iPhone app, tap Add Device and choose MG-mac. For Wi-Fi, choose Use current connection.")
        }
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Text("\(number)").font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(soft).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 13) {
            permission("Screen Recording", "To see the app in front", face.canSee, act.askToSee)
            permission("Accessibility", "To click, type and check what it presses", face.canControl, act.askToControl)
            Text("Already switched on? Reopen Skydive.").font(.system(size: 12)).foregroundStyle(soft)
            wide("Reopen Skydive", "arrow.clockwise", act.reopen)
        }
    }

    private func permission(_ name: String, _ reason: String, _ allowed: Bool, _ action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text(reason).font(.system(size: 12)).foregroundStyle(soft)
            }
            Spacer()
            if allowed { Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).accessibilityLabel("Allowed") }
            else { Button("Allow…", action: action).buttonStyle(MacButtonStyle()).accessibilityLabel("Allow \(name)") }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: act.start) {
                Text(face.canRead ? "Start" : "Getting ready, up to a minute…").font(.system(size: 15, weight: .semibold, design: .rounded)).frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(MacButtonStyle(fill: .blue)).disabled(!face.canRead)
            HStack {
                Text("Banking and passwords stay off limits.").font(.system(size: 12)).foregroundStyle(soft)
                Spacer()
                Button("Unlink…", action: act.unlink).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(soft)
            }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 12) {
            if face.connected { teach }
            if face.history.isEmpty {
                Text("Try “Open a new tab in Chrome”.").font(.system(size: 13)).foregroundStyle(soft)
            } else {
                VStack(alignment: .leading, spacing: 9) { ForEach(face.history.prefix(6)) { line($0) } }
            }
            Text("Stop from anywhere: ⌃⌥⌘ and period").font(.system(size: 12)).foregroundStyle(soft)
        }
    }

    /// Muse forgets its devices between chats, so let it write this one down.
    @ViewBuilder private var teach: some View {
        if face.lesson == .sent {
            Label("Sent. Muse will confirm in your chat.", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(soft)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(face.lesson == .failed ? "That did not reach Muse. Try again in a moment."
                     : "Does Muse forget it has your Mac? This posts a message in your Muse chat asking it to remember.")
                    .font(.system(size: 12)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true)
                wide(face.lesson == .sending ? "Sending…" : face.taught ? "Remind Muse again" : "Teach Muse to remember", "brain", act.teach).disabled(face.lesson == .sending)
            }
        }
    }

    private func line(_ entry: MacSession.Entry) -> some View {
        HStack(spacing: 9) {
            Image(systemName: entry.result == .done ? "checkmark" : entry.result == .running ? "ellipsis" : "hand.raised.fill")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(entry.result == .refused ? AnyShapeStyle(.orange) : AnyShapeStyle(soft)).frame(width: 14)
                .accessibilityLabel(entry.result == .done ? "Done" : entry.result == .running ? "Running" : "Not done")
            Text(entry.title).font(.system(size: 13)).lineLimit(1)
            Spacer()
            Text([entry.thinking.map { String(format: "Muse %.0f s", $0) }, entry.seconds.map { String(format: "Mac %.1f s", $0) }].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12)).monospacedDigit().foregroundStyle(soft)
        }
    }

    private func ask(_ question: MacFace.Question) -> some View {
        let (title, text, yes, no): (String, String, String, String) = switch question {
        case .start: ("Let Muse use this Mac?", "Until you press Stop, your Muse account can see the app in front, and click and type in it. What it sees is sent to Meta’s Muse service. Muse can make mistakes. The Mac stays awake meanwhile.", "Start", "Cancel")
        case .use(let account): ("Use this Muse link?", "A link\(account) has arrived. Agree only if you just ran the linking command yourself. That account can use this Mac whenever you press Start.", "Link this Mac", "Not mine")
        case .unlink: ("Unlink Muse from this Mac?", "Remove “\(MacCatalog.displayName)” in the Muse app as well.", "Unlink", "Cancel")
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(text).font(.system(size: 13)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(action: act.cancel) { Text(no).frame(maxWidth: .infinity, minHeight: 24) }.buttonStyle(MacButtonStyle())
                Button(action: act.agree) { Text(yes).fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 24) }
                    .buttonStyle(MacButtonStyle(fill: question == .unlink ? .red : .blue))
            }
        }
    }

    private func wide(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity, minHeight: 24) }.buttonStyle(MacButtonStyle())
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
    }
}

/// macOS fades its own glass buttons in a panel that leaves the keyboard to other apps, so these keep their colour.
private struct MacButtonStyle: ButtonStyle {
    var fill: Color?
    var isRound = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, style: self, isEnabled: isEnabled) }

    private struct Face: View {
        let configuration: Configuration
        let style: MacButtonStyle
        let isEnabled: Bool
        @State private var hovers = false

        var body: some View {
            configuration.label
                .foregroundStyle(style.fill == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                .padding(.horizontal, style.isRound ? 5 : 12).padding(.vertical, style.isRound ? 5 : 4)
                .background(style.fill.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(.primary.opacity(hovers ? 0.18 : 0.11)), in: .capsule)
                .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75))
                .brightness(hovers && style.fill != nil ? 0.06 : 0)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.55)
                .contentShape(.capsule)
                .onHover { hovers = $0 }
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}
