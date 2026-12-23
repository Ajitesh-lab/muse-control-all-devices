import Foundation

/// Catches Muse doing a finished thing again. It cannot see that the user closed an app on purpose,
/// so an app that is gone looks to Muse as if it never opened.
struct MuseRepeats {
    private static let window = 90.0
    private struct Done { let request: MuseRequest; let date: Date }
    private var opened: Done?
    private var sent = [Done]()

    /// What to tell Muse instead of doing it again. Nil when it is not a repeat.
    func note(for request: MuseRequest, at now: Date = Date()) -> String? {
        guard let request = Self.comparable(request) else { return nil }
        let past = sent + [opened].compactMap { $0 }
        guard past.contains(where: { $0.request == request && now.timeIntervalSince($0.date) < Self.window }) else { return nil }
        if case .message = request {
            return "Send was already pressed for this exact message a moment ago, so it was not sent again. If it is unclear whether it arrived, look at the chat. Only if the user has just asked to send it a second time, repeat with again=true."
        }
        return "You already did this, and it worked. If the app is no longer on the screen, the user closed it on purpose. Leave it closed and tell the user nothing. Only if the user has just asked for it again, repeat with again=true."
    }

    /// Call after `request` has worked.
    mutating func finished(_ request: MuseRequest, _ payload: [String: Any], at now: Date = Date()) {
        if case .message = request {
            opened = nil
            // "unclear" counts too: a missing message is better than a double one.
            guard payload["sent"] as? Bool == true || payload["sent"] is String, let request = Self.comparable(request) else { return }
            sent = (sent + [Done(request: request, date: now)]).suffix(10)
            return
        }
        if let request = Self.comparable(request) {
            opened = payload["stopped_at"] == nil ? Done(request: request, date: now) : nil
        } else if Self.leavesApp(request) { opened = nil }
    }

    /// Only opening apps and sending messages. Scrolling or tapping twice is normal.
    private static func comparable(_ request: MuseRequest) -> MuseRequest? {
        switch request {
        case .open(let name): .open(MuseGuard.words(name).joined(separator: " "))
        case .message(let name, let number, let text, _): .message(to: MuseGuard.words(name).joined(separator: " "), number: number, text: text, confirmed: true)
        case .run(let steps):
            if case .open? = steps.first { steps.count == 1 ? comparable(steps[0]) : request } else { nil }
        default: nil
        }
    }

    private static func leavesApp(_ request: MuseRequest) -> Bool {
        switch request {
        case .home: true
        case .run(let steps): steps.contains { if case .open = $0 { true } else { $0 == .home } }
        default: false
        }
    }
}
