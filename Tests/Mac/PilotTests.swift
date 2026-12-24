import AppKit
import Foundation

let ownBundle = Bundle.main.bundleIdentifier ?? "com.skydive.mac"

@MainActor final class FakeMac: MacDevice {
    var labels: [(String, Double, Double)] = [("General", 0.2, 0.3), ("Send", 0.8, 0.6)]
    var bundle = "com.apple.Notes", name = "Notes", titles = ["Shopping"], address: String?, secure = false, isBrowser = false
    var pid: Int32 = 10, window: UInt32 = 7
    var blocker: String?
    var isPaused = false
    var field: MacFocus? = MacFocus(role: "AXTextArea", subrole: "", label: "Note", inWeb: false)
    var dialog: String?
    var hit: MacElement?
    var covered = false, menuOpen = false, problem: String?, clipboardIsSecret = false, captureFails = false, captureHangs = false, noApp = false
    var log = [String](), typed = "", captures = 0
    var apps = [MacApp(bundle: "com.apple.Notes", name: "Notes", isBrowser: false), MacApp(bundle: "com.google.Chrome", name: "Google Chrome", isBrowser: true),
                MacApp(bundle: "com.apple.Terminal", name: "Terminal", isBrowser: false), MacApp(bundle: "com.sneaky", name: "Chase", isBrowser: false)]
    var defaultBrowser: MacApp? { apps[1] }
    var behind: MacApp?
    func bringForward(_ preferred: Int32?) -> Bool {
        guard let behind else { return false }
        log.append("bring \(behind.name)"); bundle = behind.bundle; name = behind.name; pid += 1
        return true
    }
    func openApps() -> [String] { ["Google Chrome", "Notes"] }
    var onCapture: (() -> Void)?, onPost: ((MacEvent) -> Void)?, comesToFront = true
    private var cache: (String, CGImage)?

    func front() -> MacFront? {
        noApp ? nil : MacFront(pid: pid, bundle: bundle, name: name, window: window, windows: [window], titles: titles, address: address, secureInput: secure, isBrowser: isBrowser, problem: problem)
    }
    func isMenuOpen(_ front: MacFront) -> Bool { menuOpen }
    var keyboardElsewhere = false
    func isKeyboardElsewhere(_ front: MacFront) -> Bool { keyboardElsewhere }
    var controlList = [MacElement](), room = [CGPoint]()
    var reads = 0
    func controls(_ front: MacFront) -> [MacElement] { reads += 1; return controlList }
    func makeRoom(at point: CGPoint) -> Bool { room.append(point); return false }
    var menuTitles = [MuseText]()
    func menus(_ front: MacFront) -> [MuseText] { menuTitles }
    func capture(_ front: MacFront) async throws -> CGImage {
        captures += 1
        defer { onCapture?() }
        if captureHangs { try? await Task.sleep(for: .seconds(4)) }
        if captureFails { throw MuseFailure("no picture") }
        let key = labels.map { "\($0.0)\($0.1)\($0.2)" }.joined()
        if let cache, cache.0 == key { return cache.1 }
        let width = 1920, height = 1080
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (text, x, y) in labels {
            let value = text as NSString, style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.black]
            let size = value.size(withAttributes: style)
            value.draw(at: CGPoint(x: x * 1920 - size.width / 2, y: (1 - y) * 1080 - size.height / 2), withAttributes: style)
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = context.makeImage()!
        cache = (key, image)
        return image
    }
    func owns(_ point: CGPoint, _ front: MacFront) -> Bool { !covered }
    func element(at point: CGPoint) -> MacElement? { hit }
    func focus() -> MacFocus? { field }
    func defaultButton() -> String? { dialog }
    func center(_ front: MacFront) -> CGPoint? { CGPoint(x: 0.5, y: 0.5) }
    func find(_ name: String) -> MacApp? {
        MuseApps.find(name, in: apps.map { "\($0.bundle)\t\($0.name)" }.joined(separator: "\n")).flatMap { found in apps.first { $0.bundle == found.bundle } }
    }
    func open(_ app: MacApp, url: URL?) async throws {
        log.append("open \(app.name)" + (url.map { " \($0)" } ?? ""))
        if comesToFront { bundle = app.bundle; name = app.name; isBrowser = app.isBrowser; pid += 1; titles = ["Window"]; address = url?.absoluteString }
    }
    func post(_ event: MacEvent) throws {
        switch event {
        case .move: break
        case let .click(p, button): log.append(String(format: "\(button.rawValue) %.1f %.1f", p.x, p.y))
        case .text(let text): typed += text
        case .key(let combo): log.append((combo.modifiers.map(\.rawValue).sorted() + [combo.key]).joined(separator: "+")); if combo.key == "return" { typed += "\n" }
        case let .scroll(_, direction, pages): log.append("scroll \(direction.rawValue) \(pages)")
        }
        onPost?(event)
    }
}

@MainActor func run() async {
    let timing = MacPilot.Timing(settleDelay: 0.02, settleLimit: 0.4, poll: 0.01, pause: 0.002, typingPause: 0.002, patience: 0.5, focusLimit: 0.2, callLimit: 3, launchLimit: 0.2, runLimit: 5)
    func fresh() -> (FakeMac, MacPilot) { let d = FakeMac(); return (d, MacPilot(device: d, timing: timing)) }
    func ok(_ reply: [String: Any]) -> Bool { reply["ok"] as? Bool == true }
    func error(_ reply: [String: Any]) -> String { reply["error"] as? String ?? "" }
    func payload(_ reply: [String: Any]) -> [String: Any] { reply["payload"] as? [String: Any] ?? [:] }

    // A newly built program waits up to half a minute for its first reading. The app gets this out of the way too.
    let sample = try! await FakeMac().capture(FakeMac().front()!)
    var isReady = false
    for _ in 0..<5 where !isReady { isReady = (try? await MuseScreen.texts(in: MuseFrame(image: sample, receivedAt: Date(), portrait: true)))?.isEmpty == false }
    expect(isReady, "macOS can read text at all")
    let quick = (try? MuseScreen.read(sample, .fast)) ?? []
    expect(["General", "Send"].allSatisfy { name in quick.contains { $0.text == name } }, "the backup reader reads the same words: \(quick.map(\.text))")
    do { // Reading
        let (device, pilot) = fresh()
        let reply = await pilot.perform("mac.screen", ["include_image": true]), body = payload(reply)
        let texts = body["texts"] as? [[Any]] ?? []
        expect(texts.contains { $0[0] as? String == "General" && abs(($0[1] as? Int ?? 0) - 256) < 12 && abs(($0[2] as? Int ?? 0) - 216) < 12 }, "text position: \(texts)")
        let jpeg = (body["data_base64"] as? String).flatMap { Data(base64Encoded: $0) }
        expectEqual(jpeg.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide, 1280, "image matches the coordinates")
        expect(body["app"] as? String == "Notes" && body["window"] as? String == "Shopping", "says what is in front")
        expect((try? JSONSerialization.data(withJSONObject: reply)).map { $0.count < 250_000 } == true, "reply fits a message")
        device.bundle = ownBundle
        expect(payload(await pilot.perform("mac.screen", ["include_image": false]))["in_skydive"] as? Bool == true, "says when Skydive is in front")
    }
    do { // A step looks at the screen as often as it has to, and no more
        let (device, pilot) = fresh()
        let reply = await pilot.perform("mac.run", ["steps": [["command": "click", "label": "General"]]])
        expect(ok(reply) && device.log == ["left 0.2 0.3"], "a step clicks: \(device.log)")
        expectEqual(device.reads, 2, "the screen is read once for the click and once for the answer")
        let (moving, second) = fresh()
        moving.labels = [("Title", 0.5, 0.1)]
        var pictures = 0
        moving.onCapture = { pictures += 1; moving.labels = [("Later", 0.2, pictures == 1 ? 0.3 : 0.6)] }
        _ = await second.perform("mac.run", ["steps": [["command": "click", "label": "Later"]]])
        expectEqual(moving.log, ["left 0.2 0.6"], "something that only just appeared is clicked where it ends up")
        let (opening, third) = fresh()
        opening.onCapture = { opening.window = 8 }
        let late = await third.perform("mac.run", ["steps": [["command": "click", "label": "General"]]])
        expect(ok(late) && opening.log == ["left 0.2 0.3"], "a window that opens meanwhile is looked at, too: \(late)")
    }
    do { // Longer tasks go on while Muse talks
        let (device, pilot) = fresh()
        device.labels = [("General", 0.2, 0.3)]
        let steps: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "wait", "seconds": 0.3], ["command": "type", "text": "one"], ["command": "wait", "seconds": 0.3], ["command": "type", "text": "two"]]
        let began = Date()
        let start = await pilot.perform("mac.run", ["steps": steps, "background": true])
        expect(ok(start) && Date().timeIntervalSince(began) < 0.2, "a longer task starts and Muse is free at once: \(start)")
        expect((start["payload"] as? [String: Any])?["job"] as? Int == 1, "it has a number")
        let again = await pilot.perform("mac.run", ["steps": steps, "background": true])
        expect((again["payload"] as? [String: Any])?["already_running"] as? Bool == true, "asking twice does not do it twice")
        let look = await pilot.perform("mac.screen", ["include_image": false])
        expect(ok(look) && !device.typed.contains("two"), "Muse can look at the screen in the middle of it")
        expect(((look["payload"] as? [String: Any])?["tasks"] as? [[String: Any]])?.first?["state"] as? String == "running", "and hears how it is going")
        expect(error(await pilot.perform("mac.type", ["text": "oops"])).hasPrefix("busy"), "another action does not get in between")
        expect(error(await pilot.perform("mac.run", ["steps": [["command": "type", "text": "x"]], "background": true])).contains("open step"), "a second task has to open its own app")
        let second: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "type", "text": "three"]]
        expect(ok(await pilot.perform("mac.run", ["steps": second, "background": true])), "a second task waits its turn")
        // The connection dropping, as when an answer is broken off, does not touch either of them.
        pilot.dropWaiting()
        let end = await pilot.perform("mac.jobs", ["wait": 20])
        expectEqual(device.typed, "onetwothree", "both tasks finish, in order")
        expect((((end["payload"] as? [String: Any])?["tasks"] as? [[String: Any]]) ?? []).map { $0["state"] as? String } == ["done", "done"], "Muse is told: \(end)")
        let quiet = await pilot.perform("mac.jobs", [:])
        expect((quiet["payload"] as? [String: Any])?["tasks"] == nil, "but only once")
    }
    do { // Stopping them
        let (device, pilot) = fresh()
        device.labels = [("General", 0.2, 0.3)]
        let steps: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "wait", "seconds": 5], ["command": "type", "text": "no"]]
        _ = await pilot.perform("mac.run", ["steps": steps, "background": true])
        try? await Task.sleep(for: .seconds(0.2))
        expect(ok(await pilot.perform("mac.jobs", ["cancel": "all"])), "the user can stop a task")
        expect(ok(await pilot.perform("mac.type", ["text": "free"])), "and the hands are free again")
        _ = await pilot.perform("mac.run", ["steps": steps + [["command": "wait", "seconds": 1]], "background": true, "again": true])
        pilot.cancel()
        expect(pilot.jobs.open.isEmpty, "ending the session stops everything")
        try? await Task.sleep(for: .seconds(0.3))
        expectEqual(device.typed, "free", "a stopped task types nothing")
        let bad: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "click", "label": "Missing"], ["command": "type", "text": "no"]]
        _ = await pilot.perform("mac.run", ["steps": bad, "background": true])
        let end = await pilot.perform("mac.jobs", ["wait": 20]), last = ((end["payload"] as? [String: Any])?["tasks"] as? [[String: Any]])?.last
        expect(last?["state"] as? String == "stopped" && last?["stopped_at"] as? Int == 2, "a task that gets stuck says where: \(end)")
    }
    do { // The user takes the mouse during a longer task
        let (device, pilot) = fresh()
        device.labels = [("General", 0.2, 0.3)]
        let steps: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "type", "text": "a"], ["command": "wait", "seconds": 0.2], ["command": "type", "text": "b"]]
        _ = await pilot.perform("mac.run", ["steps": steps, "background": true])
        for _ in 0..<300 where device.typed.isEmpty { try? await Task.sleep(for: .seconds(0.01)) }
        device.isPaused = true; device.blocker = "The user has the mouse."
        try? await Task.sleep(for: .seconds(0.8))
        expectEqual(device.typed, "a", "the task waits while the user has the mouse")
        expectEqual(pilot.jobs.open.count, 1, "without giving up")
        device.isPaused = false; device.blocker = nil
        _ = await pilot.perform("mac.jobs", ["wait": 20])
        expectEqual(device.typed, "ab", "and goes on where it was")
    }
    do { // Clicking
        let (device, pilot) = fresh()
        expect(ok(await pilot.perform("mac.click", ["label": "general"])), "click by label")
        expect(error(await pilot.perform("mac.click", ["label": "Send"])).hasPrefix("needs_confirmation"), "Send needs a yes")
        expect(error(await pilot.perform("mac.click", ["x": 1024, "y": 432])).hasPrefix("needs_confirmation"), "Send by position needs a yes")
        expectEqual(device.log, ["left 0.2 0.3"], "refused clicks never reach the Mac")
        expect(ok(await pilot.perform("mac.click", ["label": "Send", "confirmed": true])), "confirmed Send")
        expect(ok(await pilot.perform("mac.click", ["label": "General", "button": "double"])), "double click")
        expectEqual(device.log.suffix(2), ["left 0.8 0.6", "double 0.2 0.3"], "clicks land")
        device.log = []
        expect(!ok(await pilot.perform("mac.click", ["label": "Missing"])), "missing label")
        device.covered = true
        expect(!ok(await pilot.perform("mac.click", ["label": "General"])), "another app's window covers the point")
        device.covered = false; device.bundle = ownBundle
        expect(!ok(await pilot.perform("mac.click", ["label": "General"])), "no clicks inside Skydive")
        device.bundle = "com.apple.Notes"
        var asked = 0
        device.hit = MacElement(role: "AXButton", label: "Bold", frame: CGRect(x: 0.15, y: 0.28, width: 0.1, height: 0.04))
        device.onPost = { if case .move = $0 { asked += 1; device.hit = MacElement(role: "AXButton", label: "Italic", frame: CGRect(x: 0.15, y: 0.28, width: 0.1, height: 0.04)) } }
        expect(!ok(await pilot.perform("mac.click", ["label": "General"])) && asked == 1, "a button that changes under the pointer")
        expectEqual(device.log, [], "nothing was clicked")
    }
    do { // Typing
        let (device, pilot) = fresh()
        device.labels = [("Shopping", 0.5, 0.2)]
        let long = "Grüße 👨‍👩‍👧 " + String(repeating: "Hello there. ", count: 12) + "\nबाय"
        expect(ok(await pilot.perform("mac.type", ["text": long])), "long text")
        expectEqual(device.typed, long, "arrives whole and in order")
        device.typed = ""; device.log = []
        expect(ok(await pilot.perform("mac.type", ["text": "hi", "clear": true, "enter": true])), "clear, type, return")
        expectEqual(device.log, ["command+a", "delete", "return"], "keys in order")
        device.typed = ""; device.log = []; device.bundle = "com.apple.MobileSMS"
        expect(error(await pilot.perform("mac.type", ["text": "hi", "enter": true])).hasPrefix("needs_confirmation"), "Return sends in Messages")
        expect(error(await pilot.perform("mac.type", ["text": "hi\nyou"])).hasPrefix("needs_confirmation"), "so does a line break")
        expectEqual(device.typed, "", "a refusal types nothing")
        device.field = MacFocus(role: "AXOutline", subrole: "", label: "", inWeb: false)
        expect(!ok(await pilot.perform("mac.type", ["text": "hi", "clear": true, "confirmed": true])), "never clears outside a text field")
        expectEqual(device.log, [], "nothing pressed")
        device.field = MacFocus(role: "AXTextField", subrole: "", label: "To", inWeb: false)
        device.onPost = { if case .text = $0, device.typed.count >= 16 { device.pid = 99 } }
        let message = error(await pilot.perform("mac.type", ["text": String(repeating: "x", count: 60)]))
        expect(message.hasPrefix("Only the first 16 of 60") && device.typed.count == 16, "says how much was typed when the user switches apps: \(message)")
        device.onPost = nil; device.typed = ""
        device.onPost = { if case .text = $0 { device.field = MacFocus(role: "AXTextField", subrole: "AXSecureTextField", label: "", inWeb: true) } }
        expect(!ok(await pilot.perform("mac.type", ["text": String(repeating: "y", count: 60), "confirmed": true])) && device.typed.count <= 16, "stops when a password field takes over")
    }
    do { // A browser that says late which field is active
        let (device, pilot) = fresh()
        device.labels = [("Results", 0.5, 0.2)]
        let field = device.field
        device.field = nil
        let late = Task { @MainActor in try? await Task.sleep(for: .milliseconds(80)); device.field = field }
        expect(ok(await pilot.perform("mac.type", ["text": "hi"])) && device.typed == "hi", "waits for the field")
        await late.value
        device.field = nil
        expect(error(await pilot.perform("mac.type", ["text": "hi"])).hasPrefix("needs_confirmation"), "but not forever")
    }
    do { // Menus, and a browser that has not said which page it shows
        let (device, pilot) = fresh()
        device.labels = [("Results", 0.5, 0.2)]; device.menuOpen = true
        expect(!ok(await pilot.perform("mac.key", ["keys": "return", "confirmed": true])), "no Return in a menu")
        expect(!ok(await pilot.perform("mac.type", ["text": "a", "confirmed": true])), "no typing in a menu")
        expectEqual(device.log.joined() + device.typed, "", "nothing sent to the menu")
        device.menuOpen = false; device.problem = "unknown page"; device.captures = 0
        let body = payload(await pilot.perform("mac.screen", [:]))
        expect(body["private_screen"] as? Bool == true && device.captures == 0, "an unknown page is not read")
        expect((body["next"] as? String)?.contains("mac.open") == true, "Muse hears that the rest of the Mac still works")
        let late = Task { @MainActor in try? await Task.sleep(for: .milliseconds(80)); device.problem = nil }
        expect(ok(await pilot.perform("mac.key", ["keys": "tab"])), "waits for the browser")
        await late.value
    }
    do { // Off limits
        let (device, pilot) = fresh()
        func nothing(_ what: String) async {
            let captures = device.captures
            device.log = []; device.typed = ""
            for (command, params) in [("mac.type", ["text": "ls", "confirmed": true]), ("mac.key", ["keys": "return", "confirmed": true]), ("mac.click", ["x": 100, "y": 100, "confirmed": true]),
                                      ("mac.scroll", ["direction": "down"])] as [(String, [String: Any])] {
                expect(!ok(await pilot.perform(command, params)), "\(command) refused: \(what)")
            }
            expectEqual(device.log.joined() + device.typed, "", "nothing sent: \(what)")
            let body = payload(await pilot.perform("mac.screen", [:]))
            expect(body["private_screen"] as? Bool == true && body["data_base64"] == nil && (body["texts"] as? [Any])?.isEmpty == true && body["window"] == nil, "nothing read: \(what)")
            if device.labels[0].0 == "General" { expectEqual(device.captures, captures, "no picture taken: \(what)") }
        }
        device.bundle = "com.apple.Terminal"; await nothing("terminal")
        device.bundle = "com.apple.Notes"; device.secure = true; await nothing("secure input")
        device.secure = false; device.isBrowser = true; device.address = "https://secure.chase.com"; await nothing("bank page")
        device.address = nil; device.labels = [("Enter your password", 0.5, 0.3)]; await nothing("password screen")
        device.labels = [("General", 0.2, 0.3)]
        device.onCapture = { device.address = "https://www.paypal.com/" }
        let body = payload(await pilot.perform("mac.screen", [:]))
        expect(body["private_screen"] as? Bool == true && body["data_base64"] == nil, "a bank page that appears while the picture is taken")
    }
    do { // An app that is off limits is in front, with another one behind it
        let (device, pilot) = fresh()
        device.bundle = "com.anthropic.claudefordesktop"; device.name = "Claude"; device.behind = device.apps[0]
        let body = payload(await pilot.perform("mac.screen", [:]))
        expect(body["app"] as? String == "Notes" && body["private_screen"] == nil && device.log == ["bring Notes"], "Muse sees the app behind it \(body)")
        expectEqual(body["other_open_apps"] as? [String], ["Google Chrome"], "and what else is open")
        device.bundle = "com.anthropic.claudefordesktop"; device.name = "Claude"; device.log = []; device.secure = true
        expect(payload(await pilot.perform("mac.screen", [:]))["private_screen"] as? Bool == true && device.log.isEmpty, "a password field still keeps Muse out")
        device.secure = false; device.behind = nil; device.captures = 0
        let hidden = payload(await pilot.perform("mac.screen", [:]))
        expect(hidden["private_screen"] as? Bool == true && hidden["open_apps"] != nil && device.captures == 0, "with nothing behind it, it stays unseen")
        device.bundle = "com.apple.Notes"; device.name = "Notes"; device.behind = device.apps[1]; device.isBrowser = true; device.address = "https://secure.chase.com"
        expect(payload(await pilot.perform("mac.screen", [:]))["private_screen"] as? Bool == true && device.log.isEmpty, "a bank page is not skipped over")
    }
    do { // Opening
        let (device, pilot) = fresh()
        expect(ok(await pilot.perform("mac.open", ["name": "Chrome", "new_tab": true])), "new tab in one step")
        expectEqual(device.log, ["open Google Chrome", "command+t"], "opens, then cmd+t")
        device.log = []
        expect(ok(await pilot.perform("mac.open", ["url": "example.com"])), "address in the default browser")
        expectEqual(device.log, ["open Google Chrome https://example.com"], "opens the address")
        device.log = []
        for name in ["Terminal", "Term", "Chase", "Cha", "Nothing", "PayPal"] { expect(!ok(await pilot.perform("mac.open", ["name": name])), "does not open \(name)") }
        expect(!ok(await pilot.perform("mac.open", ["name": "Notes", "url": "https://example.com"])), "address in an app that is no browser")
        expect(!ok(await pilot.perform("mac.open", ["url": "https://chase.com"])), "bank address")
        expectEqual(device.log, [], "nothing opened")
        device.comesToFront = false; device.bundle = "other"
        expect(error(await pilot.perform("mac.open", ["name": "Notes"])).contains("was opened"), "says so when the app stays behind")
    }
    do { // Lost control
        let (device, pilot) = fresh()
        device.blocker = "The Mac is locked."
        for command in ["mac.screen", "mac.open"] { expectEqual(error(await pilot.perform(command, ["name": "Notes"])), "The Mac is locked.", "\(command) while locked") }
        expect(payload(await pilot.perform("device.health", [:]))["ready"] as? Bool == false && device.captures == 0, "health answers, nothing captured")
        device.blocker = nil
        device.onPost = { _ in device.captureFails = true }
        let reply = await pilot.perform("mac.key", ["keys": "tab"])
        expect(ok(reply) && payload(reply)["screen_error"] != nil && payload(reply)["done"] as? Bool == true, "a done action is not reported as failed")
        device.captureFails = false; device.log = []
        device.onPost = { _ in device.bundle = "com.apple.Terminal" }
        let hidden = await pilot.perform("mac.key", ["keys": "tab"])
        expect(ok(hidden) && payload(hidden)["done"] as? Bool == true && payload(hidden)["private_screen"] as? Bool == true, "done, though the next screen is private")
        device.onPost = nil; device.bundle = "com.apple.Notes"; device.log = []
        _ = await pilot.perform("mac.screen", ["include_image": false])
        device.pid = 55; device.bundle = "com.apple.mail"
        expect(error(await pilot.perform("mac.type", ["text": "hi"])).contains("since you last looked") && device.typed.isEmpty, "the user switched apps between commands")
        let blind = await pilot.perform("mac.type", ["text": "hi"])
        expect(!ok(blind) && device.typed.isEmpty, "a blind retry does not help")
        _ = await pilot.perform("mac.screen", ["include_image": false])
        expect(ok(await pilot.perform("mac.type", ["text": "hi"])), "works once Muse has looked")
    }
    do { // macOS never answers
        let device = FakeMac(), pilot = MacPilot(device: device, timing: MacPilot.Timing(settleDelay: 0.02, settleLimit: 0.1, poll: 0.01, callLimit: 0.2))
        device.captureHangs = true
        let began = Date()
        expect(!ok(await pilot.perform("mac.screen", [:])) && -began.timeIntervalSinceNow < 1, "gives up on a picture that never comes")
    }
    do { // Another app's panel has the keyboard
        let (device, pilot) = fresh()
        device.keyboardElsewhere = true; device.field = nil
        for (command, params) in [("mac.type", ["text": "ls", "enter": true, "confirmed": true]), ("mac.key", ["keys": "cmd+v", "confirmed": true]),
                                  ("mac.key", ["keys": "return", "confirmed": true])] as [(String, [String: Any])] {
            expect(!ok(await pilot.perform(command, params)), "\(command) never reaches another app's panel")
        }
        device.keyboardElsewhere = false; device.field = MacFocus(role: "AXTextArea", subrole: "", label: "Note", inWeb: false)
        device.onPost = { if case .text = $0 { device.keyboardElsewhere = true } }
        expect(!ok(await pilot.perform("mac.type", ["text": String(repeating: "a", count: 200), "confirmed": true])) && device.typed.count < 100, "stops when a panel takes the keyboard")
        expectEqual(device.log, [], "no key was pressed")
    }
    do { // Buttons read as one line
        let (device, pilot) = fresh()
        device.labels = [("Save draft Attach file Send", 0.5, 0.5)]
        device.hit = MacElement(role: "AXGroup", label: "", frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        expect(error(await pilot.perform("mac.click", ["label": "Send"])).hasPrefix("needs_confirmation"), "Send within a line, by label")
        expect(error(await pilot.perform("mac.click", ["x": 706, "y": 360])).hasPrefix("needs_confirmation"), "Send within a line, by position")
        expect(ok(await pilot.perform("mac.click", ["label": "Attach file"])), "its harmless neighbour")
    }
    do { // Buttons and fields as macOS knows them
        func item(_ role: String, _ label: String, _ x: Double, _ y: Double) -> MacElement { MacElement(role: role, label: label, frame: CGRect(x: x - 0.01, y: y - 0.01, width: 0.02, height: 0.02)) }
        let (device, pilot) = fresh()
        device.labels = [("Settings", 0.5, 0.2), ("General", 0.2, 0.3)]
        device.controlList = [item("AXButton", "Settings", 0.9, 0.1), item("AXButton", "Reload this page", 0.1, 0.1), item("AXLink", "General", 0.2, 0.3), item("AXTextField", "Search", 0.4, 0.1)]
        let body = payload(await pilot.perform("mac.screen", [:]))
        expect(body["data_base64"] == nil, "no picture unless asked")
        expectEqual((body["controls"] as? [[Any]])?.compactMap { $0[0] as? String }, ["Settings", "Reload this page", "Search"], "what the texts do not show")
        expectEqual((body["controls"] as? [[Any]])?.last.map { "\($0)" }, #"["Search", "field", 512, 72]"#, "name, kind and place")
        expect(ok(await pilot.perform("mac.click", ["label": "settings"])), "the button, not the heading")
        expect(ok(await pilot.perform("mac.click", ["label": "reload"])), "an icon by part of its name")
        expect(ok(await pilot.perform("mac.click", ["x": 134, "y": 60])), "a near miss")
        expect(ok(await pilot.perform("mac.click", ["x": 700, "y": 500])), "an empty place")
        expectEqual(device.log, ["left 0.9 0.1", "left 0.1 0.1", "left 0.1 0.1", "left 0.5 0.7"], "all land where they were meant to")
        expect(device.room.count == 4, "Skydive's own panel steps aside")
        device.controlList += [item("AXButton", "Settings", 0.7, 0.5)]
        expect(error(await pilot.perform("mac.click", ["label": "Settings"])).contains("0 at 1152,72"), "says where the choices are")
        device.controlList = [item("AXTextField", "Enter your password", 0.5, 0.5)]
        expect(payload(await pilot.perform("mac.screen", [:]))["private_screen"] as? Bool == true, "a password field by its name")
    }
    do { // Words that are read as one line
        let line = MuseText(text: "Home Files Settings", box: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.02))
        expect(abs(MacTargets.aim("home", in: line).x - 0.142) < 0.01 && abs(MacTargets.aim("Settings", in: line).x - 0.416) < 0.01, "aims at the words, not at the middle of the line")
        expectEqual(MacTargets.aim("Home, Files", in: line), line.center, "falls back to the middle")
        let (device, pilot) = fresh()
        device.labels = [("Notes File Edit", 0.1, 0.014), ("12:45", 0.95, 0.014), ("General", 0.2, 0.3)]
        device.menuTitles = [("Notes", 0.03), ("File", 0.3), ("Edit", 0.4)].map { MuseText(text: $0.0, box: CGRect(x: $0.1 - 0.02, y: 0, width: 0.04, height: 0.028)) }
        let words = (payload(await pilot.perform("mac.screen", [:]))["texts"] as? [[Any]] ?? []).compactMap { $0[0] as? String }
        expectEqual(words, ["Notes", "File", "Edit", "12:45", "General"], "exact menu names, and the rest stays")
        expect(ok(await pilot.perform("mac.click", ["label": "File"])), "click a menu")
        expectEqual(device.log, ["left 0.3 0.0"], "at its real place")
    }
    do { // Several steps at once
        let (device, pilot) = fresh()
        func steps(_ json: String) async -> [String: Any] { await pilot.perform("mac.run", ["steps": json]) }
        var reply = await steps(#"[{"command":"open","name":"Notes"},{"command":"key","keys":"cmd+n"},{"command":"type","text":"milk"},{"command":"scroll","direction":"down"}]"#)
        expect(payload(reply)["completed"] as? Int == 4 && payload(reply)["done"] as? Bool == true, "all steps run: \(reply)")
        expect(device.log == ["open Notes", "command+n", "scroll down 1.0"] && device.typed == "milk", "in order \(device.log)")
        device.log = []; device.typed = ""
        reply = await steps(#"[{"command":"type","text":"hi"},{"command":"click","label":"Send"},{"command":"type","text":"more"}]"#)
        expect(payload(reply)["stopped_at"] as? Int == 2 && payload(reply)["done"] as? Bool == false && (payload(reply)["reason"] as? String)?.hasPrefix("needs_confirmation") == true, "stops at Send")
        expect(device.typed == "hi" && device.log.isEmpty, "nothing after the stopped step runs")
        device.log = []; device.typed = ""
        let switching = Task { @MainActor in try? await Task.sleep(for: .milliseconds(120)); device.pid += 1; device.name = "Messages" }
        reply = await steps(#"[{"command":"click","label":"General"},{"command":"wait","seconds":0.3},{"command":"type","text":"secret","confirmed":true,"enter":true}]"#)
        await switching.value
        expect(payload(reply)["stopped_at"] as? Int == 3 && device.typed.isEmpty, "the user switches apps between steps: \(reply)")
        _ = await pilot.perform("mac.screen", ["include_image": false])
        device.labels = [("General", 0.2, 0.3)]; device.typed = ""; device.titles = ["Shopping"]
        let late = Task { @MainActor in try? await Task.sleep(for: .milliseconds(150)); device.labels = [("Hello", 0.5, 0.5)] }
        reply = await steps(#"[{"command":"click","label":"Hello"},{"command":"expect","text":"shopping"},{"command":"expect","text":"goodbye"},{"command":"type","text":"x"}]"#)
        await late.value
        expect(payload(reply)["completed"] as? Int == 2 && device.typed.isEmpty, "waits for a label, checks the title, and stops at a missing text: \(reply)")
    }
    do { // Order and stopping
        let (device, pilot) = fresh()
        func start(_ command: String, _ params: [String: any Sendable]) -> Task<MuseReply, Never> { Task { @MainActor in MuseReply(await pilot.perform(command, params)) } }
        let first = start("mac.type", ["text": "one "])
        try? await Task.sleep(for: .milliseconds(5))
        let second = start("mac.type", ["text": "two"])
        _ = (await first.value, await second.value)
        expectEqual(device.typed, "one two", "commands do not interleave")
        let typing = start("mac.type", ["text": String(repeating: "z", count: 1900)]), queued = start("mac.key", ["keys": "tab"])
        for _ in 0..<500 where device.typed.count < 60 { try? await Task.sleep(for: .milliseconds(2)) }
        let count = device.typed.count
        device.blocker = "The session has ended."; pilot.cancel()
        let stopped = await typing.value.body
        _ = await queued.value
        expect(device.typed.count == count && count < 1900 && !device.log.contains("tab"), "stop ends typing at once and drops the rest")
        expect(error(stopped).hasPrefix("Only the first"), "says how much was typed")
        device.blocker = nil
        let running = start("mac.wait", ["seconds": 0.3]), dropped = start("mac.key", ["keys": "tab"])
        try? await Task.sleep(for: .milliseconds(50))
        pilot.dropWaiting()
        expect(ok(await running.value.body), "a lost connection lets the current command finish")
        expect(!ok(await dropped.value.body) && !device.log.contains("tab"), "and drops waiting commands")
    }
}
await run()
finish("Mac PilotTests")
