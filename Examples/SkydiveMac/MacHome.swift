import SwiftUI

struct MacHome: View {
    let session: MacSession
    @AppStorage("muse.consent.v1") private var consent = false
    @State private var canSee = MacPermissions.canSee
    @State private var canControl = MacPermissions.canControl
    @State private var newLink: MusePairingRecord?
    @State private var linkProblem = ""
    @State private var asking = false
    @State private var unlinking = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    private enum Step { case link, permissions, ready, running }
    private var step: Step {
        if session.active { return .running }
        if !session.link.linked { return .link }
        return canSee && canControl ? .ready : .permissions
    }
    private var connected: Bool { session.active && session.link.state == .ready }
    private var accent: Color { scheme == .dark ? Color(red: 0.45, green: 0.66, blue: 1) : Color(red: 0.11, green: 0.33, blue: 0.86) }
    private let stopRed = Color(red: 0.76, green: 0.1, blue: 0.18)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            horizon
            VStack(alignment: .leading, spacing: 20) {
                switch step {
                case .link: linkSteps
                case .permissions: permissions
                case .ready, .running: activity
                }
                Spacer(minLength: 0)
                footer
            }.padding(24)
        }
        .frame(width: 440, height: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .task { await watch() }
        .task { await session.prepare() }
        .alert("Let Muse use this Mac?", isPresented: $asking) {
            Button("Start") { consent = true; session.start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Until you press Stop, your Muse account can see the app in front and can click and type in it. That text and those pictures are sent to Meta’s Muse service. Muse can make mistakes. The Mac stays awake meanwhile. Stop at any time with \(MacStopKey.label).")
        }
        .alert("Use this Muse link?", isPresented: Binding(get: { newLink != nil }, set: { if !$0 { newLink = nil } })) {
            Button("Link this Mac") {
                // The very link that is described here, whatever the file says by now.
                linkProblem = newLink.map(session.link.use) == true ? "" : "That link did not work. Run the linking command again."
                MacStagedLink.discard()
            }
            Button("Not mine", role: .cancel) { MacStagedLink.discard() }
        } message: {
            Text("A link\(account) has arrived. Agree only if you just ran the linking command yourself. That account will be able to use this Mac whenever you press Start.")
        }
        .confirmationDialog("Unlink Muse from this Mac?", isPresented: $unlinking) {
            Button("Unlink", role: .destructive) { session.link.forget() }
        } message: { Text("Remove “\(MacCatalog.displayName)” in the Muse app as well.") }
    }

    /// The top of the window shows the state at a glance: calm sky when off, bright when Muse is in control.
    private var horizon: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: session.active
                           ? [Color(red: 0.05, green: 0.16, blue: 0.5), Color(red: 0.13, green: 0.42, blue: 0.95), Color(red: 0.62, green: 0.3, blue: 0.42)]
                           : [Color(red: 0.13, green: 0.2, blue: 0.34), Color(red: 0.34, green: 0.46, blue: 0.62)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Circle().fill(connected ? .green : session.active ? .yellow : .white.opacity(0.5)).frame(width: 8, height: 8)
                    Text(connected ? "On" : session.active ? "Connecting" : "Off").font(.callout.weight(.medium))
                }.accessibilityElement(children: .combine)
                Text(title).font(.system(size: 30, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(detail).font(.body).opacity(0.9).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white).shadow(color: .black.opacity(0.25), radius: 3, y: 1).padding(24)
        }
        .frame(height: 216)
        .animation(still ? nil : .easeInOut(duration: 0.4), value: session.active)
    }

    private var account: String {
        let name = String((newLink?.username ?? "").filter { !$0.isNewline }.prefix(60))
        return name.isEmpty ? "" : " for the Muse account “\(name)”"
    }
    private var title: String {
        switch step {
        case .link: "Link your Muse account"
        case .permissions: "Allow two things"
        case .ready: "Ready for Muse"
        case .running: connected ? "Muse can use this Mac" : "Connecting to Muse…"
        }
    }
    private var detail: String {
        switch step {
        case .link: return "A one-time setup. Your iPhone stays linked as it is."
        case .permissions: return "macOS asks you to allow these yourself."
        case .ready: return "Press Start, then ask Muse to do something on your Mac."
        case .running:
            if case .waiting(let reason) = session.link.state { return reason }
            return "Ask in the Muse app or on a call. Keep the Mac unlocked."
        }
    }

    // MARK: - Steps

    private var command: String {
        let folder = Bundle.main.object(forInfoDictionaryKey: "SkydiveSource") as? String ?? "."
        return "bash '\(folder)/Scripts/link-muse.sh' --mac"
    }

    private var linkSteps: some View {
        VStack(alignment: .leading, spacing: 14) {
            row(1, "Get a token", "At gadgets.muse.ai/settings/sdk-tokens. Treat it like a password.")
            row(2, "Run the linking command", "Paste it into Terminal, then paste the token when it asks.")
            Button("Copy linking command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }.padding(.leading, 34)
            row(3, "Add the device", "On your iPhone, in the Muse app, tap Add Device and choose MG-mac. If it asks for Wi-Fi, choose Use current connection.")
            if !linkProblem.isEmpty { problem(linkProblem) } else if !session.ending.isEmpty { problem(session.ending) }
        }
    }

    private func row(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.system(.title3, design: .rounded).bold()).foregroundStyle(accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }.accessibilityElement(children: .combine)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 18) {
            permission("Screen Recording", "So Muse can see the app in front.", canSee, MacPermissions.askToSee)
            permission("Accessibility", "So Muse can click and type, and so Skydive can check what it presses.", canControl, MacPermissions.askToControl)
            Text("Turn on Skydive Mac in each list. If a switch is on but still shows Allow here, reopen Skydive.").font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Reopen Skydive", action: reopen)
        }
    }

    private func permission(_ name: String, _ reason: String, _ allowed: Bool, _ ask: @escaping () -> Void) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if allowed { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else { Button("Allow…", action: ask).accessibilityLabel("Allow \(name)") }
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.ending.isEmpty && !session.active { problem(session.ending) }
            Text("What Muse did").font(.headline)
            if session.history.isEmpty {
                Text("Nothing yet. Try “Open a new tab in Chrome on my Mac”.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { ForEach(session.history) { entry in line(entry) } }
                }
            }
        }
    }

    private func line(_ entry: MacSession.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: entry.result == .done ? "checkmark.circle.fill" : entry.result == .running ? "circle.dotted" : "hand.raised.fill")
                .foregroundStyle(entry.result == .refused ? .orange : accent)
                .accessibilityLabel(entry.result == .done ? "Done" : entry.result == .running ? "Running" : "Not done")
            Text(entry.title)
            Spacer()
            Text([entry.thinking.map { String(format: "Muse %.1f s", $0) }, entry.seconds.map { String(format: "Mac %.1f s", $0) }].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Text(entry.date, style: .time).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var footer: some View {
        if step == .ready || step == .running {
            Button {
                if session.active { session.stop() } else if consent { session.start() } else { asking = true }
            } label: {
                Text(session.active ? "Stop" : session.canRead ? "Start" : "Getting ready, up to a minute…").font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 46).foregroundStyle(.white)
                    .background(session.active ? stopRed : Color(red: 0.11, green: 0.33, blue: 0.86), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain).disabled(!session.active && !session.canRead).opacity(session.active || session.canRead ? 1 : 0.6)
        }
        HStack {
            Text(session.active ? "Stop from anywhere: \(MacStopKey.label)" : "Banking, password and command apps stay off limits.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            if session.link.linked, !session.active { Button("Unlink…") { unlinking = true }.buttonStyle(.link) }
        }
    }

    // MARK: - Watching for changes

    private func watch() async {
        while !Task.isCancelled {
            canSee = MacPermissions.canSee
            canControl = MacPermissions.canControl
            if !session.link.linked, !session.active, newLink == nil { newLink = MacStagedLink.load() }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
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
