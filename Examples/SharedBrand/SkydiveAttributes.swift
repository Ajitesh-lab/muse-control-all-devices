import ActivityKit

struct SkydiveAttributes: ActivityAttributes {
    /// Never holds anything Muse said, typed or read from the screen.
    struct ContentState: Codable, Hashable {
        var isLinked = false
        var isWorking = false
        var voice = Voice.off

        var title: String {
            if !isLinked { return "Connecting" }
            if isWorking { return "Working" }
            return voice == .off ? "Muse is on" : voice.title
        }
        var tone: MuseTone {
            if !isLinked { return .wait }
            if isWorking { return .work }
            return switch voice {
            case .off: .rest
            case .connecting: .wait
            case .listening: .listen
            case .thinking: .work
            case .speaking: .speak
            }
        }
    }

    /// Whether the microphone is on for a call with Muse.
    enum Voice: String, Codable {
        case off, connecting, listening, thinking, speaking

        var title: String {
            switch self {
            case .off: "Microphone off"
            case .connecting: "Calling"
            case .listening: "Listening"
            case .thinking: "Thinking"
            case .speaking: "Talking"
            }
        }
    }
}
