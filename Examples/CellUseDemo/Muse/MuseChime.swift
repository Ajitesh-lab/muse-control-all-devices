import AVFoundation

/// Short sounds that say how the call is doing, for a user who is not looking at the screen.
enum MuseChime: CaseIterable {
    case calling, reconnecting, connected, failed

    /// Seconds from one start to the next. Nil plays once.
    var every: Double? {
        switch self {
        case .calling: 3
        case .reconnecting: 2
        case .connected, .failed: nil
        }
    }
    /// Frequencies heard together, and for how long. No frequencies is a pause.
    private var notes: [(pitch: [Double], seconds: Double)] {
        switch self {
        case .calling: [([400, 450], 0.4), ([], 0.2), ([400, 450], 0.4)]
        case .reconnecting: [([330], 0.12), ([], 0.1), ([330], 0.12)]
        case .connected: [([523], 0.12), ([784], 0.2)]
        case .failed: [([392], 0.2), ([262], 0.35)]
        }
    }

    private static let rate = 24000.0, loudness = 0.18, fade = 0.015

    /// A WAV file, so there is nothing to ship or load.
    var file: Data {
        var sound = Data()
        for note in notes {
            let count = Int(note.seconds * Self.rate)
            for index in 0..<count {
                let time = Double(index) / Self.rate, left = Double(count - index) / Self.rate
                // Without a fade, every note starts and ends with a click.
                let edge = min(1, time / Self.fade, left / Self.fade)
                let wave = note.pitch.reduce(0) { $0 + sin(2 * .pi * $1 * time) } / Double(max(note.pitch.count, 1))
                withUnsafeBytes(of: Int16(wave * edge * Self.loudness * 32767).littleEndian) { sound.append(contentsOf: $0) }
            }
        }
        var file = Data()
        func add(_ text: String) { file.append(Data(text.utf8)) }
        func add(_ value: Int, bytes: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { file.append(contentsOf: $0.prefix(bytes)) } }
        add("RIFF"); add(36 + sound.count, bytes: 4); add("WAVEfmt "); add(16, bytes: 4)
        add(1, bytes: 2); add(1, bytes: 2) // PCM, one channel
        add(Int(Self.rate), bytes: 4); add(Int(Self.rate) * 2, bytes: 4); add(2, bytes: 2); add(16, bytes: 2)
        add("data"); add(sound.count, bytes: 4)
        return file + sound
    }
}

#if os(iOS)
/// Plays the sounds of a call. The player is used only on `MuseSoundQueue`, because starting it can take a while.
final class MuseRinger: @unchecked Sendable {
    private var player: AVAudioPlayer?
    @MainActor private var ringing: Task<Void, Never>?
    @MainActor private var current: MuseChime?

    @MainActor func play(_ tone: MuseChime) {
        // A call that tries again keeps its rhythm.
        if tone == current, ringing != nil { return }
        stop()
        current = tone
        let file = tone.file
        guard let pause = tone.every else { return sound(file) }
        // Started anew each time: iOS stops it when the microphone comes on.
        ringing = Task { [weak self] in
            while !Task.isCancelled {
                self?.sound(file)
                do { try await Task.sleep(for: .seconds(pause)) } catch { return }
            }
        }
    }

    @MainActor func stop() {
        ringing?.cancel(); ringing = nil
        current = nil
        MuseSoundQueue.shared.async { [self] in player?.stop(); player = nil }
    }

    private func sound(_ file: Data) {
        MuseSoundQueue.shared.async { [self] in
            // A missing sound must never stop a call.
            player = try? AVAudioPlayer(data: file)
            player?.play()
        }
    }
}

/// Lets the user mute with a press of their AirPods. iOS sends it here only while the microphone is in use.
/// iOS also silences the microphone itself then, so both always have to agree.
@MainActor final class PhoneMute {
    private var observer: (any NSObjectProtocol)?

    var isMuted: Bool { AVAudioApplication.shared.isInputMuted }

    func start(_ onChange: @escaping @MainActor (Bool) -> Void) {
        stop()
        observer = NotificationCenter.default.addObserver(forName: AVAudioApplication.inputMuteStateChangeNotification, object: nil, queue: .main) { note in
            guard let muted = note.userInfo?[AVAudioApplication.muteStateKey] as? Bool else { return }
            MainActor.assumeIsolated { onChange(muted) }
        }
    }

    /// Keeps the AirPods in step with the button, so the next press does the opposite.
    func tell(_ muted: Bool) {
        guard isMuted != muted else { return }
        try? AVAudioApplication.shared.setInputMuted(muted)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        tell(false)
    }
}
#endif
