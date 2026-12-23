import CoreGraphics
import Foundation

/// The app in front, and the only windows of it that may be read or clicked.
struct MacFront: Equatable, Sendable {
    let pid: Int32
    let bundle: String
    let name: String
    /// The window that takes the typing, and every window of the same app lying over it.
    let window: UInt32
    let windows: [UInt32]
    let titles: [String]
    /// The page a browser shows.
    let address: String?
    let secureInput: Bool
    let isBrowser: Bool
    /// Why it is not known what is in front, such as a browser that has not said which page it shows.
    var problem: String? = nil
}

/// The control under a point, with its place as fractions of the screen.
struct MacElement: Equatable, Sendable {
    let role: String
    let label: String
    let frame: CGRect
    var isText: Bool { MacFocus.textRoles.contains(role) }
}

/// What the keyboard would type into.
struct MacFocus: Equatable, Sendable {
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    let role: String
    let subrole: String
    let label: String
    let inWeb: Bool
    /// What the browser's own address bar holds, when that is the active field.
    var address: String? = nil
    var isSecure: Bool { subrole == "AXSecureTextField" }
    var isText: Bool { Self.textRoles.contains(role) }
    var isSearch: Bool {
        let words = Set(MuseGuard.words(label))
        // A page can name its message box "search", so names count only outside pages.
        return subrole == "AXSearchField" || role == "AXSearchField" || !inWeb && !words.isDisjoint(with: ["search", "find", "address"])
    }
}

/// Checks that run on this Mac, whatever Muse decides.
enum MacGuard {
    // MARK: - Apps, windows and pages

    /// Typing in these runs commands, reveals secrets, controls another device, or could approve Muse's own requests.
    private static let blockedBundles: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty", "com.mitchellh.ghostty", "org.alacritty", "co.zeit.hyper",
        "com.github.wez.wezterm", "org.tabby", "com.raphaelamorim.rio", "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
        "com.apple.dt.xcode", "com.panic.nova", "com.sublimetext.4", "com.exafunction.windsurf", "com.anthropic.claudefordesktop", "com.anysphere.sand", "com.meta.endo",
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.wallet", "com.apple.screensharing", "com.apple.screencontinuity",
        "com.apple.securityagent", "com.apple.loginwindow", "com.apple.spotlight", "com.apple.universalcontrol", "com.apple.migrateassistant",
        "com.apple.diskutility", "com.apple.directoryutility", "com.apple.coreservices.uiagent", "com.apple.usernotificationcenter",
        "com.raycast.macos", "com.runningwithcrayons.alfred", "com.microsoft.rdc.macos", "com.teamviewer.teamviewer", "com.philandro.anydesk", "com.realvnc.vncviewer",
    ]
    private static let blockedFamilies = ["dev.warp.", "com.microsoft.vscode", "com.jetbrains.", "com.todesktop.", "dev.zed.", "com.openai.codex", "com.1password.",
                                          "com.agilebits.", "com.lastpass.", "com.bitwarden.", "com.dashlane.", "org.keepass", "com.vscodium"]
    private static let blockedNames: Set<String> = ["terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "script editor", "automator", "shortcuts", "keychain access",
                                                    "screen sharing", "iphone mirroring", "muse", "claude", "codex", "cursor", "visual studio code", "xcode"]
    private static let blockedTitles = [
        "paypal", "venmo", "cash app", "zelle", "coinbase", "robinhood", "revolut", "capital one", "wells fargo", "american express",
        "1password", "lastpass", "bitwarden", "dashlane", "password manager", "passwords", "keychain", "wallet", "google pay", "apple pay",
        "netbanking", "net banking", "online banking", "credit union", "authenticator",
    ]
    /// Everything else in System Settings can weaken security, and search there jumps straight to it.
    private static let freePanes: Set<String> = ["displays", "sound", "appearance", "wallpaper", "screen saver", "bluetooth", "battery", "energy", "general", "about", "storage",
                                                 "keyboard", "mouse", "trackpad", "notifications", "focus", "control center", "menu bar", "desktop dock", "siri", "spotlight",
                                                 "date time", "language region", "printers scanners", "game center"]
    private static let blockedHosts = [
        "chase.com", "paypal.com", "paypal.me", "venmo.com", "cash.app", "zellepay.com", "wellsfargo.com", "citi.com", "capitalone.com", "americanexpress.com", "discover.com",
        "schwab.com", "fidelity.com", "vanguard.com", "etrade.com", "robinhood.com", "coinbase.com", "binance.com", "kraken.com", "revolut.com", "wise.com", "monzo.com",
        "n26.com", "stripe.com", "barclays.co.uk", "hsbc.com", "hsbc.co.uk", "onlinesbi.sbi", "sbi.co.in", "phonepe.com", "paytm.com", "razorpay.com", "zerodha.com", "groww.in",
        "pay.google.com", "wallet.google.com", "payments.google.com", "passwords.google.com", "1password.com", "1password.eu", "1password.ca", "lastpass.com", "bitwarden.com", "dashlane.com",
        "muse.ai", "meta.ai", "claude.ai", "shell.cloud.google.com", "github.dev", "vscode.dev",
        "localtest.me", "lvh.me", "nip.io", "sslip.io", "traefik.me",
    ]

    static let blockedApp = MuseFailure("Skydive does not open or use banking, payment or password apps, or apps that can run commands or control other devices.")
    static let blockedPage = MuseFailure("Skydive does not open or use banking, payment or password pages, browser settings, or pages on the local network.")

    static func isBlockedApp(bundle: String, name: String) -> Bool {
        let id = bundle.lowercased()
        return blockedBundles.contains(id) || blockedFamilies.contains(where: id.hasPrefix)
            || blockedNames.contains(clean(name)) || MuseGuard.isBlockedApp(name)
    }

    private static func clean(_ text: String) -> String { MuseGuard.words(text).joined(separator: " ") }

    /// Whole words, so "Apple Payment" is not "Apple Pay".
    private static func contains(_ phrases: some Sequence<String>, in text: String) -> Bool {
        let padded = " " + clean(text) + " "
        return phrases.contains { padded.contains(" \($0) ") }
    }

    /// Why nothing of the app in front may be read or used. Nil when it may.
    static func refusal(_ front: MacFront) -> MuseFailure? {
        if front.secureInput {
            return MuseFailure("A password field is active on the Mac. The user has to do this part, or close the app that is asking for a password.")
        }
        if isBlockedApp(bundle: front.bundle, name: front.name) { return blockedApp }
        let isMedia = showsMedia(front)
        if !isMedia, front.titles.contains(where: { contains(blockedTitles, in: $0) }) { return blockedPage }
        if let problem = front.problem { return MuseFailure(problem) }
        if front.isBrowser {
            if !isMedia, front.titles.contains(where: { contains(["bank", "banking"], in: $0) }) { return blockedPage }
            if let address = front.address, isBlockedAddress(address) { return blockedPage }
        }
        if front.bundle == "com.apple.systempreferences", front.titles.contains(where: { !freePanes.contains(clean($0)) }) {
            return MuseFailure("Security and account settings are off limits. The user has to change those.")
        }
        return nil
    }

    /// Places full of other people's words, where a video called "Best wallets" is not a wallet. Their sign-in pages have other addresses.
    private static let mediaHosts: Set<String> = [
        "youtube.com", "music.youtube.com", "google.com", "google.co.uk", "news.google.com", "bing.com", "duckduckgo.com", "reddit.com", "x.com", "twitter.com",
        "tiktok.com", "netflix.com", "open.spotify.com", "twitch.tv", "imdb.com", "bbc.co.uk", "bbc.com", "theguardian.com", "en.wikipedia.org", "wikipedia.org",
    ]
    private static func showsMedia(_ front: MacFront) -> Bool {
        guard front.isBrowser, let parts = front.address.flatMap(URLComponents.init(string:)), parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
              mediaHosts.contains(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) else { return false }
        let path = parts.path.lowercased()
        return !["login", "signin", "account", "password", "settings", "pay"].contains(where: path.contains)
    }

    private static func isBlockedHost(_ raw: String) -> Bool {
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let labels = host.split(separator: ".")
        // Numbers and single names lead to this Mac or the local network, where tools can run commands.
        guard labels.count >= 2, !host.contains(":"), let last = labels.last, last.allSatisfy(\.isLetter) || last.hasPrefix("xn--"),
              !["local", "localhost", "internal", "lan", "home"].contains(String(last)) else { return true }
        return labels.contains { $0.contains("bank") } || blockedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func isBlockedAddress(_ address: String) -> Bool {
        guard let parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased() else { return true }
        switch scheme {
        case "http", "https":
            return isBlockedHost(parts.host ?? "")
        case "about", "file", "favorites", "topsites": return false
        case "chrome", "edge", "brave", "arc", "vivaldi", "opera":
            return !["newtab", "new-tab-page", "new-tab-page-third-party"].contains(parts.host ?? "")
        default: return true
        }
    }

    /// What Return would open from the browser's address bar. Words to search for are fine.
    static func isBlockedEntry(_ raw: String) -> Bool {
        // Browsers read full-width letters and dots as ordinary ones.
        let text = raw.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "\u{3002}", with: ".").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["javascript:", "data:", "vbscript:", "view-source:", "file:"].contains(where: text.hasPrefix) { return true }
        if text.contains("://") { return isBlockedAddress(text) }
        // A scheme such as chrome: or file:, but not a port as in example.com:8080.
        if text.range(of: #"^[a-z][a-z0-9+.-]*:[^\s0-9]"#, options: .regularExpression) != nil { return true }
        let place = text.split(whereSeparator: { "/?#\\".contains($0) }).first.map(String.init) ?? ""
        let host = place.split(separator: "@").last.map(String.init) ?? ""
        let name = host.replacingOccurrences(of: #":\d*$"#, with: "", options: .regularExpression)
        // Words are a search. A place may still be followed by a path with spaces in it.
        if name.contains(where: \.isWhitespace) { return false }
        if text.contains(where: \.isWhitespace), !host.contains("."), !host.contains(":"), host != "localhost" { return false }
        // One plain word is a search, unless it is written as a place.
        if !name.contains("."), name == text, name != "localhost", !name.contains(":") { return false }
        return isBlockedHost(name)
    }

    /// A web address Muse wants to open.
    static func address(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://"), text.range(of: #"^[A-Za-z0-9.-]+\.[A-Za-z]{2,}([/?#].*)?$"#, options: .regularExpression) != nil { text = "https://" + text }
        guard text.utf8.count <= 2000, let parts = URLComponents(string: text), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host?.isEmpty == false, parts.user == nil, parts.password == nil, let url = parts.url else {
            throw MuseFailure("Only ordinary http and https web addresses can be opened.")
        }
        guard !isBlockedAddress(text) else { throw blockedPage }
        return url
    }

    // MARK: - Private screens

    private static let secretPhrases = ["cvv", "cvc", "name on card", "card details", "forgot password", "forgot your password", "recovery phrase", "seed phrase",
                                        "recovery key", "touch id or enter", "enter the password", "private key", "filevault"]
    private static let secretShapes = #"(sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|mgst_\w{12,}|AKIA[0-9A-Z]{16}|xox[abpr]-[\w-]{10,}|AIza[\w-]{30,}|BEGIN [A-Z ]*PRIVATE KEY)"#

    /// Screens that ask for or show a password, card or key. Nothing of them leaves the Mac.
    static func isPrivate(_ texts: [MuseText], _ front: MacFront) -> Bool {
        let isMedia = showsMedia(front)
        // A sentence about passwords is not a form that asks for one.
        let short = isMedia ? [] : texts.filter { MuseGuard.words($0.text).count <= 10 }
        if MuseGuard.isSecretScreen(short) || short.contains(where: { ["password", "passcode"].contains(clean($0.text)) || contains(secretPhrases, in: $0.text) }) { return true }
        return texts.contains { item in
            item.text.range(of: secretShapes, options: .regularExpression) != nil
                || (front.isBrowser && item.box.midY < 0.15 && showsBlockedAddress(item.text, onlyLocal: front.address != nil))
        }
    }

    /// The address bar, read from the picture, in case the browser does not report its page.
    private static func showsBlockedAddress(_ text: String, onlyLocal: Bool) -> Bool {
        text.split(separator: " ").contains { word in
            let host = word.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "").split(whereSeparator: { "/?#".contains($0) }).first
                .map { $0.replacingOccurrences(of: #":\d+$"#, with: "", options: .regularExpression) } ?? ""
            if host.lowercased() == "localhost" || host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil { return true }
            // The browser named its page, so another name up here is a bookmark or a tab.
            guard !onlyLocal else { return false }
            guard host.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil else { return false }
            return isBlockedHost(host)
        }
    }

    // MARK: - Clicks

    private static let riskyWords: Set<String> = [
        "submit", "confirm", "install", "uninstall", "allow", "authorize", "approve", "accept", "agree", "replace", "discard", "trash", "bin", "quit",
        "book", "reserve", "format", "merge", "reply", "overwrite", "revert", "wipe", "clear", "disable",
    ]
    private static let riskyPhrases = ["don t save", "log out", "sign out", "shut down", "turn off", "check out", "place order"]
    /// These say nothing about what they agree to.
    private static let vague: Set<String> = ["ok", "yes", "continue", "proceed"]
    private static let blockedMenus = ["log out", "lock screen", "shut down", "restart", "sleep", "force quit", "developer tools", "javascript console", "show javascript console", "browser console", "web developer tools", "show page source", "show page resources", "inspect",
                                       "inspect element", "view source", "show web inspector", "start screen sharing", "services", "new terminal at folder", "new terminal tab at folder"]
    private static let runnable = [".command", ".tool", ".sh", ".zsh", ".scpt", ".scptd", ".applescript", ".workflow", ".action", ".shortcut", ".pkg", ".mpkg", ".terminal",
                                   ".mobileconfig", ".jar", ".py", ".dmg", ".app", ".prefpane", ".webloc", ".inetloc", ".fileloc", ".kext"]
    private static let buttonRoles: Set<String> = ["AXButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXTab"]

    static func isRisky(_ label: String, isControl: Bool = false) -> Bool {
        let parts = MuseGuard.words(label), clean = parts.joined(separator: " ")
        if MuseGuard.needsConfirmation(label) || vague.contains(clean) { return true }
        // A control's own name can be long, such as "Send message to Mum now". A line of text that long is not a button.
        guard !parts.isEmpty, parts.count <= (isControl ? 10 : 4) else { return false }
        return parts.contains(where: riskyWords.contains) || contains(riskyPhrases, in: clean)
            || (isControl && parts.contains { MuseGuard.needsConfirmation($0) })
    }

    /// Everything known about what a click would press: the control's own name, and the words on or beside it.
    private static func labels(at point: CGPoint, element: MacElement?, texts: [MuseText]) -> [String] {
        if let element, buttonRoles.contains(element.role), element.frame.width < 0.5, element.frame.height < 0.2, element.frame.contains(point) {
            return [element.label] + texts.filter { element.frame.contains($0.center) }.map(\.text)
        }
        let area = CGRect(x: point.x, y: point.y, width: 0, height: 0)
        let near = texts.filter { $0.box.insetBy(dx: -0.025, dy: -0.018).intersects(area.insetBy(dx: -0.0001, dy: -0.0001)) }.map(\.text)
        return (element.map { [$0.label] } ?? []) + near
    }

    /// The word at a point of a line, and its neighbours, as the place within the line is an estimate.
    private static func words(at point: CGPoint, _ texts: [MuseText]) -> [String] {
        texts.filter { $0.box.contains(point) && $0.box.width > 0 }.flatMap { item -> [String] in
            let words = item.text.split(separator: " "), place = (point.x - item.box.minX) / item.box.width * Double(item.text.count)
            var end = 0
            let index = words.firstIndex { end += $0.count + 1; return Double(end) > place } ?? words.count - 1
            return words.indices.filter { abs($0 - index) <= 1 }.map { String(words[$0]) }
        }
    }

    static func check(click point: CGPoint, _ button: MacButton, element: MacElement?, texts: [MuseText], front: MacFront, asked: String? = nil, secretClipboard: Bool, confirmed: Bool) throws {
        // Several buttons may be read as one long line, so what was asked for, or the words at the point, count by themselves too.
        let labels = (labels(at: point, element: element, texts: texts) + (asked.map { [$0] } ?? words(at: point, texts))).filter { !$0.isEmpty }
        if element?.role == "AXMenuBarItem", labels.contains(where: { clean($0) == "apple" }) { throw MuseFailure("The Apple menu is off limits.") }
        for label in labels {
            let words = MuseGuard.words(label)
            if words.count <= 4, MuseGuard.isBlockedApp(label) || contains(blockedTitles, in: label) { throw blockedApp }
            if button == .double, isBlockedApp(bundle: "", name: label) { throw blockedApp }
            if secretClipboard, words.first == "paste" { throw secretPaste }
            let file = label.trimmingCharacters(in: .whitespaces).lowercased()
            if button != .right, runnable.contains(where: file.hasSuffix) { throw MuseFailure("Files that install or run something are off limits. The user has to open those.") }
        }
        if element?.role == "AXMenuItem" || element?.role == "AXMenuBarItem", let label = element.map({ clean($0.label) }) {
            let isBlocked = blockedMenus.contains { label == $0 || label.hasPrefix($0 + " ") }
            if isBlocked { throw MuseFailure("That menu item is off limits.") }
            if front.bundle == "com.apple.finder", label == "open" || label.hasPrefix("open with") || label.hasPrefix("open in") {
                throw MuseFailure("Double-click the file by its name instead, so Skydive can check it.")
            }
        }
        guard !confirmed, button != .right, element?.isText != true else { return }
        let isControl = element.map { buttonRoles.contains($0.role) } ?? false
        if let risky = labels.enumerated().first(where: { isRisky($1, isControl: isControl && $0 == 0) })?.element {
            throw needsYes("\"\(risky.prefix(60))\" may send, buy, delete or change something.")
        }
    }

    private static func needsYes(_ what: String) -> MuseFailure {
        MuseFailure("needs_confirmation: \(what) Tell the user exactly what will happen. Repeat with confirmed=true only if they asked for this exact action or say yes.")
    }

    private static let secretPaste = MuseFailure("The clipboard holds a password. It is not pasted.")

    // MARK: - Keys

    private static let freeOptionKeys: Set<String> = ["left", "right", "up", "down", "f", "v"]
    private static let freeControlKeys: Set<String> = ["tab", "a", "e", "k"]
    private static let shiftScreenshots: Set<String> = ["3", "4", "5", "6"]
    private static let documentApps: Set<String> = [
        "com.apple.notes", "com.apple.textedit", "com.apple.iwork.pages", "com.apple.iwork.numbers", "com.apple.iwork.keynote", "com.apple.stickies", "com.apple.reminders",
        "com.apple.freeform", "com.microsoft.word", "com.microsoft.excel", "com.microsoft.powerpoint", "md.obsidian", "notion.id", "net.shinyfrog.bear", "net.ankiweb.dtop",
    ]
    private static let documentHosts: Set<String> = ["docs.google.com"]

    /// A spreadsheet's active cell takes typing. In a web page or a list, the same role may be a row of shortcuts.
    static func isField(_ focus: MacFocus?, _ front: MacFront) -> Bool {
        guard let focus else { return false }
        return focus.isText || (focus.role == "AXCell" && !focus.inWeb && documentApps.contains(front.bundle.lowercased()))
    }

    /// Browser shortcuts that open tools for running code.
    private static let toolKeys: Set<String> = ["c", "e", "i", "j", "k", "m"]
    private static let menuFree: Set<String> = ["up", "down", "left", "right", "escape"]

    /// Shortcuts that leave the app in front, end the session, or open tools that run code.
    private static func isOffLimits(_ combo: MacCombo) -> Bool {
        let held = combo.modifiers, key = combo.key
        if held.contains(.control) { return !held.subtracting([.control, .shift]).isEmpty || !freeControlKeys.contains(key) && key != "return" }
        if key == "space" { return !held.subtracting([.shift]).isEmpty }
        guard held.contains(.command) else { return false }
        if ["tab", "escape"].contains(key) { return true }
        if held.contains(.option) { return !freeOptionKeys.contains(key) }
        return held.contains(.shift) && (key == "q" || shiftScreenshots.contains(key))
    }

    static func check(key combo: MacCombo, focus: MacFocus?, defaultButton: String?, front: MacFront, menuOpen: Bool = false, secretClipboard: Bool, confirmed: Bool) throws {
        if focus?.isSecure == true { throw MuseFailure("This is a password field. The user has to do this part.") }
        guard !isOffLimits(combo) else { throw MuseFailure("That shortcut is off limits. Use mac.open to switch apps.") }
        let held = combo.modifiers, key = combo.key, hasCommand = held.contains(.command)
        // Return would pick the marked item without the checks that a click gets.
        guard !menuOpen || menuFree.contains(key) else { throw MuseFailure("A menu is open. Click the menu item by its label, or press escape first.") }
        if front.isBrowser, hasCommand, held.contains(.shift), toolKeys.contains(key) { throw MuseFailure("That shortcut is off limits.") }
        if key == "return", front.isBrowser, let entry = focus?.address, isBlockedEntry(entry) { throw blockedPage }
        if hasCommand, key == "v", secretClipboard { throw secretPaste }
        if front.bundle == "com.apple.finder", hasCommand, ["o", "down"].contains(key) {
            throw MuseFailure("Double-click the file by its name instead, so Skydive can check it.")
        }
        guard !confirmed else { return }
        if key == "return" { return try checkReturn(held, focus: focus, defaultButton: defaultButton, front: front) }
        if hasCommand, key == "q" { throw needsYes("This quits \(front.name).") }
        if hasCommand, key == "d", defaultButton != nil { throw needsYes("In this dialog, cmd+D may discard changes.") }
        if hasCommand, held.contains(.shift), key == "d", front.bundle == "com.apple.mail" { throw needsYes("This sends the email.") }
        let inText = isField(focus, front)
        if ["delete", "forwarddelete"].contains(key), !inText { throw needsYes("No text field is active, so this may delete an item.") }
        if key == "space", !inText, held.isEmpty {
            guard let focus, !isRisky(focus.label, isControl: true) else { throw needsYes("Space may press the active button.") }
        }
        if combo.isCharacter, !hasCommand, !held.contains(.control), !inText { throw noField }
    }

    private static let noField = needsYes("No text field is active, so typing may trigger shortcuts. Click the field first.")

    /// Return can send a message, submit a form or press a dialog's button. It is free only where that is known not to happen.
    private static func checkReturn(_ held: Set<MacModifier>, focus: MacFocus?, defaultButton: String?, front: MacFront) throws {
        if held.contains(.command) || held.contains(.control) { throw needsYes("This shortcut often sends or submits.") }
        guard let focus else { throw needsYes("It is not known what Return would press.") }
        if !isField(focus, front) {
            let button = [focus.label, defaultButton ?? ""].first { isRisky($0, isControl: true) }
            if let button { throw needsYes("Return may press \"\(button.prefix(60))\".") }
            guard !focus.label.isEmpty || !buttonRoles.contains(focus.role) else { throw needsYes("Return may press an unnamed button.") }
            return
        }
        if let defaultButton {
            guard !isRisky(defaultButton, isControl: true), !defaultButton.isEmpty else { throw needsYes("Return presses \"\(defaultButton.prefix(60))\".") }
            return
        }
        if focus.isSearch || held.contains(.shift) || held.contains(.option) { return }
        let host = front.address.flatMap { URLComponents(string: $0)?.host?.lowercased() } ?? ""
        let isDocument = focus.inWeb ? documentHosts.contains(host) && focus.role == "AXTextArea" : documentApps.contains(front.bundle.lowercased())
        guard isDocument else { throw needsYes("Return may send or submit what is in this field.") }
    }

    static func check(typing text: String, focus: MacFocus?, defaultButton: String?, front: MacFront, menuOpen: Bool = false, confirmed: Bool) throws {
        guard !menuOpen else { throw MuseFailure("A menu is open. Press escape first.") }
        if focus?.isSecure == true { throw MuseFailure("This is a password field. The user has to do this part.") }
        guard confirmed || isField(focus, front) else { throw noField }
        if text.contains("\n") {
            try check(key: MacCombo("return"), focus: focus, defaultButton: defaultButton, front: front, secretClipboard: false, confirmed: confirmed)
        }
    }
}
