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

    mutating func choosePrimary(_ agent: EngineAgent) {
        primary = agent
        workers.removeAll { $0 == agent }
        if advisor == agent { advisor = EngineAgent.allCases.first { $0 != agent } }
        workers.removeAll { $0 == advisor }
        if designer == agent { designer = nil }
    }
}
