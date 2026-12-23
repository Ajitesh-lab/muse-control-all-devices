import CoreGraphics
import Foundation

enum MacButton: String, CaseIterable, Sendable { case left, double, right }

enum MacModifier: String, CaseIterable, Sendable { case command, shift, option, control }

/// A key with its modifiers, such as cmd+shift+t.
struct MacCombo: Equatable, Sendable {
    let key: String
    let modifiers: Set<MacModifier>

    init(_ key: String, _ modifiers: Set<MacModifier> = []) { self.key = key; self.modifiers = modifiers }

    static let named: Set<String> = ["return", "tab", "space", "delete", "forwarddelete", "escape", "up", "down", "left", "right",
                                     "home", "end", "pageup", "pagedown"]
    private static let aliases = ["enter": "return", "backspace": "delete", "esc": "escape", "plus": "=", "+": "=", "minus": "-", "page up": "pageup", "page down": "pagedown"]
    private static let modifierNames: [String: MacModifier] = [
        "cmd": .command, "command": .command, "shift": .shift, "opt": .option, "option": .option, "alt": .option, "ctrl": .control, "control": .control,
    ]
    var isCharacter: Bool { !Self.named.contains(key) }

    static func parse(_ text: String) throws -> MacCombo {
        let problem = MuseFailure("Give keys such as cmd+t, cmd+shift+n, return, tab, escape, delete, up, down, left, right, pageup or pagedown.")
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count >= 3, parts.suffix(2) == ["", ""] { parts.removeLast(2); parts.append("+") }
        guard let last = parts.popLast() else { throw problem }
        let key = aliases[last] ?? last
        guard named.contains(key) || (key.utf8.count == 1 && key.utf8.allSatisfy { (33...126).contains($0) }) else { throw problem }
        var modifiers = Set<MacModifier>()
        for part in parts {
            guard let modifier = modifierNames[part] else { throw problem }
            modifiers.insert(modifier)
        }
        return MacCombo(key, modifiers)
    }
}

enum MacRequest: Equatable, Sendable {
    case health
    case screen(image: Bool)
    case open(name: String?, url: URL?, newTab: Bool)
    case click(MuseTarget, MacButton, confirmed: Bool)
    case type(String, into: MuseTarget?, clear: Bool, enter: Bool, confirmed: Bool)
    case key(MacCombo, times: Int, confirmed: Bool)
    case scroll(MuseDirection, at: CGPoint?, pages: Double)
    case wait(Double)
    case expect(String)
    case run([MacRequest])
    /// Steps the device works through by itself while Muse talks.
    case job([MacRequest])
    case jobs(cancel: MuseJobPick?, wait: Double)

    static let maximumTextLength = 2000
    static let maximumSteps = 12
    static let maximumJobSteps = 60
    static let maximumRepeats = 30

    /// Muse's parameters are untrusted. Reject anything incomplete before touching the Mac.
    static func parse(_ command: String, _ params: [String: Any]) throws -> MacRequest {
        let confirmed = MuseRequest.flag(params["confirmed"]) ?? false
        switch command {
        case "device.health": return .health
        case "mac.screen": return .screen(image: MuseRequest.flag(params["include_image"]) ?? false)
        case "mac.open": return try open(params)
        case "mac.click":
            guard let target = try MuseRequest.target(params) else { throw MuseFailure("Give a label, or both x and y.") }
            let name = (params["button"] as? String)?.lowercased() ?? MacButton.left.rawValue
            guard let button = MacButton(rawValue: name) else { throw MuseFailure("Button must be left, double or right.") }
            return .click(target, button, confirmed: confirmed)
        case "mac.type":
            return .type(try typeable(params["text"]), into: try MuseRequest.target(params), clear: MuseRequest.flag(params["clear"]) ?? false,
                         enter: MuseRequest.flag(params["enter"]) ?? false, confirmed: confirmed)
        case "mac.key":
            let times = MuseRequest.number(params["times"]) ?? 1
            guard (1...Double(maximumRepeats)).contains(times) else { throw MuseFailure("Repeat a key 1 to \(maximumRepeats) times.") }
            return .key(try MacCombo.parse(params["keys"] as? String ?? ""), times: Int(times), confirmed: confirmed)
        case "mac.scroll": return try scroll(params)
        case "mac.wait":
            guard let seconds = MuseRequest.number(params["seconds"]) else { throw MuseFailure("Give a number of seconds.") }
            return .wait(min(10, max(0.1, seconds)))
        case "mac.expect":
            guard let text = params["text"] as? String, !MuseGuard.words(text).isEmpty else { throw MuseFailure("Give the text to look for.") }
            return .expect(text)
        case "mac.run":
            let isJob = MuseRequest.flag(params["background"]) ?? false
            let steps = try steps(params["steps"], limit: isJob ? maximumJobSteps : maximumSteps)
            return isJob ? .job(steps) : .run(steps)
        case "mac.jobs": return .jobs(cancel: try MuseRequest.pick(params["cancel"]), wait: min(40, max(0, MuseRequest.number(params["wait"]) ?? 0)))
        default: throw MuseFailure("Unknown command \(command.prefix(40)).")
        }
    }

    /// Every step is checked before the first one runs.
    private static func steps(_ value: Any?, limit: Int) throws -> [MacRequest] {
        let list = (value as? String).map { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } ?? value
        guard let steps = list as? [[String: Any]], !steps.isEmpty else {
            throw MuseFailure("Give steps as a JSON list, such as [{\"command\":\"open\",\"name\":\"Notes\"}].")
        }
        guard steps.count <= limit else {
            throw MuseFailure("Send at most \(limit) steps at a time." + (limit < maximumJobSteps ? " With background=true, up to \(maximumJobSteps)." : ""))
        }
        return try steps.enumerated().map { index, step in
            let name = (step["command"] as? String ?? "").replacingOccurrences(of: "mac.", with: "")
            guard !["run", "jobs", "screen"].contains(name) else {
                throw MuseFailure("Step \(index + 1): \(name) cannot be a step. Nothing was done.")
            }
            do { return try parse("mac." + name, step) }
            catch let failure as MuseFailure { throw MuseFailure("Step \(index + 1): \(failure.message) Nothing was done.") }
        }
    }

    private static let emptyTabs: Set<String> = ["about:blank", "about:newtab", "chrome://newtab", "chrome://new-tab-page", "edge://newtab"]

    private static func open(_ params: [String: Any]) throws -> MacRequest {
        let name = (params["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Muse may fill in every field, and has its own ways to say "a new tab".
        let given = (params["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isEmptyTab = emptyTabs.contains(given.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        let url = given.isEmpty || isEmptyTab ? nil : try MacGuard.address(given)
        let newTab = isEmptyTab || MuseRequest.flag(params["new_tab"]) ?? false
        guard name?.isEmpty == false || url != nil || newTab else { throw MuseFailure("Give the app's name, a web address, or both.") }
        guard (name?.count ?? 0) <= 60 else { throw MuseFailure("Use the app's name as shown in the Applications folder.") }
        return .open(name: name?.isEmpty == false ? name : nil, url: url, newTab: newTab)
    }

    private static func scroll(_ params: [String: Any]) throws -> MacRequest {
        guard let direction = MuseDirection(rawValue: (params["direction"] as? String ?? "").lowercased()) else {
            throw MuseFailure("Direction must be up, down, left or right.")
        }
        let pages = MuseRequest.number(params["pages"]) ?? 1
        guard (0.1...10).contains(pages) else { throw MuseFailure("Scroll 0.1 to 10 pages.") }
        switch (MuseRequest.number(params["x"]), MuseRequest.number(params["y"])) {
        case let (x?, y?): return .scroll(direction, at: CGPoint(x: x, y: y), pages: pages)
        case (nil, nil): return .scroll(direction, at: nil, pages: pages)
        default: throw MuseFailure("Give both x and y.")
        }
    }

    private static func typeable(_ value: Any?) throws -> String {
        guard let raw = value as? String else { throw MuseFailure("The text is missing.") }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard !text.isEmpty else { throw MuseFailure("The text is empty.") }
        guard text.utf16.count <= maximumTextLength else { throw MuseFailure("Type at most \(maximumTextLength) characters at a time.") }
        guard text.unicodeScalars.allSatisfy({ $0 == "\n" || $0.properties.generalCategory != .control }) else {
            throw MuseFailure("Tabs and control characters cannot be typed. Use mac.key for tab.")
        }
        let start = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !["javascript:", "data:", "vbscript:"].contains(where: start.hasPrefix) else { throw MuseFailure("Script addresses cannot be typed.") }
        return text
    }
}
