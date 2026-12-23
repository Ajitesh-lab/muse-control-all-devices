// Portions translated from the Muse Gadget SDK (linux/src/musegadget/link_client.py, commit 6a1630e),
// Copyright (c) Meta Platforms, Inc. and affiliates. Licensed under the Apache License, Version 2.0.
// Adapted from MuseDive for iPhone (Copyright 2026 notef, Apache-2.0). See NOTICE.

import Foundation

/// What a device tells Muse about itself.
struct MuseProfile {
    let displayName: String
    let modelID: String
    let commands: @MainActor () -> [String: Any]
    let guide: String
    /// The command that reads the screen, named when a result was too large to send.
    let screenCommand: String
    /// What the hardware is, in plain ASCII. The display name when empty.
    var modelName = ""
}

/// One encrypted connection to the user's Muse computer.
@MainActor final class MuseChannel {
    enum Outcome: Equatable { case closed(String), signInRejected, refused, unlinked, down }
    typealias Handler = @MainActor (_ command: String, _ params: [String: Any]) async -> [String: Any]

    private let profile: MuseProfile
    private let computer: String
    private let token: String
    private let record: MusePairingRecord
    private let onReady: @MainActor () -> Void
    private let onCommand: Handler
    private var socket: URLSessionWebSocketTask?
    private var transport: MuseNoiseTransport?
    private var decoder = MuseControlDecoder()
    private var stream: Int64 = 0
    private var registration = ""
    private var ping: Task<Void, Never>?

    init(profile: MuseProfile, computer: String, token: String, record: MusePairingRecord,
         onReady: @escaping @MainActor () -> Void, onCommand: @escaping Handler) {
        self.profile = profile; self.computer = computer; self.token = token; self.record = record
        self.onReady = onReady; self.onCommand = onCommand
    }

    func close() {
        ping?.cancel(); ping = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil; transport = nil; registered = false
        waiting.keys.forEach { finish($0, nil) }
    }

    func run() async -> Outcome {
        guard let request = Self.request(record, computer: computer, token: token) else { return .closed("invalid address") }
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 * 1024 * 1024
        socket = task
        defer { close(); session.finishTasksAndInvalidate() }
        task.resume()
        // A stalled handshake would otherwise wait forever.
        let watchdog = Task { try await Task.sleep(for: .seconds(25)); task.cancel() }
        defer { watchdog.cancel() }
        do {
            transport = try await Self.handshake(task)
            try await register(task)
        } catch {
            switch (task.response as? HTTPURLResponse)?.statusCode {
            case 401: return .signInRejected
            case 403: return .refused
            // Meta answers, but the user's Muse computer behind it does not.
            case let status? where status >= 500: return .down
            default: return .closed("could not connect")
            }
        }
        keepAlive(task)
        do {
            while !Task.isCancelled {
                let raw = try await Self.receive(task)
                guard let frame = try transport?.decryptFrame(raw) else { continue }
                if frame.streamId != stream { answer(frame); continue }
                if let outcome = try handle(frame, ready: watchdog.cancel) { return outcome }
            }
            return .closed("stopped")
        } catch { return .closed("connection lost") }
    }

    /// `app` names the kind of connection. Voice calls have their own.
    static func request(_ record: MusePairingRecord, computer: String, token: String, app: String? = nil) -> URLRequest? {
        var address = URLComponents()
        address.scheme = "wss"
        address.host = MuseServerHosts.noiseHost(record.noise_host)
        address.path = "/v1/noise"
        address.queryItems = [URLQueryItem(name: "vm_id", value: computer)] + (app.map { [URLQueryItem(name: "app_id", value: $0)] } ?? [])
        guard let url = address.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(MuseAPI.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func handshake(_ task: URLSessionWebSocketTask) async throws -> MuseNoiseTransport {
        let initiator = MuseNoiseXXInitiator()
        try initiator.initialize()
        try await task.send(.data(try initiator.writeMessage1()))
        _ = try initiator.readMessage2(try await Self.receive(task))
        try await task.send(.data(try initiator.writeMessage3()))
        let keys = try initiator.split()
        return MuseNoiseTransport(send: keys.send, recv: keys.recv)
    }

    private func register(_ task: URLSessionWebSocketTask) async throws {
        guard let transport else { throw MuseNoiseError.protocolError("not connected") }
        let opened = try transport.startStreamRequest(method: "POST", path: "/api/gadget/control", service: .gadget)
        stream = opened.streamId
        for frame in opened.frames { try await task.send(.data(frame)) }
        registration = UUID().uuidString.lowercased()
        try await send(["type": "req", "id": registration, "method": "link.register", "params": [
            "node_id": record.node_id, "display_name": profile.displayName,
            "platform": "linux", "version": "1.0.0", "device_family": "gadget",
            "model_id": profile.modelID, "metadata": ["model_name": profile.modelName.isEmpty ? profile.displayName : profile.modelName],
            "is_wakeup_supported": false, "commands_v2": profile.commands(),
        ] as [String: Any]])
    }

    private func keepAlive(_ task: URLSessionWebSocketTask) {
        ping = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                // A dead network can leave a socket open. Without an answer, reconnect.
                let deadline = Task { try await Task.sleep(for: .seconds(10)); task.cancel() }
                task.sendPing { error in
                    deadline.cancel()
                    if error != nil { task.cancel() }
                }
            }
        }
    }

    private func handle(_ frame: MuseServiceFrame, ready: () -> Void) throws -> Outcome? {
        let bytes: Data, ended: Bool
        switch frame.payload {
        case .reset: return .closed("reset by Muse")
        case .response(let reply):
            guard (200..<300).contains(reply.status) else {
                return reply.status == 401 ? .signInRejected : reply.status == 403 ? .refused : .closed("HTTP \(reply.status)")
            }
            (bytes, ended) = (reply.body, reply.endBody)
        case .bodyChunk(let chunk): (bytes, ended) = (chunk.data, chunk.endBody)
        case .request, nil: return nil
        }
        for message in try decoder.feed(bytes) {
            if message["id"] as? String == registration, message["method"] == nil {
                guard message["error"] == nil, message["ok"] as? Bool != false else { return .refused }
                registered = true
                ready(); onReady()
            } else if let event = message["event"] as? String, ["link.unpaired", "node.unpaired"].contains(event) {
                return .unlinked
            } else if message["method"] as? String == "link.invoke" { invoke(message) }
        }
        return ended ? .closed("ended by Muse") : nil
    }

    private func invoke(_ message: [String: Any]) {
        guard let id = message["id"] as? String, !id.isEmpty else { return }
        let command = message["command"] as? String ?? ""
        let params = MuseReply(message["params"] as? [String: Any] ?? [:])
        // Starts now, so commands queue in the order Muse sent them.
        Task.immediate {
            var reply = command == "device.guide"
                ? ["ok": true, "payload": ["format": "markdown", "guide": profile.guide]]
                : await onCommand(command, params.body)
            reply["method"] = "link.result"
            reply["id"] = id
            do { try await send(reply) }
            catch MuseNoiseError.payloadTooLarge {
                // Say so, rather than leave Muse waiting and repeating the action.
                try? await send(["method": "link.result", "id": id, "ok": false,
                                 "error": "The action finished, but the result was too large. Use \(profile.screenCommand) with include_image=false."])
            } catch { socket?.cancel() }
        }
    }

    /// Finds the side chat for Skydive, and starts it when there is none yet. Nil when Muse did not confirm one.
    func sideChat() async -> String? {
        for attempt in 0..<MuseSideChat.attempts {
            let chat = MuseSideChat.id(for: computer, attempt: attempt)
            switch await post("/chat/subscribe", ["session_id": chat], isLookup: true) {
            case let status? where (200..<300).contains(status): return chat
            case 404: break
            default: return nil
            }
            if await say(MuseSideChat.opening, in: chat) { return chat }
            // Muse may not bring back a chat the user deleted, so the next one gets a new name.
        }
        return nil
    }

    /// Posts a message in one of the user's own Muse chats, as if they had written it. True once Muse has accepted it.
    func say(_ message: String, in chat: String) async -> Bool {
        let status = await post("/chat/stream", ["message": message, "output_modality": "text", "device_id": record.node_id, "session_id": chat])
        return status.map((200..<300).contains) ?? false
    }

    /// The status Muse answers with, or nil without an answer. A lookup is closed as soon as Muse has answered.
    private func post(_ path: String, _ message: [String: Any], isLookup: Bool = false) async -> Int? {
        guard registered, let socket, let transport,
              let body = try? JSONSerialization.data(withJSONObject: message),
              let request = try? transport.encryptHttpRequest(method: "POST", path: path, body: body, headers: [
                  MuseHeader(key: "Content-Type", value: "application/json"), MuseHeader(key: "x-request-id", value: UUID().uuidString.lowercased()),
                  MuseHeader(key: "x-app-id", value: "musegadget"),
              ] + (isLookup ? [MuseHeader(key: "Accept", value: "application/x-ndjson")] : [])) else { return nil }
        let sent = transmit(request.frames, over: socket)
        let status = await withCheckedContinuation { continuation in
            waiting[request.streamId] = continuation
            Task { @MainActor in
                do { try await sent.value } catch { finish(request.streamId, nil) }
                try? await Task.sleep(for: .seconds(20))
                finish(request.streamId, nil)
            }
        }
        if isLookup, status != 404, self.socket === socket, let frames = try? transport.encryptReset(streamId: request.streamId) {
            _ = transmit(frames, over: socket)
        }
        return status
    }
    private var waiting: [Int64: CheckedContinuation<Int?, Never>] = [:]
    private var registered = false

    private func answer(_ frame: MuseServiceFrame) {
        switch frame.payload {
        case .response(let reply): finish(frame.streamId, Int(reply.status))
        case .reset: finish(frame.streamId, nil)
        default: break
        }
    }
    private func finish(_ stream: Int64, _ status: Int?) { waiting.removeValue(forKey: stream)?.resume(returning: status) }

    /// Encrypted frames carry a counter, so another message must not slip in between.
    private func transmit(_ frames: [Data], over socket: URLSessionWebSocketTask) -> Task<Void, any Error> {
        let previous = sending
        let work = Task { @MainActor in
            try? await previous?.value
            for frame in frames { try await socket.send(.data(frame)) }
        }
        sending = work
        return work
    }

    private func send(_ message: [String: Any]) async throws {
        guard let socket, let transport else { throw MuseNoiseError.protocolError("not connected") }
        let body = try MuseControlFraming.encode(message)
        guard body.count <= MuseControlFraming.maxControlMessageBytes else { throw MuseNoiseError.payloadTooLarge(body.count) }
        let frames = try transport.encryptBodyChunk(streamId: stream, data: body, service: .gadget, endBody: false)
        try await transmit(frames, over: socket).value
    }
    private var sending: Task<Void, any Error>?

    static func receive(_ task: URLSessionWebSocketTask) async throws -> Data {
        while true { if case .data(let data) = try await task.receive() { return data } }
    }
}
