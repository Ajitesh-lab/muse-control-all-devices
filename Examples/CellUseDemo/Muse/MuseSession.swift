import CellUse
import CellUseRuntime
import DeviceHubClient
import DeviceHubCore
import DeviceHubMedia
import Foundation
import Observation
import UserNotifications

/// Connects the Muse commands to the paired screen and touch session.
@MainActor private final class LivePhone: MuseDevice {
    let model: ProbeModel
    let session: DeviceSession
    init(model: ProbeModel, session: DeviceSession) { self.model = model; self.session = session }

    var connected: Bool { model.session?.id == session.id }
    var outsideApp: Bool { model.backgrounded }
    var blocker: String? {
        if !connected { return "Phone control is disconnected. The user has to open Skydive and start again." }
        return model.inputReady ? nil : "Touch control is not ready. Try again in a moment."
    }
    var frame: MuseFrame? {
        model.latestFrame.map {
            MuseFrame(image: $0.image, receivedAt: $0.metadata.receivedAt, portrait: $0.metadata.orientation == .portrait)
        }
    }

    func send(_ event: PhoneInputEvent) async throws {
        guard let image = model.latestFrame?.image else { throw MuseFailure("The screen is not visible.") }
        try await session.command(CellUseRuntime.nativeCommand(event, width: image.width, height: image.height))
    }

    func press(_ key: MuseKeystroke) async throws {
        let command: DeviceCommand = switch key {
        case .selectAll: .keyTap(.character("a"), modifiers: .command)
        case .key(let key): .keyTap(Self.native(key), modifiers: [])
        }
        try await session.command(command)
    }

    func pressHome() async throws {
        try await session.command(.buttonTap(.home))
        // iOS reports the change of app a moment later.
        for _ in 0..<40 where !model.backgrounded { try await Task.sleep(for: .milliseconds(50)) }
    }

    func launch(_ name: String) async throws -> Bool {
        guard skydive_launch_available(), let app = MuseApps.find(name, in: Self.installedApps()) else { return false }
        guard !MuseGuard.isBlockedApp(app.name) else { throw MuseGuard.blockedApp }
        let bundle = Array(app.bundle.utf8)
        let id = bundle.withUnsafeBufferPointer { skydive_launch_bundle($0.baseAddress, $0.count) }
        return try await finished(launch: id)
    }

    func openMessage(to name: String, number: String?, text: String) async throws -> [String] {
        let person = try MusePeople.find(name, in: try await MuseContacts.people())
        guard let link = MuseDraft.link(number: try MusePeople.number(of: person, label: number), text: text) else {
            throw MuseFailure("This contact's number cannot be used. Nothing was sent.")
        }
        // Looking up contacts takes a moment. The user may have stopped meanwhile.
        try Task.checkCancellation()
        if let blocker { throw MuseFailure(blocker) }
        let bytes = Array(link.utf8)
        let id = bytes.withUnsafeBufferPointer { skydive_open_message($0.baseAddress, $0.count) }
        guard try await finished(launch: id) else {
            throw MuseFailure("Messages could not be opened directly. Nothing was sent. Use phone.run with the Messages app instead.")
        }
        return person.names
    }

    private func finished(launch id: UInt64) async throws -> Bool {
        guard id != 0 else { return false }
        defer { _ = skydive_launch_poll(id, true) }
        for _ in 0..<200 {
            switch skydive_launch_poll(id, false) {
            case 0: try await Task.sleep(for: .milliseconds(20))
            case 1:
                for _ in 0..<40 where !model.backgrounded { try await Task.sleep(for: .milliseconds(50)) }
                return true
            default: return false
            }
        }
        return false
    }

    private static func installedApps() -> String {
        let size = skydive_apps_copy(nil, 0)
        guard size > 0 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard skydive_apps_copy(&bytes, size) == size else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func native(_ key: MuseKey) -> DeviceKey {
        switch key {
        case .enter: .return
        case .backspace: .delete
        case .escape: .escape
        case .tab: .tab
        case .up: .upArrow
        case .down: .downArrow
        case .left: .leftArrow
        case .right: .rightArrow
        }
    }
}

/// A user-started period in which the linked Muse account can see and use this iPhone.
@MainActor @Observable final class MuseSession {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let date = Date()
        let title: String
        var result: Result = .running
        /// How long the phone took, and how long Muse took to ask for it after the step before.
        var seconds: Double?
        var thinking: Double?
        enum Result { case running, done, refused }
    }

    let link = MuseLink()
    let talk = MuseTalk()
    private(set) var active = false
    private(set) var ending = ""
    private(set) var history = [Entry]()
    private let busy = MuseBusy()
    @ObservationIgnored private var log = MuseStepLog()
    var isWorking: Bool { busy.isOn }
    @ObservationIgnored private var answered = 0
    @ObservationIgnored private var finished: Date?
    @ObservationIgnored private var phone: MusePhone?
    @ObservationIgnored private var device: LivePhone?
    /// Phone control is still connecting. The call does not wait for it.
    var isPhoneComing = false
    var hasPhone: Bool { active && phone != nil }
    /// How long a command from Muse waits for phone control.
    private static let phoneWait = 8.0
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private let awake = MuseKeepAlive()
    @ObservationIgnored private let activity = MuseActivity()

    /// With `talking` the call starts at once. `attach` adds phone control when it is ready.
    func start(_ model: ProbeModel, talking: Bool) throws {
        guard !active else { return }
        do { try awake.start() } catch {
            // Siri may still hold the sound. The call opens its own, and keeps the app running.
            guard talking else { awake.stop(); throw error }
        }
        active = true
        ending = ""
        history = []
        finished = nil
        busy.reset()
        activity.start()
        SkydiveRemote.shared.onTalk = { [weak self] wanted in self?.setTalking(wanted) }
        SkydiveRemote.shared.onMute = { [weak self] wanted in self?.setMuted(wanted) }
        link.onCommand = { [weak self] command, params in
            guard let self, self.active else { return ["ok": false, "error": "The session has ended."] }
            guard let phone = await self.readyPhone() else {
                let reason = self.isPhoneComing ? "Phone control is still connecting. Keep talking and try again in a few seconds."
                    : "Phone control is not connected. Talking still works. Tell the user to open Skydive to connect it."
                return ["ok": false, "error": reason]
            }
            return await self.carryOut(command, params, phone)
        }
        link.onConnectionLost = { [weak self] in self?.phone?.dropWaiting() }
        link.connect()
        if talking { setTalking(true) }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.active else { return }
                if self.phone == nil, !self.isPhoneComing, !self.talk.isOn {
                    self.stop(model, reason: self.talk.problem); return
                }
                guard self.device?.connected != false else {
                    self.stop(model, reason: "Phone control disconnected. Tap the microphone to reconnect."); return
                }
                if self.link.state == .relink {
                    self.stop(model, reason: "Muse no longer recognizes this iPhone. Link it again."); return
                }
                self.awake.check()
                self.showActivity()
            }
        }
    }

    /// Lets Muse see and use the iPhone from now on.
    func attach(_ model: ProbeModel) {
        guard active, phone == nil, let session = model.session else { return }
        let device = LivePhone(model: model, session: session), phone = MusePhone(device: device)
        self.device = device
        self.phone = phone
        phone.warmUp()
        phone.jobs.onChange = { [weak self] in self?.follow($0.state, areOpen: !phone.jobs.open.isEmpty) }
        // Nobody else reads this signal. Setting it keeps pictures of the screen out of the test recorder.
        model.liveFrameSignal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1)).continuation
    }

    private func readyPhone() async -> MusePhone? {
        let deadline = Date().addingTimeInterval(Self.phoneWait)
        while phone == nil, active, isPhoneComing, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        return active ? phone : nil
    }

    /// The buttons in the app and the Dynamic Island, and the Action button. Nil switches it over.
    func setTalking(_ wanted: Bool?) {
        guard active else { return }
        if wanted ?? !talk.isOn { talk.start(link) } else { talk.stop() }
        showActivity()
    }

    /// The mute buttons in the app and the Dynamic Island. Muse goes on with what it is doing.
    func setMuted(_ muted: Bool) {
        guard active else { return }
        talk.setMuted(muted)
        showActivity()
    }

    func stop(_ model: ProbeModel, reason: String = "") {
        guard active else { return }
        active = false
        SkydiveRemote.shared.onTalk = nil
        SkydiveRemote.shared.onMute = nil
        // Before the keep-alive sound, which lets go of the iPhone's sound.
        talk.stop()
        ending = reason
        monitor?.cancel(); monitor = nil
        phone?.cancel(); phone = nil; device = nil
        busy.reset()
        link.onCommand = nil
        link.onConnectionLost = nil
        link.disconnect()
        activity.end()
        awake.stop()
        model.liveFrameSignal?.finish()
        model.liveFrameSignal = nil
        if !reason.isEmpty && model.backgrounded { notify(reason) }
        Task { if !model.closing { await model.stop() } }
    }

    private func carryOut(_ command: String, _ params: [String: Any], _ phone: MusePhone) async -> [String: Any] {
        guard let title = Self.title(command) else { return await phone.perform(command, params) }
        let gap = finished.map { -$0.timeIntervalSinceNow }
        let entry = Entry(title: title, thinking: gap.flatMap { $0 < 90 ? $0 : nil })
        // What the user said before the first action was the request itself.
        let heard = talk.timesHeard, wasBusy = busy.isOn
        busy.begin()
        defer { finished = Date(); talk.noteActivity(); busy.end() }
        talk.noteActivity()
        history = Array(([entry] + history).prefix(30))
        showActivity()
        let reply = await phone.perform(command, params)
        log = log.adding(command, began: entry.date, reply: reply)
        log.save()
        if let index = history.firstIndex(where: { $0.id == entry.id }) {
            let stopped = (reply["payload"] as? [String: Any])?["stopped_at"] != nil
            history[index].result = reply["ok"] as? Bool == true && !stopped ? .done : .refused
            history[index].seconds = -entry.date.timeIntervalSinceNow
        }
        showActivity()
        guard talk.isOn, var payload = reply["payload"] as? [String: Any] else { return reply }
        payload["how_to_answer"] = MuseCatalog.callReminder
        if wasBusy ? talk.timesHeard > answered : talk.timesHeard > heard { payload["user_spoke"] = MuseCatalog.spokeReminder }
        answered = talk.timesHeard
        return reply.merging(["payload": payload]) { $1 }
    }

    /// Longer tasks go on without Muse asking for anything.
    private func follow(_ state: MuseJobs<MuseRequest>.State, areOpen: Bool) {
        guard active else { return }
        talk.noteActivity()
        busy.jobs(areOpen)
        if state == .done || state == .stopped {
            history = Array(([Entry(title: "Finished a longer task", result: state == .done ? .done : .refused)] + history).prefix(30))
        }
        showActivity()
    }

    private func showActivity() {
        let voice: SkydiveAttributes.Voice = switch talk.state {
        case .off: .off
        case .connecting: talk.isReconnecting ? .reconnecting : .connecting
        case .listening: .listening
        case .thinking: .thinking
        case .speaking: .speaking
        }
        activity.show(.init(isLinked: link.state == .ready, isWorking: isWorking, isMuted: talk.isMuted, voice: voice))
    }

    /// What the user sees. Never include typed text or anything read from the screen.
    private static func title(_ command: String) -> String? {
        switch command {
        case "phone.screen": "Looked at the screen"
        case "phone.message": "Wrote a message"
        case "phone.run": "Did several steps"
        case "phone.expect": "Checked the screen"
        case "phone.tap": "Tapped"
        case "phone.type": "Typed text"
        case "phone.key": "Pressed a key"
        case "phone.swipe": "Scrolled"
        case "phone.open": "Opened an app"
        case "phone.siri": "Asked Siri"
        case "phone.home": "Went to the Home Screen"
        case "phone.back": "Went back"
        default: nil
        }
    }

    private func notify(_ text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Muse session ended"
        content.body = text
        Task { try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "muse-ended", content: content, trigger: nil)) }
    }
}
