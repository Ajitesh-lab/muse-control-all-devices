import SwiftUI

/// Connects the panel to the session, and asks before anything that matters.
struct MacHome: View {
    let session: MacSession
    let side: MacPanelSide
    let close: () -> Void
    let resized: (CGSize) -> Void
    @AppStorage(MacSession.consent) private var hasStarted = false
    @AppStorage("muse.taught.v3") private var taught = false
    @State private var canSee = MacPermissions.canSee
    @State private var canControl = MacPermissions.canControl
    @State private var newLink: MusePairingRecord?
    @State private var linkProblem = ""
    @State private var question: MacFace.Question?

    var body: some View {
        MacCard(face: face, act: actions)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side.alignment)
            .task { await watch() }
            .task { await session.prepare() }
            .onChange(of: session.lesson) { if session.lesson == .sent { taught = true } }
    }

    private var step: MacFace.Step {
        if session.active { return .running }
        if !session.link.linked { return .link }
        return canSee && canControl ? .ready : .permissions
    }

    private var face: MacFace {
        var face = MacFace(step: step, connected: session.active && session.link.state == .ready, canRead: session.canRead, canSee: canSee, canControl: canControl,
                           lesson: session.lesson, taught: taught, history: session.history)
        if case .waiting(let reason) = session.link.state { face.detail = reason }
        face.talk = session.talk.state
        face.isMuted = session.talk.isMuted
        face.caption = session.talk.isCaptionFresh ? session.talk.caption : ""
        face.isWorking = session.isWorking
        face.isNew = !hasStarted
        face.yours = session.isYours
        face.needsMicrophone = session.talk.needsMicrophone
        face.problem = !linkProblem.isEmpty && step == .link ? linkProblem : !session.talk.problem.isEmpty ? session.talk.problem : session.active ? "" : session.ending
        face.question = newLink != nil ? .use(account: account) : session.needsConsent ? .start : question
        return face
    }

    private var actions: MacActions {
        MacActions(
            start: { session.ask(talking: false) },
            talk: { session.toggleTalk() },
            mute: { session.talk.toggleMute() },
            carryOn: { session.carryOn() },
            allowMicrophone: MacPermissions.askToHear,
            stop: { session.stop() },
            close: close,
            cancel: {
                if newLink != nil { MacStagedLink.discard(); newLink = nil }
                question = nil
                session.answer(false)
            },
            agree: agree,
            unlink: { question = .unlink },
            teach: { session.teach() },
            copyCommand: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            },
            reopen: reopen,
            askToSee: MacPermissions.askToSee,
            askToControl: MacPermissions.askToControl,
            meter: session.talk.sound.meter)
    }

    private func agree() {
        if let newLink {
            // The very link that was described, whatever the file says by now.
            linkProblem = session.link.use(newLink) ? "" : "That link did not work. Run the linking command again."
            MacStagedLink.discard()
            self.newLink = nil
            return
        }
        if session.needsConsent { session.answer(true); return }
        if question == .unlink { session.link.forget() }
        question = nil
    }

    private var account: String {
        let name = String((newLink?.username ?? "").filter { !$0.isNewline }.prefix(60))
        return name.isEmpty ? "" : " for the Muse account “\(name)”"
    }
    private var command: String {
        let folder = Bundle.main.object(forInfoDictionaryKey: "SkydiveSource") as? String ?? "."
        return "bash '\(folder)/Scripts/link-muse.sh' --mac"
    }

    private func watch() async {
        while !Task.isCancelled {
            if canSee != MacPermissions.canSee { canSee.toggle() }
            if canControl != MacPermissions.canControl { canControl.toggle() }
            if !session.link.linked, !session.active, newLink == nil { newLink = MacStagedLink.load() }
            // Only while setting up does anything here change from one second to the next.
            let isWaiting = !canSee || !canControl || !session.link.linked
            do { try await Task.sleep(for: .seconds(isWaiting ? 1 : 10)) } catch { return }
        }
    }

    /// macOS applies some permissions only to a freshly started app.
    private func reopen() {
        let settings = NSWorkspace.OpenConfiguration()
        settings.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: settings) { _, error in
            guard error == nil else { return }
            Task { @MainActor in NSApplication.shared.terminate(nil) }
        }
    }
}
