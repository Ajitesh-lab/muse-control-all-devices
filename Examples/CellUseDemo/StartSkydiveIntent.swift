import AppIntents
import Foundation
import Observation

// Handoff survives a cold launch in memory only. Never start sharing later
// from an old shortcut request or resume an explicitly paused session.
@MainActor @Observable final class SkydiveLaunch {
    static let shared = SkydiveLaunch()
    private(set) var pending: Date?
    private var talking = false
    /// Siri can stay on the screen for a while before Skydive may act.
    private static let limit = 20.0

    func request(talking: Bool) { self.talking = talking; pending = Date() }
    /// Whether to start talking too. Nil when there is no recent request.
    func consume() -> Bool? {
        guard let pending else { return nil }
        self.pending = nil
        return (0...Self.limit).contains(-pending.timeIntervalSinceNow) ? talking : nil
    }
}

struct StartSkydiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Skydive"
    static let description = IntentDescription("Open Skydive and start talking with Muse. Muse can see and use this iPhone meanwhile.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveLaunch.shared.request(talking: true)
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

/// For "Hey Siri, hand off to Skydive". Never use the words "call" or "ring" in a phrase or title: Siri then phones someone.
/// Only ever starts a call, so saying it twice does not hang up.
/// Always opens Skydive: iOS reliably allows the microphone there, and phone control has to start there.
struct CallSkydiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Hand off to Skydive"
    static let description = IntentDescription("Open Skydive and start talking with Muse out loud. Muse can see and use this iPhone meanwhile.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveLaunch.shared.request(talking: true)
        return .result()
    }
}

struct SkydiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CallSkydiveIntent(), phrases: [
            "Hand off to \(.applicationName)",
            "Let me talk to \(.applicationName)",
            "\(.applicationName) time",
            "Talk to \(.applicationName)"
        ], shortTitle: "Hand off to Skydive", systemImageName: "waveform.badge.mic")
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
