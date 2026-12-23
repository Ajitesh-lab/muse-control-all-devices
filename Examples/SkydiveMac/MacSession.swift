import AppKit
import Observation

/// A user-started period in which the linked Muse account can see and use this Mac.
@MainActor @Observable final class MacSession {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let date = Date()
        let title: String
        var result: Result = .running
        /// How long the Mac took, and how long Muse took to ask for it after the step before.
        var seconds: Double?
        var thinking: Double?
        /// Why it was not done. Shown only here on the Mac, when the user opens the list.
        var reason = ""
        enum Result { case running, done, refused }
    }

    let link = MuseLink(profile: MuseProfile(displayName: MacCatalog.displayName, modelID: "skydive-mac", commands: MacCatalog.commands,
                                             guide: MacCatalog.guide, screenCommand: "mac.screen", modelName: MacCatalog.modelName), importsAtLaunch: false)
    private(set) var active = false
    /// False until macOS has loaded its text reader. The first time after installing, that takes about half a minute.
    private(set) var canRead = false
    private(set) var ending = ""
    private(set) var history = [Entry]()
    private let busy = MuseBusy()
    var isWorking: Bool { busy.isOn }
    @ObservationIgnored private var answered = 0
    /// Moves the panel off a point on the screen. True when it had to.
    @ObservationIgnored var stepAside: ((CGPoint) -> Bool)?
    @ObservationIgnored private var finished: Date?
    @ObservationIgnored private var mac: LiveMac?
    @ObservationIgnored private var pilot: MacPilot?
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    @ObservationIgnored private var stopKey: MacHotKey?
    @ObservationIgnored private var watch: MacUserWatch?
    let talk = MuseTalk()
    /// The user took the mouse. Muse keeps its hands off until they speak, press the button, or have let go for a while.
    private(set) var isYours = false
    /// The user has to agree once before Muse may use this Mac.
    private(set) var needsConsent = false
    @ObservationIgnored private var wantsTalk = false
    @ObservationIgnored private var startsWhenReady = false
    @ObservationIgnored private var letGo: Task<Void, Never>?
    static let consent = "muse.consent.v1"
    /// Without a call, Muse may go on this long after the last movement, because the user may be asking from their phone.
    private static let letGoAfter = 10.0

    /// A click on the wave, and its shortcut. Only ever called when the user presses one of them.
    func toggleTalk() {
        if talk.isOn { talk.stop() } else { ask(talking: true) }
    }

    func ask(talking: Bool) {
        wantsTalk = talking
        guard UserDefaults.standard.bool(forKey: Self.consent) else { needsConsent = true; return }
        begin()
    }

    func answer(_ agreed: Bool) {
        guard needsConsent else { return }
        needsConsent = false
        guard agreed else { return }
        UserDefaults.standard.set(true, forKey: Self.consent)
        begin()
    }

    /// Gives the front back to the app the user was in, so Muse starts there.
    private func begin() {
        guard canRead else { startsWhenReady = true; return }
        start()
        guard active else { return }
        if NSApplication.shared.isActive { NSApplication.shared.hide(nil) }
        guard wantsTalk else { return }
        carryOn()
        talk.onHeard = { [weak self] in self?.carryOn() }
        talk.start(link)
    }

    private func takeOver() {
        guard active, isYours || history.contains(where: { $0.result == .running }) || pilot?.jobs.open.isEmpty == false else { return }
        isYours = true
        mac?.isYours = true
        letGo?.cancel()
        letGo = Task { [weak self] in
            repeat { do { try await Task.sleep(for: .seconds(Self.letGoAfter)) } catch { return } } while self?.talk.isOn == true
            self?.carryOn()
        }
    }

    func carryOn() {
        letGo?.cancel()
        isYours = false
        mac?.isYours = false
    }

    /// Reads a small made-up picture, never the screen.
    func prepare() async {
        guard !canRead, let context = CGContext(data: nil, width: 320, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 80))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Skydive", attributes: [.font: NSFont.systemFont(ofSize: 36)]))
        context.textPosition = CGPoint(x: 20, y: 25)
        CTLineDraw(line, context)
        // Preparing can fail while macOS is busy. Commands report it themselves if it still does after this.
        for _ in 0..<3 where !Task.isCancelled {
            guard let image = context.makeImage(), (try? await MuseScreen.texts(in: MuseFrame(image: image, receivedAt: Date(), portrait: true))) == nil else { break }
            try? await Task.sleep(for: .seconds(2))
        }
        canRead = true
        if startsWhenReady { startsWhenReady = false; begin() }
    }

    private func start() {
        guard !active, canRead, link.linked else { return }
        guard MacPermissions.canSee, MacPermissions.canControl else { ending = "Allow both permissions first."; return }
        let stopKey = MacHotKey(.stop) { [weak self] in self?.stop() }
        guard stopKey.start() else {
            ending = "Another app uses the stop shortcut \(MacHotKey.Kind.stop.label). Close that app and try again."
            return
        }
        self.stopKey = stopKey
        watch = MacUserWatch(onEscapeTwice: { [weak self] in self?.stop() }, onMove: { [weak self] in self?.takeOver() })
        watch?.start()
        let mac = LiveMac(), pilot = MacPilot(device: mac)
        self.mac = mac
        self.pilot = pilot
        mac.stepAside = { [weak self] in self?.stepAside?($0) ?? false }
        mac.prepare()
        active = true
        ending = ""
        history = []
        finished = nil
        busy.reset()
        pilot.jobs.onChange = { [weak self] in self?.follow($0, areOpen: !pilot.jobs.open.isEmpty) }
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Muse can use this Mac")
        link.onCommand = { [weak self] command, params in
            guard let self, self.active else { return ["ok": false, "error": "The session has ended."] }
            return await self.carryOut(command, params, pilot)
        }
        link.onConnectionLost = { pilot.dropWaiting() }
        link.connect()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.active else { return }
                if self.link.state == .relink { self.stop(reason: "Muse no longer recognizes this Mac. Link it again."); return }
                guard MacPermissions.canControl else { self.stop(reason: "Accessibility was turned off for Skydive."); return }
            }
        }
    }

    enum Lesson { case idle, sending, sent, failed }
    private(set) var lesson = Lesson.idle
    /// Asks Muse, in the user's own chat, to remember that it has this Mac. Only ever called from a button.
    func teach() {
        guard link.state == .ready, lesson != .sending else { return }
        lesson = .sending
        Task { lesson = await link.say(MacCatalog.lesson) ? .sent : .failed }
    }

    func stop(reason: String = "") {
        guard active else { return }
        // First, so nothing more reaches the Mac even while the rest is being cleaned up.
        active = false
        mac?.isActive = false
        watch?.stop(); watch = nil
        carryOn()
        talk.stop()
        pilot?.cancel(); pilot = nil
        busy.reset()
        mac?.finish(); mac = nil
        ending = reason
        monitor?.cancel(); monitor = nil
        link.onCommand = nil
        link.onConnectionLost = nil
        link.disconnect()
        stopKey?.stop(); stopKey = nil
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        for index in history.indices where history[index].result == .running { history[index].result = .refused }
    }

    private func carryOut(_ command: String, _ params: [String: Any], _ pilot: MacPilot) async -> [String: Any] {
        guard let title = Self.title(command) else { return await pilot.perform(command, params) }
        let gap = finished.map { -$0.timeIntervalSinceNow }
        let entry = Entry(title: title, thinking: gap.flatMap { $0 < 90 ? $0 : nil })
        // What the user said before the first action was the request itself.
        let heard = talk.timesHeard, wasBusy = busy.isOn
        busy.begin()
        defer { finished = Date(); talk.noteActivity(); busy.end() }
        talk.noteActivity()
        history = Array(([entry] + history).prefix(30))
        let reply = await pilot.perform(command, params)
        if let index = history.firstIndex(where: { $0.id == entry.id }) {
            let payload = reply["payload"] as? [String: Any], stopped = payload?["stopped_at"] != nil
            history[index].reason = payload?["why"] as? String ?? reply["error"] as? String ?? (stopped ? payload?["reason"] as? String : nil) ?? ""
            history[index].result = reply["ok"] as? Bool == true && !stopped ? .done : .refused
            history[index].seconds = -entry.date.timeIntervalSinceNow
        }
        guard talk.isOn, var payload = reply["payload"] as? [String: Any] else { return reply }
        payload["how_to_answer"] = MacCatalog.callReminder
        if wasBusy ? talk.timesHeard > answered : talk.timesHeard > heard { payload["user_spoke"] = MacCatalog.spokeReminder }
        answered = talk.timesHeard
        return reply.merging(["payload": payload]) { $1 }
    }

    /// Longer tasks go on without Muse asking for anything.
    private func follow(_ job: MuseJobs<MacRequest>.Job, areOpen: Bool) {
        guard active else { return }
        talk.noteActivity()
        busy.jobs(areOpen)
        guard job.state == .done || job.state == .stopped else { return }
        history = Array(([Entry(title: "Finished a longer task", result: job.state == .done ? .done : .refused, reason: job.reason)] + history).prefix(30))
    }

    /// What the user sees. Never include typed text or anything read from the screen.
    private static func title(_ command: String) -> String? {
        switch command {
        case "mac.screen": "Looked at the screen"
        case "mac.run": "Did several steps"
        case "mac.expect": "Checked the screen"
        case "mac.click": "Clicked"
        case "mac.type": "Typed text"
        case "mac.key": "Pressed keys"
        case "mac.scroll": "Scrolled"
        case "mac.open": "Opened an app or page"
        case "mac.wait": "Waited"
        default: nil
        }
    }
}

/// A link that `Scripts/link-muse.sh --mac` left for this app. It is used only after the user agrees,
/// because any program could leave a file there and so hand this Mac to someone else's Muse account.
enum MacStagedLink {
    private static var file: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("muse-pairing.json")
    }

    static func load() -> MusePairingRecord? {
        guard let file else { return nil }
        var info = stat()
        // A plain file of this user that nobody else can read, and not a pointer to another file.
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size < 65536,
              let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(MusePairingRecord.self, from: data)
    }

    static func discard() { if let file { try? FileManager.default.removeItem(at: file) } }
}
