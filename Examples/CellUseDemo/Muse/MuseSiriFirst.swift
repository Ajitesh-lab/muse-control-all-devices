import Foundation

/// Muse tends to open Clock or Music and tap through them, although Siri does the same in one step.
/// This turns the first such try back. The next one is let through, because Siri may have failed or the user may want to see the app.
struct MuseSiriFirst {
    private static let apps: Set<String> = ["clock", "music", "apple music", "reminders"]
    private static let window = 60.0
    private var lastTold: Date?

    /// Why `request` should go to Siri instead. Nil when it may go ahead.
    mutating func reason(against request: MuseRequest, at now: Date = Date()) -> String? {
        if Self.asksSiri(request) { lastTold = now; return nil }
        guard let app = Self.app(in: request) else { return nil }
        if let lastTold, now.timeIntervalSince(lastTold) < Self.window { return nil }
        lastTold = now
        return "Nothing was done. Do not use the \(app) app for this. Send phone.siri now with the whole request, such as \"Set a timer for 5 minutes\" or \"Play Back in Black by AC/DC\". Only if Siri has failed, or the user wants to see the app itself, send this again. In Music, never press play in the small player at the bottom: it holds the song from before."
    }

    private static func asksSiri(_ request: MuseRequest) -> Bool {
        switch request {
        case .siri: true
        case .run(let steps), .job(let steps): steps.contains(where: asksSiri)
        default: false
        }
    }

    private static func app(in request: MuseRequest) -> String? {
        switch request {
        case .open(let name): apps.contains(MuseGuard.words(name).joined(separator: " ")) ? name : nil
        case .run(let steps), .job(let steps): steps.lazy.compactMap(app).first
        default: nil
        }
    }
}
