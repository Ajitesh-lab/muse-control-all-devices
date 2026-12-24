// Portions translated from the Muse Gadget SDK (linux/src/musegadget/voice_call.py, commit dfff3ea),
// Copyright (c) Meta Platforms, Inc. and affiliates. Licensed under the Apache License, Version 2.0. See NOTICE.

import Foundation

/// One live voice call with the user's own Muse, on its own encrypted connection.
@MainActor final class MuseCall {
    enum End: Equatable { case hungUp, goodbye, lost, refused, wrongChat }

    private static let readyLimit = 25.0, goodbyeLimit = 3.0
    /// Muse normally notices the user within a second.
    private static let noticeLimit = 3.0
    /// A lost network says nothing by itself, so the call asks for a sign of life.
    private static let pulse = 3.0, silenceLimit = 8.0
    private let lease: MuseLease
    private let onAction: @MainActor (MuseCallRules.Action) -> Void
    private let started = Date()
    private let chat: String
    private var rules: MuseCallRules
    private var lines = MuseLines()
    private var socket: URLSessionWebSocketTask?
    private var transport: MuseNoiseTransport?
    private var stream: Int64 = 0
    private var farewell: Int64?
    private var end: End?
    private var isHeld = false
    private var lastSign = Date()
    private var answersPings = false
    private var sending: Task<Void, any Error>?

    var isReady: Bool { rules.isReady && end == nil }

    /// `chat` is the side chat the call happens in.
    init(lease: MuseLease, chat: String, onAction: @escaping @MainActor (MuseCallRules.Action) -> Void) {
        self.lease = lease
        self.chat = chat
        rules = MuseCallRules(callID: UUID().uuidString.lowercased(), chat: chat)
        self.onAction = onAction
    }

    func run() async -> End {
        guard let request = MuseChannel.request(lease.record, computer: lease.computer, token: lease.token, app: "hatch-web") else { return .refused }
        let session = URLSession(configuration: .ephemeral), task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 * 1024 * 1024
        socket = task
        defer { task.cancel(with: .normalClosure, reason: nil); session.finishTasksAndInvalidate(); socket = nil; transport = nil }
        task.resume()
        let watchdog = Task { try await Task.sleep(for: .seconds(Self.readyLimit)); task.cancel() }
        defer { watchdog.cancel() }
        let pulse = Task { [weak self] in await self?.watchPulse(task) }
        defer { pulse.cancel() }
        do {
            let transport = try await MuseChannel.handshake(task)
            self.transport = transport
            if let end { return end }
            let opened = try transport.startStreamRequest(method: "POST", path: "/voice/realtime?call_id=" + rules.callID,
                                                          headers: [MuseHeader(key: "Content-Type", value: "application/x-ndjson; charset=utf-8")])
            stream = opened.streamId
            transmit(opened.frames)
            write(["type": "hatch.voice.call.start", "call_id": rules.callID, "device_id": lease.record.node_id, "thread_id": chat,
                   "call_media_type": "audio", "proactive_greeting_enabled": false])
            write(["type": "hatch.voice.capability.offer", "end_call_stop": 1])
            while true {
                guard let frame = try transport.decryptFrame(try await MuseChannel.receive(task)) else { continue }
                lastSign = Date()
                if frame.streamId == farewell { return end ?? .hungUp }
                guard frame.streamId == stream, end == nil else { continue }
                if try handle(frame) { watchdog.cancel() }
            }
        } catch {
            let status = (task.response as? HTTPURLResponse)?.statusCode
            return end ?? (status == 401 || status == 403 || error as? MuseCallError == .refused ? .refused : .lost)
        }
    }

    /// Ends a call whose network has gone, so `MuseTalk` can say so and reconnect.
    private func watchPulse(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(Self.pulse)) } catch { return }
            // Never judge a server that does not answer pings at all.
            if isReady, answersPings, Date().timeIntervalSince(lastSign) > Self.silenceLimit { task.cancel(); return }
            task.sendPing { [weak self] error in
                guard error == nil else { return }
                Task { @MainActor in self?.answersPings = true; self?.lastSign = Date() }
            }
        }
    }

    /// True once Muse is listening.
    private func handle(_ frame: MuseServiceFrame) throws -> Bool {
        let bytes: Data, ended: Bool
        switch frame.payload {
        case .response(let reply):
            guard (200..<300).contains(reply.status) else { throw reply.status >= 500 ? MuseCallError.dead : .refused }
            (bytes, ended) = (reply.body, reply.endBody)
        case .bodyChunk(let chunk): (bytes, ended) = (chunk.data, chunk.endBody)
        case .reset: throw MuseCallError.dead
        case .request, nil: return false
        }
        for event in try lines.feed(bytes) {
            for action in try rules.receive(event) {
                if case .hold(let held) = action { isHeld = held }
                onAction(action)
                if action == .goodbye { finish(.goodbye); return true }
                if action == .wrongChat { finish(.wrongChat); return true }
            }
        }
        if ended { throw MuseCallError.dead }
        return rules.isReady
    }

    /// Up to 40 ms of sound from the microphone.
    func speak(_ sound: Data) {
        guard isReady, !isHeld, !sound.isEmpty, sound.count <= MuseCallRules.frameBytes else { return }
        write(["type": "input_audio_buffer.append", "audio": sound.base64EncodedString(), "send_timestamp_ms": Int(Date().timeIntervalSince1970 * 1000)])
    }

    /// The user is talking over Muse. Calls `falseAlarm` if Muse then hears nobody.
    /// Meta's SDK also sends `response.cancel` here. That cancels the work behind the answer too, so a guess, a question
    /// or a cough would end the task Muse was busy with. Muse hears the user itself and stops if they ask it to.
    func interrupt(falseAlarm: @escaping @MainActor () -> Void) {
        guard isReady else { return }
        rules.bargeIn().forEach(onAction)
        Task {
            try? await Task.sleep(for: .seconds(Self.noticeLimit))
            if end == nil, rules.reopen() { falseAlarm() }
        }
    }

    func hangUp() { finish(.hungUp) }

    /// Tells Muse the call is over, so it does not stay open there.
    private func finish(_ reason: End) {
        guard end == nil else { return }
        end = reason
        guard let socket, let transport, stream != 0 else { self.socket?.cancel(); return }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let body: [String: Any] = ["call_id": rules.callID, "thread_id": chat, "call_started_at": format.string(from: started), "call_ended_at": format.string(from: max(Date(), started + 0.001))]
        if let data = try? JSONSerialization.data(withJSONObject: body),
           let request = try? transport.encryptHttpRequest(method: "POST", path: "/voice/end-call", body: data, headers: [MuseHeader(key: "Content-Type", value: "application/json")]) {
            farewell = request.streamId
            transmit(request.frames)
            if let last = try? transport.encryptBodyChunk(streamId: stream, data: Data(), endBody: true) { transmit(last) }
        }
        Task { try? await Task.sleep(for: .seconds(Self.goodbyeLimit)); socket.cancel() }
    }

    private func write(_ event: [String: Any]) {
        guard let transport, var data = try? JSONSerialization.data(withJSONObject: event) else { return }
        data.append(0x0A)
        guard let frames = try? transport.encryptBodyChunk(streamId: stream, data: data) else { socket?.cancel(); return }
        transmit(frames)
    }

    /// Encrypted frames carry a counter, so they leave in the order they were made.
    private func transmit(_ frames: [Data]) {
        guard let socket else { return }
        let previous = sending
        sending = Task { @MainActor in
            try await previous?.value
            do { for frame in frames { try await socket.send(.data(frame)) } } catch { socket.cancel(); throw error }
        }
    }
}
