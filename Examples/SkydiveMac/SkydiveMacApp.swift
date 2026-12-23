import SwiftUI

@main struct SkydiveMacApp: App {
    @NSApplicationDelegateAdaptor(MacDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MacMenu(session: delegate.session, show: delegate.show)
        } label: {
            Image(systemName: delegate.session.active ? "cursorarrow.rays" : "cursorarrow")
                .accessibilityLabel(delegate.session.active ? "Skydive: Muse can use this Mac" : "Skydive: off")
        }
    }
}

@MainActor final class MacDelegate: NSObject, NSApplicationDelegate {
    let session = MacSession()
    private lazy var panel = MacPanel(session: session)

    private lazy var talkKey = MacHotKey(.talk) { [weak self] in
        self?.show()
        self?.session.toggleTalk()
    }

    func show() { panel.show() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        session.stepAside = { [weak self] in self?.panel.stepAside($0) ?? false }
        // With another app on the same shortcut, the microphone button still works.
        _ = talkKey.start()
        show()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return false }
    /// The menu bar item keeps running, so hiding the panel does not end a session by surprise.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { session.stop() }
}

private struct MacMenu: View {
    let session: MacSession
    let show: () -> Void

    var body: some View {
        Text(session.active ? (session.link.state == .ready ? "Muse can use this Mac" : "Connecting to Muse…") : "Muse cannot use this Mac")
        if session.active { Button("Stop (\(MacHotKey.Kind.stop.label))") { session.stop() } }
        Divider()
        // The panel opens too, so the user sees that the microphone is on.
        Button(session.talk.isOn ? "Stop Listening" : "Talk to Muse") { show(); session.toggleTalk() }
        Button("Show Skydive", action: show)
        Button("Quit Skydive") { NSApplication.shared.terminate(nil) }
    }
}
