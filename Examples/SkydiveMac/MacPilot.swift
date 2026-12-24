import CoreGraphics
import Foundation

struct MacApp: Equatable, Sendable {
    let bundle: String
    let name: String
    let isBrowser: Bool
}

enum MacEvent: Equatable, Sendable {
    case move(CGPoint)
    case click(CGPoint, MacButton)
    case text(String)
    case key(MacCombo)
    case scroll(CGPoint, MuseDirection, pages: Double)
}

/// The Mac as the Muse commands see it. Points are fractions of the screen, from the top left.
@MainActor protocol MacDevice: AnyObject {
    /// Why the Mac cannot be used right now. Nil when it can.
    var blocker: String? { get }
    /// The app in front, looked up at this moment.
    func front() -> MacFront?
    /// A picture with only these windows and the menu bar in it.
    func capture(_ front: MacFront) async throws -> CGImage
    /// Whether a click here would reach one of these windows, or the menus of the app in front.
    func owns(_ point: CGPoint, _ front: MacFront) -> Bool
    func element(at point: CGPoint) -> MacElement?
    func focus() -> MacFocus?
    /// Whether the keys would go to another app, such as a floating panel over the app in front.
    func isKeyboardElsewhere(_ front: MacFront) -> Bool
    /// Whether a menu of the app in front is open and takes the keys.
    func isMenuOpen(_ front: MacFront) -> Bool
    /// The buttons, links and fields in view, by the names macOS knows them by.
    func controls(_ front: MacFront) -> [MacElement]
    /// Moves Skydive's own panel away from a point. True when it had to move.
    func makeRoom(at point: CGPoint) -> Bool
    /// The names in the menu bar and their places. Read from the picture, they often run together.
    func menus(_ front: MacFront) -> [MuseText]
    /// The button Return would press in the current dialog.
    func defaultButton() -> String?
    /// The middle of the window in front.
    func center(_ front: MacFront) -> CGPoint?
    var clipboardIsSecret: Bool { get }
    func find(_ name: String) -> MacApp?
    var defaultBrowser: MacApp? { get }
    func open(_ app: MacApp, url: URL?) async throws
    /// Brings up the nearest app that may be used, this one if possible. False when none has a window.
    func bringForward(_ preferred: Int32?) -> Bool
    /// Open apps that Muse could switch to.
    func openApps() -> [String]
    /// Sends one complete input. It never leaves a button or key held down.
    func post(_ event: MacEvent) throws
    /// Moves the pointer there in a way the user can follow.
    func glide(to point: CGPoint, _ front: MacFront) async throws
    /// The user has the mouse for now, and gives it back later.
    var isPaused: Bool { get }
}

extension MacDevice {
    func glide(to point: CGPoint, _ front: MacFront) async throws { try post(.move(point)) }
    func bringForward(_ preferred: Int32?) -> Bool { false }
    func openApps() -> [String] { [] }
    var isPaused: Bool { false }
}

/// Carries out one Muse command at a time.
@MainActor final class MacPilot {
    struct Timing {
        /// How long to wait for a change before deciding that nothing moved.
        var settleDelay = 0.25
        var settleLimit = 1.6
        var poll = 0.03
        var pause = 0.03
        var typingPause = 0.012
        /// How long a step waits for its text to appear.
        var patience = 4.0
        /// Browsers need a moment before they first say which field is active.
        var focusLimit = 4.0
        /// macOS can stall while taking or reading a picture. Muse still gets an answer.
        var callLimit = 12.0
        /// How long an app may take to come to the front.
        var launchLimit = 8.0
        /// No new step starts after this, so Muse still gets the answer.
        var runLimit = 60.0
    }

    /// One look at the screen, and what was in front while it was taken.
    private struct View {
        let frame: MuseFrame
        let front: MacFront
        var space: MuseSpace {
            MuseSpace(imageWidth: frame.image.width, imageHeight: frame.image.height, referenceWidth: MacPilot.referenceWidth)
        }
    }

    private typealias Reading = (view: View, texts: [MuseText], controls: [MacElement])

    /// The screen may not be read or used.
    private struct Private: Error { let reason: MuseFailure }

    private static let ownBundle = Bundle.main.bundleIdentifier ?? "com.skydive.mac"
    private nonisolated static let referenceWidth = 1280.0
    private static let maximumTexts = 220
    private static let maximumTextBytes = 36_000
    private static let chunk = 16

    private let device: any MacDevice
    private let timing: Timing
    private let reader = MuseReader()
    private var last: Task<Void, Never>?
    private var running = [UUID: Task<MuseReply, Never>]()
    private var current: UUID?
    /// The screen just before the last input. Shows whether that input has had an effect yet.
    private var before: [UInt8]?
    private var typedLast = false
    /// The app Muse saw or opened last. Input goes nowhere else, even if the user has switched since.
    private var seen: Int32?
    /// Longer tasks, which go on while Muse talks.
    private(set) lazy var jobs = MuseJobs<MacRequest>(run: { [weak self] in
        guard let self else { throw CancellationError() }
        try await self.runStep($0, isFirst: $1)
    }, explain: { Self.message($0) })

    init(device: any MacDevice, timing: Timing = Timing()) {
        self.device = device
        self.timing = timing
    }

    /// Commands run in the order they arrive. One that waited too long is dropped, because Muse has given up on it.
    func perform(_ command: String, _ params: [String: Any]) async -> [String: Any] {
        let request: MacRequest
        do { request = try MacRequest.parse(command, params) }
        catch { return Self.failure(error) }
        do { if let answer = try await answerJob(request) { return jobs.addingNews(to: ["ok": true, "payload": answer]) } }
        catch { return Self.failure(error) }
        let previous = last
        let limit = MacCatalog.timeout(command) / 3
        let arrived = ContinuousClock.now
        let id = UUID()
        let work = Task { @MainActor () -> MuseReply in
            await previous?.value
            guard ContinuousClock.now - arrived < .seconds(limit) else {
                return MuseReply(Self.failure(MuseFailure("Another action was still running. Look at the screen and try again.")))
            }
            do {
                try Task.checkCancellation()
                self.current = id
                defer { self.current = nil }
                return MuseReply(["ok": true, "payload": try await self.run(request)])
            } catch { return MuseReply(Self.failure(error)) }
        }
        running[id] = work
        last = Task { _ = await work.value }
        let reply = await work.value
        running[id] = nil
        return jobs.addingNews(to: reply.body)
    }

    // MARK: - Longer tasks

    /// Everything about longer tasks is answered at once. Nil when `request` is an ordinary action.
    private func answerJob(_ request: MacRequest) async throws -> [String: Any]? {
        switch request {
        case .job(let steps):
            if !jobs.open.isEmpty {
                // Another task will have left some other app in front by then.
                guard case .open? = steps.first else { throw MuseFailure("Another task is still running. Start this one with an open step, so it does not depend on what is on the screen now.") }
            }
            return try jobs.start(steps).merging(["note": "This goes on by itself, also while you talk. Answer the user meanwhile."]) { $1 }
        case let .jobs(pick, seconds):
            if let pick { try jobs.cancel(pick) }
            await jobs.wait(seconds)
            return ["unfinished": jobs.open.count]
        case .health, .screen, .expect: return nil
        default:
            guard jobs.open.isEmpty else {
                throw MuseFailure("busy: Task \(jobs.open[0].id) is using the Mac, and it goes on. To do this next, send it as mac.run with background=true. To stop the task first, use mac.jobs with cancel.")
            }
            return nil
        }
    }

    /// One step of a longer task. It takes its turn among the commands, so Muse can look at the screen between two steps.
    private func runStep(_ request: MacRequest, isFirst: Bool) async throws {
        while true {
            // The user has the mouse. The task waits and then goes on where it was.
            while device.isPaused { try await Task.sleep(for: .seconds(timing.poll * 4)) }
            do { return try await takeTurn(request, isFirst: isFirst) }
            // Exactly this refusal means that the step had not touched anything yet.
            catch let failure as MuseFailure where device.isPaused && failure.message == device.blocker { continue }
        }
    }

    private func takeTurn(_ request: MacRequest, isFirst: Bool) async throws {
        let previous = last
        let work = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            var settled: View?
            if isFirst { try await self.leaveBlockedApp(for: request) } else { settled = try await self.settledView() }
            try await self.act(request, patient: true, on: settled)
        }
        last = Task { _ = await work.result }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Stops the current command and every one still waiting.
    func cancel() {
        try? jobs.cancel(.all)
        running.values.forEach { $0.cancel() }
    }

    /// Muse cannot see the results of commands from a lost connection and may send them again.
    func dropWaiting() { running.filter { $0.key != current }.values.forEach { $0.cancel() } }

    private static func message(_ error: Error) -> String {
        switch error {
        case let failure as MuseFailure: failure.message
        case let hidden as Private: hidden.reason.message
        case is CancellationError: "Stopped on the Mac."
        default: "The Mac did not accept the action. Look at the screen before trying again."
        }
    }
    private static func failure(_ error: Error) -> [String: Any] { ["ok": false, "error": message(error)] }

    // MARK: - Commands

    private func run(_ request: MacRequest) async throws -> [String: Any] {
        // A look during a longer task must not send its next step to another app.
        let kept = seen
        defer { if !jobs.open.isEmpty { seen = kept } }
        switch request {
        case .health:
            let blocker = device.blocker
            return ["ready": blocker == nil, "reason": blocker ?? "ready"]
        case .screen(let image):
            try requireReady()
            try await leaveBlockedApp()
            return try await describe(settled: nil, image: image)
        case .run(let steps):
            if let first = steps.first { try await leaveBlockedApp(for: first) }
            return try await run(steps: steps)
        default:
            try await leaveBlockedApp(for: request)
            try await act(request, patient: false)
            return await result(since: Date())
        }
    }

    /// The user often talks to Muse with an app in front that is off limits, such as a chat with an assistant.
    /// That app stays unseen. The one behind it comes up instead, so Muse has something to work with.
    private func leaveBlockedApp(for request: MacRequest? = nil) async throws {
        switch request {
        case .open, .wait, .health: return
        default: break
        }
        // A password field keeps the Mac to the user, whichever app it is in.
        guard let front = device.front(), !front.secureInput, front.bundle == Self.ownBundle || MacGuard.isBlockedApp(bundle: front.bundle, name: front.name) else { return }
        try requireReady()
        guard device.bringForward(seen) else { return }
        let deadline = Date().addingTimeInterval(timing.focusLimit / 2)
        while device.front()?.pid == front.pid, Date() < deadline { try await Task.sleep(for: .seconds(timing.poll)) }
    }

    /// Does one thing on the Mac, with every check it needs. `view` is a look at the screen from just now, if there is one.
    private func act(_ request: MacRequest, patient: Bool, on view: View? = nil) async throws {
        switch request {
        case .health, .screen, .run, .job, .jobs: break
        case .wait(let seconds): try await Task.sleep(for: .seconds(seconds))
        case .expect(let text): try await expect(text)
        case let .open(name, url, newTab): try await open(name, url: url, newTab: newTab)
        case let .click(target, button, confirmed): try await click(target, button, confirmed: confirmed, patient: patient, on: view)
        case let .key(combo, times, confirmed): try await press(combo, times: times, confirmed: confirmed, on: view)
        case let .scroll(direction, point, pages): try await scroll(direction, at: point, pages: pages, on: view)
        case let .type(text, target, clear, enter, confirmed):
            try await type(text, into: target, clear: clear, enter: enter, confirmed: confirmed, patient: patient, on: view)
        }
    }

    /// Runs the steps in order and stops at the first problem.
    private func run(steps: [MacRequest]) async throws -> [String: Any] {
        let began = Date()
        for (index, step) in steps.enumerated() {
            do {
                var settled: View?
                if index > 0 {
                    settled = try await settledView()
                    guard -began.timeIntervalSinceNow < timing.runLimit else { throw MuseFailure("The steps took too long.") }
                }
                try await act(step, patient: true, on: settled)
            } catch {
                guard index > 0 else { throw error }
                return await result(since: Date()).merging([
                    "done": false, "completed": index, "total": steps.count, "stopped_at": index + 1, "reason": Self.message(error),
                    "note": "The first \(index) steps were done. Do not repeat them. Look at the texts, then continue.",
                ]) { $1 }
            }
        }
        return await result(since: Date()).merging(["completed": steps.count, "total": steps.count]) { $1 }
    }

    private func expect(_ text: String) async throws {
        let wanted = MuseGuard.words(text).joined(separator: " ")
        func has(_ value: String) -> Bool { MuseGuard.words(value).joined(separator: " ").contains(wanted) }
        let deadline = Date().addingTimeInterval(timing.patience)
        while true {
            if let (view, texts, controls) = try? await read(), texts.contains(where: { has($0.text) }) || controls.contains(where: { has($0.label) }) || view.front.titles.contains(where: has) { return }
            try requireReady()
            guard Date() < deadline else { throw MuseFailure("\"\(text.prefix(60))\" is not on the screen.") }
            try await Task.sleep(for: .seconds(timing.poll * 3))
        }
    }

    private func click(_ target: MuseTarget, _ button: MacButton, confirmed: Bool, patient: Bool, on settled: View? = nil) async throws {
        var found: Reading?
        if patient, case let .label(label, index) = target { found = try await waitFor(label, index: index, on: settled) }
        let (view, texts, controls) = if let found { try use(found) } else { try await readForInput() }
        var point: CGPoint
        var asked: String?
        switch target {
        case let .label(label, index):
            asked = label
            point = try MacTargets.find(label, index: index, texts: texts, controls: controls, space: view.space)
        case .point(let position):
            guard let fraction = view.space.fraction(position) else { throw MuseFailure("That point is outside the screen.") }
            point = fraction
            // A small icon is easily missed by a few points.
            if device.element(at: point).map({ MacTargets.isControl($0.role) }) != true { point = MacTargets.nearest(point, controls, space: view.space) ?? point }
        }
        if device.makeRoom(at: point) { try await Task.sleep(for: .seconds(timing.poll * 4)) }
        func check() throws -> MacElement? {
            try requireUnchanged(view.front)
            guard device.owns(point, view.front) else {
                throw MuseFailure("Nothing of the app in front is at that point, or another window covers it.")
            }
            let element = device.element(at: point)
            try MacGuard.check(click: point, button, element: element, texts: texts, front: view.front, asked: asked,
                               secretClipboard: device.clipboardIsSecret, confirmed: confirmed)
            return element
        }
        let element = try check()
        noteInput(view)
        try await device.glide(to: point, view.front)
        // Some controls appear only once the pointer is over them, so check again with it there.
        try await Task.sleep(for: .seconds(timing.pause))
        let now = try check()
        guard now?.role == element?.role, now?.label == element?.label || element?.isText == true else {
            throw MuseFailure("What is at that point just changed. Look at the screen and try again.")
        }
        try device.post(.click(point, button))
    }

    /// Swaps what was read in the menu bar for the exact names. The clock and icons on the right stay.
    static func merge(_ texts: [MuseText], menus: [MuseText]) -> [MuseText] {
        guard let bar = menus.map(\.box).reduce(nil, { (all: CGRect?, box) in all?.union(box) ?? box }) else { return texts }
        return menus + texts.filter { !(bar.minY...bar.maxY).contains($0.box.midY) || $0.box.minX >= bar.maxX }
    }

    /// The screen of the step before may still be loading. The click itself reports a label that never shows.
    /// Returns what it read if the label was there at once and the same window is still in front.
    /// A label that only just appeared may still be moving, so that screen has to be read again.
    private func waitFor(_ label: String, index: Int?, on settled: View?) async throws -> Reading? {
        let deadline = Date().addingTimeInterval(timing.patience)
        var isFirst = true
        while Date() < deadline {
            if let reading = try? await read(isFirst ? settled : nil),
               (try? MacTargets.find(label, index: index, texts: reading.texts, controls: reading.controls, space: reading.view.space)) != nil {
                return isFirst && device.front() == reading.view.front ? reading : nil
            }
            isFirst = false
            try requireReady()
            try await Task.sleep(for: .seconds(timing.poll * 3))
        }
        return nil
    }

    private func press(_ combo: MacCombo, times: Int, confirmed: Bool, on settled: View? = nil) async throws {
        let (view, _, _) = try await readForInput(settled)
        if !combo.modifiers.contains(.command) { try await waitForFocus() }
        noteInput(view)
        for index in 0..<times {
            do {
                if index > 0 { try await Task.sleep(for: .seconds(timing.pause)) }
                try send(combo, view.front, confirmed: confirmed)
            } catch {
                guard index > 0 else { throw error }
                throw MuseFailure("The key was pressed \(index) of \(times) times, then it stopped: \(Self.message(error))")
            }
        }
    }

    private func send(_ combo: MacCombo, _ front: MacFront, confirmed: Bool) throws {
        try requireUnchanged(front)
        try requireKeyboard(front)
        try MacGuard.check(key: combo, focus: device.focus(), defaultButton: device.defaultButton(), front: front,
                           menuOpen: device.isMenuOpen(front), secretClipboard: device.clipboardIsSecret, confirmed: confirmed)
        try device.post(.key(combo))
    }

    private func scroll(_ direction: MuseDirection, at position: CGPoint?, pages: Double, on settled: View?) async throws {
        let (view, _, _) = try await readForInput(settled)
        guard let point = position.map({ view.space.fraction($0) }) ?? device.center(view.front) else {
            throw MuseFailure("There is no window to scroll at that point.")
        }
        guard device.owns(point, view.front) else { throw MuseFailure("Another window covers the place to scroll. Give x and y.") }
        noteInput(view)
        try requireUnchanged(view.front)
        try device.post(.scroll(point, direction, pages: pages))
    }

    private func type(_ text: String, into target: MuseTarget?, clear: Bool, enter: Bool, confirmed: Bool, patient: Bool, on settled: View?) async throws {
        var progress = "", settled = settled
        do {
            if let target {
                try await click(target, .left, confirmed: confirmed, patient: patient, on: settled)
                progress = "The field was clicked, but nothing was typed. "
                settled = try await settledView()
            }
            let (view, _, _) = try await readForInput(settled)
            try requireKeyboard(view.front)
            try await waitForFocus()
            // Decide about Return before typing, so a refusal leaves the field untouched.
            let focus = device.focus(), button = device.defaultButton()
            try MacGuard.check(typing: text + (enter ? "\n" : ""), focus: focus, defaultButton: button, front: view.front,
                               menuOpen: device.isMenuOpen(view.front), confirmed: confirmed)
            noteInput(view, typing: !enter)
            if clear {
                // Outside a text field this would select and delete everything in the window.
                guard MacGuard.isField(focus, view.front) else { throw MuseFailure("No text field is active, so nothing was cleared. Click the field first.") }
                try send(MacCombo("a", [.command]), view.front, confirmed: false)
                try await Task.sleep(for: .seconds(timing.pause))
                try send(MacCombo("delete"), view.front, confirmed: false)
                progress = "The field was cleared, but nothing was typed. "
                try await Task.sleep(for: .seconds(timing.pause))
            }
            var rest = Substring(text), typed = 0
            while !rest.isEmpty {
                try requireUnchanged(view.front)
                try requireKeyboard(view.front)
                try requireField(focus, view.front)
                if rest.first == "\n" {
                    try send(MacCombo("return"), view.front, confirmed: confirmed)
                    rest = rest.dropFirst()
                    typed += 1
                } else {
                    let piece = Self.piece(rest)
                    try device.post(.text(String(piece)))
                    rest = rest.dropFirst(piece.count)
                    typed += piece.count
                }
                progress = typed == text.count ? "The text was typed\(enter ? ", but Return was not pressed" : ""). "
                    : "Only the first \(typed) of \(text.count) characters were typed. "
                if !rest.isEmpty || enter { try await Task.sleep(for: .seconds(timing.typingPause)) }
            }
            if enter {
                try await Task.sleep(for: .seconds(timing.pause))
                try requireField(focus, view.front)
                try send(MacCombo("return"), view.front, confirmed: confirmed)
            }
        } catch {
            guard !progress.isEmpty else { throw error }
            let reason = Self.message(error)
            // Muse looks for this word at the start.
            let marker = "needs_confirmation: "
            throw MuseFailure(reason.hasPrefix(marker) ? marker + progress + reason.dropFirst(marker.count) : progress + reason)
        }
    }

    private func waitForFocus() async throws {
        let deadline = Date().addingTimeInterval(timing.focusLimit)
        while device.focus() == nil, Date() < deadline {
            try requireReady()
            try await Task.sleep(for: .seconds(timing.poll * 2))
        }
    }

    /// Whole characters up to the next line break, few enough to stop quickly.
    private static func piece(_ text: Substring) -> Substring {
        var end = text.startIndex, units = 0
        while end < text.endIndex, text[end] != "\n" {
            units += text[end].utf16.count
            if units > chunk, end > text.startIndex { break }
            end = text.index(after: end)
        }
        return text[..<end]
    }

    /// No yes from the user covers typing into a panel that Muse cannot see.
    private func requireKeyboard(_ front: MacFront) throws {
        guard !device.isKeyboardElsewhere(front) else { throw MuseFailure("Another app's panel has the keyboard. The user has to close it first.") }
    }

    /// The user, or a page, may have moved the typing somewhere else.
    private func requireField(_ first: MacFocus?, _ front: MacFront) throws {
        let now = device.focus()
        if now?.isSecure == true { throw MuseFailure("This is a password field. The user has to do this part.") }
        guard !MacGuard.isField(first, front) || MacGuard.isField(now, front) else { throw MuseFailure("The text field is no longer active.") }
    }

    private func open(_ name: String?, url: URL?, newTab: Bool) async throws {
        try requireReady()
        let app: MacApp
        if let name {
            guard !MacGuard.isBlockedApp(bundle: "", name: name) else { throw MacGuard.blockedApp }
            guard let found = device.find(name) else {
                throw MuseFailure("No single app is called \"\(name.prefix(60))\". Use its full name from the Applications folder.")
            }
            app = found
        } else {
            guard let browser = device.defaultBrowser else { throw MuseFailure("No web browser was found.") }
            app = browser
        }
        guard !MacGuard.isBlockedApp(bundle: app.bundle, name: app.name) else { throw MacGuard.blockedApp }
        guard app.bundle != Self.ownBundle else { throw MuseFailure("Skydive cannot be used through Skydive.") }
        guard app.isBrowser || (url == nil && !newTab) else { throw MuseFailure("\(app.name) is not a web browser.") }
        before = nil
        typedLast = false
        try await device.open(app, url: url)
        let deadline = Date().addingTimeInterval(timing.launchLimit)
        while device.front()?.bundle.lowercased() != app.bundle.lowercased() {
            try requireReady()
            guard Date() < deadline else { throw MuseFailure("\(app.name) was opened, but it is not in front yet. Look at the screen before trying again.") }
            try await Task.sleep(for: .seconds(timing.poll))
        }
        seen = device.front()?.pid
        if newTab, url == nil {
            try await settle(since: Date())
            do { try await press(MacCombo("t", [.command]), times: 1, confirmed: false) }
            catch { throw MuseFailure("\(app.name) is open, but a new tab was not opened: \(Self.message(error))") }
        }
    }

    // MARK: - Checks

    private func requireReady() throws {
        try Task.checkCancellation()
        if let blocker = device.blocker { throw MuseFailure(blocker) }
    }

    /// Reading the screen takes a moment. The user may have stopped or switched windows meanwhile.
    private func requireUnchanged(_ front: MacFront) throws {
        try requireReady()
        guard let now = device.front() else { throw MuseFailure("No app is in front.") }
        if let reason = MacGuard.refusal(now) { throw Private(reason: reason) }
        guard seen == nil || now.pid == seen else {
            throw MuseFailure("Another app has come to the front since you last looked. Look at the screen first.")
        }
        guard now.pid == front.pid, now.window == front.window else {
            throw MuseFailure("Another window came to the front. Look at the screen before trying again.")
        }
        guard now.bundle != Self.ownBundle else { throw MuseFailure("Skydive is in front. Use mac.open first.") }
    }

    private func readForInput(_ view: View? = nil) async throws -> Reading { try use(await read(view)) }

    /// Input may follow only if the same window is still in front.
    private func use(_ reading: Reading) throws -> Reading {
        try requireUnchanged(reading.view.front)
        seen = reading.view.front.pid
        return reading
    }

    // MARK: - Screen

    /// A picture in which nothing off limits was in front, before or after it was taken.
    private func look() async throws -> View {
        var deadline = Date().addingTimeInterval(timing.settleLimit)
        var waited = false
        while true {
            try requireReady()
            if let front = device.front() {
                // A browser that just started needs a moment to say which page it shows.
                if front.problem != nil, !waited { waited = true; deadline = Date().addingTimeInterval(timing.focusLimit) }
                if front.problem != nil, Date() < deadline {
                    try await Task.sleep(for: .seconds(timing.poll * 2))
                    continue
                }
                if let reason = MacGuard.refusal(front) { throw Private(reason: reason) }
                // A window that just closed can make the capture fail once.
                if let image = try? await limited({ MuseFrame(image: try await self.device.capture(front), receivedAt: Date(), portrait: true) }), device.front() == front {
                    return View(frame: image, front: front)
                }
            }
            guard Date() < deadline else { throw MuseFailure("The screen could not be read. It may still be changing.") }
            try await Task.sleep(for: .seconds(timing.poll))
        }
    }

    /// Gives up on work that never answers.
    private func limited<Value: Sendable>(_ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        let seconds = timing.callLimit
        return try await withCheckedThrowingContinuation { continuation in
            let answer = FirstAnswer(continuation)
            answer.timer = Task { @MainActor in
                try await Task.sleep(for: .seconds(seconds))
                answer.give(.failure(MuseFailure("macOS is slow to read the screen right now. Try again in half a minute.")))
            }
            Task { @MainActor in
                do { answer.give(.success(try await work())) } catch { answer.give(.failure(error)) }
            }
        }
    }

    private func read(_ view: View? = nil) async throws -> Reading {
        let view = if let view { view } else { try await look() }
        let reader = reader, frame = view.frame
        // Both take a while, so the picture is read while macOS lists the controls.
        let reading = Task.detached(priority: .userInitiated) { try await reader.texts(in: frame) }
        var controls = device.controls(view.front)
        // The page may have changed meanwhile. What it says now has not been checked.
        if device.front() != view.front { controls = [] }
        let texts = try await limited { try await reading.value }
        guard !MacGuard.isPrivate(texts + controls.map { MuseText(text: $0.label, box: .zero) }, view.front) else {
            throw Private(reason: MuseFailure("This screen asks for or shows a password, card or key. The user has to do this part."))
        }
        return (view, Self.merge(texts, menus: device.menus(view.front)), controls)
    }

    private func noteInput(_ view: View, typing: Bool = false) {
        before = MuseScreen.fingerprint(view.frame.image)
        typedLast = typing
    }

    /// A blinking cursor covers only a few of these cells.
    private static func similar(_ first: [UInt8], _ second: [UInt8]) -> Bool {
        var changed = 0
        for (a, b) in zip(first, second) where abs(Int(a) - Int(b)) > 20 {
            changed += 1
            if changed > 30 { return false }
        }
        return first.count == second.count
    }

    /// The screen once the last step has taken effect, for the next step to use. Nil if it is still changing.
    private func settledView() async throws -> View? {
        let (view, settled) = try await settle(since: Date())
        return settled ? view : nil
    }

    /// Waits until the screen has reacted and two pictures in a row match.
    @discardableResult private func settle(since action: Date) async throws -> (view: View, settled: Bool) {
        let deadline = action.addingTimeInterval(timing.settleDelay + timing.settleLimit)
        // Typed text appears at once and changes too little to notice.
        let quiet = action.addingTimeInterval(typedLast ? timing.settleDelay / 4 : timing.settleDelay)
        var reacted = false
        var previous: [UInt8]?
        while true {
            let view = try await look()
            let print = MuseScreen.fingerprint(view.frame.image)
            if let print {
                if let before, !Self.similar(before, print) { reacted = true }
                if reacted || Date() >= quiet {
                    if let previous, Self.similar(previous, print) { return (view, true) }
                    previous = print
                }
            }
            guard Date() < deadline else { return (view, false) }
            try await Task.sleep(for: .seconds(timing.poll))
        }
    }

    /// The action already happened, so a failure to read the screen must not look like a failed action.
    private func result(since action: Date) async -> [String: Any] {
        do {
            let (view, settled) = try await settle(since: action)
            return try await describe(view, settled: settled, image: false)
        } catch let hidden as Private {
            return Self.hidden(hidden).merging(["done": true]) { $1 }
        } catch {
            let message = error is MuseFailure || error is CancellationError ? Self.message(error) : "The screen could not be read."
            return ["done": true, "settled": false, "screen_error": message]
        }
    }

    private static func hidden(_ hidden: Private) -> [String: Any] {
        ["private_screen": true, "texts": [Any](), "why": hidden.reason.message, "image_omitted": "private screen", "next": MacCatalog.afterPrivate]
    }

    private func describe(_ given: View? = nil, settled: Bool?, image: Bool) async throws -> [String: Any] {
        let view: View, texts: [MuseText], controls: [MacElement]
        do { (view, texts, controls) = try await read(given) }
        catch let hidden as Private {
            seen = device.front()?.pid
            var payload = Self.hidden(hidden)
            payload["open_apps"] = device.openApps()
            if let settled { payload["settled"] = settled; payload["done"] = true }
            return payload
        }
        seen = view.front.pid
        let space = view.space
        var bytes = 0
        let items = texts.prefix(Self.maximumTexts).prefix { bytes += $0.text.utf8.count + 16; return bytes <= Self.maximumTextBytes }
        var payload: [String: Any] = ["width": Int(space.width), "height": Int(space.height), "app": view.front.name,
                                      "window": String((view.front.titles.first ?? "").prefix(150)),
                                      "texts": items.map { $0.payload(in: space) }]
        if view.front.bundle == Self.ownBundle { payload["in_skydive"] = true }
        let others = device.openApps().filter { $0 != view.front.name }
        if !others.isEmpty { payload["other_open_apps"] = others }
        let extra = MacTargets.payload(controls, beside: texts, in: space)
        if !extra.isEmpty { payload["controls"] = extra }
        if items.count < texts.count { payload["texts_cut"] = true }
        if let settled { payload["settled"] = settled; payload["done"] = true }
        if image {
            if let data = await MuseScreen.jpeg(view.frame, space: space) {
                payload["format"] = "jpeg-base64"
                payload["data_base64"] = data.base64EncodedString()
            } else { payload["image_omitted"] = "could not encode the image" }
        }
        return payload
    }
}

@MainActor private final class FirstAnswer<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, any Error>?
    var timer: Task<Void, any Error>?
    init(_ continuation: CheckedContinuation<Value, any Error>) { self.continuation = continuation }
    func give(_ result: Result<Value, any Error>) {
        timer?.cancel()
        continuation?.resume(with: result)
        continuation = nil
    }
}
