import SwiftUI

@main struct SkydiveMacApp: App {
    @NSApplicationDelegateAdaptor(MacDelegate.self) private var delegate
    @State private var session = MacSession()

    var body: some Scene {
        Window(MacCatalog.displayName, id: "main") {
            MacHome(session: session)
                .onAppear { delegate.session = session }
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }

        MenuBarExtra {
            MacMenu(session: session)
        } label: {
            Image(systemName: session.active ? "cursorarrow.rays" : "cursorarrow")
                .accessibilityLabel(session.active ? "Skydive: Muse can use this Mac" : "Skydive: off")
        }
    }
}

@MainActor final class MacDelegate: NSObject, NSApplicationDelegate {
    var session: MacSession?
    /// The menu bar item keeps running, so closing the window does not end a session by surprise.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { session?.stop() }
}

private struct MacMenu: View {
    let session: MacSession
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(session.active ? (session.link.state == .ready ? "Muse can use this Mac" : "Connecting to Muse…") : "Muse cannot use this Mac")
        if session.active { Button("Stop (\(MacStopKey.label))") { session.stop() } }
        Divider()
        // Starting happens in the window, where the user sees what they agree to.
        Button(session.active ? "Show Skydive" : "Open Skydive to Start…") {
            openWindow(id: "main")
            NSApplication.shared.activate()
        }
        Button("Quit Skydive") { NSApplication.shared.terminate(nil) }
    }
}
