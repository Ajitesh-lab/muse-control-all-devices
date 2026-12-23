import CellUse
import CellUseRuntime
import DeviceHubClient
import DeviceHubMedia
import Foundation
import Observation

/// Carries out one action in the next app the user opens.
@MainActor @Observable final class OnDeviceAgentRun {
    private(set) var result: PhoneActionRunner.Snapshot
    @ObservationIgnored private let runtime: CellUseRuntime
    var active: Bool { runtime.active }

    init(runID: UUID, session: DeviceSession, agent: any PhoneAgent, onEnded: @escaping () -> Void) {
        var configuration = PhoneActionRunner.Configuration()
        configuration.initialDelay = 4
        configuration.decisionTimeout = 10
        configuration.maximumDecisionFrameAge = 10
        configuration.maximumDecisions = 4
        runtime = CellUseRuntime(runID: runID, session: session, agent: agent, configuration: configuration)
        result = runtime.snapshot
        runtime.onUpdate = { [weak self] in self?.result = $0 }
        runtime.onEnded = onEnded
    }

    func beginBackground(at time: Double) { runtime.start(at: time) }
    func receive(_ frame: RemoteDisplayFrame, inputReady: Bool) { runtime.receive(frame, inputReady: inputReady) }
    func cancel(_ reason: String, notify: Bool = true) { runtime.cancel(reason, notify: notify) }
    func updateInputReadiness(_ ready: Bool) { runtime.updateInputReadiness(ready) }
}
