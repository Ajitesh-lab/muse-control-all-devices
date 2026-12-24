import AppIntents

/// Lets the Dynamic Island and the Action button reach the running session. Empty when there is none.
@MainActor final class SkydiveRemote {
    static let shared = SkydiveRemote()
    /// True starts talking, false stops, nil switches over.
    var onTalk: ((Bool?) -> Void)?
    /// True mutes the user, false lets Muse hear them again.
    var onMute: ((Bool) -> Void)?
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

/// The call goes on, but Muse cannot hear the user.
struct MuteIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mute Skydive’s microphone"
    static let isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveRemote.shared.onMute?(true)
        return .result()
    }
}

/// Separate from muting, so that a locked iPhone never lets anyone else talk to Muse.
struct UnmuteIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Unmute Skydive’s microphone"
    static let isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveRemote.shared.onMute?(false)
        return .result()
    }
}
