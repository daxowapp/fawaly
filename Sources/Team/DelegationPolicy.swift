import Foundation

struct DelegationPolicy: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable { case general, code, research, review, design
        /// The kinds with an order of workers. Design work belongs to one person.
        static let ordered: [Kind] = [.general, .code, .research, .review]
    }
    var timeoutSeconds = 900
    /// Only assigned workers may appear here. An empty order uses the saved team order.
    var orders: [String: [EngineAgent]] = [:]
    /// The user wants one worker at a time. Otherwise the primary may split work that
    /// divides well between several. Nil in rules saved before the choice existed.
    var oneAtATime: Bool?

    func validate(team: TeamSettings?) throws {
        guard (1...3600).contains(timeoutSeconds), orders.allSatisfy({ key, order in
            Kind(rawValue: key).map(Kind.ordered.contains) == true && Set(order).count == order.count && order.allSatisfy { team?.workers.contains($0) == true }
        }) else { throw FawalyError.invalid("Choose a timeout from 1 to 3600 seconds and an order of assigned workers.") }
    }

    func workers(kind: String?, team: TeamSettings) -> [EngineAgent] {
        let kind = kind.flatMap(Kind.init) ?? .general
        if kind == .design, let designer = team.designer { return [designer] }
        return following(team).orders[(kind == .design ? .general : kind).rawValue] ?? team.workers
    }

    /// The team with one of its workers earlier or later, and the orders that go with it.
    func moving(_ worker: EngineAgent, by offset: Int, in team: TeamSettings) -> (policy: DelegationPolicy, team: TeamSettings) {
        var order = workers(kind: nil, team: team)
        guard let index = order.firstIndex(of: worker), order.indices.contains(index + offset) else { return (self, team) }
        order.swapAt(index, index + offset)
        var policy = self, team = team
        team.workers = order
        if policy.orders[Kind.general.rawValue] != nil { policy.orders[Kind.general.rawValue] = order }
        return (policy, team)
    }

    /// Saved orders outlive a team edit. Workers who left the team are dropped, and a
    /// worker who joined goes last, because the rules page can only reorder.
    func following(_ team: TeamSettings) -> DelegationPolicy {
        var policy = self
        policy.orders = orders.compactMapValues { order in
            let kept = order.filter(team.workers.contains)
            return kept.isEmpty ? nil : kept + team.workers.filter { !kept.contains($0) }
        }
        return policy
    }
}
