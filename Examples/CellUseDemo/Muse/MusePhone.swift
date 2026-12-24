import CellUse
import CoreGraphics
import Foundation
#if canImport(PhoneProbeCore)
import PhoneProbeCore
#endif

enum MuseKeystroke: Equatable, Sendable { case key(MuseKey), selectAll }

/// The phone as the Muse commands see it.
@MainActor protocol MuseDevice: AnyObject {
    var frame: MuseFrame? { get }
    /// Why the phone cannot take input right now. Nil when it can.
    var blocker: String? { get }
    /// False while Skydive itself is on the screen.
    var outsideApp: Bool { get }
    func send(_ event: PhoneInputEvent) async throws
    func press(_ key: MuseKeystroke) async throws
    func pressHome() async throws
    /// Opens an installed app directly. False when that is not possible.
    func launch(_ name: String) async throws -> Bool
    /// Opens the contact's chat with the text filled in, unsent. Returns the names the chat may show.
    func openMessage(to name: String, number: String?, text: String) async throws -> [String]
}

/// Carries out one Muse command at a time.
@MainActor final class MusePhone {
    struct Timing {
        /// How long to wait for a change before deciding that nothing moved.
        var settleDelay = 0.4
        var settleLimit = 1.5
        var poll = 0.05
        var pace = 0.65
        var typingPace = 0.4
        /// How long a step waits for its text to appear.
        var patience = 3.0
        /// No new step starts after this, so Muse still gets the answer.
        var runLimit = 60.0
        var frameAge = 1.5
        var frameWait = 3.0
    }

    private let device: any MuseDevice
    private let timing: Timing
    private let reader = MuseReader()
    private var last: Task<Void, Never>?
    private var running = [UUID: Task<MuseReply, Never>]()
    private var current: UUID?
    /// The screen just before the last input. Shows whether that input has had an effect yet.
    private var before: MuseFrame?
    private var typedLast = false
    private var repeats = MuseRepeats()
    private var siriFirst = MuseSiriFirst()
    /// Longer tasks, which go on while Muse talks.
    private(set) lazy var jobs = MuseJobs<MuseRequest>(run: { [weak self] in
        guard let self else { throw CancellationError() }
        try await self.runStep($0, isFirst: $1)
    }, explain: { Self.failure($0)["error"] as? String ?? "" })
    /// A shorter drag would act as a tap and skip the checks for taps.
    private static let minimumDrag = 40.0
    /// Where apps show the name of the open chat or page.
    private static let topArea = 0.17

    init(device: any MuseDevice, timing: Timing = Timing()) {
        self.device = device
        self.timing = timing
    }

    /// Reads the screen once, so the first command does not wait for iOS to load its text model.
    func warmUp() {
        guard let frame = device.frame else { return }
        Task { _ = try? await reader.texts(in: frame) }
    }

    /// Commands run in the order they arrive. One that waited too long is dropped, because Muse has given up on it.
    func perform(_ command: String, _ params: [String: Any]) async -> [String: Any] {
        let request: MuseRequest
        do { request = try MuseRequest.parse(command, params) }
        catch { return Self.failure(error) }
        let again = params["again"] as? Bool == true
        if let reason = siriFirst.reason(against: request) { return Self.failure(MuseFailure(reason)) }
        do { if let answer = try await answerJob(request, again: again) { return addingNews(["ok": true, "payload": answer]) } }
        catch { return Self.failure(error) }
        let previous = last
        let limit = MuseCatalog.timeout(command) / 3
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
                return MuseReply(["ok": true, "payload": try await self.runOnce(request, again: again)])
            } catch { return MuseReply(Self.failure(error)) }
        }
        running[id] = work
        last = Task { _ = await work.value }
        let reply = await work.value
        running[id] = nil
        return addingNews(reply.body)
    }

    // MARK: - Longer tasks

    /// Everything about longer tasks is answered at once. Nil when `request` is an ordinary action.
    private func answerJob(_ request: MuseRequest, again: Bool) async throws -> [String: Any]? {
        switch request {
        case .job(let steps):
            if !jobs.open.isEmpty {
                // Another task will have left some other app in front by then.
                guard case .open? = steps.first else { throw MuseFailure("Another task is still running. Start this one with an open step, so it does not depend on what is on the screen now.") }
            }
            if !again, let note = repeats.note(for: .run(steps)) { return ["already_done": true, "note": note] }
            return try jobs.start(steps).merging(["note": "This goes on by itself, also while you talk. Answer the user meanwhile."]) { $1 }
        case let .jobs(pick, seconds):
            if let pick { try jobs.cancel(pick) }
            await jobs.wait(seconds)
            return ["unfinished": jobs.open.count]
        case .health, .screen, .expect: return nil
        default:
            guard jobs.open.isEmpty else {
                throw MuseFailure("busy: Task \(jobs.open[0].id) is using the iPhone, and it goes on. To do this next, send it as phone.run with background=true. To stop the task first, use phone.jobs with cancel.")
            }
            return nil
        }
    }

    /// One step of a longer task. It takes its turn among the commands, so Muse can look at the screen between two steps.
    private func runStep(_ request: MuseRequest, isFirst: Bool) async throws {
        let previous = last
        let work = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            if !isFirst { _ = try await self.settle(since: Date()) }
            try await self.act(request, patient: true)
        }
        last = Task { _ = await work.result }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Tells Muse, along with any answer, how its longer tasks are going.
    private func addingNews(_ reply: [String: Any]) -> [String: Any] {
        guard var payload = reply["payload"] as? [String: Any] else { return reply }
        let news = jobs.news()
        guard !news.isEmpty else { return reply }
        payload["tasks"] = news
        return reply.merging(["payload": payload]) { $1 }
    }

    /// Stops the current command and every one still waiting.
    func cancel() {
        try? jobs.cancel(.all)
        running.values.forEach { $0.cancel() }
    }

    /// Muse cannot see the results of commands from a lost connection and may send them again.
    func dropWaiting() { running.filter { $0.key != current }.values.forEach { $0.cancel() } }

    private static func failure(_ error: Error) -> [String: Any] {
        let message: String = switch error {
        case let failure as MuseFailure: failure.message
        case is CancellationError: "Stopped on the iPhone."
        case PhoneInputDelivery.Failure.contextChanged: "The screen changed or control was lost partway. Look at the screen before trying again."
        default: "The iPhone did not accept the action. Look at the screen before trying again."
        }
        return ["ok": false, "error": message]
    }

    // MARK: - Commands

    private func runOnce(_ request: MuseRequest, again: Bool) async throws -> [String: Any] {
        if !again, let note = repeats.note(for: request) {
            return try await result(since: Date()).merging(["already_done": true, "note": note]) { $1 }
        }
        var payload = try await run(request)
        repeats.finished(request, payload)
        if let note = repeats.typingNote(for: request) { payload["typing"] = note }
        if case .siri = request {
            payload["note"] = "The request was given to Siri. The texts show whether it worked. If Siri is still busy, use phone.wait. If it could not do it, use the app instead of asking again."
        }
        if case .open(let name) = request {
            payload["opened"] = name
            payload["note"] = "\(name) was opened, so this is finished. If it is gone later, the user closed it. Do not open it again."
        }
        return payload
    }

    private func run(_ request: MuseRequest) async throws -> [String: Any] {
        switch request {
        case .health:
            return ["ready": device.blocker == nil, "in_skydive": !device.outsideApp,
                    "reason": device.blocker ?? "ready"]
        case .screen(let image):
            let frame = try await freshFrame()
            return try await describe(frame, settled: nil, image: image)
        case .run(let steps): return try await run(steps: steps)
        case let .message(name, number, text, confirmed):
            return try await message(to: name, number: number, text: text, confirmed: confirmed)
        default:
            try await act(request, patient: false)
            return try await result(since: Date())
        }
    }

    /// Does one thing on the phone, with every check it needs.
    private func act(_ request: MuseRequest, patient: Bool) async throws {
        switch request {
        case .health, .screen, .run, .message, .job, .jobs: break
        case .wait(let seconds):
            try await Task.sleep(for: .seconds(seconds))
        case .home: try await goHome()
        case .open(let name): try await open(name)
        case .siri(let request, _): try await askSiri(request)
        case .expect(let text, let top): try await expect(text, top: top)
        case .back:
            try await deliver(.swipe(fromX: 0.004, fromY: 0.5, toX: 0.75, toY: 0.5, duration: 0.3))
        case .scroll(let direction): try await deliver(Self.swipe(direction))
        case .drag(let from, let to):
            try requireInput()
            let frame = try await freshFrame()
            let space = Self.space(frame)
            guard hypot(to.x - from.x, to.y - from.y) >= Self.minimumDrag else {
                throw MuseFailure("The drag is too short. Use phone.tap to tap.")
            }
            guard let a = space.fraction(from), let b = space.fraction(to) else { throw MuseFailure("The drag leaves the screen.") }
            // Keep clear of the edges that open Control Center, notifications or the app switcher.
            guard (0.055...0.95).contains(a.y), (0.055...0.95).contains(b.y) else {
                throw MuseFailure("Drag inside the app, away from the top and bottom edges.")
            }
            try refuseSecrets(try await reader.texts(in: frame))
            try await deliver(.swipe(fromX: a.x, fromY: a.y, toX: b.x, toY: b.y, duration: 0.4))
        case .tap(let target, let confirmed):
            try await tap(target, confirmed: confirmed, patient: patient)
        case .key(let key, let confirmed):
            let texts = try await inputTexts()
            try checkReturn(key == .enter, confirmed: confirmed, texts: texts)
            try await press(.key(key))
        case let .type(text, target, clear, enter, confirmed):
            try await type(text, into: target, clear: clear, enter: enter, confirmed: confirmed, patient: patient)
        }
    }

    /// Runs the steps in order and stops at the first problem.
    private func run(steps: [MuseRequest]) async throws -> [String: Any] {
        let began = Date()
        for (index, step) in steps.enumerated() {
            do {
                if index > 0 {
                    _ = try await settle(since: Date())
                    guard -began.timeIntervalSinceNow < timing.runLimit else { throw MuseFailure("The steps took too long.") }
                }
                try await act(step, patient: true)
            } catch {
                guard index > 0 else { throw error }
                let reason = Self.failure(error)["error"] as? String ?? ""
                return try await result(since: Date()).merging([
                    "done": false, "completed": index, "total": steps.count, "stopped_at": index + 1, "reason": reason,
                    "note": "The first \(index) steps were done. Do not repeat them. Look at the texts, then continue.",
                ]) { $1 }
            }
        }
        return try await result(since: Date()).merging(["completed": steps.count, "total": steps.count]) { $1 }
    }

    private func expect(_ text: String, top: Bool) async throws {
        let wanted = MuseGuard.words(text).joined(separator: " ")
        let deadline = Date().addingTimeInterval(timing.patience)
        while true {
            let texts = try await reader.texts(in: try await freshFrame())
            if texts.contains(where: {
                (!top || $0.center.y < Self.topArea) && MuseGuard.words($0.text).joined(separator: " ").contains(wanted)
            }) { return }
            guard Date() < deadline else {
                throw MuseFailure("\"\(text.prefix(60))\" is not \(top ? "at the top of" : "on") the screen.")
            }
            try await Task.sleep(for: .seconds(timing.poll * 4))
        }
    }

    private static func swipe(_ direction: MuseDirection) -> PhoneAction {
        switch direction {
        case .down: .swipe(fromX: 0.5, fromY: 0.75, toX: 0.5, toY: 0.3, duration: 0.35)
        case .up: .swipe(fromX: 0.5, fromY: 0.3, toX: 0.5, toY: 0.75, duration: 0.35)
        case .right: .swipe(fromX: 0.85, fromY: 0.5, toX: 0.15, toY: 0.5, duration: 0.3)
        case .left: .swipe(fromX: 0.15, fromY: 0.5, toX: 0.85, toY: 0.5, duration: 0.3)
        }
    }

    private func tap(_ target: MuseTarget, confirmed: Bool, patient: Bool) async throws {
        if patient, case let .label(label, index) = target { try await waitFor(label, index: index) }
        try requireInput()
        let frame = try await freshFrame()
        let texts = try await reader.texts(in: frame)
        try refuseSecrets(texts)
        let point: CGPoint
        switch target {
        case let .label(label, index):
            let match = try MuseLabel.find(label, index: index, in: texts)
            try MuseGuard.check(tap: match.text, confirmed: confirmed)
            point = match.center
        case .point(let position):
            guard let fraction = Self.space(frame).fraction(position) else { throw MuseFailure("That point is outside the screen.") }
            try MuseGuard.check(point: fraction, in: texts, confirmed: confirmed)
            if !confirmed, MuseIcon.button(at: fraction, in: await MuseIcon.buttons(in: frame.image)) != nil { throw MuseGuard.sendIcon }
            point = fraction
        }
        try await deliver(.tap(x: point.x, y: point.y))
    }

    /// The screen of the step before may still be loading. The tap itself reports a label that never shows.
    private func waitFor(_ label: String, index: Int?) async throws {
        let deadline = Date().addingTimeInterval(timing.patience)
        while Date() < deadline {
            let texts = try await reader.texts(in: try await freshFrame())
            if (try? MuseLabel.find(label, index: index, in: texts)) != nil { return }
            try await Task.sleep(for: .seconds(timing.poll * 4))
        }
    }

    private func type(_ text: String, into target: MuseTarget?, clear: Bool, enter: Bool, confirmed: Bool, patient: Bool) async throws {
        if let target {
            try await tap(target, confirmed: confirmed, patient: patient)
            _ = try await settle(since: Date())
        }
        let texts = try await inputTexts()
        // Decide about Return before typing, so a refusal leaves the field untouched.
        try checkReturn(enter, confirmed: confirmed, texts: texts)
        if clear {
            try await press(.selectAll)
            try await press(.key(.backspace))
        }
        try await typeCharacters(text)
        repeats.typed(text)
        if enter {
            try await press(.key(.enter))
        }
    }

    private func open(_ name: String) async throws {
        guard !MuseGuard.isBlockedApp(name) else { throw MuseGuard.blockedApp }
        guard !MuseGuard.isPartOfBlockedName(name) else { throw MuseFailure("Use the app's full name.") }
        try requireReady()
        noteInput()
        if try await device.launch(name) { return }
        try await goHome()
        let wanted = MuseGuard.words(name).joined(separator: " ")
        let home = try await settle(since: Date())
        if let icon = Self.icon(wanted, in: try await reader.texts(in: home.frame)) {
            try await deliver(.tap(x: icon.x, y: icon.y))
            return
        }
        let texts = try await search(for: name)
        guard texts.contains(where: { MuseGuard.words($0.text).joined(separator: " ").contains(wanted) }) else {
            throw MuseFailure("iPhone search did not open. Use phone.screen and tap the app's icon instead.")
        }
        // Return opens the top result, which may not be the app that was named.
        guard !texts.contains(where: { MuseGuard.isBlockedApp($0.text) }) else {
            throw MuseFailure("Search also found a banking, payment or password app. Go home and tap the app's icon instead.")
        }
        try await press(.key(.enter))
    }

    /// Types into the search on the Home Screen, which is also where iOS 27 takes requests for Siri. Return is up to the caller.
    private func search(for text: String) async throws -> [MuseText] {
        try await deliver(.swipe(fromX: 0.5, fromY: 0.3, toX: 0.5, toY: 0.77, duration: 0.3))
        _ = try await settle(since: Date())
        // Clears an earlier search. If select all does not work, this still leaves nothing extra behind.
        try await press(.selectAll)
        try await press(.key(.backspace))
        try await typeCharacters(text)
        return try await reader.texts(in: try await settle(since: Date()).frame)
    }

    private func askSiri(_ request: String) async throws {
        try await goHome()
        _ = try await settle(since: Date())
        var texts = try await search(for: request)
        let deadline = Date().addingTimeInterval(timing.patience)
        while !Self.shows(request, in: texts), Date() < deadline {
            try await Task.sleep(for: .seconds(timing.poll * 4))
            texts = try await reader.texts(in: try await freshFrame())
        }
        try refuseSecrets(texts)
        guard Self.shows(request, in: texts) else { throw MuseFailure("Siri's text field did not open, so nothing was asked. Use the app instead.") }
        // Without Siri, Return would open the top result.
        guard !texts.contains(where: { MuseGuard.isBlockedApp($0.text) }) else {
            throw MuseFailure("Search also found a banking, payment or password app, so nothing was asked. Use the app instead.")
        }
        try await press(.key(.enter))
    }

    /// Whether most words of the request are on the screen. A long one does not fit the field, and some letters are read wrongly.
    private static func shows(_ request: String, in texts: [MuseText]) -> Bool {
        let wanted = Set(MuseGuard.words(request)), seen = Set(texts.flatMap { MuseGuard.words($0.text) })
        return wanted.intersection(seen).count * 2 > wanted.count
    }

    // MARK: - Messages

    /// Sends only after the phone itself has checked the name and the text on the screen.
    private func message(to name: String, number: String?, text: String, confirmed: Bool) async throws -> [String: Any] {
        try requireReady()
        noteInput()
        let names = try await device.openMessage(to: name, number: number, text: text)
        let deadline = Date().addingTimeInterval(timing.patience * 2)
        var check = MuseDraft.Check.wrongChat
        while true {
            let frame = try await settle(since: Date()).frame
            let texts = try await reader.texts(in: frame)
            try refuseSecrets(texts)
            let buttons = await MuseIcon.buttons(in: frame.image).filter(\.hasGlyph).map(\.box)
            check = MuseDraft.check(names: names, text: text, texts: texts, buttons: buttons)
            if case .ready = check { break }
            if Date() >= deadline { break }
        }
        guard case .ready(let point) = check else {
            let reason = check == .wrongChat ? "The chat with this contact could not be confirmed at the top of the screen."
                : "The text field does not show exactly this text, or no send button was found."
            return try await result(since: Date()).merging(["done": false, "sent": false,
                "reason": "Nothing was sent. " + reason + " Look at the screen and finish it there. Do not repeat phone.message."]) { $1 }
        }
        guard confirmed else {
            let space = Self.space(try await freshFrame())
            return try await result(since: Date()).merging(["sent": false,
                "send_button": [Int(point.x * space.width), Int(point.y * space.height)],
                "note": "The message is ready but not sent. Ask the user, then use phone.tap on send_button with confirmed=true."]) { $1 }
        }
        try await deliver(.tap(x: point.x, y: point.y))
        let sent = await buttonGone(at: point)
        return try await result(since: Date()).merging(sent ? ["sent": true]
            : ["sent": "unclear", "note": "Send was pressed, but the phone cannot tell if it worked. Look at the screen. Do not send it again."]) { $1 }
    }

    /// The send button disappears once the text field is empty.
    private func buttonGone(at point: CGPoint) async -> Bool {
        let tapped = Date(), deadline = tapped.addingTimeInterval(timing.patience)
        while Date() < deadline, !Task.isCancelled {
            if device.blocker == nil, device.outsideApp, let frame = device.frame, frame.receivedAt > tapped,
               MuseIcon.button(at: point, in: await MuseIcon.buttons(in: frame.image)) == nil { return true }
            try? await Task.sleep(for: .seconds(timing.poll * 2))
        }
        return false
    }

    /// The middle of the icon above the app's name, which is quicker than searching.
    private static func icon(_ wanted: String, in texts: [MuseText]) -> CGPoint? {
        let names = texts.filter { MuseGuard.words($0.text).joined(separator: " ") == wanted && $0.box.width < 0.25 }
        guard names.count == 1, let name = names.first, (0.12...0.9).contains(name.center.y) else { return nil }
        let point = CGPoint(x: name.center.x, y: name.box.minY - 0.035)
        return MuseGuard.isBlockedIcon(at: point, in: texts) ? nil : point
    }

    // MARK: - Checks

    private func requireReady() throws {
        try Task.checkCancellation()
        if let blocker = device.blocker { throw MuseFailure(blocker) }
    }

    private func requireInput() throws {
        try requireReady()
        guard device.outsideApp else { throw MuseFailure("Skydive is on the screen. Use phone.open or phone.home first.") }
    }

    private func refuseSecrets(_ texts: [MuseText]) throws {
        guard !MuseGuard.isSecretScreen(texts) else {
            throw MuseFailure("This screen asks for a password, passcode or payment. The user has to do this part.")
        }
    }

    private func inputTexts() async throws -> [MuseText] {
        try requireInput()
        let texts = try await reader.texts(in: try await freshFrame())
        try refuseSecrets(texts)
        return texts
    }

    /// Return can press the highlighted button, such as Pay or Send.
    private func checkReturn(_ enter: Bool, confirmed: Bool, texts: [MuseText]) throws {
        guard enter, !confirmed, let risky = texts.first(where: { MuseGuard.needsConfirmation($0.text) }) else { return }
        throw MuseFailure("needs_confirmation: Return may trigger \"\(risky.text.prefix(60))\". Repeat with confirmed=true only if the user asked for this exact action or says yes.")
    }

    // MARK: - Input and screen

    private func goHome() async throws {
        try requireReady()
        noteInput()
        try await device.pressHome()
    }

    private func typeCharacters(_ text: String) async throws {
        var rest = Substring(text)
        while !rest.isEmpty {
            try await deliver(.typeText(String(rest.prefix(32))), pace: timing.typingPace)
            rest = rest.dropFirst(32)
        }
    }

    /// Reading the screen takes a moment. The user may have stopped or switched apps meanwhile.
    private func press(_ key: MuseKeystroke) async throws {
        try requireInput()
        noteInput()
        try await device.press(key)
    }

    private func noteInput(typing: Bool = false) {
        before = device.frame
        typedLast = typing
    }

    private func deliver(_ action: PhoneAction, pace: Double? = nil) async throws {
        try requireInput()
        if case .typeText = action { noteInput(typing: true) } else { noteInput() }
        let pace = pace ?? timing.pace
        try await PhoneInputDelivery.deliver(action, settleVertical: true,
            contextIsValid: { self.device.blocker == nil && self.device.outsideApp },
            send: { try await self.device.send($0) },
            sleep: { try await Task.sleep(for: .seconds($0 * pace)) })
    }

    private static func space(_ frame: MuseFrame) -> MuseSpace {
        MuseSpace(imageWidth: frame.image.width, imageHeight: frame.image.height)
    }

    private func freshFrame() async throws -> MuseFrame {
        try requireReady()
        let deadline = Date().addingTimeInterval(timing.frameWait)
        while true {
            if let frame = device.frame, -frame.receivedAt.timeIntervalSinceNow <= timing.frameAge {
                guard frame.portrait else { throw MuseFailure("The iPhone is sideways. It has to be upright.") }
                return frame
            }
            guard Date() < deadline else { throw MuseFailure("The screen is not visible. The iPhone may be locked.") }
            try await Task.sleep(for: .seconds(timing.poll))
        }
    }

    /// Waits until the screen has reacted and two pictures in a row match.
    private func settle(since action: Date) async throws -> (frame: MuseFrame, settled: Bool) {
        let deadline = action.addingTimeInterval(timing.settleDelay + timing.settleLimit)
        // Typed text appears at once and changes too little to notice.
        let quiet = action.addingTimeInterval(typedLast ? timing.settleDelay / 4 : timing.settleDelay)
        var reacted = false
        let start = before.flatMap { ScreenMatch.signature($0.image) }
        var previous: ScreenMatch.Signature?, seen = action
        while Date() < deadline {
            try Task.checkCancellation()
            if let frame = device.frame, frame.receivedAt > seen {
                seen = frame.receivedAt
                let print = ScreenMatch.signature(frame.image)
                if !reacted, before != nil { reacted = !MuseScreen.similar(start, print) }
                if reacted || frame.receivedAt >= quiet {
                    if previous != nil, MuseScreen.similar(previous, print) { return (frame, true) }
                    previous = print
                }
            }
            try await Task.sleep(for: .seconds(timing.poll))
        }
        return (try await freshFrame(), false)
    }

    /// The action already happened, so a failure to read the screen must not look like a failed action.
    private func result(since action: Date) async throws -> [String: Any] {
        do {
            let view = try await settle(since: action)
            return try await describe(view.frame, settled: view.settled, image: false)
        } catch {
            let message = Self.failure(error)["error"] as? String ?? ""
            return ["done": true, "settled": false,
                    "screen_error": error is MuseFailure || error is CancellationError ? message : "The screen could not be read."]
        }
    }

    private func describe(_ frame: MuseFrame, settled: Bool?, image: Bool) async throws -> [String: Any] {
        let space = Self.space(frame)
        let texts = try await reader.texts(in: frame)
        // Nothing from a passcode, password or payment screen leaves the phone.
        let secret = MuseGuard.isSecretScreen(texts)
        var payload: [String: Any] = ["width": Int(space.width), "height": Int(space.height),
                                      "in_skydive": !device.outsideApp,
                                      "texts": secret ? [] : texts.prefix(200).map { $0.payload(in: space) }]
        if let settled { payload["settled"] = settled; payload["done"] = true }
        if secret { payload["private_screen"] = true }
        if image {
            if secret { payload["image_omitted"] = "private screen" }
            else if let data = await MuseScreen.jpeg(frame, space: space) {
                payload["format"] = "jpeg-base64"
                payload["data_base64"] = data.base64EncodedString()
            } else { payload["image_omitted"] = "could not encode the image" }
        }
        return payload
    }
}

/// JSON built by one task and handed to the next, never shared.
struct MuseReply: @unchecked Sendable {
    let body: [String: Any]
    init(_ body: [String: Any]) { self.body = body }
}
