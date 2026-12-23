@preconcurrency import AVFoundation

/// Starting and stopping the iPhone's sound takes up to a second each time. This queue keeps that away from the screen,
/// and keeps every change in order.
enum MuseSoundQueue {
    static let shared = DispatchQueue(label: "muse.sound", qos: .userInitiated)

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { next in
            shared.async { next.resume(with: Result { try work() }) }
        }
    }
}

/// One microphone and one speaker. Started and stopped only on `MuseSoundQueue`.
final class MuseEngine: @unchecked Sendable {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    private let feed: AsyncStream<Data>.Continuation

    var isRunning: Bool { engine.isRunning }

    init(feed: AsyncStream<Data>.Continuation) { self.feed = feed }

    func open(cancelEcho: Bool) async throws {
        try await MuseSoundQueue.run { [self] in
            let input = engine.inputNode
            if cancelEcho {
                try input.setVoiceProcessingEnabled(true)
                input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
            }
            guard let voice = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(MuseCallRules.sampleRate), channels: 1, interleaved: false) else {
                throw MuseSound.Failure.notReady
            }
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: voice)
            try begin()
        }
    }

    /// iOS stops the sound whenever headphones or the speaker take over. The same engine carries on afterwards.
    /// Building a new one makes iOS switch again, which never ends.
    func resume() async throws {
        try await MuseSoundQueue.run { [self] in
            guard !engine.isRunning else { return }
            engine.inputNode.removeTap(onBus: 0)
            // The player still believes it is playing, and would stay silent. The speaker's format may be new as well.
            player.stop()
            engine.disconnectNodeOutput(engine.mainMixerNode)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            try begin()
        }
    }

    func close() {
        MuseSoundQueue.shared.async { [self] in
            engine.inputNode.removeTap(onBus: 0)
            player.stop()
            engine.stop()
            feed.finish()
        }
    }

    private func begin() throws {
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let microphone = MuseMicrophone(from: format) else { throw MuseSound.Failure.notReady }
        let feed = feed
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate * 0.04), format: format) { buffer, _ in
            for frame in microphone.frames(buffer) { feed.yield(frame) }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        player.play()
    }
}
