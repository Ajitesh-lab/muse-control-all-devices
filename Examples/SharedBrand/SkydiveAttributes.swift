import ActivityKit

struct SkydiveAttributes: ActivityAttributes {
    /// Never holds anything Muse said, typed or read from the screen.
    struct ContentState: Codable, Hashable {
        var isLinked = false
        var isWorking = false
        var isMuted = false
        var voice = Voice.off

        var title: String {
            if voice == .connecting || voice == .reconnecting { return voice.title }
            if !isLinked { return "Connecting" }
            if isWorking { return "Working" }
            if isMuted, voice == .listening { return "Muted" }
            return voice == .off ? "Muse is on" : voice.title
        }
        var tone: MuseTone {
            if !isLinked { return .wait }
            if isWorking { return .work }
            return switch voice {
            case .off: .rest
            case .connecting, .reconnecting: .wait
            case .listening: isMuted ? .rest : .listen
            case .thinking: .work
            case .speaking: .speak
            }
        }
    }

    /// Whether the microphone is on for a call with Muse.
    enum Voice: String, Codable {
        case off, connecting, reconnecting, listening, thinking, speaking

        var title: String {
            switch self {
            case .off: "Microphone off"
            case .connecting: "Calling"
            case .reconnecting: "Reconnecting"
            case .listening: "Listening"
            case .thinking: "Thinking"
            case .speaking: "Talking"
            }
        }
    }
}
