import AppKit
import CellUse
import Foundation

@MainActor final class FakePhone: MuseDevice {
    var labels: [(String, Double, Double)] = [("General", 0.2, 0.3), ("Send", 0.8, 0.6)]
    var outsideApp = true
    var blocker: String?
    var frozen = false
    var log = [String]()
    /// What search shows once typing starts.
    var results: [(String, Double, Double)]?
    var typed = ""
    var onKey: ((MuseKeystroke) -> Void)?
    /// A round blue button with a white arrow, and its size in points.
    var arrow: (x: Double, y: Double, size: Double)?
    private var cache: (String, CGImage)?

    private var picture: CGImage {
        let key = labels.map { "\($0.0)\($0.1)\($0.2)" }.joined() + "\(String(describing: arrow))"
        if let cache, cache.0 == key { return cache.1 }
        let width = 603, height = 1311
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (text, x, y) in labels {
            let value = text as NSString, style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]
            let size = value.size(withAttributes: style)
            value.draw(at: CGPoint(x: x * 603 - size.width / 2, y: (1 - y) * 1311 - size.height / 2), withAttributes: style)
        }
        if let arrow {
            let box = CGRect(x: arrow.x * 603 - arrow.size / 2, y: (1 - arrow.y) * 1311 - arrow.size / 2, width: arrow.size, height: arrow.size)
            context.setFillColor(CGColor(red: 0, green: 0.48, blue: 1, alpha: 1)); context.fillEllipse(in: box)
            context.setFillColor(.white); context.fill(CGRect(x: box.midX - 3, y: box.minY + 12, width: 6, height: arrow.size - 24))
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = context.makeImage()!
        cache = (key, image)
        return image
    }
    var onFrame: (() -> Void)?
    var frame: MuseFrame? {
        defer { onFrame?() }
        return frozen ? nil : MuseFrame(image: picture, receivedAt: Date(), portrait: true)
    }
    func send(_ event: PhoneInputEvent) async throws {
        switch event {
        case let .tap(x, y): log.append(String(format: "tap %.1f %.1f", x, y)); onTap?()
        case let .touch(_, y, phase): if phase != .moved { log.append(String(format: "\(phase) %.2f", y)) }
        case .character(let c): typed.append(c); if let results { labels = results }
        case .releaseAll: log.append("release")
        }
    }
    func press(_ key: MuseKeystroke) async throws { 
        switch key { case .key(let name): log.append(name.rawValue); case .selectAll: log.append("selectAll") }
        onKey?(key)
    }
    var onTap: (() -> Void)?
    var chat: (() -> Void)?
    func openMessage(to name: String, number: String?, text: String) async throws -> [String] {
        guard let chat else { throw MuseFailure("No contact.") }
        log.append("message \(name)"); outsideApp = true; chat()
        return ["Mum"]
    }
    var installed = Set<String>()
    func launch(_ name: String) async throws -> Bool {
        guard installed.contains(name) else { return false }
        log.append("launch \(name)"); outsideApp = true
        return true
    }
    func pressHome() async throws { log.append("home"); outsideApp = true }
}

@MainActor func run() async {
    let timing = MusePhone.Timing(settleDelay: 0.02, settleLimit: 0.5, poll: 0.01, pace: 0.01, typingPace: 0.01, patience: 0.4, runLimit: 5, frameAge: 1.5, frameWait: 0.1)
    func fresh() -> (FakePhone, MusePhone) { let d = FakePhone(); return (d, MusePhone(device: d, timing: timing)) }
    func ok(_ reply: [String: Any]) -> Bool { reply["ok"] as? Bool == true }
    func error(_ reply: [String: Any]) -> String { reply["error"] as? String ?? "" }

    do { // Reading
        let (_, phone) = fresh()
        let reply = await phone.perform("phone.screen", [:])
        let payload = reply["payload"] as? [String: Any] ?? [:]
        let texts = payload["texts"] as? [[Any]] ?? []
        expect(ok(reply), "screen works")
        expect(texts.contains { $0.count == 3 && $0[0] as? String == "General" && abs(($0[1] as? Int ?? 0) - 120) < 12 && abs(($0[2] as? Int ?? 0) - 391) < 12 }, "text position: \(texts)")
        let jpeg = (payload["data_base64"] as? String).flatMap { Data(base64Encoded: $0) }
        expect(jpeg.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == payload["width"] as? Int, "image matches the coordinates")
        expect((try? JSONSerialization.data(withJSONObject: reply)).map { $0.count < 250_000 } == true, "reply fits a message")
    }
    do { // Something that only just appeared may still be moving
        let (device, phone) = fresh()
        device.labels = [("Title", 0.5, 0.1)]
        var pictures = 0
        device.onFrame = { pictures += 1; device.labels = [("Later", 0.2, pictures == 1 ? 0.3 : 0.6)] }
        _ = await phone.perform("phone.run", ["steps": [["command": "tap", "label": "Later"]]])
        expectEqual(device.log.first, "tap 0.2 0.6", "it is tapped where it ends up")
    }
    do { // Tapping and confirmation
        let (device, phone) = fresh()
        expect(ok(await phone.perform("phone.tap", ["label": "general"])), "tap by label")
        expectEqual(device.log, ["tap 0.2 0.3"], "tap lands on the label")
        expect(error(await phone.perform("phone.tap", ["label": "Send"])).hasPrefix("needs_confirmation"), "send needs a yes")
        expect(error(await phone.perform("phone.tap", ["x": 480, "y": 782])).hasPrefix("needs_confirmation"), "send by position needs a yes")
        expectEqual(device.log.count, 1, "refused taps never reach the phone")
        expect(ok(await phone.perform("phone.tap", ["label": "Send", "confirmed": true])), "confirmed send")
        expectEqual(device.log.last, "tap 0.8 0.6", "confirmed tap lands")
        expect(!ok(await phone.perform("phone.tap", ["label": "Missing"])), "missing label")
    }
    do { // Longer tasks go on while Muse talks
        let (device, phone) = fresh()
        device.labels = [("General", 0.2, 0.3)]; device.installed = ["Notes"]
        let steps: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "wait", "seconds": 0.3], ["command": "type", "text": "one"], ["command": "wait", "seconds": 0.3], ["command": "type", "text": "two"]]
        let began = Date()
        let start = await phone.perform("phone.run", ["steps": steps, "background": true])
        expect(ok(start) && Date().timeIntervalSince(began) < 0.2, "a longer task starts and Muse is free at once: \(start)")
        expect((start["payload"] as? [String: Any])?["job"] as? Int == 1, "it has a number")
        let again = await phone.perform("phone.run", ["steps": steps, "background": true])
        expect((again["payload"] as? [String: Any])?["already_running"] as? Bool == true, "asking twice does not do it twice")
        let look = await phone.perform("phone.screen", ["include_image": false])
        expect(ok(look) && !device.typed.contains("two"), "Muse can look at the screen in the middle of it")
        expect(((look["payload"] as? [String: Any])?["tasks"] as? [[String: Any]])?.first?["state"] as? String == "running", "and hears how it is going")
        expect(error(await phone.perform("phone.type", ["text": "oops"])).hasPrefix("busy"), "another action does not get in between")
        expect(error(await phone.perform("phone.run", ["steps": [["command": "type", "text": "x"]], "background": true])).contains("open step"), "a second task has to open its own app")
        let second: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "type", "text": "three"]]
        expect(ok(await phone.perform("phone.run", ["steps": second, "background": true])), "a second task waits its turn")
        // The connection dropping, as when an answer is broken off, does not touch either of them.
        phone.dropWaiting()
        let end = await phone.perform("phone.jobs", ["wait": 20])
        expectEqual(device.typed, "onetwothree", "both tasks finish, in order")
        expect((((end["payload"] as? [String: Any])?["tasks"] as? [[String: Any]]) ?? []).map { $0["state"] as? String } == ["done", "done"], "Muse is told: \(end)")
        let quiet = await phone.perform("phone.jobs", [:])
        expect((quiet["payload"] as? [String: Any])?["tasks"] == nil, "but only once")
    }
    do { // Stopping them
        let (device, phone) = fresh()
        device.labels = [("General", 0.2, 0.3)]; device.installed = ["Notes"]
        let steps: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "wait", "seconds": 5], ["command": "type", "text": "no"]]
        _ = await phone.perform("phone.run", ["steps": steps, "background": true])
        try? await Task.sleep(for: .seconds(0.2))
        expect(ok(await phone.perform("phone.jobs", ["cancel": "all"])), "the user can stop a task")
        expect(ok(await phone.perform("phone.type", ["text": "free"])), "and the hands are free again")
        _ = await phone.perform("phone.run", ["steps": steps + [["command": "wait", "seconds": 1]], "background": true, "again": true])
        phone.cancel()
        expect(phone.jobs.open.isEmpty, "ending the session stops everything")
        try? await Task.sleep(for: .seconds(0.3))
        expectEqual(device.typed, "free", "a stopped task types nothing")
        let bad: [[String: Any]] = [["command": "open", "name": "Notes"], ["command": "tap", "label": "Missing"], ["command": "type", "text": "no"]]
        _ = await phone.perform("phone.run", ["steps": bad, "background": true])
        let end = await phone.perform("phone.jobs", ["wait": 20]), last = ((end["payload"] as? [String: Any])?["tasks"] as? [[String: Any]])?.last
        expect(last?["state"] as? String == "stopped" && last?["stopped_at"] as? Int == 2, "a task that gets stuck says where: \(end)")
    }
    do { // Typing
        let (device, phone) = fresh()
        let long = String(repeating: "Hello there. ", count: 8)
        expect(ok(await phone.perform("phone.type", ["text": long])), "long text")
        expectEqual(device.typed, long, "text over 32 characters arrives whole and in order")
        device.typed = ""
        expect(error(await phone.perform("phone.type", ["text": "hi", "enter": true])).hasPrefix("needs_confirmation"), "Return near Send needs a yes")
        expectEqual(device.typed, "", "a refusal types nothing")
        device.labels = [("Search", 0.5, 0.2)]
        expect(ok(await phone.perform("phone.type", ["text": "hi", "clear": true, "enter": true])), "clear, type, enter")
        expectEqual(device.log.suffix(3), ["selectAll", "backspace", "enter"].suffix(3), "keys in order")
    }
    do { // Send buttons without words
        let (device, phone) = fresh()
        device.labels = [("Mum", 0.5, 0.1), ("Hello", 0.3, 0.55)]
        device.arrow = (0.91, 0.55, 48)
        expect(error(await phone.perform("phone.tap", ["x": 546, "y": 717])).hasPrefix("needs_confirmation"), "a send arrow needs a yes")
        expectEqual(device.log, [], "the arrow was not tapped")
        expect(ok(await phone.perform("phone.tap", ["x": 546, "y": 717, "confirmed": true])), "a confirmed send arrow")
        expect(ok(await phone.perform("phone.tap", ["x": 300, "y": 500])), "other places are fine")
        device.arrow = (0.86, 0.55, 90)
        expect(ok(await phone.perform("phone.tap", ["x": 516, "y": 717])), "an app icon is not a send button")
        device.arrow = (0.86, 0.55, 16)
        expect(ok(await phone.perform("phone.tap", ["x": 516, "y": 717])), "a dot is not a send button")
    }
    do { // Apple's own send symbols, at the size of a real screen
        func icons(_ symbol: String, _ color: NSColor, dark: Bool, size: CGFloat = 30, x: Double = 0.91) -> [MuseIcon.Button] {
            let context = CGContext(data: nil, width: 1206, height: 2622, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.setFillColor(dark ? .black : .white); context.fill(CGRect(x: 0, y: 0, width: 1206, height: 2622))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let style = NSImage.SymbolConfiguration(pointSize: size * 3 * 0.8, weight: .semibold).applying(.init(paletteColors: [.white, color]))
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!.withSymbolConfiguration(style)!
            image.draw(at: CGPoint(x: x * 1206 - image.size.width / 2, y: 1180 - image.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            return MuseIcon.find(in: context.makeImage()!)
        }
        for dark in [false, true] {
            for color in [NSColor.systemBlue, .systemGreen] {
                let found = icons("arrow.up.circle.fill", color, dark: dark)
                expect(found.count == 1 && found[0].hasGlyph && MuseIcon.button(at: CGPoint(x: 0.91, y: 0.55), in: found) != nil, "send arrow \(color) dark \(dark): \(found)")
            }
            expect(icons("arrow.up.circle.fill", .systemGray, dark: dark).isEmpty, "gray is not a send button")
            expect(icons("arrow.up.circle.fill", .systemBlue, dark: dark, x: 0.3).isEmpty, "the left side is not checked")
        }
    }
    do { // Texting in one step
        let (device, phone) = fresh()
        func send(_ params: [String: Any] = [:]) async -> [String: Any] {
            device.log = []
            let reply = await phone.perform("phone.message", ["to": "mum", "text": "I am on my way", "again": true].merging(params) { $1 })
            return reply["payload"] as? [String: Any] ?? reply
        }
        func show(_ title: String, _ text: String) { device.labels = [(title, 0.5, 0.1), (text, 0.4, 0.55)]; device.arrow = (0.91, 0.55, 48) }
        expect(await send(["confirmed": true])["ok"] as? Bool == false, "an unknown contact")
        device.chat = { show("Mum", "I am on my way") }
        device.onTap = { device.labels = [("Mum", 0.5, 0.1), ("I am on my way", 0.6, 0.45), ("iMessage", 0.3, 0.55)]; device.arrow = nil }
        var reply = await send(["confirmed": true])
        expect(reply["sent"] as? Bool == true, "sends: \(reply)")
        expectEqual(device.log, ["message mum", "tap 0.9 0.6"], "one tap, on the send button")
        reply = await send()
        expect(reply["sent"] as? Bool == false && (reply["send_button"] as? [Int])?.count == 2, "prepares without a yes: \(reply)")
        expectEqual(device.log, ["message mum"], "and presses nothing")
        device.chat = { show("Mum and Dad", "I am on my way") }
        reply = await send(["confirmed": true])
        expect(reply["sent"] as? Bool == false && device.log == ["message mum"], "never sends in another chat")
        device.chat = { show("Mum", "old words I am on my way") }
        reply = await send(["confirmed": true])
        expect(reply["sent"] as? Bool == false && device.log == ["message mum"], "never sends other words")
        device.chat = { show("Mum", "I am on my way") }
        device.onTap = nil
        reply = await send(["confirmed": true])
        expect(reply["sent"] as? String == "unclear" && device.log.count == 2, "does not claim or repeat an unclear send")
    }
    do { // Private screens
        let (device, phone) = fresh()
        device.labels = [("Enter Passcode", 0.5, 0.3), ("1", 0.3, 0.5)]
        expect(!ok(await phone.perform("phone.type", ["text": "1234"])), "never types a passcode")
        expect(!ok(await phone.perform("phone.tap", ["x": 180, "y": 652])), "never taps a passcode")
        expectEqual(device.typed + device.log.joined(), "", "nothing sent to a passcode screen")
        let payload = await phone.perform("phone.screen", [:])["payload"] as? [String: Any]
        expect(payload?["data_base64"] == nil, "no picture of a passcode screen")
        expect((payload?["texts"] as? [Any])?.isEmpty == true && payload?["private_screen"] as? Bool == true, "no text of a passcode screen")
        expect(!ok(await phone.perform("phone.swipe", ["from_x": 180, "from_y": 652, "to_x": 180, "to_y": 900])), "no drags on a passcode screen")
        expectEqual(device.log, [], "the drag never reached the phone")
    }
    do { // Opening apps
        let (device, phone) = fresh()
        device.outsideApp = false
        expect(!ok(await phone.perform("phone.tap", ["label": "General"])), "no taps inside Skydive")
        device.labels = [("Notes", 0.15, 0.5), ("Maps", 0.85, 0.5)]
        expect(ok(await phone.perform("phone.open", ["name": "Notes"])), "open works from Skydive")
        expect(device.typed.isEmpty && device.log.last?.hasPrefix("tap 0.1 ") == true || device.log.last?.hasPrefix("tap 0.2 ") == true, "taps an icon that is on the Home Screen: \(device.log)")
        device.labels = [("Maps", 0.6, 0.5)]
        device.results = [("Notes", 0.5, 0.2)]
        expect(ok(await phone.perform("phone.open", ["name": "Notes", "again": true])), "search opens an app that is elsewhere")
        expectEqual(device.typed, "Notes", "searches by name")
        expectEqual(device.log.last, "enter", "opens the result")
        device.log = []; device.outsideApp = false; device.installed = ["Settings", "Chase"]
        expect(ok(await phone.perform("phone.open", ["name": "Settings"])), "opens an installed app directly")
        expectEqual(device.log, ["launch Settings"], "without searching or typing")
        device.log = []
        expect(!ok(await phone.perform("phone.open", ["name": "Chase"])), "blocked app")
        expectEqual(device.log, [], "blocked app does nothing")
        for name in ["pay", "Cash", "walle", "pass"] {
            expect(!ok(await phone.perform("phone.open", ["name": name])), "part of a blocked name: \(name)")
        }
        expectEqual(device.log, [], "part of a blocked name does nothing")
        device.labels = [("Maps", 0.6, 0.5)]
        device.results = [("Money", 0.5, 0.2), ("PayPal", 0.5, 0.4)]
        expect(!ok(await phone.perform("phone.open", ["name": "Money"])), "a blocked app among the results")
        expect(device.log.last != "enter", "no Return with a blocked app among the results")
        device.results = nil
        device.labels = [("Calendar", 0.5, 0.2)]
        expect(!ok(await phone.perform("phone.open", ["name": "Notes"])), "search that did not open")
        expect(device.log.last != "enter", "no Return without a result")
    }
    do { // Asking Siri
        let (device, phone) = fresh()
        device.outsideApp = false
        device.labels = [("Maps", 0.6, 0.5)]
        device.results = [("Play Back in Black by AC/DC", 0.5, 0.2)]
        let song = ["request": "Play Back in Black by AC/DC"]
        let reply = await phone.perform("phone.siri", song)
        expect(ok(reply) && (reply["payload"] as? [String: Any])?["note"] != nil, "Siri is asked, also from inside Skydive: \(reply)")
        expectEqual(device.typed, "Play Back in Black by AC/DC", "the whole request is typed")
        expect(device.log.first == "home" && device.log.last == "enter", "home first, Return last: \(device.log)")
        device.log = []; device.typed = ""
        let twice = await phone.perform("phone.siri", song)
        expect((twice["payload"] as? [String: Any])?["already_done"] as? Bool == true && device.log.isEmpty, "Siri is not asked twice")
        expect(error(await phone.perform("phone.siri", ["request": "Call mum"])).hasPrefix("needs_confirmation"), "a phone call needs a yes")
        expectEqual(device.log, [], "and a refusal does nothing")
        for (shown, name) in [([("Calendar", 0.5, 0.2)], "a field that did not open"), ([("Play Halo", 0.5, 0.2), ("PayPal", 0.5, 0.4)], "a blocked app among the results")] {
            device.results = shown; device.labels = [("Maps", 0.6, 0.5)]; device.log = []
            expect(!ok(await phone.perform("phone.siri", ["request": "Play Halo"])) && device.log.last != "enter", "no Return with \(name)")
        }
    }
    do { // Siri before Clock and Music
        let (device, phone) = fresh()
        device.installed = ["Clock", "Music", "Notes"]
        let first = await phone.perform("phone.open", ["name": "Clock"])
        expect(error(first).contains("phone.siri") && device.log.isEmpty, "Clock is not opened before Siri was asked: \(first)")
        expect(ok(await phone.perform("phone.open", ["name": "Clock"])), "but it opens when Muse insists")
        let (other, second) = fresh()
        other.installed = ["Music", "Notes"]
        let steps = #"[{"command":"open","name":"Apple Music"},{"command":"tap","label":"Search"}]"#
        expect(error(await second.perform("phone.run", ["steps": steps])).contains("phone.siri"), "also not as a list of steps")
        let (third, job) = fresh()
        expect(error(await job.perform("phone.run", ["steps": steps, "background": true])).contains("phone.siri") && third.log.isEmpty, "or as a longer task")
        expect(ok(await fresh().1.perform("phone.home", [:])), "other actions are free")
        var rule = MuseSiriFirst()
        let now = Date()
        expect(rule.reason(against: .open("Notes"), at: now) == nil, "other apps are free")
        expect(rule.reason(against: .siri("Play Halo", confirmed: false), at: now) == nil && rule.reason(against: .open("Music"), at: now + 20) == nil, "the app is free once Siri was asked")
        expect(rule.reason(against: .open("Music"), at: now + 90) != nil, "only for a short while")
        let log = MuseStepLog().adding("phone.tap", began: now, reply: ["ok": false, "error": "\"Secret\" is not on the screen."]).adding("phone.siri", began: now, reply: ["ok": true])
        expect(log.steps.count == 2 && log.steps[0].reason == nil && !log.steps[0].worked && log.steps[1].worked, "the log keeps nothing from the screen")
    }
    do { // Lost control
        let (device, phone) = fresh()
        device.frozen = true
        expect(error(await phone.perform("phone.screen", [:])).contains("locked"), "hidden screen")
        device.frozen = false; device.blocker = "Phone control is off."
        expectEqual(error(await phone.perform("phone.home", [:])), "Phone control is off.", "blocker is explained")
        expect(ok(await phone.perform("device.health", [:])), "health still answers")
        device.blocker = nil
        device.onKey = { _ in device.frozen = true }
        let reply = await phone.perform("phone.key", ["key": "tab"])
        expect(ok(reply) && (reply["payload"] as? [String: Any])?["screen_error"] != nil, "a done action is not reported as failed")
    }
    do { // Waiting for the screen to react
        let slow = MusePhone.Timing(settleDelay: 0.5, settleLimit: 1, poll: 0.01, pace: 0.01, typingPace: 0.01, frameWait: 0.1)
        let device = FakePhone(), phone = MusePhone(device: device, timing: slow)
        func shows(_ reply: [String: Any], _ text: String) -> Bool {
            ((reply["payload"] as? [String: Any])?["texts"] as? [[Any]])?.contains { $0.first as? String == text } == true
        }
        _ = await phone.perform("phone.screen", ["include_image": false])
        device.onKey = { _ in Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            device.labels = [("Loaded", 0.5, 0.3), ("Everything here is new", 0.5, 0.5), ("Another line of text", 0.5, 0.7)]
        } }
        let reply = await phone.perform("phone.key", ["key": "tab"])
        expect(shows(reply, "Loaded"), "waits for a slow screen instead of returning the old one: \(reply)")
    }
    do { // Several steps at once
        let (device, phone) = fresh()
        func run(_ steps: String) async -> [String: Any] { await phone.perform("phone.run", ["steps": steps]) }
        func payload(_ reply: [String: Any]) -> [String: Any] { reply["payload"] as? [String: Any] ?? [:] }
        var reply = await run(#"[{"command":"tap","label":"General"},{"command":"phone.type","text":"hi"},{"command":"swipe","direction":"down"}]"#)
        expect(ok(reply) && payload(reply)["completed"] as? Int == 3 && payload(reply)["done"] as? Bool == true, "all steps run")
        expect(device.typed == "hi" && device.log.first == "tap 0.2 0.3" && device.log.last?.hasPrefix("ended") == true, "steps run in order")

        device.log = []; device.typed = ""
        reply = await run(#"[{"command":"type","text":"hi"},{"command":"tap","label":"Send"},{"command":"type","text":"more"}]"#)
        expect(payload(reply)["stopped_at"] as? Int == 2 && payload(reply)["done"] as? Bool == false, "stops at Send")
        expect((payload(reply)["reason"] as? String)?.hasPrefix("needs_confirmation") == true, "says why it stopped")
        expect(device.typed == "hi" && device.log.isEmpty, "nothing after the stopped step runs")

        device.typed = ""
        expect(!ok(await run(#"[{"command":"type","text":"hi"},{"command":"tap"}]"#)), "a bad step refuses the list")
        expect(!ok(await run(#"[{"command":"type","text":"hi"},{"command":"run","steps":"[]"}]"#)), "lists do not nest")
        expectEqual(device.typed, "", "a refused list does nothing")

        device.labels = [("General", 0.2, 0.3)]
        let late = Task { @MainActor in try? await Task.sleep(for: .milliseconds(150)); device.labels = [("Mum", 0.5, 0.1), ("Hello", 0.5, 0.5)] }
        reply = await run(#"[{"command":"tap","label":"Hello"},{"command":"expect","text":"mum","top":true},{"command":"expect","text":"hello","top":true},{"command":"type","text":"x"}]"#)
        await late.value
        expect(payload(reply)["completed"] as? Int == 2, "waits for a label, and checks the name at the top: \(reply)")
        expectEqual(device.typed, "", "a failed check stops the typing")

        device.labels = [("Enter Passcode", 0.5, 0.3)]
        expect(!ok(await run(#"[{"command":"type","text":"1234"}]"#)) && device.typed.isEmpty, "steps never type a passcode")
    }
    do { // Drags
        let (device, phone) = fresh()
        expect(!ok(await phone.perform("phone.swipe", ["from_x": 480, "from_y": 782, "to_x": 480.01, "to_y": 782])), "a tiny drag is a tap")
        expect(!ok(await phone.perform("phone.swipe", ["from_x": 480, "from_y": 782, "to_x": 500, "to_y": 790])), "a short drag may be a tap")
        expectEqual(device.log, [], "refused drags never reach the phone")
        expect(ok(await phone.perform("phone.swipe", ["from_x": 300, "from_y": 700, "to_x": 300, "to_y": 500])), "a real drag works")
    }
    do { // The user takes over while the screen is being read
        let (device, phone) = fresh()
        device.labels = [("Notes", 0.5, 0.2)]
        device.onFrame = { device.outsideApp = false }
        for (command, params) in [("phone.key", ["key": "enter"]), ("phone.type", ["text": "hi", "clear": true]), ("phone.tap", ["label": "Notes"])] as [(String, [String: Any])] {
            device.outsideApp = true
            expect(!ok(await phone.perform(command, params)), "\(command) stops when the user takes over")
        }
        expectEqual(device.typed + device.log.joined(), "", "nothing sent after the user takes over")
    }
    do { // Order and stopping
        let (device, phone) = fresh()
        func start(_ command: String, _ params: [String: any Sendable]) -> Task<MuseReply, Never> {
            Task { @MainActor in MuseReply(await phone.perform(command, params)) }
        }
        let first = start("phone.type", ["text": "one "])
        try? await Task.sleep(for: .milliseconds(5))
        let second = start("phone.type", ["text": "two"])
        _ = (await first.value, await second.value)
        expectEqual(device.typed, "one two", "commands do not interleave")
        let waiting = start("phone.wait", ["seconds": 10]), queued = start("phone.home", [:])
        try? await Task.sleep(for: .milliseconds(50))
        let began = Date()
        phone.cancel()
        expectEqual(error(await waiting.value.body), "Stopped on the iPhone.", "stop interrupts")
        expectEqual(error(await queued.value.body), "Stopped on the iPhone.", "stop drops waiting commands")
        expect(!device.log.contains("home"), "a dropped command never runs")

        let running = start("phone.wait", ["seconds": 0.3]), late = start("phone.home", [:])
        try? await Task.sleep(for: .milliseconds(50))
        phone.dropWaiting()
        expect(ok(await running.value.body), "a lost connection lets the current command finish")
        expect(!ok(await late.value.body), "a lost connection drops waiting commands")
        expect(!device.log.contains("home"), "the dropped command never ran")
        expect(ok(await phone.perform("phone.home", [:])), "new commands work after a drop")

        device.onKey = { _ in device.frozen = true }
        let sent = start("phone.key", ["key": "tab"])
        for _ in 0..<200 where !device.frozen { try? await Task.sleep(for: .milliseconds(10)) }
        phone.cancel()
        let reply = await sent.value.body
        expect(ok(reply) && (reply["payload"] as? [String: Any])?["done"] as? Bool == true, "stopping after the key was sent still reports it as done")
        expect(-began.timeIntervalSinceNow < 1, "stop is immediate")
    }
    do { // Not doing things twice
        func body(_ reply: [String: Any]) -> [String: Any] { reply["payload"] as? [String: Any] ?? [:] }
        let (device, phone) = fresh()
        device.installed = ["TikTok", "Notes"]
        let first = body(await phone.perform("phone.open", ["name": "TikTok"]))
        expect(first["opened"] as? String == "TikTok" && first["already_done"] == nil, "says plainly that it opened")
        let second = await phone.perform("phone.open", ["name": "tiktok"])
        expect(ok(second) && body(second)["already_done"] as? Bool == true, "an app the user closed stays closed")
        expect(body(await phone.perform("phone.run", ["steps": #"[{"command":"open","name":"TikTok"}]"#]))["already_done"] as? Bool == true, "also as a single step")
        expectEqual(device.log, ["launch TikTok"], "it was opened once")
        _ = await phone.perform("phone.open", ["name": "TikTok", "again": true])
        expectEqual(device.log.count, 2, "unless the user asks again")
        _ = await phone.perform("phone.open", ["name": "Notes"])
        _ = await phone.perform("phone.open", ["name": "TikTok"])
        expectEqual(device.log.suffix(2), ["launch Notes", "launch TikTok"], "going back to an earlier app is fine")
        let swipe = ["steps": #"[{"command":"swipe","direction":"down"}]"#]
        _ = await phone.perform("phone.run", swipe)
        expect(body(await phone.perform("phone.run", swipe))["already_done"] == nil, "scrolling twice is fine")
        let failed = await phone.perform("phone.open", ["name": "Chase"])
        let retried = await phone.perform("phone.open", ["name": "Chase"])
        expect(!ok(failed) && !ok(retried), "something that failed is not called done")
    }
    do { // Typing the same description over and over
        let (device, phone) = fresh()
        device.labels = [("Describe a shortcut", 0.4, 0.6)]
        let text = "open linkedin and twitter"
        func typing(_ params: [String: Any] = [:]) async -> [String: Any] {
            (await phone.perform("phone.type", ["text": text].merging(params) { $1 }))["payload"] as? [String: Any] ?? [:]
        }
        expect((await typing()["typing"] as? String)?.contains("Do not type it again") == true, "Muse hears that the text was typed")
        expect((await typing()["typing"] as? String)?.contains("2 times") == true, "the second time it hears that this does not help")
        device.typed = ""
        let third = await typing()
        expect(third["already_done"] as? Bool == true && device.typed.isEmpty, "a third time is not typed")
        expect(third["texts"] != nil, "it still gets the screen")
        let steps: [[String: Any]] = [["command": "tap", "label": "Describe a shortcut"], ["command": "type", "text": "Open LinkedIn and Twitter."]]
        let inSteps = await phone.perform("phone.run", ["steps": steps])
        expect((inSteps["payload"] as? [String: Any])?["already_done"] as? Bool == true && device.typed.isEmpty, "also not inside a list of steps")
        expect(ok(await phone.perform("phone.type", ["text": "every day at 9 am, " + text])) && device.typed.hasPrefix("every day"), "a better text is typed at once")
        device.typed = ""
        _ = await typing(["again": true])
        expectEqual(device.typed, text, "unless it is really needed again")
        device.typed = ""
        for _ in 0..<4 { _ = await phone.perform("phone.type", ["text": "milk"]) }
        expectEqual(device.typed, "milkmilkmilkmilk", "short words may be typed as often as needed")
    }
    do { // What counts as a repeat, and for how long
        var repeats = MuseRepeats()
        let now = Date(), hello = MuseRequest.message(to: "Mum", number: nil, text: "Hello", confirmed: true)
        repeats.finished(hello, ["sent": false], at: now)
        expect(repeats.note(for: hello, at: now) == nil, "a message that was only prepared can still be sent")
        repeats.finished(hello, ["sent": true], at: now)
        repeats.finished(.open("Notes"), [:], at: now)
        expect(repeats.note(for: hello, at: now + 10) != nil, "the same message is not sent twice, even after another app")
        expect(repeats.note(for: .message(to: "Mum", number: nil, text: "Hello!", confirmed: true), at: now + 10) == nil, "other words are a new message")
        expect(repeats.note(for: hello, at: now + 100) == nil && repeats.note(for: .open("Notes"), at: now + 100) == nil, "only for a short while")
        expect(repeats.note(for: .open("Notes"), at: now + 10) != nil, "an open is remembered")
        repeats.finished(.home, [:], at: now)
        expect(repeats.note(for: .open("Notes"), at: now + 10) == nil, "Muse left the app itself, so it may come back")
        repeats.finished(hello, ["sent": "unclear"], at: now + 200)
        expect(repeats.note(for: hello, at: now + 210) != nil, "an unclear send is not repeated")
    }
}
await run()
finish("PhoneTests")
