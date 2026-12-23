import AppIntents
import Foundation
import Observation

// Handoff survives a cold launch in memory only. Never start sharing later
// from an old shortcut request or resume an explicitly paused session.
@MainActor @Observable final class SkydiveLaunch {
    static let shared = SkydiveLaunch()
    private(set) var pending: Date?
    private var talking = false

    func request(talking: Bool = false) { self.talking = talking; pending = Date() }
    /// Whether to start talking too. Nil when there is no recent request.
    func consume() -> Bool? {
        guard let pending else { return nil }
        self.pending = nil
        return (0...10).contains(-pending.timeIntervalSinceNow) ? talking : nil
    }
}

struct StartSkydiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Skydive"
    static let description = IntentDescription("Open Skydive and let your linked Muse account see and use this iPhone.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveLaunch.shared.request()
        return .result()
    }
}

/// For the Action button. Turns talking on or off in any app, and opens Skydive only when no session is running.
struct TalkToMuseIntent: AudioRecordingIntent {
    static let title: LocalizedStringResource = "Talk to Muse"
    static let description = IntentDescription("Start or stop talking with Muse out loud. Muse can see and use this iPhone meanwhile.")
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        if let toggle = SkydiveRemote.shared.onTalk {
            toggle(nil)
        } else {
            try await continueInForeground(alwaysConfirm: false)
            SkydiveLaunch.shared.request(talking: true)
        }
        return .result()
    }
}

struct SkydiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToMuseIntent(), phrases: [
            "Talk to Muse with \(.applicationName)",
            "Talk with \(.applicationName)"
        ], shortTitle: "Talk to Muse", systemImageName: "mic.fill")
        AppShortcut(intent: StartSkydiveIntent(), phrases: [
            "Start \(.applicationName)",
            "Start a session in \(.applicationName)"
        ], shortTitle: "Start Skydive", systemImageName: "waveform")
    }
}
