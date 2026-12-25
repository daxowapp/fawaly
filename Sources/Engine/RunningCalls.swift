import Foundation

/// Team work that outlives the call that started it, for programs that stop waiting for a
/// tool sooner than a worker finishes.
final class RunningCalls: @unchecked Sendable {
    private struct Call { var task: Task<Void, Never>?, outcome: Result<Data, Error>? }
    static let most = 8
    private let lock = NSLock()
    private var calls: [UUID: Call] = [:]

    func start(_ work: @escaping @Sendable () async throws -> Data) throws -> UUID {
        lock.lock(); defer { lock.unlock() }
        guard calls.values.filter({ $0.outcome == nil }).count < Self.most else { throw FawalyError.invalid("The team already has \(Self.most) calls under way. Wait for one of them first.") }
        let id = UUID()
        calls[id] = Call()
        calls[id]?.task = Task { [weak self] in
            let outcome: Result<Data, Error>
            do { outcome = .success(try await work()) } catch { outcome = .failure(error) }
            self?.finish(id, outcome)
        }
        return id
    }

    /// Nil when the work goes on past that time. An answer is given out once.
    func answer(_ id: UUID, within patience: Duration) async throws -> Data? {
        let deadline = ContinuousClock.now.advanced(by: patience)
        repeat {
            if let outcome = try take(id) { return try outcome.get() }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return nil
    }

    func cancelAll() {
        lock.lock(); defer { lock.unlock() }
        calls.values.forEach { $0.task?.cancel() }
    }

    private func finish(_ id: UUID, _ outcome: Result<Data, Error>) { lock.lock(); calls[id]?.outcome = outcome; lock.unlock() }

    private func take(_ id: UUID) throws -> Result<Data, Error>? {
        lock.lock(); defer { lock.unlock() }
        guard let call = calls[id] else { throw FawalyError.invalid("No call with this callId is under way. Its answer may have been read already.") }
        if call.outcome != nil { calls[id] = nil }
        return call.outcome
    }
}
