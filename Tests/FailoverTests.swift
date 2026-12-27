import Foundation
import os
import SQLite3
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

/// A plan with its week used up for five more days.
private func spentWeek(_ used: Int = 100, resets: Date) -> PlanLimits {
    PlanLimits(windows: [.init(minutes: 300, used: 0, resets: Date() + 3_600), .init(minutes: 10_080, used: used, resets: resets)])
}

@Test func aUsedUpWeekRestsUntilTheProviderSaysItStartsOver() async throws {
    let fixture = try LimitFixture(workers: [.minimax, .kimi]); defer { fixture.remove() }
    let resets = Date() + 5 * 86_400, configuration = fixture.configuration
    try APIAssistantStore(root: fixture.root).save(.suggested(.minimax))
    let bridge = EngineBridge(configuration: configuration, client: .claude, worker: { agent, _, _, _ in
        if agent == .minimax { throw FawalyError.invalid(LimitFixture.refusal) }
        return agent.rawValue
    }, ready: { _ in true }, limits: { $0 == .minimax ? spentWeek(resets: resets) : nil })
    #expect(try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil).finalMessage == "kimi")
    #expect(configuration.cooldown(.minimax, now: Date() + 4 * 86_400)?.stated == true, "half an hour later it would be asked in vain")
}

@Test func aPlanSeenAsUsedUpGetsNoTaskAtAll() async throws {
    let fixture = try LimitFixture(workers: [.minimax, .kimi]); defer { fixture.remove() }
    let configuration = fixture.configuration, resets = Date() + 5 * 86_400
    try APIAssistantStore(root: fixture.root).save(.suggested(.minimax))
    configuration.noteLimits(.minimax, spentWeek(resets: resets))
    #expect(try await fixture.bridge(limited: [.minimax]).delegate(brief: "x", cwd: nil, provider: nil, timeout: nil).finalMessage == "kimi|x")
    #expect(try TeamJobLog(root: fixture.root).recent().map(\.worker) == [.kimi], "it was not tried first")
    let rest = try #require(configuration.cooldown(.minimax))
    #expect(abs(rest.until.timeIntervalSince(resets)) < 1)
    let member = CrewMember.member(.minimax, place: 1, jobs: [], cooldowns: [.minimax: rest], issues: [])
    #expect(member.label(arabic: true) != "جاهز" && member.text(arabic: true).contains(WorkshopCopy.day(resets, arabic: true)), "the day is said, not only the time")
}

@Test func aRestEndsWhenTheProviderShowsUseAgain() async throws {
    let fixture = try LimitFixture(workers: [.minimax]); defer { fixture.remove() }
    let configuration = fixture.configuration, now = Date(), resets = now + 5 * 86_400
    configuration.noteLimits(.minimax, spentWeek(resets: resets), now: now)
    await configuration.settleRests(now: now + 60) { _ in Issue.record("it was asked a minute ago"); return nil }
    await configuration.settleRests(now: now + 700) { _ in nil }
    #expect(configuration.cooldown(.minimax, now: now + 700) != nil, "no answer is no news")
    await configuration.settleRests(now: now + 1_400) { _ in spentWeek(40, resets: resets) }
    #expect(configuration.lastCooldown(.minimax) == nil, "the plan was raised")
}

@Test func aRefusalThatTheNumbersDoNotExplainKeepsItsOwnRest() async throws {
    let fixture = try LimitFixture(workers: [.minimax]); defer { fixture.remove() }
    let configuration = fixture.configuration, now = Date()
    try APIAssistantStore(root: fixture.root).save(.suggested(.minimax))
    _ = try? await configuration.notingCooldown(.minimax) { throw FawalyError.invalid(LimitFixture.refusal) }
    #expect(configuration.lastCooldown(.minimax)?.reason == .plan)
    await configuration.settleRests(now: now) { _ in spentWeek(40, resets: now + 86_400) }
    #expect(configuration.cooldown(.minimax, now: now + 60)?.stated == nil, "half an hour as before")
    #expect(configuration.cooldown(.minimax, now: now + 60) != nil && configuration.lastCooldown(.minimax)?.asked != nil)
    // Once that half hour is over, the provider is asked before a task is spent on it.
    await configuration.settleRests(now: now + 1_900) { _ in spentWeek(resets: now + 86_400) }
    #expect(configuration.cooldown(.minimax, now: now + 80_000)?.stated == true)
}

@Test func aLimitThatOnlyTimeEndsOffersNothingToFix() async throws {
    #expect(!TeamIssue(problem: .planLimit, agent: .minimax).fixable && TeamIssue(problem: .signInNeeded, agent: .minimax).fixable)
    let fixture = try LimitFixture(workers: [.codex], designer: .kimi); defer { fixture.remove() }
    #expect(fixture.bridge(limited: []).designerAdvice(arabic: false).contains("Fix now"))
    _ = try? await fixture.bridge(limited: [.kimi]).delegate(brief: "x", cwd: nil, provider: nil, timeout: nil, kind: "design")
    #expect(!fixture.bridge(limited: []).designerAdvice(arabic: false).contains("Fix now"))
}

@Test func anAnswerIsHandedOverEvenWhenItsRecordCannotBeSaved() async throws {
    let fixture = try LimitFixture(workers: [.kimi, .codex]); defer { fixture.remove() }
    let root = fixture.root, asked = OSAllocatedUnfairLock(initialState: [EngineAgent]())
    let bridge = EngineBridge(configuration: fixture.configuration, client: .claude, worker: { agent, _, _, _ in
        asked.withLock { $0.append(agent) }
        // From here on the log refuses every change.
        try WorkLog(root: root).database { sqlite3_exec($0, "CREATE TRIGGER full BEFORE UPDATE ON team_jobs BEGIN SELECT RAISE(ABORT, 'full'); END", nil, nil, nil) }
        return "the answer"
    }, ready: { _ in true })
    let result = try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil)
    #expect(result.finalMessage == "the answer" && result.status == "completed")
    #expect(asked.withLock { $0 } == [.kimi], "nobody does the same work twice")
    #expect(fixture.configuration.lastCooldown(.kimi) == nil)
}

@Test func unreadableJobsLeaveRoomForOlderOnes() throws {
    let fixture = try LimitFixture(workers: [.kimi]); defer { fixture.remove() }
    let log = TeamJobLog(root: fixture.root)
    for age in 1...6 { var job = TeamJob(primary: .claude, worker: .kimi, title: "\(age)"); job.started = Date() - Double(age); try log.save(job) }
    try WorkLog(root: fixture.root).database { _ = sqlite3_exec($0, "UPDATE team_jobs SET payload = 'x' WHERE started IN (SELECT started FROM team_jobs ORDER BY started DESC LIMIT 2)", nil, nil, nil) }
    let loaded = try log.load(limit: 3)
    #expect(loaded.jobs.map(\.title) == ["3", "4", "5"] && loaded.unreadable == 2)
    #expect(try log.load(limit: nil).jobs.count == 4)
}
