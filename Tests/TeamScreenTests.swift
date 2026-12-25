import Foundation
import Testing
@testable import FawalyApp

private func screenRoot() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("team-screen-" + UUID().uuidString) }

@Test func aRoleIsFilledAndEmptiedWithoutBreakingTheTeam() throws {
    var team = TeamSettings(primary: .claude, advisor: .kimi, workers: [.minimax, .zai])
    let everyone: [EngineAgent] = [.codex, .claude, .kimi, .gemini, .zai, .minimax]
    #expect(team.candidates(for: .designer, from: everyone) == [.codex, .kimi, .gemini, .zai, .minimax], "the design advisor may hold another role")
    #expect(team.candidates(for: .worker, from: everyone) == [.codex, .gemini])
    #expect(team.candidates(for: .advisor, from: everyone) == [.codex, .gemini, .zai, .minimax])

    team.assign(.gemini, to: .designer)
    team.assign(.zai, to: .advisor)
    team.assign(.kimi, to: .worker)
    team.assign(.kimi, to: .worker)
    try team.validate()
    #expect(team == TeamSettings(primary: .claude, advisor: .zai, workers: [.minimax, .kimi], designer: .gemini))

    team.remove(.gemini, from: .worker)
    #expect(team.designer == .gemini, "only the role it is removed from changes")
    team.remove(.gemini, from: .designer)
    team.remove(.zai, from: .advisor)
    team.remove(.minimax, from: .worker)
    #expect(team == TeamSettings(primary: .claude, advisor: nil, workers: [.kimi]))
}

@Test func movingAWorkerChangesTheOrderWorkIsHandedOutIn() {
    let team = TeamSettings(primary: .claude, advisor: nil, workers: [.minimax, .deepseek, .zai])
    let plain = DelegationPolicy().moving(.zai, by: -1, in: team)
    #expect(plain.team.workers == [.minimax, .zai, .deepseek])
    #expect(plain.policy == DelegationPolicy())

    var policy = DelegationPolicy()
    policy.orders = ["general": [.zai, .minimax, .deepseek], "code": [.deepseek, .zai, .minimax]]
    let moved = policy.moving(.zai, by: 1, in: team)
    #expect(moved.policy.workers(kind: nil, team: moved.team) == [.minimax, .zai, .deepseek])
    #expect(moved.policy.workers(kind: "code", team: moved.team) == [.deepseek, .zai, .minimax], "an order the user made for code stays")
    #expect(policy.moving(.zai, by: -1, in: team).team == team, "the first cannot go earlier")
    #expect(policy.moving(.kimi, by: 1, in: team).team == team)
}

@Test @MainActor func theTeamScreenSavesARoleWithoutSetup() throws {
    let root = screenRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var state = WorkshopState()
    state.onboardingVersion = 2
    state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.minimax, .zai])
    state.advisors.mode = .off
    state.delegationPolicy = DelegationPolicy()
    state.delegationPolicy?.orders = ["general": [.zai, .minimax]]
    try WorkshopStore(root: root).save(state)
    let model = AppModel(root: root)
    #expect(model.selectableAssistants.contains(.gemini))

    model.assign(.deepseek, to: .designer)
    model.assign(.deepseek, to: .worker)
    model.assign(.openrouter, to: .advisor)
    model.moveWorker(.deepseek, by: -1)
    let saved = try WorkshopStore(root: root).load()
    #expect(saved.team?.designer == .deepseek)
    #expect(saved.team?.advisor == .openrouter)
    #expect(saved.advisors.mode == .important, "an advisor just chosen is asked")
    #expect(saved.team?.workers == [.zai, .deepseek, .minimax])
    #expect(saved.delegationPolicy?.orders["general"] == [.zai, .deepseek, .minimax])
    #expect(model.crew.map(\.place) == [1, 2, 3])
    #expect(model.setup.team == saved.team)
    #expect(!model.showOnboarding)

    model.remove(.openrouter, from: .advisor)
    #expect(try WorkshopStore(root: root).load().advisors.mode == .off)
}

@Test func movingToTheSubscriptionNeverReusesThePayPerUseKey() throws {
    for agent in [EngineAgent.zai, .minimax] {
        let paid = try #require(APIAssistant.suggested(agent).billed(byPlan: false)), plan = try #require(paid.billed(byPlan: true))
        #expect(!paid.usesPlan && plan.usesPlan)
        try plan.validate()
        #expect(!plan.canUseKey(of: paid), "\(agent.label) bills by the kind of key")
        #expect(!paid.canUseKey(of: plan))
        #expect(plan.canUseKey(of: plan) && plan.canUseKey(of: nil))
        #expect(try APIAssistantKeychain.carried(from: paid, to: plan, allowInteraction: false).isEmpty)
        #expect(TeamIssue(problem: .paidUse, agent: agent).offersPlan && TeamIssue(problem: .planAvailable, agent: agent).offersPlan)
        #expect(!TeamIssue(problem: .limitReached, agent: agent).offersPlan)
    }
    #expect(!TeamIssue(problem: .paidUse, agent: .deepseek).offersPlan, "DeepSeek has no plan to move to")
}
