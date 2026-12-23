import Foundation
import Observation

/// Whether Muse is working here, without going off and on again between one action and the next.
@MainActor @Observable final class MuseBusy {
    private(set) var isOn = false
    @ObservationIgnored private var commands = 0
    @ObservationIgnored private var hasJobs = false
    @ObservationIgnored private var rest: Task<Void, Never>?
    /// Muse needs a few seconds to decide on its next action.
    @ObservationIgnored private let linger: Double

    init(linger: Double = 5) { self.linger = linger }

    func begin() { commands += 1; update() }
    func end() { commands = max(0, commands - 1); update() }
    func jobs(_ areOpen: Bool) { hasJobs = areOpen; update() }
    func reset() {
        rest?.cancel(); rest = nil
        commands = 0; hasJobs = false
        isOn = false
    }

    private func update() {
        rest?.cancel(); rest = nil
        if commands > 0 || hasJobs {
            if !isOn { isOn = true }
            return
        }
        guard isOn else { return }
        let linger = linger
        rest = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(linger)) } catch { return }
            self?.isOn = false
        }
    }
}
