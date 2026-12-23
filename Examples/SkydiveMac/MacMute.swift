import AVFAudio

/// Lets the user mute with a squeeze of their AirPods. macOS sends the squeeze here only while the microphone is in use.
@MainActor final class MacMute {
    /// macOS calls this on a thread of its own, also after `tell`.
    func start(_ onChange: @escaping @MainActor (Bool) -> Void) {
        let handler: @Sendable (Bool) -> Bool = { muted in
            Task { @MainActor in onChange(muted) }
            return true
        }
        // Without this, the button in the pill still works.
        try? AVAudioApplication.shared.setInputMuteStateChangeHandler(handler)
        tell(false)
    }

    /// Keeps the AirPods in step with the button, so the next squeeze does the opposite.
    func tell(_ muted: Bool) {
        guard AVAudioApplication.shared.isInputMuted != muted else { return }
        try? AVAudioApplication.shared.setInputMuted(muted)
    }

    func stop() {
        try? AVAudioApplication.shared.setInputMuteStateChangeHandler(nil)
        tell(false)
    }
}
