import Foundation

/// Which longer tasks to stop.
enum MuseJobPick: Equatable, Sendable { case one(Int), all }

/// JSON built by one task and handed to the next, never shared.
struct MuseReply: @unchecked Sendable {
    let body: [String: Any]
    init(_ body: [String: Any]) { self.body = body }
}

/// Longer tasks that the device works through by itself. Muse is free to talk meanwhile, and an answer that
/// Muse breaks off cannot take the task down with it. They run one after another, because there is one pair of hands.
@MainActor final class MuseJobs<Request: Equatable & Sendable> {
    enum State: String { case waiting, running, done, stopped, cancelled }
    struct Job {
        let id: Int
        let steps: [Request]
        var state = State.waiting
        var completed = 0
        var reason = ""
        /// Muse has been told how it ended.
        var isReported = false
        var isOpen: Bool { state == .waiting || state == .running }

        var payload: [String: Any] {
            var payload: [String: Any] = ["job": id, "state": state.rawValue, "completed": completed, "total": steps.count]
            if state == .stopped {
                payload["stopped_at"] = completed + 1
                payload["reason"] = reason
                payload["note"] = "Only the first \(completed) steps were done. Do not repeat them. Look at the screen, then continue."
            }
            return payload
        }
    }

    private static var maximumOpen: Int { 5 }
    private static var maximumKept: Int { 20 }
    private let run: @MainActor (_ step: Request, _ isFirst: Bool) async throws -> Void
    private let explain: @MainActor (any Error) -> String
    private var list = [Job]()
    private var lastID = 0
    private var worker: Task<Void, Never>?
    private var step: Task<Void, any Error>?
    /// Called whenever a task starts, moves on or ends.
    var onChange: ((Job) -> Void)?

    init(run: @escaping @MainActor (_ step: Request, _ isFirst: Bool) async throws -> Void, explain: @escaping @MainActor (any Error) -> String) {
        self.run = run
        self.explain = explain
    }

    var open: [Job] { list.filter(\.isOpen) }

    func start(_ steps: [Request]) throws -> [String: Any] {
        // Muse may ask again when it did not see the first answer.
        if let same = open.first(where: { $0.steps == steps }) { return same.payload.merging(["already_running": true]) { $1 } }
        guard open.count < Self.maximumOpen else { throw MuseFailure("\(Self.maximumOpen) tasks are already waiting. Let one finish first.") }
        lastID += 1
        let job = Job(id: lastID, steps: steps)
        list = Array((list + [job]).suffix(Self.maximumKept))
        if worker == nil { worker = Task { await work() } }
        onChange?(job)
        return job.payload
    }

    func cancel(_ pick: MuseJobPick) throws {
        if case .one(let id) = pick, !open.contains(where: { $0.id == id }) { throw MuseFailure("There is no unfinished task \(id).") }
        for job in open where pick == .all || pick == .one(job.id) {
            if job.state == .running { step?.cancel() }
            change(job.id) { $0.state = .cancelled }
        }
    }

    /// Tasks still going, and those that ended since Muse was last told.
    func news() -> [[String: Any]] {
        let fresh = list.filter { $0.isOpen || !$0.isReported }
        list = list.map { job in
            var job = job
            if !job.isOpen { job.isReported = true }
            return job
        }
        return fresh.map(\.payload)
    }

    /// Tells Muse, along with any answer, how its longer tasks are going.
    func addingNews(to reply: [String: Any]) -> [String: Any] {
        guard var payload = reply["payload"] as? [String: Any] else { return reply }
        let news = news()
        guard !news.isEmpty else { return reply }
        payload["tasks"] = news
        return reply.merging(["payload": payload]) { $1 }
    }

    /// Returns early once everything has finished.
    func wait(_ seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !open.isEmpty, Date() < deadline, !Task.isCancelled { try? await Task.sleep(for: .seconds(0.05)) }
    }

    private func change(_ id: Int, _ edit: (inout Job) -> Void) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[index])
        onChange?(list[index])
    }

    private func work() async {
        while let job = list.first(where: { $0.state == .waiting }) { await carryOut(job) }
        worker = nil
    }

    private func carryOut(_ job: Job) async {
        func isRunning() -> Bool { list.contains { $0.id == job.id && $0.state == .running } }
        change(job.id) { $0.state = .running }
        for (index, request) in job.steps.enumerated() {
            guard isRunning() else { return }
            let next = Task { try await run(request, index == 0) }
            step = next
            do { try await next.value } catch {
                guard isRunning() else { return }
                return change(job.id) { $0.state = .stopped; $0.reason = explain(error) }
            }
            guard isRunning() else { return }
            change(job.id) { $0.completed = index + 1 }
        }
        change(job.id) { $0.state = .done }
    }
}
