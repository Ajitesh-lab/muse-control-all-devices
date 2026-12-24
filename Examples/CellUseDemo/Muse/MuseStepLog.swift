import Foundation

/// The last actions Muse took, to find out why something was slow or went another way.
/// Stays on this iPhone, and holds no typed text and nothing from the screen.
struct MuseStepLog: Codable {
    struct Step: Codable {
        let date: Date, command: String, seconds: Double, worked: Bool
        /// Only for commands whose reasons never quote the screen.
        let reason: String?
    }
    private(set) var steps = [Step]()
    private static let limit = 40

    func adding(_ command: String, began: Date, reply: [String: Any]) -> MuseStepLog {
        let payload = reply["payload"] as? [String: Any]
        let worked = reply["ok"] as? Bool == true && payload?["stopped_at"] == nil
        let reason = ["phone.siri", "phone.open"].contains(command) ? reply["error"] as? String : nil
        let step = Step(date: began, command: command, seconds: -began.timeIntervalSinceNow, worked: worked, reason: reason)
        var next = self
        next.steps = (steps + [step]).suffix(Self.limit)
        return next
    }

    func save() {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Losing this file harms nothing, so a full disk is no reason to stop.
        try? encoder.encode(self).write(to: folder.appending(path: "muse-steps.json"), options: .atomic)
    }
}
