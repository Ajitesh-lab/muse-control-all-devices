import AVFoundation
import Foundation

/// iOS suspends apps that leave the screen. Playing silence keeps this one running
/// so it can answer Muse. It does not use the microphone and mixes with other audio.
@MainActor final class MuseKeepAlive {
    private var player: AVAudioPlayer?
    private var isOn = false
    private var observers = [any NSObjectProtocol]()

    /// When this throws it stays on, and `check` tries again. Call `stop` to give up.
    func start() throws {
        isOn = true
        let center = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard kind != AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in if self?.isOn == true { try? self?.play() } }
            })
        }
        try play()
    }

    func stop() {
        isOn = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        player?.stop(); player = nil
        // After the call has let go of the microphone.
        MuseSoundQueue.shared.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Restarts silence that another app stopped. During a call the call itself keeps the app running.
    func check() { if !MuseAudioSession.isTalking, isOn, player?.isPlaying != true { try? play() } }

    private func play() throws {
        try MuseAudioSession.activate()
        let next = try AVAudioPlayer(data: Self.silence)
        next.numberOfLoops = -1
        guard next.play() else { throw MuseFailure("Skydive couldn’t stay awake in the background.") }
        player = next
    }

    /// One second of 8 kHz, 16-bit mono silence as a WAV file.
    private static let silence: Data = {
        let size: UInt32 = 16000
        var file = Data()
        func add(_ text: String) { file.append(Data(text.utf8)) }
        func add(_ value: UInt32, bytes: Int) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0.prefix(bytes)) } }
        add("RIFF"); add(36 + size, bytes: 4); add("WAVEfmt "); add(16, bytes: 4)
        add(1, bytes: 2); add(1, bytes: 2) // PCM, one channel
        add(8000, bytes: 4); add(16000, bytes: 4); add(2, bytes: 2); add(16, bytes: 2)
        add("data"); add(size, bytes: 4)
        file.append(Data(count: Int(size)))
        return file
    }()
}
