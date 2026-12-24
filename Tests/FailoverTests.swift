import Foundation
import Testing
@testable import FawalyApp

private struct LimitFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-limit-" + UUID().uuidString).resolvingSymlinksInPath()
    var configuration: EngineConfiguration { .init(root: root) }
    static let refusal = WorkerProcess.stoppedPrefix + "You've reached your 5-hour usage limit. Your quota will reset when the current 5-hour window ends."

    init(workers: [EngineAgent], designer: EngineAgent? = nil) throws {
        try Paths.ensurePrivateDirectory(root)
        var state = WorkshopState()
        state.team = TeamSettings(primary: .claude, advisor: nil, workers: workers, designer: designer)
        try WorkshopStore(root: root).save(state)
    }
    func bridge(limited: Set<EngineAgent>) -> EngineBridge {
        EngineBridge(configuration: configuration, client: .claude, worker: { agent, prompt, _, _ in
            if limited.contains(agent) { throw FawalyError.invalid(Self.refusal) }
            return agent.rawValue + "|" + prompt
        }, ready: { _ in true })
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func aSpentPlanHandsItsWorkToTheNextWorker() async throws {
    let fixture = try LimitFixture(workers: [.kimi, .codex]); defer { fixture.remove() }
    let bridge = fixture.bridge(limited: [.kimi])
    #expect(try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil).finalMessage.hasPrefix("codex|x\n\nAnother worker started this task"))
    #expect(try bridge.standing(.kimi, WorkshopStore(root: fixture.root).load()) == .resting)
    #expect(try bridge.status().providers[EngineAgent.kimi.providerID]?.status == "resting")
    let tried = try TeamJobLog(root: fixture.root).recent().filter { $0.worker == .kimi }
    #expect(tried.count == 1 && tried.first?.failed == true, "the refused try stays visible")
    #expect(try await bridge.delegate(brief: "y", cwd: nil, provider: nil, timeout: nil).finalMessage == "codex|y")
    #expect(try TeamJobLog(root: fixture.root).recent().filter { $0.worker == .kimi }.count == 1, "it is not asked again at once")
    // Asked by name it gets a try, and one answer ends the pause.
    _ = try await fixture.bridge(limited: []).delegate(brief: "z", cwd: nil, provider: EngineAgent.kimi.providerID, timeout: nil)
    #expect(fixture.configuration.lastCooldown(.kimi) == nil)
}

@Test func aTeamWithNoPlanLeftSaysSoInsteadOfBlamingTheSignIn() async throws {
    let fixture = try LimitFixture(workers: [.kimi]); defer { fixture.remove() }
    for _ in 0..<2 {
        do {
            _ = try await fixture.bridge(limited: [.kimi]).delegate(brief: "x", cwd: nil, provider: nil, timeout: nil)
            Issue.record("a spent plan cannot finish a task")
        } catch { #expect(error.localizedDescription.contains("sign-ins are fine") && error.localizedDescription.contains("Kimi")) }
    }
    let now = Date()
    #expect(fixture.configuration.cooldown(.kimi, now: now) != nil)
    #expect(fixture.configuration.cooldown(.kimi, now: now.addingTimeInterval(1_801)) == nil, "it is tried again after the pause")
}

@Test func aSpentDesignAdvisorIsNotReplacedInSilence() async throws {
    let fixture = try LimitFixture(workers: [.codex], designer: .kimi); defer { fixture.remove() }
    let bridge = fixture.bridge(limited: [.kimi])
    do {
        _ = try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil, kind: "design")
        Issue.record("design work must wait for its advisor")
    } catch { #expect(error.localizedDescription.contains("design part is waiting")) }
    #expect(bridge.designerProblem(arabic: true)?.contains("حد اشتراك Kimi") == true)
}

@Test func onlyAUsedUpPlanCountsAsOne() async throws {
    #expect(PlanLimit.names("Claude usage limit reached. Your limit will reset at 3am"))
    #expect(PlanLimit.names("You have reached the quota limit for this model."))
    #expect(Cooldown.after("code 429, status: RESOURCE_EXHAUSTED", subscription: true).reason == .rate)
    for other in ["The worker exceeded its time limit.", "The worker exceeded its output limit.", "Not logged in", "429 Too Many Requests"] { #expect(!PlanLimit.names(other), "\(other)") }
    let said = WorkshopCopy.report(LimitFixture.refusal, arabic: true)
    #expect(said.contains("حد الاشتراك خلص") && said.contains("5-hour"))
}
