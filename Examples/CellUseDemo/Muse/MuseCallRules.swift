// Portions translated from the Muse Gadget SDK (linux/src/musegadget/voice_call.py and voice_gate.py, commit dfff3ea),
// Copyright (c) Meta Platforms, Inc. and affiliates. Licensed under the Apache License, Version 2.0. See NOTICE.

import Foundation

/// Decides which of Muse's speech may still be heard after the user interrupts.
struct MuseReplyGate {
    enum Verdict { case drop, hold, play }
    private enum State { case stale, waiting, playing, continuing }
    private static let limit = 128

    private var ids = [String: State]()
    private var items = Set<String>()
    private var fenced = false
    private var item: String?
    private var confirmedTurn = false, blocked = false, freshTurn = false
    private var flushPlaying = false, flushWaiting = false
    private var wordsFenced = false
    private var wordSources = [String]()
    /// The answer Muse is still working on, which an interruption cancels.
    private(set) var openReply: String?

    var isConfirmed: Bool { confirmedTurn }
    var isHolding: Bool { fenced && item != nil && !blocked && !confirmedTurn }

    static func identifier(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= 128, !text.contains("\0") else { return nil }
        return text
    }

    private func has(_ states: State...) -> Bool { ids.values.contains { states.contains($0) } }
    private mutating func replace(_ states: [State], with target: State) { ids = ids.mapValues { states.contains($0) ? target : $0 } }

    /// The app heard the user before Muse did. Nothing more is played until Muse hears them too, or `reopen`.
    mutating func bargeIn() -> String? {
        let reply = openReply
        interrupt()
        return reply
    }

    /// Muse never heard anyone, so it was only a noise. New answers may play again. True if that was so.
    mutating func reopen() -> Bool {
        guard fenced, item == nil else { return false }
        fenced = false; wordsFenced = false
        return true
    }

    private mutating func interrupt(_ next: String? = nil) {
        openReply = nil
        fenced = true; wordsFenced = true
        ids = ids.mapValues { _ in .stale }
        item = next
        confirmedTurn = false; blocked = false; freshTurn = false
        flushPlaying = true; flushWaiting = true
    }

    mutating func takeFlush() -> (playing: Bool, waiting: Bool) {
        defer { flushPlaying = false; flushWaiting = false }
        return (flushPlaying, flushWaiting)
    }

    mutating func event(_ event: [String: Any]) throws {
        switch event["type"] as? String {
        case "input_audio_buffer.speech_started":
            let next = Self.identifier(event["item_id"])
            if let next {
                // A repeated start cannot bring back an older turn.
                if items.contains(next) { return }
                guard items.count < 4096 else { throw MuseCallError.invalid }
                items.insert(next)
            }
            interrupt(next)
        case "hatch.voice.turn_started":
            guard let item, let next = Self.identifier(event["item_id"]), Self.identifier(event["submission_message_id"]) != nil else { return }
            guard next == item else {
                flushWaiting = flushWaiting || has(.waiting)
                flushPlaying = flushPlaying || has(.continuing)
                replace([.waiting, .continuing], with: .stale)
                blocked = true; freshTurn = false
                return
            }
            let hadReply = has(.waiting, .playing, .continuing)
            replace([.waiting, .continuing], with: .playing)
            confirmedTurn = true; blocked = false
            freshTurn = !hadReply
        case "hatch.voice.input_suppressed":
            if let item, Self.identifier(event["item_id"]) == item { interrupt() }
        case "response.created":
            wordsFenced = false
            wordSources = []
            openReply = Self.identifier((event["response"] as? [String: Any])?["id"]) ?? openReply
        case "response.done", "response.cancelled":
            if let openReply, Self.identifier((event["response"] as? [String: Any])?["id"]) == openReply { self.openReply = nil }
        default: break
        }
    }

    /// Words name no source, so they go with the sound of the same reply.
    func words() -> Verdict {
        if wordsFenced { return .drop }
        if !wordSources.isEmpty {
            let states = wordSources.compactMap { ids[$0] }
            if states.contains(.playing) || states.contains(.continuing) { return .play }
            return states.contains(.waiting) ? .hold : .drop
        }
        if fenced, item == nil || blocked { return .drop }
        return isHolding ? .hold : .play
    }

    mutating func audio(_ event: [String: Any]) throws -> Verdict {
        guard event["type"] as? String == "continuous_audio_video.delta", let source = Self.identifier(event["response_id"]) else { return fenced ? .drop : .play }
        if let state = ids[source] { return state == .waiting ? .hold : state == .stale ? .drop : .play }
        if ids.count >= Self.limit { ids = ids.filter { $0.value != .stale } }
        guard ids.count < Self.limit else { throw MuseCallError.invalid }
        let state: State
        if !fenced { state = .playing }
        else if item == nil || blocked { state = .stale }
        else if confirmedTurn {
            flushPlaying = flushPlaying || has(.playing, .continuing)
            replace([.playing, .continuing], with: .stale)
            state = freshTurn ? .playing : .continuing
            freshTurn = false
        } else {
            flushWaiting = flushWaiting || has(.waiting)
            replace([.waiting], with: .stale)
            state = .waiting
        }
        ids[source] = state
        wordSources.append(source)
        return state == .waiting ? .hold : state == .stale ? .drop : .play
    }
}

enum MuseCallError: Error { case invalid, refused, dead }

/// Turns what Muse sends during a call into what the app has to do. No network and no sound, so it can be tested.
struct MuseCallRules {
    enum Action: Equatable {
        case ready, play(Data), flush, reply, words(String), heard, thinking(Bool), hold(Bool), goodbye
    }

    static let sampleRate = 24_000
    /// 40 ms of 16-bit sound.
    static let frameBytes = 1920
    private static let maximumAudio = sampleRate * 2 * 4
    private static let maximumHeld = sampleRate * 2 * 5

    let callID: String
    private(set) var isReady = false
    private var gate = MuseReplyGate()
    private var held = [Action](), heldBytes = 0
    private var heardMuse = false

    init(callID: String) { self.callID = callID }

    mutating func receive(_ event: [String: Any]) throws -> [Action] {
        guard let kind = event["type"] as? String else { throw MuseCallError.invalid }
        var actions = [Action]()
        switch kind {
        case "error":
            // A single failed operation does not end the call.
            guard isReady, (event["error"] as? [String: Any])?["code"] as? String != "session_dead" else { throw MuseCallError.dead }
            return []
        case "hatch.voice.session":
            guard !isReady, event["call_id"] as? String == callID, let session = event["session_id"] as? String, !session.isEmpty else { throw MuseCallError.invalid }
            isReady = true
            actions.append(.ready)
        case "hatch.voice.switch_input_hold":
            guard let held = event["held"] as? Bool else { throw MuseCallError.invalid }
            actions.append(.hold(held))
        case "input_audio_buffer.speech_started": actions.append(.heard)
        case "conversation.item.added":
            if isReady, let item = event["item"] as? [String: Any], item["type"] as? String == "session_control",
               (item["name"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() == "stop" { return [.goodbye] }
        case "hatch.voice.turn_started": actions.append(.thinking(true))
        case "hatch.voice.turn_settled", "hatch.voice.input_suppressed": actions.append(.thinking(false))
        case "response.created": actions.append(.reply)
        case "response.output_audio_transcript.delta":
            if let text = event["delta"] as? String, !text.isEmpty {
                switch gate.words() {
                case .play: actions.append(.words(text))
                case .hold: try hold(.words(text), size: text.utf8.count)
                case .drop: break
                }
            }
        default: break
        }
        let wasHolding = gate.isHolding
        try gate.event(event)
        applyFlush(&actions)
        if wasHolding, !gate.isHolding {
            if gate.isConfirmed { actions += held }
            clearHeld()
        }
        guard let sound = try Self.audio(event), !sound.isEmpty else { return actions }
        // Muse sends silence to keep the line open.
        let silent = !heardMuse && !sound.contains { $0 != 0 }
        guard isReady || silent else { throw MuseCallError.invalid }
        let verdict = isReady ? try gate.audio(event) : .drop
        applyFlush(&actions)
        guard !silent else { return actions }
        switch verdict {
        case .drop: break
        case .hold: try hold(.play(sound), size: sound.count)
        case .play: heardMuse = true; actions.append(.play(sound))
        }
        return actions
    }

    /// Silences Muse at once. Returns the answer to cancel, if Muse is still making one.
    mutating func bargeIn() -> (actions: [Action], cancel: String?) {
        let reply = gate.bargeIn()
        var actions = [Action]()
        applyFlush(&actions)
        return (actions + [.thinking(false)], reply)
    }
    mutating func reopen() -> Bool { gate.reopen() }

    private mutating func applyFlush(_ actions: inout [Action]) {
        let flush = gate.takeFlush()
        if flush.playing { actions.append(.flush) }
        if flush.playing || flush.waiting { clearHeld() }
    }
    private mutating func hold(_ action: Action, size: Int) throws {
        guard heldBytes + size <= Self.maximumHeld else { throw MuseCallError.invalid }
        held.append(action)
        heldBytes += size
    }
    private mutating func clearHeld() { held = []; heldBytes = 0 }

    static func audio(_ event: [String: Any]) throws -> Data? {
        let encoded: String?
        switch event["type"] as? String {
        case "continuous_audio_video.delta":
            guard let delta = event["audio_delta"], !(delta is NSNull) else { return nil }
            guard let delta = delta as? [String: Any] else { throw MuseCallError.invalid }
            if let format = delta["format"] as? [String: Any] {
                guard ["", "audio/pcm"].contains(format["type"] as? String ?? ""), format["rate"] as? Int == sampleRate else { throw MuseCallError.invalid }
            }
            guard delta["num_channels"] as? Int ?? 1 == 1 else { throw MuseCallError.invalid }
            encoded = delta["audio_frames"] as? String
        case "response.output_audio.delta", "response.audio.delta": encoded = event["delta"] as? String
        default: return nil
        }
        guard let encoded, encoded.utf8.count <= (maximumAudio + 2) / 3 * 4, let sound = Data(base64Encoded: encoded),
              sound.count.isMultiple(of: 2), sound.count <= maximumAudio else { throw MuseCallError.invalid }
        return sound
    }
}

/// Notices the user talking over Muse, from how loud the microphone is. Some of Muse's own voice always comes
/// back through it, so this learns how loud that is and waits for something clearly louder that lasts.
struct MuseEar {
    private static let learning = 6, window = 7, needed = 5
    private static let margin = 0.17, step = 0.1, ceiling = 0.75
    private var echo = 0.0, frames = 0
    private var recent = [Bool]()
    private(set) var minimum = 0.33

    /// One 40 ms piece while Muse is talking. True when the user has clearly started to talk.
    mutating func hears(_ level: Double) -> Bool {
        frames += 1
        let isLoud = level > max(minimum, echo + Self.margin)
        echo += (level - echo) * (frames <= Self.learning ? 0.3 : level > echo ? 0.06 : 0.04)
        guard frames > Self.learning else { return false }
        recent = Array((recent + [isLoud]).suffix(Self.window))
        guard recent.count(where: { $0 }) >= Self.needed else { return false }
        recent = []
        return true
    }
    /// Muse stopped talking. What was learned about the echo stays.
    mutating func rest() { recent = [] }
    /// It was a noise, not the user, so be harder to convince.
    mutating func wasWrong() { minimum = min(minimum + Self.step, Self.ceiling) }
}

/// Joins pieces of the stream into one JSON object per line.
struct MuseLines {
    private static let limit = 1024 * 1024
    private var pending = Data()

    mutating func feed(_ data: Data) throws -> [[String: Any]] {
        pending.append(data)
        var found = [[String: Any]](), start = pending.startIndex
        while let end = pending[start...].firstIndex(of: 0x0A) {
            let line = pending[start..<end]
            start = pending.index(after: end)
            guard line.contains(where: { ![0x20, 0x09, 0x0D].contains($0) }) else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw MuseCallError.invalid }
            found.append(object)
        }
        pending = Data(pending[start...])
        guard pending.count <= Self.limit else { throw MuseCallError.invalid }
        return found
    }
}
