import SwiftUI

/// One wave, one word, and the button that matters now.
struct MuseHome: View {
    @State private var model = ProbeModel()
    @State private var muse = MuseSession()
    @AppStorage("glide.connectedOnce") private var paired = false
    @AppStorage("muse.consent.v1") private var consent = false
    @State private var starting: Task<Void, Never>?
    @State private var problem = ""
    @State private var sheet: Sheet?
    @State private var asking = false
    @State private var wantsTalk = true
    @Environment(\.scenePhase) private var phase

    private enum Sheet: String, Identifiable {
        case link, phone, settings, activity
        var id: String { rawValue }
    }

    private var step: MuseFace.Step {
        if muse.active { return .running }
        if starting != nil { return .starting }
        if !muse.link.linked { return .link }
        return paired || model.phoneReady ? .ready : .phone
    }
    private var face: MuseFace {
        var face = MuseFace(step: step, talk: muse.talk.state, isConnected: muse.link.state == .ready, isWorking: muse.isWorking)
        if case .waiting(let reason) = muse.link.state { face.waiting = reason }
        face.caption = muse.talk.caption
        face.isMuted = muse.talk.isMuted
        face.isReconnecting = muse.talk.isReconnecting
        if muse.isPhoneComing { face.note = "Connecting phone control. Keep your iPhone upright." }
        face.isNew = !consent
        face.problem = step == .running && !muse.talk.problem.isEmpty ? muse.talk.problem : problem.isEmpty ? muse.ending : problem
        face.needsMicrophone = step == .running && muse.talk.needsMicrophone
        return face
    }

    var body: some View {
        MuseStage(face: face, meter: muse.talk.sound.meter, act: { act() }, mute: { muse.setMuted(!muse.talk.isMuted) }, stop: { starting?.cancel(); problem = ""; muse.stop(model) }, interrupt: { muse.talk.interrupt() })
            .overlay(alignment: .topTrailing) { menu.padding(.horizontal, 20).padding(.top, 8) }
            .sheet(item: $sheet) { item in
                NavigationStack {
                    switch item {
                    case .link: MuseLinkGuide(link: muse.link)
                    case .phone: PhoneSetup(model: model)
                    case .settings: MuseSettings(model: model, link: muse.link)
                    case .activity: MuseHistory(entries: muse.history)
                    }
                }
            }
            .alert("Let Muse use this iPhone?", isPresented: $asking) {
                Button("Start session") { consent = true; start() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Until you tap Stop, your Muse account can see whatever is on the screen, including notifications, and can tap, type and send messages in your apps. While you talk, the microphone is on. Your voice, screen text and pictures are sent to Meta’s Muse service. Muse can make mistakes.")
            }
            .onChange(of: phase) { _, phase in
                if phase == .background && starting != nil { starting?.cancel() }
                if phase == .active { muse.link.refresh() }
                if phase != .inactive {
                    model.sceneChanged(isBackground: phase == .background, streamingAudio: muse.active)
                }
                if phase == .active {
                    handleShortcut()
                    // Skydive was left before phone control was ready.
                    if muse.active, !muse.hasPhone { connectPhone() }
                }
            }
            .onChange(of: SkydiveLaunch.shared.pending, initial: true) { _, _ in handleShortcut() }
    }

    private var menu: some View {
        Menu {
            if step == .ready { Button("Start without talking", systemImage: "iphone") { act(talking: false) } }
            Button("What Muse did", systemImage: "clock") { sheet = .activity }.disabled(muse.history.isEmpty)
            Button("Settings", systemImage: "gearshape") { sheet = .settings }.disabled(step == .running || step == .starting)
        } label: {
            Image(systemName: "ellipsis").font(.title3.weight(.medium)).frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: .circle)
        }
        .tint(.primary).accessibilityLabel("More")
    }

    private func act(talking: Bool = true) {
        wantsTalk = talking
        switch step {
        case .link: sheet = .link
        case .phone: sheet = .phone
        case .ready: if consent { start() } else { asking = true }
        case .starting: starting?.cancel()
        case .running: muse.setTalking(nil)
        }
    }

    private func handleShortcut() {
        guard phase == .active, let talking = SkydiveLaunch.shared.consume() else { return }
        // Someone calling hands-free cannot close these first. The setup guides stay open.
        if sheet == .activity || sheet == .settings { sheet = nil }
        guard sheet == nil, !asking else { return }
        guard step != .starting else { wantsTalk = wantsTalk || talking; return }
        if step == .running { if talking { muse.setTalking(true) } } else { act(talking: talking) }
    }

    private func start() {
        guard starting == nil, !muse.active else { return }
        problem = ""
        // The call never waits for phone control, which can take many seconds.
        if wantsTalk { do { try muse.start(model, talking: true) } catch { return explain(error) } }
        connectPhone()
    }

    private func connectPhone() {
        guard starting == nil else { return }
        problem = ""
        muse.isPhoneComing = true
        starting = Task {
            defer { starting = nil; muse.isPhoneComing = false }
            do {
                await MuseContacts.askOnce()
                let isOnCall = muse.active
                try await model.restorePhone()
                try Task.checkCancellation()
                // The call ended, and the session with it, while phone control was connecting.
                if isOnCall, !muse.active { throw CancellationError() }
                if !muse.active { try muse.start(model, talking: wantsTalk) }
                muse.attach(model)
            } catch {
                if !model.closing && (model.hasSession || model.connecting) { await model.stop() }
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                explain(error)
            }
        }
    }

    private func explain(_ error: any Error) {
        switch error as? GlideReconnectError {
        case .pairing, .choose:
            // Do not cover a call with the setup guide.
            if muse.active { problem = "Phone control isn’t connected. Set it up in Settings after this call." } else { sheet = .phone }
        case .tunnel: problem = "Skydive couldn’t start its local VPN. Pause any other VPN and try again."
        case .network: problem = "Check Wi-Fi and Skydive’s Local Network permission, then try again."
        case .portrait: problem = "Hold your iPhone upright and try again."
        case .busy: problem = "Phone control is busy. Try again in a moment."
        case .unavailable: problem = "Skydive couldn’t reach this iPhone. Check Wi-Fi and try again, or pair again in Settings."
        case nil: problem = (error as? MuseFailure)?.message ?? "The session couldn’t start. Try again."
        }
    }
}
