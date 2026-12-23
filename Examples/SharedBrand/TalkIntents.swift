import AppIntents

/// Lets the Dynamic Island and the Action button reach the running session. Empty when there is none.
@MainActor final class SkydiveRemote {
    static let shared = SkydiveRemote()
    /// True starts talking, false stops, nil switches over.
    var onTalk: ((Bool?) -> Void)?
}

/// iOS runs these in the app, also in the background, and allows the first one to turn on the microphone there.
struct StartTalkingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Turn on Skydive’s microphone"
    static let isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveRemote.shared.onTalk?(true)
        return .result()
    }
}

struct StopTalkingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Turn off Skydive’s microphone"
    static let isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveRemote.shared.onTalk?(false)
        return .result()
    }
}
