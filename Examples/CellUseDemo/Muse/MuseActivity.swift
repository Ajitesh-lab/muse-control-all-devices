@preconcurrency import ActivityKit
import Foundation

/// Shows on the Lock Screen and Dynamic Island that Muse can use the phone.
@MainActor final class MuseActivity {
    private var current: Activity<SkydiveAttributes>?
    private var state = SkydiveAttributes.ContentState()
    private var updates: Task<Void, Never>?

    static func clearPrevious() {
        for activity in Activity<SkydiveAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func start() {
        guard current == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        state = .init()
        current = try? Activity.request(attributes: SkydiveAttributes(), content: ActivityContent(state: state, staleDate: nil))
    }

    func show(_ phase: SkydiveAttributes.Phase) {
        guard state.phase != phase else { return }
        state.phase = phase
        state.turns += 1
        update()
    }

    func show(_ voice: SkydiveAttributes.Voice) {
        guard state.voice != voice else { return }
        state.voice = voice
        update()
    }

    private func update() {
        guard let current else { return }
        let next = state, previous = updates
        updates = Task {
            await previous?.value
            await current.update(ActivityContent(state: next, staleDate: nil))
        }
    }

    func end() {
        guard let current else { return }
        self.current = nil
        let previous = updates
        Task {
            await previous?.value
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}
