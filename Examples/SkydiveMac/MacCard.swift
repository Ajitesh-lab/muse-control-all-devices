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
    var talk = MuseTalk.State.off
    /// The call goes on, but Muse cannot hear the user.
    var isMuted = false
    /// What Muse is saying right now.
    var caption = ""
    var isWorking = false
    /// The user moved the mouse, so Muse keeps its hands off.
    var yours = false
    var needsMicrophone = false
    /// The user has never started Muse here, so the pill says how.
    var isNew = false

    /// Everything that may move the glass. New words in a caption only replace the old ones.
    var shape: MacFace {
        var shape = self
        shape.caption = caption.isEmpty ? "" : "…"
        return shape
    }
}

struct MacActions {
    var start = {}, talk = {}, mute = {}, carryOn = {}, allowMicrophone = {}, stop = {}, close = {}, cancel = {}, agree = {}, unlink = {}, teach = {}, copyCommand = {}, reopen = {}, askToSee = {}, askToControl = {}
    var meter: MuseMeter?
}

/// The floating panel: a glass card for setting up, and a slim glass bar for everything after that.
struct MacCard: View {
    let face: MacFace
    let act: MacActions
    @State var expanded = false
    @State private var copied = false
    @State private var isPointed = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private let soft = Color.primary.opacity(0.78)
    private var isBar: Bool { face.step == .running || face.step == .ready }
    private var isPill: Bool { isBar && !expanded && face.question == nil && face.problem.isEmpty && !face.needsMicrophone }
    private var spring: Animation? { still ? nil : .smooth(duration: 0.35) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isBar { MacBar(face: face, act: act, expanded: expanded, isCard: !isPill, showsControls: isPointed || voiceOver, toggle: { expanded.toggle() }) } else { header }
            if !isPill { content.transition(.blurReplace) }
        }
        .padding(.horizontal, isPill ? 12 : 18).padding(.vertical, isPill ? 8 : 18)
        .frame(minHeight: 44)
        .frame(width: isPill ? nil : 340)
        .glassEffect(.regular.interactive(isPill), in: .rect(cornerRadius: isPill ? 22 : 28))
        .contentShape(.rect(cornerRadius: isPill ? 22 : 28))
        .gesture(WindowDragGesture())
        .onHover { isPointed = $0 }
        .contextMenu { Button("Hide Skydive", action: act.close) }
        .padding(18)
        .fixedSize()
        .animation(spring, value: isPill)
        .animation(spring, value: isPointed)
        .animation(spring, value: expanded)
        .animation(still ? nil : .smooth(duration: 0.25), value: face.shape)
        // Until Muse has been taught, show the offer once it is there to hear it.
        .onChange(of: face.connected) { if face.connected, !face.taught, face.talk == .off { expanded = true } }
        .onChange(of: face.step) { if face.step != .running { expanded = false } }
    }

    // MARK: - Header

    /// Only for setting up. After that, the bar takes its place.
    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "cursorarrow").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Color.gray.gradient, in: .circle).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(face.step == .link ? "Link your Muse account" : "Allow two things").font(.system(size: 16, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Text(face.step == .link ? "Once only. Your iPhone stays linked." : "macOS wants you to allow these yourself.")
                    .font(.system(size: 12)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            MacIcon(name: "xmark", label: "Hide. Open it again from the menu bar.", action: act.close)
        }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if let question = face.question { ask(question) } else {
            if !face.problem.isEmpty { warning(face.problem) }
            if face.needsMicrophone { wide("Open microphone settings", "mic", act.allowMicrophone) }
            switch face.step {
            case .link: link
            case .permissions: permissions
            case .ready: if expanded { ready }
            case .running: if expanded { activity }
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
            Text("Muse hears you only while the microphone is on. Banking and passwords stay off limits.")
                .font(.system(size: 12)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true)
            wide("Start without talking", "iphone", act.start).disabled(!face.canRead)
            HStack {
                Button("Hide", action: act.close)
                Spacer()
                Button("Unlink…", action: act.unlink)
            }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(soft)
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 12) {
            if face.connected { teach }
            if face.history.isEmpty {
                Text("Try saying “Open a new tab in Chrome”.").font(.system(size: 13)).foregroundStyle(soft)
            } else {
                VStack(alignment: .leading, spacing: 9) { ForEach(face.history.prefix(6)) { entry in
                    line(entry)
                    if !entry.reason.isEmpty { Text(entry.reason).font(.system(size: 12)).foregroundStyle(soft).fixedSize(horizontal: false, vertical: true).padding(.leading, 23) }
                } }
            }
            Text("Escape twice stops everything. Move the mouse to take over.").font(.system(size: 12)).foregroundStyle(soft)
        }
    }

    /// Muse forgets its devices between chats, so let it write this one down.
    @ViewBuilder private var teach: some View {
        if face.lesson == .sent {
            Label("Sent. Muse will confirm in your chat.", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(soft)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(face.lesson == .failed ? "That did not reach Muse. Try again in a moment."
                     : "Does Muse talk too much, or ask for an extension? This posts a message in your Skydive side chat asking it to remember how you like it.")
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
        case .start: ("Let Muse use this Mac?", "Until you stop, your Muse account can see the app in front, and click and type in it. While the microphone is on, it also hears you. All of this is sent to Meta’s Muse service. Muse can make mistakes. The Mac stays awake meanwhile.", "Start", "Cancel")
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
struct MacButtonStyle: ButtonStyle {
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
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .opacity(isEnabled ? 1 : 0.55)
                .contentShape(.capsule)
                .onHover { hovers = $0 }
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}
