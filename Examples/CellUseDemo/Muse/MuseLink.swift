import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// What is needed to reach the user's Muse computer right now.
struct MuseLease {
    let computer: String, token: String
    let record: MusePairingRecord
}

/// Keeps this device reachable from the user's Muse account while a session is on.
@MainActor @Observable final class MuseLink {
    enum State: Equatable { case off, connecting, ready, waiting(String), relink }

    private(set) var linked: Bool
    private(set) var state = State.off
    @ObservationIgnored var onCommand: MuseChannel.Handler?
    @ObservationIgnored var onConnectionLost: (@MainActor () -> Void)?
    @ObservationIgnored private var renewal: Task<Renewal, Never>?
    @ObservationIgnored private var unsaved = false
    /// The user's internet is fine, so do not send them looking there.
    static let downNotice = "Muse isn’t responding right now. Retrying."
    private enum Renewal { case renewed, rejected, unavailable }
    @ObservationIgnored private var record: MusePairingRecord?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var channel: MuseChannel?
    /// Set while this device is connected, so a voice call can reach the same Muse.
    @ObservationIgnored private(set) var lease: MuseLease?
    @ObservationIgnored private var chatSearch: Task<String?, Never>?
    @ObservationIgnored private let api = MuseAPI()
    @ObservationIgnored private let profile: MuseProfile

    /// A device that lets the user approve a new link first passes false, and calls `use(_:)` once they have.
    init(profile: MuseProfile, importsAtLaunch: Bool = true) {
        self.profile = profile
        record = (importsAtLaunch ? MuseVault.importStagedLink() : nil) ?? MuseVault.load()
        linked = record != nil
    }

    /// Picks up a link that arrived over the cable while the app was open.
    func refresh() {
        guard loop == nil, let staged = MuseVault.importStagedLink() else { return }
        record = staged
        linked = true
        state = .off
    }

    /// Uses exactly the link the user agreed to. False when it is not usable.
    func use(_ approved: MusePairingRecord) -> Bool {
        guard loop == nil, MuseVault.accept(approved) else { return false }
        record = approved
        linked = true
        state = .off
        return true
    }

    func forget() {
        disconnect()
        MuseVault.clear()
        record = nil
        linked = false
    }

    /// Posts a message in the Skydive side chat. Only for something the user chose to send.
    func say(_ message: String) async -> Bool {
        guard let chat = await sideChat() else { return false }
        return await channel?.say(message, in: chat) ?? false
    }

    /// The chat every call happens in. Nil when Muse has not confirmed one, so nothing ends up in the main chat instead.
    func sideChat() async -> String? {
        if let chat = await chatSearch?.value { return chat }
        guard state == .ready, let channel else { return nil }
        let search = Task { await channel.sideChat() }
        chatSearch = search
        return await search.value
    }

    /// Looks the chat up again next time, for when the user may have deleted it.
    func forgetSideChat() { chatSearch = nil }

    /// Asks Muse again, for when the last one is no longer accepted.
    func freshLease() async -> MuseLease? {
        guard let record, case .found(let computers) = await api.computers(record),
              let choice = MuseVMSelector.select(from: computers, preferred: record.preferred_vm_id) else { return nil }
        return MuseLease(computer: choice.sessionId, token: choice.vm.vmAuthToken, record: record)
    }

    func connect() {
        guard loop == nil, linked else { return }
        loop = Task { [weak self] in await self?.keepConnected() }
    }

    func disconnect() {
        loop?.cancel(); loop = nil
        channel?.close(); channel = nil
        lease = nil
        state = .off
    }

    private func keepConnected() async {
        var delay = 2.0
        var renewed = false
        func pause(_ reason: String) async {
            state = .waiting(reason)
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 30)
        }
        // A renewal from the last session may still be finishing.
        _ = await renewal?.value
        while !Task.isCancelled, let record {
            if unsaved { unsaved = !MuseVault.save(record) }
            if case .waiting = state {} else { state = .connecting }
            let found = await api.computers(record)
            if Task.isCancelled { return }
            switch found {
            case .unavailable: await pause("Can’t reach Muse. Retrying.")
            case .expired where renewed:
                renewed = false
                await pause("Muse didn’t accept the sign-in. Retrying.")
            case .expired:
                let outcome = await renew(record)
                if Task.isCancelled { return }
                switch outcome {
                case .renewed: renewed = true
                case .rejected: state = .relink; return
                case .unavailable: await pause("Can’t reach Muse. Retrying.")
                }
            case .found(let computers):
                renewed = false
                guard let choice = MuseVMSelector.select(from: computers, preferred: record.preferred_vm_id) else {
                    await pause("Muse is starting up. Retrying."); continue
                }
                let outcome = await open(choice.sessionId, choice.vm.vmAuthToken, record) { delay = 2 }
                if Task.isCancelled { return }
                switch outcome {
                case .unlinked:
                    MuseVault.clear(); self.record = nil; linked = false; state = .relink
                    return
                case .refused: await pause("Muse refused the connection. Retrying.")
                case .down: await pause(Self.downNotice)
                case .signInRejected, .closed: await pause("Reconnecting to Muse.")
                }
            }
        }
    }

    /// Muse replaces the sign-in when it is renewed, and the old one stops working.
    /// This runs in its own task, so stopping the session cannot lose the new one.
    private func renew(_ old: MusePairingRecord) async -> Renewal {
        let work = Task { () -> Renewal in
            #if canImport(UIKit)
            let time = UIApplication.shared.beginBackgroundTask(withName: "Muse sign-in")
            defer { UIApplication.shared.endBackgroundTask(time) }
            #endif
            switch await api.renew(old) {
            case .rejected: return .rejected
            case .unavailable: return .unavailable
            case let .renewed(access, refresh):
                // The user may have unlinked, or linked again, meanwhile.
                guard var next = record, next.node_id == old.node_id, next.refresh_token == old.refresh_token else { return .unavailable }
                next.access_token = access
                next.refresh_token = refresh
                record = next
                unsaved = !MuseVault.save(next)
                return .renewed
            }
        }
        renewal = work
        let outcome = await work.value
        if renewal == work { renewal = nil }
        return outcome
    }

    private func open(_ computer: String, _ token: String, _ record: MusePairingRecord,
                      ready: @escaping @MainActor () -> Void) async -> MuseChannel.Outcome {
        let next = MuseChannel(profile: profile, computer: computer, token: token, record: record, onReady: { [weak self] in
            self?.lease = MuseLease(computer: computer, token: token, record: record)
            self?.state = .ready
            ready()
            // Found now, so a call does not have to wait for it.
            self?.forgetSideChat()
            Task { _ = await self?.sideChat() }
        }, onCommand: { [weak self] command, params in
            guard let handler = self?.onCommand else { return ["ok": false, "error": "The session has ended."] }
            return await handler(command, params)
        })
        channel = next
        let outcome = await next.run()
        // A later session has its own channel and its own commands.
        if channel === next {
            channel = nil
            lease = nil
            onConnectionLost?()
        }
        return outcome
    }
}

#if canImport(UIKit)
extension MuseLink {
    convenience init() {
        self.init(profile: MuseProfile(displayName: MuseCatalog.displayName, modelID: "skydive-iphone",
                                       commands: MuseCatalog.commands, guide: MuseCatalog.guide, screenCommand: "phone.screen"))
    }
}
#endif
