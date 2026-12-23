import SwiftUI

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
    @ScaledMetric private var orb = 150.0
    private let ink = Color(red: 0.09, green: 0.16, blue: 0.26)
    private let blue = Color(red: 0.14, green: 0.35, blue: 0.88)
    private let red = Color(red: 0.76, green: 0.1, blue: 0.18)

    private enum Sheet: String, Identifiable {
        case link, phone, settings
        var id: String { rawValue }
    }
    private enum Step { case link, phone, ready, starting, running }

    private var step: Step {
        if muse.active { return .running }
        if starting != nil { return .starting }
        if !muse.link.linked { return .link }
        return paired || model.phoneReady ? .ready : .phone
    }
    private var title: String {
        switch step {
        case .link: "Link your Muse account"
        case .phone: "Connect this iPhone"
        case .ready: "Ready for Muse"
        case .starting: "Getting ready…"
        case .running:
            switch muse.talk.state {
            case .off: muse.link.state == .ready ? "Muse can use this iPhone" : "Connecting to Muse…"
            case .connecting: "Calling Muse…"
            case .listening: "Listening"
            case .thinking: "Thinking…"
            case .speaking: "Muse is talking"
            }
        }
    }
    private var detail: String {
        switch step {
        case .link: return "A one-time setup with your Mac. After that, the Mac isn’t needed."
        case .phone: return "Set up screen and touch control."
        case .ready: return "Tap Talk to Muse, then just say what you want done."
        case .starting: return "Keep your iPhone upright."
        case .running:
            if case .waiting(let reason) = muse.link.state { return reason }
            guard muse.talk.isOn else { return "Tap Talk to Muse, or ask in the Muse app. Keep this iPhone unlocked, with the screen on." }
            return muse.talk.caption.isEmpty ? "Just speak. You can leave Skydive and use any app." : muse.talk.caption
        }
    }
    private var action: String {
        switch step {
        case .link: "Link Muse"
        case .phone: "Set up phone control"
        case .ready: "Talk to Muse"
        case .starting: "Cancel"
        case .running: muse.talk.isOn ? "Stop talking" : "Talk to Muse"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SkydiveBloom(size: orb, listening: muse.talk.isOn, visible: sheet == nil)
                    .padding(.top, 36)
                Text(title).font(.title.bold()).padding(.top, 28).accessibilityAddTraits(.isHeader)
                Text(detail).foregroundStyle(ink.opacity(0.75)).frame(maxWidth: 330).padding(.top, 10)
                if step != .running && step != .starting {
                    let note = problem.isEmpty ? muse.ending : problem
                    if !note.isEmpty { Text(note).foregroundStyle(.red).frame(maxWidth: 330).padding(.top, 16) }
                }
                if muse.talk.state == .speaking {
                    Button { muse.talk.interrupt() } label: {
                        Label("Interrupt", systemImage: "hand.raised.fill").font(.headline).padding(.horizontal, 22).frame(minHeight: 48)
                            .background(.white.opacity(0.85), in: Capsule())
                    }.buttonStyle(.plain).foregroundStyle(blue).padding(.top, 18)
                }
                if step == .running, !muse.talk.problem.isEmpty {
                    Text(muse.talk.problem).foregroundStyle(.red).frame(maxWidth: 330).padding(.top, 16)
                    if muse.talk.needsMicrophone, let settings = URL(string: UIApplication.openSettingsURLString) {
                        Link("Open Settings", destination: settings).font(.headline).padding(.top, 8)
                    }
                }
                if !muse.history.isEmpty { activityList.padding(.top, 28) }
            }
            .frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top) {
            HStack {
                Text("Skydive").font(.title3.bold())
                Spacer()
                Button { sheet = .settings } label: { Image(systemName: "gearshape").font(.title3).padding(10) }
                    .accessibilityLabel("Settings").disabled(step == .running || step == .starting)
            }.padding(.horizontal, 24).padding(.top, 6)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                Button { act() } label: {
                    Label(action, systemImage: muse.talk.isOn ? "mic.slash.fill" : "mic.fill")
                        .labelStyle(TalkLabel(showsIcon: step == .ready || step == .running))
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 58).foregroundStyle(.white)
                        .background(muse.talk.isOn ? red : blue, in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain)
                if step == .ready {
                    Button("Start without talking") { act(talking: false) }.frame(minHeight: 44)
                } else if step == .running {
                    Button("Stop session") { muse.stop(model) }.foregroundStyle(red).frame(minHeight: 44)
                }
            }.padding(.horizontal, 24).padding(.vertical, 10)
        }
        .multilineTextAlignment(.center).foregroundStyle(ink).tint(blue)
        .background(LinearGradient(colors: [Color(red: 0.88, green: 0.94, blue: 1), .white],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .preferredColorScheme(.light)
        .sheet(item: $sheet) { item in
            NavigationStack {
                switch item {
                case .link: MuseLinkGuide(link: muse.link)
                case .phone: PhoneSetup(model: model)
                case .settings: MuseSettings(model: model, link: muse.link)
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

    private var activityList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What Muse did").font(.headline)
            ForEach(muse.history) { entry in
                HStack(spacing: 10) {
                    Image(systemName: entry.result == .done ? "checkmark.circle.fill" : entry.result == .running ? "circle.dotted" : "hand.raised.fill")
                        .foregroundStyle(entry.result == .refused ? .orange : blue)
                        .accessibilityLabel(entry.result == .done ? "Done" : entry.result == .running ? "Running" : "Not done")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                        if let times = Self.times(entry) { Text(times).font(.caption).foregroundStyle(ink.opacity(0.6)) }
                    }
                    Spacer()
                    Text(entry.date, style: .time).foregroundStyle(ink.opacity(0.6))
                }.font(.subheadline)
            }
        }
        .multilineTextAlignment(.leading).padding(18)
        .background(.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 22))
    }

    private static func times(_ entry: MuseSession.Entry) -> String? {
        let parts = [entry.thinking.map { String(format: "Muse %.1f s", $0) }, entry.seconds.map { String(format: "iPhone %.1f s", $0) }]
        return parts.contains { $0 != nil } ? parts.compactMap { $0 }.joined(separator: " · ") : nil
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

private struct TalkLabel: LabelStyle {
    let showsIcon: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            if showsIcon { configuration.icon }
            configuration.title
        }
    }
}

private struct MuseLinkGuide: View {
    let link: MuseLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section {
                step(1, "Get a token", "On your Mac, open gadgets.muse.ai/settings/sdk-tokens and create a token. Treat it like a password.")
                step(2, "Allow community devices", "In the Muse app on this iPhone, open Settings, Devices, Developer mode, and turn on Allow community devices.")
                step(3, "Run the linking script", "With this iPhone unlocked and on the same Wi-Fi as your Mac, run Scripts/link-muse.sh on the Mac. Paste the token when it asks.")
                step(4, "Add the device", "In the Muse app, tap Add Device and choose MG-mac. If it asks for Wi-Fi, choose Use current connection.")
            } footer: {
                Text("The link is kept in this iPhone’s Keychain. This connection is unofficial and not made by Meta.")
            }
            if link.linked { Label("Linked", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        }
        .navigationTitle("Link Muse").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .task {
            // The script delivers the link while this page is open.
            while !Task.isCancelled && !link.linked {
                link.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "\(number).circle.fill").font(.title2).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

private struct MuseSettings: View {
    let model: ProbeModel
    let link: MuseLink
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false

    var body: some View {
        Form {
            Section("Phone") {
                NavigationLink { PhoneSetup(model: model) } label: { Label("Phone control", systemImage: "iphone") }
            }
            Section {
                if link.linked {
                    Label("Muse is linked", systemImage: "checkmark.circle")
                    Button("Unlink Muse", role: .destructive) { confirm = true }
                } else {
                    NavigationLink { MuseLinkGuide(link: link) } label: { Label("Link Muse", systemImage: "link") }
                }
            } header: { Text("Muse") } footer: {
                Text("Unlinking removes the link from this iPhone. Remove “\(MuseCatalog.displayName)” in the Muse app as well.")
            }
            Section("Safety") {
                Text("Skydive refuses banking, payment and password apps, and screens that ask for a passcode or card.")
                Text("Buttons such as Send, Buy and Delete need your OK in Muse. Skydive can’t recognize buttons that are only an icon, so Muse is told to ask you about those.")
            }.font(.subheadline)
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .confirmationDialog("Unlink Muse from this iPhone?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { link.forget() }
        }
    }
}
