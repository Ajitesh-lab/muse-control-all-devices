import CellUse
import CellUseTunnel
import DeviceHubClient
import DeviceHubCore
import DeviceHubDiagnostics
import DeviceHubLive
import DeviceHubMedia
import DeviceHubPersistence
import DeviceHubTransport
import Foundation
import Observation
import PhoneProbeCore
import UIKit
import UserNotifications

/// Pairs with this iPhone, connects to it, and keeps the latest picture of its screen.
@MainActor @Observable final class ProbeModel {
    @ObservationIgnored let localConnection = CellUseTunnelController(
        providerBundleIdentifier: (Bundle.main.bundleIdentifier ?? "com.example.skydive") + ".tunnel")

    private(set) var devices: [DeviceSummary] = []
    private(set) var initialized = false
    private(set) var discoveryActive = false

    private(set) var pairing = false
    private(set) var pairingCode: String?
    private(set) var pairedNow = false
    private(set) var justPairedDevice: DeviceSummary?

    private(set) var connecting = false
    private(set) var closing = false
    private(set) var inputReady = false
    private(set) var backgrounded = false
    private(set) var latestFrame: RemoteDisplayFrame?
    private(set) var lastFailure: DeviceHubError?
    private(set) var agentRun: OnDeviceAgentRun?
    /// Set while Muse has the phone, so pictures go nowhere else.
    @ObservationIgnored var liveFrameSignal: AsyncStream<Void>.Continuation?

    @ObservationIgnored private(set) var session: DeviceSession?
    /// Changes with every attempt, so that late news from an older one is ignored.
    @ObservationIgnored private var run = UUID()
    private var ended = false
    @ObservationIgnored private var client: DeviceHubClient?
    @ObservationIgnored private let availability = AvailabilityObserver<[DeviceSummary]>()
    @ObservationIgnored private var discoveryStoppedByUser = false
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var framesTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundLease: UIBackgroundTaskIdentifier = .invalid

    var hasSession: Bool { session != nil }
    var canStart: Bool { initialized && !pairing && !connecting && !closing && !hasSession }
    var canControl: Bool { agentRun == nil && hasSession && inputReady && !backgrounded && !ended }
    var phoneReady: Bool { canControl && latestFrame?.metadata.orientation == .portrait }

    // MARK: - Preparing

    func prepare() async {
        guard !initialized else { return }
        do {
            let route = try ConnectionRoute(mode: .localVPN, peer: TunnelConfiguration.standard.deviceAddress)
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let diagnostics = try DeviceHubDiagnosticsRuntime.live(applicationSupportDirectory: directory)
            // Use only the screenshot service. Starting the display stream coincided with loss of microphone input across apps on iOS.
            let native = RoutedNativeClient.wrap(try NativeSessionClient.deviceHubLive(probeScreenshots: true),
                                                 route: route, diagnostics: RouteDiagnostics(mode: route.mode))
            let configuration = try DeviceHubTransportConfiguration(
                controllerDisplayName: "Skydive", controllerModel: "Mac17,7", remoteTargetPolicy: .authenticatedDevices)
            let persistence = PairingPersistenceClient.live(
                descriptor: .pairingVault(service: "\(Bundle.main.bundleIdentifier ?? "PhoneProbe").pairing"))
            let client = DeviceHubClient.live(nativeSessions: native, configuration: configuration,
                                              diagnostics: diagnostics.recorder, pairingPersistence: persistence)
            self.client = client
            devices = try await client.pairedDevices()
            initialized = true
            startDiscovery()
        } catch {
            // `initialized` stays false, which the callers explain to the user.
            fail(error)
        }
    }

    /// Discovery is owned by the model, not by a view.
    func startDiscovery() {
        guard initialized, let client, !availability.isRunning else { return }
        discoveryStoppedByUser = false
        discoveryActive = true
        availability.start(source: { client.availability() }, onValue: { [weak self] in self?.devices = $0 }, onEnd: { [weak self] _ in
            guard let self else { return }
            discoveryActive = false
            devices = devices.map { device in
                var copy = device
                copy.reachability = .unavailable
                return copy
            }
        })
    }

    // MARK: - Pairing

    func startPairing() {
        guard canStart, let client else { return }
        startDiscovery()
        newRun()
        pairedNow = false
        justPairedDevice = nil
        pairing = true
        let run = run
        pairingTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.run == run {
                    pairing = false
                    pairingCode = nil
                    endBackgroundLease()
                    clearPairingNotification()
                }
            }
            do {
                for try await event in client.pair(PairingRequest()) {
                    guard !Task.isCancelled, self.run == run else { return }
                    await handle(event)
                }
            } catch {
                if !Task.isCancelled, self.run == run { fail(error) }
            }
        }
    }

    private func handle(_ event: PairingEvent) async {
        switch event {
        case .advertising: break
        case .waitingForCodeEntry(let code):
            // The first event shows the new code. The second is the same one, when Settings connects.
            let isRepeated = pairingCode == code.displayValue
            pairingCode = code.displayValue
            if isRepeated && backgrounded { await showPairingNotification(code.displayValue) }
        case .saving:
            pairingCode = nil
            clearPairingNotification()
        case .paired(let device):
            pairedNow = true
            justPairedDevice = device
            // Keep what discovery found: saved records never say whether a device can be reached.
            if !devices.contains(where: { $0.id == device.id }) { devices.append(device) }
        }
    }

    private func showPairingNotification(_ code: String) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = "Skydive pairing code"
        content.body = code
        try? await center.add(UNNotificationRequest(identifier: Self.pairingNotification, content: content, trigger: nil))
    }

    private func clearPairingNotification() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.pairingNotification])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.pairingNotification])
    }
    private static let pairingNotification = "phone-probe-pairing"

    // MARK: - Connecting

    func connect(to device: DeviceSummary) {
        guard canStart, let client, discoveryActive,
              devices.contains(where: { $0.id == device.id && $0.reachability == .reachable }) else { return }
        newRun()
        connecting = true
        let run = run
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let opened = try await client.connect(device.id)
                guard !Task.isCancelled, self.run == run else {
                    await opened.disconnect()
                    return
                }
                session = opened
                connecting = false
                eventsTask = Task { [weak self] in await self?.follow(opened, run) }
                framesTask = Task { [weak self] in await self?.watch(opened, run) }
            } catch {
                guard !Task.isCancelled, self.run == run else { return }
                connecting = false
                fail(error)
            }
        }
    }

    private func follow(_ opened: DeviceSession, _ run: UUID) async {
        do {
            for try await update in opened.events {
                guard !Task.isCancelled, self.run == run, update.generation.rawValue == opened.id.rawValue else { return }
                handle(update.event)
            }
        } catch {
            if !Task.isCancelled, self.run == run { fail(error) }
        }
        if !Task.isCancelled { await closeSession(run) }
    }

    private func watch(_ opened: DeviceSession, _ run: UUID) async {
        for await frame in opened.frames {
            guard !Task.isCancelled, self.run == run, frame.metadata.generation.rawValue == opened.id.rawValue else { return }
            latestFrame = frame
            if let liveFrameSignal { liveFrameSignal.yield(()); continue }
            if backgrounded { agentRun?.receive(frame, inputReady: inputReady) }
        }
    }

    private func handle(_ event: DeviceSessionEvent) {
        switch event {
        case .hidReadinessChanged(let readiness):
            inputReady = readiness == .ready
            agentRun?.updateInputReadiness(inputReady)
        case .ended(let error):
            agentRun?.cancel("sessionEnded", notify: false)
            if let error { fail(error) }
            ended = true
            inputReady = false
        default: break
        }
    }

    // MARK: - Ending

    func stop() async {
        agentRun?.cancel("stoppedByUser", notify: false)
        closing = true
        discoveryStoppedByUser = true
        await availability.stop()
        let run = run
        cancelTasks()
        pairing = false
        connecting = false
        pairingCode = nil
        clearPairingNotification()
        ended = true
        await closeSession(run)
    }

    private func cancelTasks() {
        for task in [pairingTask, connectTask, eventsTask, framesTask] { task?.cancel() }
    }

    private func closeSession(_ run: UUID) async {
        guard self.run == run else { return }
        agentRun?.cancel("sessionEnded", notify: false)
        closing = true
        inputReady = false
        let old = session
        session = nil
        framesTask?.cancel()
        endBackgroundLease()
        await old?.disconnect()
        // A new run may have begun while the old connection was closing.
        guard self.run == run else { return }
        ended = true
        closing = false
    }

    private func newRun() {
        agentRun?.cancel("replacedByNewRun", notify: false)
        agentRun = nil
        run = UUID()
        ended = false
        latestFrame = nil
        inputReady = false
        lastFailure = nil
    }

    private func fail(_ error: any Error) { lastFailure = error as? DeviceHubError }

    // MARK: - Background

    func sceneChanged(isBackground: Bool, streamingAudio: Bool = false) {
        let isReturning = backgrounded && !isBackground
        backgrounded = isBackground
        if isBackground {
            guard hasSession || pairing || connecting else { return }
            agentRun?.beginBackground(at: ProcessInfo.processInfo.systemUptime)
            if !streamingAudio { beginBackgroundLease() }
        } else {
            if isReturning { agentRun?.cancel("returnedToForeground") }
            endBackgroundLease()
            if !discoveryStoppedByUser { startDiscovery() }
        }
    }

    private func beginBackgroundLease() {
        guard backgroundLease == .invalid else { return }
        let run = run
        backgroundLease = UIApplication.shared.beginBackgroundTask(withName: "PhoneProbe") { [weak self] in
            Task { @MainActor in
                guard let self, self.run == run else { return }
                self.cancelTasks()
                self.endBackgroundLease()
                await self.closeSession(run)
            }
        }
    }

    private func endBackgroundLease() {
        guard backgroundLease != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundLease)
        backgroundLease = .invalid
    }

    // MARK: - One action without Muse, from "Other controls"

    func runOnce(_ goal: String) {
        guard canControl, let session else { return }
        let agent: any PhoneAgent
        if let name = LabelAgent.label(goal) {
            agent = LabelAgent(target: name)
        } else if let action = GlideCommand.local(goal) {
            agent = ScriptedPhoneAgent(actions: [action, .finish])
        } else { return }
        let run = run
        agentRun = OnDeviceAgentRun(runID: run, session: session, agent: agent) { [weak self] in
            Task { @MainActor in await self?.closeSession(run) }
        }
    }
}
