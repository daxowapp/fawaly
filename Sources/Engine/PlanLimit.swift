import Foundation

/// A subscription that has no use left for now. The service says so only when a task
/// fails, so the last such answer is kept until one succeeds.
struct PlanLimit: Codable, Equatable, Sendable {
    /// Services rarely say when a plan renews, so the assistant gets another try this
    /// long after it last refused. A task given to it by name does not wait.
    static let pause: TimeInterval = 1_800
    var refused = Date()
    var retry: Date { refused.addingTimeInterval(Self.pause) }

    /// Whether a service's failure means the plan is used up, not that something broke.
    static func names(_ message: String) -> Bool {
        ["usage limit", "hour limit", "weekly limit", "hit your limit", "limit will reset", "quota will reset", "quota exceeded", "exceeded your current quota", "quota reached"]
            .contains { message.localizedCaseInsensitiveContains($0) }
    }
}

extension EngineConfiguration {
    private func planLimitFile(_ agent: EngineAgent) -> URL { root.appendingPathComponent("plan-limits/" + agent.rawValue + ".json") }

    /// The last refusal, until a task succeeds.
    func lastPlanLimit(_ agent: EngineAgent) -> PlanLimit? {
        (try? Data(contentsOf: planLimitFile(agent))).flatMap { try? JSONDecoder().decode(PlanLimit.self, from: $0) }
    }

    /// Set while work should go to another assistant.
    func planLimit(_ agent: EngineAgent, now: Date = Date()) -> PlanLimit? {
        lastPlanLimit(agent).flatMap { $0.retry > now && $0.refused <= now ? $0 : nil }
    }

    /// Runs one request and remembers whether the plan had room for it.
    func notingPlanLimit<T>(_ agent: EngineAgent, _ request: () async throws -> T) async throws -> T {
        let file = planLimitFile(agent)
        do {
            let answer = try await request()
            try? FileManager.default.removeItem(at: file)
            return answer
        } catch {
            if billingLabel(agent) == "subscription", PlanLimit.names(error.localizedDescription) {
                // Without this record the assistant is only tried once more than needed.
                try? Paths.ensurePrivateDirectory(file.deletingLastPathComponent())
                try? JSONEncoder().encode(PlanLimit()).write(to: file, options: .atomic)
            }
            throw error
        }
    }
}
