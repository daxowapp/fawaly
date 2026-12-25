import Foundation

struct TeamSettings: Codable, Equatable, Sendable {
    var primary = EngineAgent.codex
    var advisor: EngineAgent? = .claude
    var workers: [EngineAgent] = []
    /// The UI/UX specialist who gets every interface part. It may hold another role as
    /// well, but it is never the primary. Nil in teams saved before the role existed.
    var designer: EngineAgent?

    var supporters: [EngineAgent] {
        EngineAgent.allCases.filter { $0 == advisor || $0 == designer || workers.contains($0) }
    }
    /// Everyone who can be given a task, each once.
    var taskTakers: [EngineAgent] { workers + (designer.map { workers.contains($0) ? [] : [$0] } ?? []) }

    func validate() throws {
        guard EngineAgent.primaryAgents.contains(primary), advisor != primary, designer != primary, !workers.contains(primary),
              advisor.map({ !workers.contains($0) }) ?? true,
              Set(workers).count == workers.count else {
            throw FawalyError.invalid("Choose a different agent for each team role.")
        }
    }

    /// A role filled from the team screen. The primary is chosen in setup, which connects it.
    enum Role: Sendable { case advisor, designer, worker }

    /// Who could take this role as the team is now, in the given order.
    func candidates(for role: Role, from agents: [EngineAgent]) -> [EngineAgent] {
        agents.filter { agent in
            guard agent != primary else { return false }
            return switch role {
            case .advisor: agent != advisor
            case .designer: agent != designer
            case .worker: agent != advisor && !workers.contains(agent)
            }
        }
    }

    mutating func assign(_ agent: EngineAgent, to role: Role) {
        switch role {
        case .advisor: advisor = agent; workers.removeAll { $0 == agent }
        case .designer: designer = agent
        case .worker: if !workers.contains(agent) { workers.append(agent) }
        }
    }

    mutating func remove(_ agent: EngineAgent, from role: Role) {
        switch role {
        case .advisor: if advisor == agent { advisor = nil }
        case .designer: if designer == agent { designer = nil }
        case .worker: workers.removeAll { $0 == agent }
        }
    }

    mutating func choosePrimary(_ agent: EngineAgent) {
        primary = agent
        workers.removeAll { $0 == agent }
        if advisor == agent { advisor = EngineAgent.allCases.first { $0 != agent } }
        workers.removeAll { $0 == advisor }
        if designer == agent { designer = nil }
    }
}
