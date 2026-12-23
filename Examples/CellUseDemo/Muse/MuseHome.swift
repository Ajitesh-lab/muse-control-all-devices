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
        face.isNew = !consent
        face.problem = step == .running ? muse.talk.problem : problem.isEmpty ? muse.ending : problem
        face.needsMicrophone = step == .running && muse.talk.needsMicrophone
        return face
    }

    var body: some View {
        MuseStage(face: face, meter: muse.talk.sound.meter, act: { act() }, stop: { muse.stop(model) }, interrupt: { muse.talk.interrupt() })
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
                if phase == .active { handleShortcut() }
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
        guard phase == .active, let talking = SkydiveLaunch.shared.consume(), sheet == nil, !asking, step != .starting else { return }
        if step == .running { if talking { muse.setTalking(true) } } else { act(talking: talking) }
    }

    private func start() {
        guard starting == nil, !muse.active else { return }
        problem = ""
        starting = Task {
            defer { starting = nil }
            do {
                await MuseContacts.askOnce()
                try await model.restorePhone()
                guard !Task.isCancelled, phase == .active else { throw CancellationError() }
                try muse.start(model)
                if wantsTalk { muse.setTalking(true) }
            } catch {
                if !model.closing && (model.hasSession || model.connecting) { await model.stop() }
                guard !Task.isCancelled else { return }
                explain(error)
            }
        }
    }

    private func explain(_ error: any Error) {
        switch error as? GlideReconnectError {
        case .pairing, .choose: sheet = .phone
        case .tunnel: problem = "Skydive couldn’t start its local VPN. Pause any other VPN and try again."
        case .network: problem = "Check Wi-Fi and Skydive’s Local Network permission, then try again."
        case .portrait: problem = "Hold your iPhone upright and try again."
        case .busy: problem = "Phone control is busy. Try again in a moment."
        case .unavailable: problem = "Skydive couldn’t reach this iPhone. Check Wi-Fi and try again, or pair again in Settings."
        case nil: problem = (error as? MuseFailure)?.message ?? "The session couldn’t start. Try again."
        }
    }
}
