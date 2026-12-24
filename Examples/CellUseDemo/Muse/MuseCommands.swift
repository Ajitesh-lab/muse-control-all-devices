import CoreGraphics
import Foundation

/// Every coordinate Muse sees or sends uses this space, which is also the size
/// of the screenshots it receives. (0, 0) is the top left corner.
struct MuseSpace: Equatable, Sendable {
    static let referenceWidth = 600.0
    let width: Double
    let height: Double

    init(imageWidth: Int, imageHeight: Int, referenceWidth: Double = Self.referenceWidth) {
        width = referenceWidth
        height = (referenceWidth * Double(imageHeight) / Double(max(1, imageWidth))).rounded()
    }

    func fraction(_ point: CGPoint) -> CGPoint? {
        let x = point.x / width, y = point.y / height
        guard x.isFinite, y.isFinite, (0..<1).contains(x), (0..<1).contains(y) else { return nil }
        return CGPoint(x: x, y: y)
    }
}

/// One line of text on the screen, as fractions of the screen from the top left.
struct MuseText: Equatable, Sendable {
    let text: String
    let box: CGRect
    var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }

    /// Short on purpose. Muse reads this after every action, and reading takes it time.
    func payload(in space: MuseSpace) -> [Any] {
        [text, Int((box.midX * space.width).rounded()), Int((box.midY * space.height).rounded())]
    }
}

struct MuseFailure: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

enum MuseTarget: Equatable, Sendable {
    case point(CGPoint)
    case label(String, index: Int?)
}

enum MuseKey: String, CaseIterable, Sendable {
    case enter, backspace, escape, tab, up, down, left, right
}

enum MuseDirection: String, CaseIterable, Sendable { case up, down, left, right }

enum MuseRequest: Equatable, Sendable {
    case health
    case screen(image: Bool)
    case tap(MuseTarget, confirmed: Bool)
    case type(String, into: MuseTarget?, clear: Bool, enter: Bool, confirmed: Bool)
    case key(MuseKey, confirmed: Bool)
    case scroll(MuseDirection)
    case drag(from: CGPoint, to: CGPoint)
    case open(String)
    case home
    case back
    case wait(Double)
    case expect(String, top: Bool)
    case run([MuseRequest])
    /// Steps the device works through by itself while Muse talks.
    case job([MuseRequest])
    case jobs(cancel: MuseJobPick?, wait: Double)
    /// `number` is the label of one of the contact's numbers.
    case message(to: String, number: String?, text: String, confirmed: Bool)
    /// A request typed to Siri, which is quicker than using an app by hand.
    case siri(String, confirmed: Bool)

    static let maximumTextLength = 500
    static let maximumMessageBytes = 2000
    static let maximumSteps = 12
    static let maximumSiriLength = 120
    static let maximumJobSteps = 60

    /// Muse's parameters are untrusted. Reject anything incomplete before touching the phone.
    static func parse(_ command: String, _ params: [String: Any]) throws -> MuseRequest {
        let confirmed = flag(params["confirmed"]) ?? false
        switch command {
        case "device.health": return .health
        case "phone.screen": return .screen(image: flag(params["include_image"]) ?? true)
        case "phone.home": return .home
        case "phone.back": return .back
        case "phone.tap":
            guard let target = try target(params) else { throw MuseFailure("Give a label, or both x and y.") }
            return .tap(target, confirmed: confirmed)
        case "phone.type":
            let text = try typeable(params["text"])
            return .type(text, into: try target(params), clear: flag(params["clear"]) ?? false,
                         enter: flag(params["enter"]) ?? false, confirmed: confirmed)
        case "phone.key":
            guard let name = params["key"] as? String, let key = MuseKey(rawValue: name.lowercased()) else {
                throw MuseFailure("Use one of these keys: " + MuseKey.allCases.map(\.rawValue).joined(separator: ", ") + ".")
            }
            return .key(key, confirmed: confirmed)
        case "phone.swipe": return try swipe(params)
        case "phone.open":
            let name = try typeable(params["name"])
            guard name.count <= 32 else { throw MuseFailure("Use the app's name as shown under its icon.") }
            return .open(name)
        case "phone.siri":
            // Song and artist names often have accents, which cannot be typed.
            let plain = (params["request"] as? String)?.trimmingCharacters(in: .whitespaces).applyingTransform(.stripDiacritics, reverse: false)
            let request = try typeable(plain)
            guard !MuseGuard.words(request).isEmpty, request.count <= maximumSiriLength else {
                throw MuseFailure("Give one short request, \(maximumSiriLength) characters at most.")
            }
            try MuseGuard.check(siri: request, confirmed: confirmed)
            return .siri(request, confirmed: confirmed)
        case "phone.wait":
            guard let seconds = number(params["seconds"]) else { throw MuseFailure("Give a number of seconds.") }
            return .wait(min(10, max(0.1, seconds)))
        case "phone.expect":
            guard let text = params["text"] as? String, !MuseGuard.words(text).isEmpty else { throw MuseFailure("Give the text to look for.") }
            return .expect(text, top: flag(params["top"]) ?? false)
        case "phone.message":
            guard let name = params["to"] as? String, (1...80).contains(name.count), !MuseGuard.words(name).isEmpty else {
                throw MuseFailure("Give the contact's name in to.")
            }
            return .message(to: name, number: params["number"] as? String, text: try messageText(params["text"]), confirmed: confirmed)
        case "phone.run":
            let isJob = flag(params["background"]) ?? false
            let steps = try steps(params["steps"], limit: isJob ? maximumJobSteps : maximumSteps)
            return isJob ? .job(steps) : .run(steps)
        case "phone.jobs": return .jobs(cancel: try MuseRequest.pick(params["cancel"]), wait: min(40, max(0, number(params["wait"]) ?? 0)))
        default: throw MuseFailure("Unknown command \(command.prefix(40)).")
        }
    }

    /// Every step is checked before the first one runs.
    private static func steps(_ value: Any?, limit: Int) throws -> [MuseRequest] {
        let list = (value as? String).map { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? value
        guard let steps = list as? [[String: Any]], !steps.isEmpty else {
            throw MuseFailure("Give steps as a JSON list, such as [{\"command\":\"open\",\"name\":\"Notes\"}].")
        }
        guard steps.count <= limit else {
            throw MuseFailure("Send at most \(limit) steps at a time." + (limit < maximumJobSteps ? " With background=true, up to \(maximumJobSteps)." : ""))
        }
        return try steps.enumerated().map { index, step in
            let name = (step["command"] as? String ?? "").replacingOccurrences(of: "phone.", with: "")
            guard !["run", "jobs", "screen", "message"].contains(name) else {
                throw MuseFailure("Step \(index + 1): \(name) cannot be a step. Nothing was done.")
            }
            do { return try parse("phone." + name, step) }
            catch let failure as MuseFailure { throw MuseFailure("Step \(index + 1): \(failure.message) Nothing was done.") }
        }
    }

    private static func swipe(_ params: [String: Any]) throws -> MuseRequest {
        if let name = params["direction"] as? String {
            guard let direction = MuseDirection(rawValue: name.lowercased()) else {
                throw MuseFailure("Direction must be up, down, left or right.")
            }
            return .scroll(direction)
        }
        guard let x = number(params["from_x"]), let y = number(params["from_y"]),
              let endX = number(params["to_x"]), let endY = number(params["to_y"]) else {
            throw MuseFailure("Give a direction, or all of from_x, from_y, to_x and to_y.")
        }
        return .drag(from: CGPoint(x: x, y: y), to: CGPoint(x: endX, y: endY))
    }

    static func pick(_ value: Any?) throws -> MuseJobPick? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = (value as? String)?.trimmingCharacters(in: .whitespaces).lowercased() {
            if text.isEmpty { return nil }
            if text == "all" { return .all }
            if let id = Int(text) { return .one(id) }
        }
        guard let id = number(value), (0..<1_000_000).contains(id) else { throw MuseFailure("Give the task's number in cancel, or all.") }
        return .one(Int(id))
    }

    static func target(_ params: [String: Any]) throws -> MuseTarget? {
        if let label = (params["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            let index = number(params["index"])
            guard index.map({ $0 >= 0 && $0 < 1000 }) ?? true else { throw MuseFailure("The index is out of range.") }
            return .label(label, index: index.map { Int($0) })
        }
        switch (number(params["x"]), number(params["y"])) {
        case let (x?, y?): return .point(CGPoint(x: x, y: y))
        case (nil, nil): return nil
        default: throw MuseFailure("Give both x and y.")
        }
    }

    private static func messageText(_ value: Any?) throws -> String {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw MuseFailure("The text is missing.")
        }
        guard text.count <= maximumTextLength, text.utf8.count <= maximumMessageBytes else {
            throw MuseFailure("Send at most \(maximumTextLength) characters at a time.")
        }
        guard text.unicodeScalars.allSatisfy({ $0 == "\n" || $0.properties.generalCategory != .control }) else {
            throw MuseFailure("The text has characters that cannot be sent.")
        }
        return text
    }

    /// The phone's keyboard link accepts printable US-ASCII only.
    private static func typeable(_ value: Any?) throws -> String {
        guard let raw = value as? String else { throw MuseFailure("The text is missing.") }
        let replacements: [Character: String] = ["\u{2019}": "'", "\u{2018}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
                                                 "\u{2013}": "-", "\u{2014}": "-", "\u{2026}": "...", "\u{00A0}": " "]
        let text = raw.map { replacements[$0] ?? String($0) }.joined()
        guard !text.isEmpty else { throw MuseFailure("The text is empty.") }
        guard text.utf8.count <= maximumTextLength else {
            throw MuseFailure("Type at most \(maximumTextLength) characters at a time.")
        }
        guard text.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw MuseFailure("Only plain English letters, numbers and punctuation can be typed. Emoji, accents and line breaks are not supported.")
        }
        return text
    }

    /// JSON booleans also bridge to numbers, so tell them apart.
    private static func isBoolean(_ value: Any?) -> Bool {
        (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
    }
    static func flag(_ value: Any?) -> Bool? { isBoolean(value) ? value as? Bool : nil }
    static func number(_ value: Any?) -> Double? {
        guard !isBoolean(value), let number = (value as? NSNumber)?.doubleValue, number.isFinite else { return nil }
        return number
    }
}

/// Checks that run on the phone, whatever Muse decides. They read visible words
/// only. MuseIcon covers send buttons without words.
enum MuseGuard {
    private static let blockedNames: Set<String> = [
        "wallet", "passwords", "paypal", "venmo", "cash app", "zelle", "coinbase", "robinhood", "revolut", "chase",
        "wells fargo", "capital one", "citi mobile", "1password", "lastpass", "bitwarden", "dashlane", "duo mobile",
    ]
    private static let blockedParts = ["authenticator", "banking", "credit union"]
    private static let secretScreens = [
        "enter passcode", "enter iphone passcode", "enter your passcode", "double click to pay",
        "enter password", "enter your password", "apple account password", "card number", "security code",
    ]
    private static let riskyWords: Set<String> = [
        "send", "pay", "buy", "purchase", "order", "checkout", "subscribe", "delete", "erase", "remove", "post",
        "publish", "transfer", "donate", "unsubscribe", "reset", "call", "facetime",
    ]
    private static let riskyPhrases = ["place order", "check out", "sign out", "log out", "turn off", "book now"]

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func isBlockedApp(_ name: String) -> Bool {
        let parts = words(name), clean = parts.joined(separator: " ")
        return blockedNames.contains(clean) || parts.contains("bank") || blockedParts.contains { clean.contains($0) }
    }

    /// "Cash" would let iPhone search pick Cash App.
    static func isPartOfBlockedName(_ name: String) -> Bool {
        let clean = words(name).joined(separator: " ")
        return clean.isEmpty || blockedNames.contains { $0.hasPrefix(clean) }
    }

    static func isSecretScreen(_ texts: [MuseText]) -> Bool {
        texts.contains { item in
            let clean = words(item.text).joined(separator: " ")
            return secretScreens.contains { clean.contains($0) }
        }
    }

    /// Buttons are short. A sentence that merely mentions "send" is not a button.
    static func needsConfirmation(_ label: String) -> Bool {
        let parts = words(label), clean = parts.joined(separator: " ")
        guard !parts.isEmpty, parts.count <= 4 else { return false }
        return parts.contains { riskyWords.contains($0) } || riskyPhrases.contains { clean.contains($0) }
    }

    private static let riskySiriWords = riskyWords.union([
        "text", "message", "email", "mail", "reply", "tell", "share", "cancel", "clear", "unlock", "disarm", "dial", "phone", "ring",
    ])

    /// Siri acts at once and has no send button to stop at, so the words themselves are checked.
    static func check(siri request: String, confirmed: Bool) throws {
        var parts = words(request)
        // A title such as "Call Me Maybe" is harmless. Anything added after it may not be.
        if parts.first == "play" { parts = Array(parts.drop { !["and", "then", "also"].contains($0) }) }
        let clean = " " + parts.joined(separator: " ") + " "
        if parts.contains("bank") || blockedNames.contains(where: { clean.contains(" \($0) ") }) || blockedParts.contains(where: { clean.contains($0) }) {
            throw blockedApp
        }
        guard !confirmed, parts.contains(where: { riskySiriWords.contains($0) }) || riskyPhrases.contains(where: { clean.contains($0) }) else { return }
        throw MuseFailure("needs_confirmation: Siri would do this at once. Repeat with confirmed=true only if the user asked for exactly this or says yes. To text someone, use phone.message.")
    }

    /// The text under a tap, with a margin for the button around it.
    static func text(at point: CGPoint, in texts: [MuseText]) -> MuseText? {
        texts.filter { $0.box.insetBy(dx: -0.03, dy: -0.012).contains(point) }
            .min { hypot($0.center.x - point.x, $0.center.y - point.y) < hypot($1.center.x - point.x, $1.center.y - point.y) }
    }

    /// A button is larger than its words. Without text right under the tap, use the nearest text in the same row.
    static func governingText(at point: CGPoint, in texts: [MuseText]) -> MuseText? {
        func gap(_ item: MuseText) -> Double { max(item.box.minX - point.x, point.x - item.box.maxX, 0) }
        return text(at: point, in: texts)
            ?? texts.filter { $0.box.insetBy(dx: 0, dy: -0.022).minY...$0.box.insetBy(dx: 0, dy: -0.022).maxY ~= point.y }
                .min { gap($0) < gap($1) }
    }

    /// A Home Screen icon sits right above its name.
    static func isBlockedIcon(at point: CGPoint, in texts: [MuseText]) -> Bool {
        texts.contains {
            isBlockedApp($0.text) && abs($0.center.x - point.x) <= 0.1
                && ($0.box.minY - 0.09...$0.box.maxY + 0.012).contains(point.y)
        }
    }

    static func check(point: CGPoint, in texts: [MuseText], confirmed: Bool) throws {
        if isBlockedIcon(at: point, in: texts) { throw blockedApp }
        try check(tap: governingText(at: point, in: texts)?.text, confirmed: confirmed)
    }

    static let sendIcon = MuseFailure("needs_confirmation: This looks like a send button. Check who the chat is with and the exact text first. Repeat with confirmed=true only if the user asked for this exact message or says yes. To text a contact, phone.message does these checks itself.")
    static let blockedApp = MuseFailure("Skydive does not open or use banking, payment or password apps.")

    static func check(tap label: String?, confirmed: Bool) throws {
        guard let label else { return }
        if isBlockedApp(label) { throw blockedApp }
        if needsConfirmation(label) && !confirmed {
            throw MuseFailure("needs_confirmation: \"\(label.prefix(60))\" may send, buy, delete or change something. Tell the user exactly what will happen. Repeat with confirmed=true only if they asked for this exact action or say yes.")
        }
    }
}

/// The apps this phone reports as installed, one "bundle<tab>name" per line.
enum MuseApps {
    static func find(_ name: String, in list: String) -> (bundle: String, name: String)? {
        let wanted = MuseGuard.words(name)
        let apps = list.split(separator: "\n").compactMap { line -> (bundle: String, name: String)? in
            let parts = line.split(separator: "\t")
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        guard !wanted.isEmpty else { return nil }
        let exact = apps.filter { MuseGuard.words($0.name) == wanted }
        // "Google Chrome" is called Chrome on the phone, and "Gmail" may be "Gmail - Email by Google".
        let close = apps.filter {
            let words = Set(MuseGuard.words($0.name))
            return !words.isEmpty && (words.isSubset(of: wanted) || words.isSuperset(of: wanted))
        }
        let matches = exact.isEmpty ? close : exact
        return matches.count == 1 ? matches[0] : nil
    }
}

enum MuseLabel {
    /// Prefers an exact match. Several matches need an index rather than a guess.
    static func find(_ label: String, index: Int?, in texts: [MuseText]) throws -> MuseText {
        let wanted = MuseGuard.words(label).joined(separator: " ")
        guard !wanted.isEmpty else { throw MuseFailure("The label has no letters or numbers. Use x and y.") }
        func clean(_ item: MuseText) -> String { MuseGuard.words(item.text).joined(separator: " ") }
        let exact = texts.filter { clean($0) == wanted }
        let matches = exact.isEmpty ? texts.filter { clean($0).contains(wanted) } : exact
        guard !matches.isEmpty else { throw MuseFailure("\"\(label.prefix(60))\" is not on the screen.") }
        if let index {
            guard matches.indices.contains(index) else { throw MuseFailure("There are only \(matches.count) matches.") }
            return matches[index]
        }
        guard matches.count == 1 else {
            throw MuseFailure("\(matches.count) places match \"\(label.prefix(60))\". Repeat with index, counting from 0 at the top.")
        }
        return matches[0]
    }
}
