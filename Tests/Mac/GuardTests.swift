import CoreGraphics
import Foundation

func parse(_ command: String, _ json: String = "{}") -> MacRequest? {
    let params = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    return try? MacRequest.parse(command, params)
}
func combo(_ text: String) -> MacCombo { try! MacCombo.parse(text) }
func text(_ value: String, _ x: Double, _ y: Double) -> MuseText {
    MuseText(text: value, box: CGRect(x: x - 0.04, y: y - 0.01, width: 0.08, height: 0.02))
}
func front(_ bundle: String = "com.apple.Notes", name: String = "Notes", titles: [String] = ["Shopping"], address: String? = nil,
           secure: Bool = false, browser: Bool = false, problem: String? = nil) -> MacFront {
    MacFront(pid: 1, bundle: bundle, name: name, window: 7, windows: [7], titles: titles, address: address, secureInput: secure, isBrowser: browser, problem: problem)
}
func passes(_ work: () throws -> Void) -> Bool { do { try work(); return true } catch { return false } }

for entry in ["127。0。0。1", "１２７.0.0.1", "127.0.0.1/a b", "localhost/a b", "localhost:8080/a b"] { expect(MacGuard.isBlockedEntry(entry), "local address: \(entry)") }
for entry in ["and/or meaning", "weather in berlin", "example.com/a b", "what is 3.5 plus 2"] { expect(!MacGuard.isBlockedEntry(entry), "fine to search or open: \(entry)") }
expect(MacGuard.refusal(front("com.apple.systempreferences", name: "System Settings", titles: ["Wi-Fi"])) != nil, "network settings can redirect everything")

// Parsing
expectEqual(parse("mac.click", #"{"label":"File"}"#), .click(.label("File", index: nil), .left, confirmed: false), "label click")
expectEqual(parse("mac.click", #"{"x":1,"y":2,"button":"right"}"#), .click(.point(CGPoint(x: 1, y: 2)), .right, confirmed: false), "right click")
expectEqual(parse("mac.click", #"{"x":1,"y":2,"button":"middle"}"#), nil, "unknown button")
expectEqual(parse("mac.click"), nil, "click needs a target")
expectEqual(parse("mac.click", #"{"label":"A","confirmed":"true"}"#), .click(.label("A", index: nil), .left, confirmed: false), "a string does not confirm")
expectEqual(parse("mac.type", #"{"text":"Grüße 👋\nबाय"}"#), .type("Grüße 👋\nबाय", into: nil, clear: false, enter: false, confirmed: false), "any language, emoji and lines")
expectEqual(parse("mac.type", "{\"text\":\"a\\u001b[A\"}"), nil, "control characters")
expectEqual(parse("mac.type", "{\"text\":\"a\\tb\"}"), nil, "tab would move the focus")
expectEqual(parse("mac.type", #"{"text":" JavaScript:alert(1)"}"#), nil, "script address")
expectEqual(parse("mac.type", "{\"text\":\"" + String(repeating: "x", count: 2001) + "\"}"), nil, "too long")
expectEqual(parse("mac.key", #"{"keys":"cmd+t"}"#), .key(MacCombo("t", [.command]), times: 1, confirmed: false), "combination")
expectEqual(parse("mac.key", #"{"keys":"Shift + Command + ]"}"#), .key(MacCombo("]", [.command, .shift]), times: 1, confirmed: false), "spelled out")
expectEqual(parse("mac.key", #"{"keys":"cmd++"}"#), .key(MacCombo("=", [.command]), times: 1, confirmed: false), "zoom in")
expectEqual(parse("mac.key", #"{"keys":"Enter","times":3}"#), .key(MacCombo("return"), times: 3, confirmed: false), "repeats")
for bad in ["", "cmd", "cmd+", "cmd+foo", "a+b", "cmd+é", "hyper+a"] { expectEqual(parse("mac.key", "{\"keys\":\"\(bad)\"}"), nil, "bad keys \(bad)") }
expectEqual(parse("mac.key", #"{"keys":"tab","times":500}"#), nil, "too many repeats")
expectEqual(parse("mac.scroll", #"{"direction":"down"}"#), .scroll(.down, at: nil, pages: 1), "scroll")
expectEqual(parse("mac.scroll", #"{"direction":"down","x":5}"#), nil, "half a point")
expectEqual(parse("mac.open", #"{"name":"Chrome","new_tab":true}"#), .open(name: "Chrome", url: nil, newTab: true), "new tab")
expectEqual(parse("mac.open", #"{"url":"https://example.com/a?b=c"}"#), .open(name: nil, url: URL(string: "https://example.com/a?b=c"), newTab: false), "address alone")
expectEqual(parse("mac.open", #"{"url":"example.com"}"#), .open(name: nil, url: URL(string: "https://example.com"), newTab: false), "address without https")
for bad in ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:a", "https://user:pw@example.com", "ssh://a", "https://", "chrome://settings",
            "https://www.chase.com", "http://localhost:8888", "http://127.0.0.1", "http://[::1]/", "https://muse.ai", "https://www.paypal.com.", "https://PayPal.com",
            "http://2130706433/", "http://0x7f.1/", "http://127.1/"] {
    expectEqual(parse("mac.open", "{\"url\":\"\(bad)\"}"), nil, "refuses \(bad)")
}
expectEqual(parse("mac.open"), nil, "open needs something")
expectEqual(parse("mac.wait", #"{"seconds":600}"#), .wait(10), "wait is capped")
expectEqual(parse("phone.tap", #"{"label":"A"}"#), nil, "phone commands are not Mac commands")
expectEqual(parse("mac.run", #"{"steps":[{"command":"open","name":"Notes"},{"command":"mac.key","keys":"cmd+n"}]}"#),
            .run([.open(name: "Notes", url: nil, newTab: false), .key(MacCombo("n", [.command]), times: 1, confirmed: false)]), "steps")
for bad in [#"{}"#, #"{"steps":[]}"#, #"{"steps":[{"command":"run","steps":"[]"}]}"#, #"{"steps":[{"command":"screen"}]}"#, #"{"steps":[{"command":"click"}]}"#] {
    expectEqual(parse("mac.run", bad), nil, "bad steps \(bad)")
}
expectEqual(parse("mac.run", "{\"steps\":[" + Array(repeating: #"{"command":"wait","seconds":1}"#, count: 13).joined(separator: ",") + "]}"), nil, "too many steps")

// Apps, windows and pages that are off limits
for bundle in ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts",
               "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.jetbrains.pycharm",
               "com.anthropic.claudefordesktop", "com.openai.codex", "com.meta.endo", "com.apple.ScreenSharing", "com.apple.ScreenContinuity",
               "com.apple.SecurityAgent", "com.apple.loginwindow", "com.raycast.macos", "com.apple.Spotlight"] {
    expect(MacGuard.isBlockedApp(bundle: bundle, name: "Something"), "blocks \(bundle)")
    expect(MacGuard.refusal(front(bundle, name: "Something")) != nil, "refuses while \(bundle) is in front")
}
for name in ["Wallet", "PayPal", "Bank of America", "iTerm", "Terminal", "Passwords"] { expect(MacGuard.isBlockedApp(bundle: "x.y", name: name), "blocks the name \(name)") }
for (bundle, name) in [("com.google.Chrome", "Google Chrome"), ("com.apple.MobileSMS", "Messages"), ("com.apple.finder", "Finder"), ("com.apple.systempreferences", "System Settings"), ("com.apple.mail", "Mail")] {
    expect(!MacGuard.isBlockedApp(bundle: bundle, name: name), "allows \(name)")
}
expect(MacGuard.refusal(front()) == nil, "an ordinary window is fine")
expect(MacGuard.refusal(front(secure: true)) != nil, "secure input")
let chrome = { (title: String, address: String?) in front("com.google.Chrome", name: "Google Chrome", titles: [title], address: address, browser: true) }
expect(MacGuard.refusal(chrome("News", "https://example.com/")) == nil, "ordinary page")
for address in ["https://secure.chase.com/x", "https://www.hdfcbank.com/", "https://www.paypal.com/", "https://my.1password.com/", "https://passwords.google.com/", "chrome://password-manager/passwords",
                "chrome://settings/", "devtools://devtools/x", "http://localhost:8888/tree", "https://app.muse.ai/", "https://www.meta.ai/", "https://claude.ai/code/x"] {
    expect(MacGuard.refusal(chrome("Page", address)) != nil, "page \(address)")
}
expect(MacGuard.refusal(chrome("New Tab", "chrome://newtab/")) == nil && MacGuard.refusal(chrome("New Tab", "chrome://new-tab-page/")) == nil, "new tab page")
expect(MacGuard.refusal(chrome("HDFC Bank: NetBanking", nil)) != nil, "bank by title")
expect(MacGuard.refusal(chrome("Log in to your PayPal account", nil)) != nil, "payment by title")
expect(MacGuard.refusal(front(titles: ["Notes", "1Password mini"])) != nil, "any window counts")
expect(MacGuard.refusal(front("com.apple.MobileSMS", name: "Messages", titles: ["Chase"])) == nil, "a contact called Chase")
for pane in ["Privacy & Security", "Accessibility", "Full Disk Access", "Automation", "Screen & System Audio Recording", "Developer Tools", "Remote Login", "Network", "Something New", "Passwords", "Users & Groups", "Sharing", "Touch ID & Password", "Login Items & Extensions"] {
    expect(MacGuard.refusal(front("com.apple.systempreferences", name: "System Settings", titles: [pane])) != nil, "settings pane \(pane)")
}
expect(MacGuard.refusal(front("com.apple.systempreferences", name: "System Settings", titles: ["Displays"])) == nil, "displays pane")

// Private screens
for words in ["Enter your password", "Password", "Card number", "CVV", "Touch ID or enter your password to allow this.", "Forgot password?", "Recovery phrase",
              "ghp_" + String(repeating: "a1", count: 18), "sk-proj-" + String(repeating: "b2", count: 18), "mgst_" + String(repeating: "c3", count: 12)] {
    expect(MacGuard.isPrivate([text(words, 0.5, 0.5)], front()), "private: \(words)")
}
for words in ["Passwordless future", "Shopping list", "Reset your view", "skating"] { expect(!MacGuard.isPrivate([text(words, 0.5, 0.5)], front()), "not private: \(words)") }
expect(MacGuard.isPrivate([text("secure.chase.com/login", 0.3, 0.05)], chrome("Sign in", nil)), "address bar read from the picture")
expect(!MacGuard.isPrivate([text("example.com/login", 0.3, 0.05)], chrome("Sign in", nil)), "ordinary address bar")

// Clicks
func click(_ x: Double, _ y: Double, _ texts: [MuseText] = [], _ element: MacElement? = nil, button: MacButton = .left, clipboard: Bool = false, confirmed: Bool = false, in place: MacFront = front()) -> Bool {
    passes { try MacGuard.check(click: CGPoint(x: x, y: y), button, element: element, texts: texts, front: place, secretClipboard: clipboard, confirmed: confirmed) }
}
func control(_ role: String, _ label: String, _ frame: CGRect = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.05)) -> MacElement { MacElement(role: role, label: label, frame: frame) }
for label in ["Send", "Send message to Mum now", "Buy Now", "Delete", "Empty Trash…", "OK", "Yes", "Continue", "Allow", "Submit", "Install", "Quit Notes", "Don't Save"] {
    expect(!click(0.5, 0.42, [], control("AXButton", label)), "\(label) needs a yes")
    expect(click(0.5, 0.42, [], control("AXButton", label), confirmed: true), "\(label) with a yes")
}
for label in ["New Note", "Bold", "Back", "Search", "Cancel"] { expect(click(0.5, 0.42, [], control("AXButton", label)), "\(label) is free") }
expect(!click(0.41, 0.42, [text("Pay $20", 0.5, 0.42)], control("AXButton", "")), "wide button without a label")
expect(!click(0.41, 0.42, [text("Pay $20", 0.5, 0.42)], control("AXButton", "Go")), "words on a button that calls itself something else")
expect(!click(0.5, 0.5, [text("Send", 0.5, 0.5)]), "words without Accessibility")
expect(!click(0.44, 0.5, [text("Send", 0.5, 0.5)]), "beside the words without Accessibility")
expect(click(0.1, 0.5, [text("Send", 0.8, 0.5)]), "far away in the same row")
expect(click(0.5, 0.42, [text("Send", 0.5, 0.42)], control("AXTextArea", "Message")), "clicking into a text field")
expect(click(0.5, 0.42, [], control("AXButton", "Delete"), button: .right), "right click only opens a menu")
for label in ["Log Out Ajitesh…", "Lock Screen", "Shut Down…", "Restart…", "Force Quit…", "Developer Tools", "Inspect Element", "JavaScript Console"] {
    expect(!click(0.5, 0.42, [], control("AXMenuItem", label), confirmed: true), "menu item \(label) is off limits")
}
expect(!click(0.01, 0.01, [], control("AXMenuBarItem", "Apple"), confirmed: true), "Apple menu")
expect(!click(0.5, 0.42, [], control("AXButton", "PayPal"), confirmed: true), "a yes cannot unlock a payment service")
expect(!click(0.5, 0.5, [text("install.command", 0.5, 0.5)], nil, button: .double, confirmed: true), "files that run")
expect(!click(0.5, 0.5, [], control("AXCell", "setup.pkg"), confirmed: true), "installers")
let finder = front("com.apple.finder", name: "Finder", titles: ["Downloads"])
expect(!click(0.5, 0.42, [], control("AXMenuItem", "Open"), confirmed: true, in: finder), "Open in Finder hides which file")

// Keys
let field = MacFocus(role: "AXTextField", subrole: "", label: "Name", inWeb: false)
let area = MacFocus(role: "AXTextArea", subrole: "", label: "Message", inWeb: false)
let list = MacFocus(role: "AXOutline", subrole: "", label: "", inWeb: false)
func key(_ keys: String, _ focus: MacFocus? = nil, in place: MacFront = front(), dialog: String? = nil, menu: Bool = false, clipboard: Bool = false, confirmed: Bool = false) -> Bool {
    passes { try MacGuard.check(key: combo(keys), focus: focus, defaultButton: dialog, front: place, menuOpen: menu, secretClipboard: clipboard, confirmed: confirmed) }
}
for keys in ["cmd+space", "opt+space", "ctrl+space", "cmd+opt+space", "cmd+tab", "cmd+shift+tab", "cmd+shift+q", "cmd+opt+shift+q", "ctrl+cmd+q", "cmd+opt+esc", "ctrl+up", "ctrl+left",
             "cmd+shift+3", "cmd+shift+4", "cmd+shift+5", "cmd+opt+i", "cmd+opt+j", "cmd+opt+c", "cmd+opt+u", "cmd+opt+shift+delete", "ctrl+cmd+space", "ctrl+cmd+f", "ctrl+opt+cmd+."] {
    expect(!key(keys, area, confirmed: true), "\(keys) is off limits")
}
for keys in ["cmd+t", "cmd+w", "cmd+n", "cmd+l", "cmd+c", "cmd+v", "cmd+z", "cmd+shift+t", "cmd+shift+]", "ctrl+tab", "ctrl+shift+tab", "cmd+opt+right", "cmd+1", "tab", "escape", "down", "cmd+down", "pagedown", "opt+left"] {
    expect(key(keys, area), "\(keys) is free")
}
expect(!key("cmd+v", area, clipboard: true, confirmed: true), "never pastes a copied password")
expect(!key("cmd+q", area) && key("cmd+q", area, confirmed: true), "quit needs a yes")
expect(!key("cmd+down", list, in: finder, confirmed: true) && !key("cmd+o", list, in: finder, confirmed: true), "opening an unknown file in Finder")
expect(!key("delete", list) && key("delete", field), "delete outside a text field needs a yes")
expect(!key("cmd+delete", list) && key("cmd+delete", field), "cmd+delete outside a text field needs a yes")
expect(!key("e", list) && !key("e") && key("e", field), "single letters are shortcuts outside a text field")
expect(!key("cmd+d", nil, dialog: "Save") && key("cmd+d"), "cmd+D is Don't Save in a dialog")

// Return
let mail = front("com.apple.mail", name: "Mail", titles: ["New Message"])
let messages = front("com.apple.MobileSMS", name: "Messages", titles: ["Mum"])
let web = { (role: String, label: String) in MacFocus(role: role, subrole: "", label: label, inWeb: true) }
let page = chrome("Page", "https://example.com/")
expect(key("return", area), "a new line in Notes")
expect(!key("return", area, in: messages) && key("return", area, in: messages, confirmed: true), "Return sends in Messages")
expect(!key("cmd+return", area) && !key("cmd+return", area, in: mail) && !key("ctrl+return", area), "cmd+Return often sends")
expect(key("shift+return", area, in: messages), "shift+Return is a new line")
expect(!key("return", web("AXTextArea", "Message"), in: page) && !key("return", web("AXTextField", "Amount"), in: page), "Return in a page may submit")
expect(!key("return", web("AXTextArea", "Message #search"), in: page), "a page cannot name its message box search")
expect(key("return", MacFocus(role: "AXTextField", subrole: "AXSearchField", label: "", inWeb: true), in: page), "Return in a real search field")
expect(key("return", MacFocus(role: "AXTextField", subrole: "", label: "Address and search bar", inWeb: false), in: page), "Return in the address bar")
expect(key("return", MacFocus(role: "AXTextField", subrole: "AXSearchField", label: "", inWeb: false), in: finder), "Return in a search field")
expect(!key("return", nil), "Return with an unknown focus")
expect(!key("return", field, dialog: "Delete") && !key("return", field, dialog: "OK"), "Return presses the default button")
expect(key("return", field, dialog: "Save"), "harmless default button")
expect(!key("return", MacFocus(role: "AXButton", subrole: "", label: "Send", inWeb: false)) && !key("space", MacFocus(role: "AXButton", subrole: "", label: "Send", inWeb: false)), "a focused Send button")
expect(key("return", web("AXTextArea", "Document content"), in: chrome("Doc", "https://docs.google.com/document/d/1/edit")), "a new line in Google Docs")
expect(!passes { try MacGuard.check(typing: "hi\nthere", focus: area, defaultButton: nil, front: messages, confirmed: false) }, "a line break is a Return")
expect(passes { try MacGuard.check(typing: "hi\nthere", focus: area, defaultButton: nil, front: front(), confirmed: false) }, "lines in Notes")
expect(!passes { try MacGuard.check(typing: "hi", focus: list, defaultButton: nil, front: front(), confirmed: false) }, "typing outside a text field")
expect(!passes { try MacGuard.check(typing: "hi", focus: nil, defaultButton: nil, front: front(), confirmed: false) }, "typing with an unknown focus")
expect(!passes { try MacGuard.check(typing: "hi", focus: MacFocus(role: "AXTextField", subrole: "AXSecureTextField", label: "", inWeb: false), defaultButton: nil, front: front(), confirmed: true) }, "never types a password")

// Problems found in the security review
func bar(_ value: String) -> MacFocus { MacFocus(role: "AXTextField", subrole: "", label: "Address and search bar", inWeb: false, address: value) }
for value in ["localhost:8888/terminals/1", "localhost", "127.0.0.1:8080", "http://127.1/", "router/", "javascript:alert(1)", " JavaScript: alert(1)", "chrome://settings", "file:///etc", "view-source:https://a.com",
              "www.chase.com", "user@localhost:80", "[::1]:80", "https://claude.ai./code", "localtest.me:8888", "192.168.1.1"] {
    expect(!key("return", bar(value), in: page, confirmed: true), "address bar: \(value)")
}
for value in ["example.com", "https://example.com/a?b", "example.com:8080/x", "cheap flights", "weather", "what is 3.5 + 2", "movie: the sequel"] {
    expect(key("return", bar(value), in: page), "address bar allows \(value)")
}
for value in ["localhost:8888/tree", "127.0.0.1:8080"] { expect(MacGuard.isPrivate([text(value, 0.3, 0.05)], page), "local page in the picture: \(value)") }
expect(MacGuard.refusal(front(browser: true, problem: "unknown page")) != nil, "a page that is not known")
for keys in ["return", "space", "a", "cmd+t"] { expect(!key(keys, field, menu: true, confirmed: true), "\(keys) in an open menu") }
expect(key("down", field, menu: true) && key("escape", field, menu: true), "moving in and closing a menu")
for keys in ["cmd+shift+c", "cmd+shift+j"] { expect(!key(keys, area, in: page, confirmed: true), "\(keys) opens developer tools") }
for label in ["Paste", "Paste and Match Style"] {
    expect(!click(0.5, 0.42, [], control("AXMenuItem", label), clipboard: true, confirmed: true), "\(label) with a copied password")
    expect(click(0.5, 0.42, [], control("AXMenuItem", label)), "\(label) otherwise")
}
let cell = MacFocus(role: "AXCell", subrole: "", label: "", inWeb: true)
expect(!key("delete", cell, in: page) && !key("e", cell, in: page), "a web cell is not a text field")
expect(key("e", MacFocus(role: "AXCell", subrole: "", label: "", inWeb: false), in: front("com.apple.iWork.Numbers", name: "Numbers")), "a spreadsheet cell is")
expect(!click(0.5, 0.5, [text("Terminal", 0.5, 0.5)], button: .double, confirmed: true, in: finder), "Terminal in Finder")

// Catalog
let samples: [String: String] = ["mac.click": #"{"label":"A"}"#, "mac.type": #"{"text":"a"}"#, "mac.key": #"{"keys":"tab"}"#, "mac.scroll": #"{"direction":"up"}"#,
    "mac.open": #"{"name":"Notes"}"#, "mac.wait": #"{"seconds":1}"#, "mac.expect": #"{"text":"a"}"#, "mac.run": #"{"steps":"[{\"command\":\"wait\",\"seconds\":1}]"}"#]
for name in MacCatalog.commands().keys where name != "device.guide" { expect(parse(name, samples[name] ?? "{}") != nil, "\(name) is implemented") }
for name in ["mac.open", "mac.run", "device.guide"] {
    expect(((MacCatalog.commands()[name] as? [String: Any])?["description"] as? String)?.contains(MacCatalog.whenToUse) == true, "\(name) says when to use the Mac")
}
expect(JSONSerialization.isValidJSONObject(MacCatalog.commands()), "the catalog is valid JSON")
expect(MacCatalog.guide.contains(MacCatalog.whenToUse) && MacCatalog.displayName == "Skydive Mac", "guide and name")
for text in [MacCatalog.whenToUse, MacCatalog.lesson] {
    for part in ["websites", "WhatsApp", "Gmail"] { expect(text.contains(part), "the device rule covers \(part)") }
}
expect(MacCatalog.guide.utf8.count <= 4096, "Muse accepts guides up to 4096 bytes")
expect((1...128).contains(MacCatalog.modelName.count) && MacCatalog.modelName.allSatisfy { $0.isASCII && $0 != "\"" && $0 != "\\" }, "a model name Muse accepts")
expect(parse("mac.screen") == .screen(image: false) && parse("mac.screen", #"{"include_image":true}"#) == .screen(image: true), "the picture is optional")
let newTab = MacRequest.open(name: "Google Chrome", url: nil, newTab: true)
for url in ["", " ", "about:blank", "chrome://newtab/", "chrome://newtab"] {
    expect(parse("mac.open", "{\"name\":\"Google Chrome\",\"url\":\"\(url)\",\"new_tab\":true}") == newTab, "a new tab with address \"\(url)\"")
}
expect(parse("mac.open", #"{"name":"Google Chrome","url":"chrome://newtab"}"#) == newTab, "a new tab by its address alone")
expect(parse("mac.open", #"{"name":"","new_tab":true}"#) == .open(name: nil, url: nil, newTab: true), "a new tab in the usual browser")
for url in ["chrome://settings", "about:config", "file:///etc/passwd"] { expect(parse("mac.open", "{\"url\":\"\(url)\",\"new_tab\":true}") == nil, "\(url) stays closed") }
expect(MacCatalog.whenToUse.contains("one short sentence") && MacCatalog.lesson.contains("one short sentence"), "Muse keeps it short on a call")
expect(MacCatalog.whenToUse.contains("extension") && MacCatalog.lesson.contains("extension"), "Muse does not ask for an extension")
// Too much hidden is a fault as well
let video = chrome("Best wallet 2026 | bank robbery | passwords explained", "https://www.youtube.com/watch?v=1")
expect(MacGuard.refusal(video) == nil, "a video's title is not a bank")
expect(!MacGuard.isPrivate([text("Forgot password? How hackers get in", 0.5, 0.5), text("Password", 0.5, 0.6)], video), "nor are the words around it")
expect(MacGuard.isPrivate([text("mgst_abcdefghijklmnop", 0.5, 0.5)], video), "a key is, anywhere")
for address in ["https://accounts.google.com/signin", "http://www.youtube.com/", "https://youtube.com.evil.net/", "https://www.reddit.com/login", "https://www.netflix.com/password"] {
    expect(MacGuard.isPrivate([text("Enter your password", 0.5, 0.5)], chrome("Page", address)), "a sign-in page stays private: \(address)")
}
expect(MacGuard.refusal(chrome("Online banking", "https://www.santander.co.uk/")) != nil, "a bank that is not on the list")
expect(!MacGuard.isPrivate([text("The article says you should never enter your password on a page that you reached from an email", 0.5, 0.5)], chrome("News", "https://example.com/")), "a sentence about passwords")
expect(!MacGuard.isPrivate([text("claude.ai", 0.3, 0.05)], chrome("News", "https://example.com/")), "a bookmark is not the page")
// Longer tasks
func list(_ count: Int, _ more: String = "") -> String { "{\"steps\":[" + Array(repeating: #"{"command":"wait","seconds":1}"#, count: count).joined(separator: ",") + "]\(more)}" }
expectEqual(parse("mac.run", list(2, ",\"background\":true")), .job([.wait(1), .wait(1)]), "a task that goes on by itself")
expect(parse("mac.run", list(13)) == nil && parse("mac.run", list(60, ",\"background\":true")) != nil && parse("mac.run", list(61, ",\"background\":true")) == nil, "it may have more steps")
expectEqual(parse("mac.jobs", #"{"cancel":"all"}"#), .jobs(cancel: .all, wait: 0), "stopping all tasks")
expectEqual(parse("mac.jobs", #"{"cancel":2,"wait":900}"#), .jobs(cancel: .one(2), wait: 40), "stopping one, and a limit to waiting")
expect(parse("mac.jobs", #"{"cancel":"banana"}"#) == nil && parse("mac.jobs", #"{"cancel":""}"#) == .jobs(cancel: nil, wait: 0), "a wrong number stops nothing")
expect(MacCatalog.guide.utf8.count <= 4096, "Muse accepts the guide")
expect(MacCatalog.whenToUse.contains("carry on with the task") && MacCatalog.spokeReminder.contains("did not cancel"), "a question does not end a task")
// Talking to other people
for name in ["mac.open", "mac.run", "device.guide"] {
    let words = ((MacCatalog.commands()[name] as? [String: Any])?["description"] as? String) ?? ""
    expect(words.contains(MuseManners.rule), "\(name) says when to stay out of a conversation")
}
for text in [MacCatalog.callReminder, MacCatalog.spokeReminder] {
    expect(text.contains(MuseManners.reminder), "every answer on a call repeats it")
}
expect(MacCatalog.lesson.contains(MuseManners.pause) && MacCatalog.lesson.contains(MuseManners.resume), "Muse can remember the phrases")
finish("Mac GuardTests")
