import Foundation

/// Catches Muse doing a finished thing again. It cannot see that the user closed an app on purpose,
/// so an app that is gone looks to Muse as if it never opened.
struct MuseRepeats {
    private static let window = 90.0
    private struct Done { let request: MuseRequest; let date: Date }
    private var opened: Done?
    private var sent = [Done]()
    private var typed = [(text: String, date: Date)]()
    /// A description that did not work is often tried again minutes later.
    private static let typingWindow = 240.0
    /// Twice is normal, such as the same words for two people. After that Muse is stuck.
    private static let typingLimit = 2
    /// Short words, such as a search, are often typed again for good reasons.
    private static let shortText = 12

    /// What to tell Muse instead of doing it again. Nil when it is not a repeat.
    func note(for request: MuseRequest, at now: Date = Date()) -> String? {
        if Self.texts(in: request).contains(where: { count($0, at: now) >= Self.typingLimit }) {
            return "Nothing was typed. You already typed exactly this \(Self.typingLimit) times and it did not do the job, so once more will not help. Compare it with everything the user asked for: is a time, day, name or app missing? Then type a better text with clear=true, or do it another way. Only if the same words are really needed again, repeat with again=true."
        }
        guard let request = Self.comparable(request) else { return nil }
        let past = sent + [opened].compactMap { $0 }
        guard past.contains(where: { $0.request == request && now.timeIntervalSince($0.date) < Self.window }) else { return nil }
        if case .message = request {
            return "Send was already pressed for this exact message a moment ago, so it was not sent again. If it is unclear whether it arrived, look at the chat. Only if the user has just asked to send it a second time, repeat with again=true."
        }
        if case .siri = request {
            return "You already asked Siri exactly this a moment ago, so it was not asked again. Look at the texts. If Siri did not do it, use the app instead. Only if the user has just asked for it again, repeat with again=true."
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

    /// Call after `text` was typed.
    mutating func typed(_ text: String, at now: Date = Date()) { typed = (typed + [(text, now)]).suffix(20) }

    /// What to tell Muse after it typed something. Nil when there was no longer text.
    func typingNote(for request: MuseRequest, at now: Date = Date()) -> String? {
        guard let most = Self.texts(in: request).map({ count($0, at: now) }).max(), most > 0 else { return nil }
        if most == 1 { return "The text was typed. Do not type it again. If the app is still working on it, use phone.wait and look again." }
        return "You have typed this same text \(most) times now. If it did not work, it is the text or the way that is wrong. Check for anything the user asked for that is missing from it, and change it."
    }

    private func count(_ text: String, at now: Date) -> Int {
        typed.count { Self.clean($0.text) == Self.clean(text) && now.timeIntervalSince($0.date) < Self.typingWindow }
    }

    private static func clean(_ text: String) -> String { MuseGuard.words(text).joined(separator: " ") }

    private static func texts(in request: MuseRequest) -> [String] {
        switch request {
        case .type(let text, _, _, _, _): clean(text).count >= shortText ? [text] : []
        case .run(let steps), .job(let steps): steps.flatMap(texts)
        default: []
        }
    }

    /// Only opening apps, asking Siri and sending messages. Scrolling or tapping twice is normal.
    private static func comparable(_ request: MuseRequest) -> MuseRequest? {
        switch request {
        case .open(let name): .open(MuseGuard.words(name).joined(separator: " "))
        case .message(let name, let number, let text, _): .message(to: MuseGuard.words(name).joined(separator: " "), number: number, text: text, confirmed: true)
        case .siri(let text, _): .siri(clean(text), confirmed: true)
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
