import ActivityKit

struct SkydiveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: Phase = .ready
        var levels = [Int](repeating:0,count:5)
        var turns = 0
        var issue: ControlIssue?
        var voice = Voice.off
        var title: String { issue?.title ?? phase.title }
        var sharingActive: Bool { phase.sharingActive }
        var feedbackNote: SessionNote? {
            if case .feedback(let note) = phase { return note }
            return nil
        }
    }

    /// Whether the microphone is on for a call with Muse. Never holds any words.
    enum Voice: String, Codable {
        case off, connecting, listening, thinking, speaking

        var title: String {
            switch self {
            case .off: "Microphone off"
            case .connecting: "Calling Muse"
            case .listening: "Listening"
            case .thinking: "Thinking"
            case .speaking: "Muse is talking"
            }
        }
        var symbol: String {
            switch self {
            case .off: "mic.slash.fill"
            case .connecting: "ellipsis"
            case .listening: "mic.fill"
            case .thinking: "sparkles"
            case .speaking: "waveform"
            }
        }
    }

    enum Phase: Codable, Hashable {
        case ready, sharing, paused, feedback(SessionNote)

        var title: String {
            switch self {
            case .ready: "Connecting"
            case .sharing: "Muse can use this iPhone"
            case .paused: "Sharing paused"
            case .feedback(let note):
                switch note.kind {
                case .reply: "Reply"
                case .done: "Done"
                case .progress: "Working"
                case .help: "Needs help"
                }
            }
        }

        var sharingActive: Bool {
            switch self {
            case .sharing, .feedback: true
            default: false
            }
        }
    }
}
