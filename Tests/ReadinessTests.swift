import Foundation
import Testing
@testable import FawalyApp

private func temporaryRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-readiness-test-" + UUID().uuidString).resolvingSymlinksInPath()
    try Paths.ensurePrivateDirectory(root)
    return root
}

@Test func aDevelopmentBuildSharesNothingWithTheInstalledApp() {
    // Tests run in the development build.
    #expect(AppIdentity.bundle != AppIdentity.released)
    #expect(AppCopy.identifier == AppIdentity.bundle, "it neither replaces nor removes the installed app")
    #expect(Paths.rebuiltRoot().lastPathComponent != "Fawaly Rebuilt")
}

@Test func theDevelopmentBuildIsAnAppOfItsOwn() {
    #expect(Bundle.main.bundleIdentifier == AppIdentity.bundle)
}

@Test func anOldDefaultLimitIsRaisedOnceAndAChosenOneStays() throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = APIAssistantStore(root: root), file = root.appendingPathComponent("api-assistants.json")
    func write(_ limits: [EngineAgent: Int]) throws {
        let values = limits.map { agent, limit in var value = APIAssistant.preset(agent); value.model = "m"; value.dailyRequestLimit = limit; return value }
        // As the versions before this one saved them, without a mark.
        try JSONEncoder().encode(values).write(to: file)
    }
    func limit(_ agent: EngineAgent) throws -> Int? { try store.load(agent)?.dailyRequestLimit }
    try write([.minimax: 100, .deepseek: 100, .ollama: 100])
    #expect(try limit(.minimax) == 5000 && limit(.ollama) == 10000)
    #expect(try limit(.deepseek) == 100, "a paid balance is never exposed without asking")
    try write([.minimax: 250])
    #expect(try limit(.minimax) == 250, "the user's own number")
    var chosen = try #require(try store.load(.minimax)); chosen.dailyRequestLimit = 100
    try store.save(chosen)
    #expect(try limit(.minimax) == 100, "100 chosen from now on is a choice")
    #expect(try store.load(.minimax) == chosen)
    #expect(APIAssistant.preset(.minimax).dailyRequestLimit == 5000 && APIAssistant.preset(.deepseek).dailyRequestLimit == 500)
}

@Test func subscriptionsOnlyHoldsEvenWhenEveryWorkerIsPaid() async throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkshopStore(root: root)
    try APIAssistantStore(root: root).save(.preset(.minimax))
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.minimax])
    let bridge = EngineBridge(configuration: .init(root: root), client: .claude, worker: { _, _, _, _ in "ok" }, ready: { _ in true })
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = root; link.ownCopy = { _, _ in .init(elsewhere: true) }
    let health = TeamHealth(link: link, works: { _ in true }, install: { _ in })
    try store.save(state)
    #expect(try await health.check().contains { $0.problem == .paidTeam && !$0.advisory }, "the user is told that no work goes out")
    await #expect(throws: FawalyError.self, "nobody pays before saying yes") { try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil) }
    for (allowed, standing) in [(nil, EngineBridge.Standing.payPerUse), (false, .payPerUse), (true, .ready)] as [(Bool?, EngineBridge.Standing)] {
        state.allowPaidWorkers = allowed; try store.save(state)
        #expect(try bridge.standing(.minimax, state) == standing)
        #expect(try await health.check().contains(TeamIssue(problem: .paidTeam)) == (allowed != true))
    }
    state.allowPaidWorkers = false; try store.save(state)
    await #expect(throws: FawalyError.self) { try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil) }
}

@Test func aWorkerTheUserTurnedOffForItsPriceIsNotAProblem() async throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkshopStore(root: root), configuration = EngineConfiguration(root: root), assistants = APIAssistantStore(root: root)
    try assistants.save(.preset(.deepseek))
    try assistants.save(#require(APIAssistant.preset(.minimax).billed(byPlan: false)))
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi, .deepseek, .minimax])
    #expect(!configuration.isSetAside(.deepseek, state), "nobody was asked yet, so the app may still ask")
    state.allowPaidWorkers = true
    #expect(!configuration.isSetAside(.deepseek, state))
    state.allowPaidWorkers = false
    #expect(configuration.isSetAside(.deepseek, state))
    #expect(!configuration.isSetAside(.minimax, state), "it has a subscription to switch to")
    #expect(!configuration.isSetAside(.kimi, state), "a subscription always works")
    state.team?.designer = .deepseek
    #expect(!configuration.isSetAside(.deepseek, state), "design work waits for it, so the user has to know")
    state.team?.designer = nil
    try store.save(state)
    let bridge = EngineBridge(configuration: configuration, client: .claude, worker: { _, _, _, _ in "ok" }, ready: { _ in true })
    #expect(try bridge.standing(.deepseek, state) == .payPerUse, "it still gets no work")
    let crew = CrewMember.crew(state.team!, policy: nil, jobs: [], cooldowns: [:], issues: [], aside: [.deepseek])
    #expect(crew.map(\.doing) == [.ready, .setAside, .ready] && crew[1].label(arabic: true) == "متوقف باختيارك")
}

/// Two pages once said "ready" and "checking" about the same worker at the same moment.
@Test func aWorkerIsReadyOnlyOnceItsConnectionWasSeen() {
    let issue = TeamIssue(problem: .signInNeeded, agent: .minimax)
    let crew = CrewMember.crew(TeamSettings(primary: .claude, advisor: nil, workers: [.kimi, .zai, .minimax]), policy: nil, jobs: [], cooldowns: [:], issues: [issue])
    #expect(crew.map { $0.seen(connected: [.zai]).doing } == [.checking, .ready, .needsUser(issue)])
}

@Test func aTaskPastItsTimeIsReported() async throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    var job = TeamJob(primary: .claude, worker: .kimi, title: "slow"); job.timeout = 600
    #expect(!job.isStuck(now: job.started.addingTimeInterval(800)))
    #expect(job.isStuck(now: job.started.addingTimeInterval(1000)))
    var finished = job; finished.status = "completed"
    #expect(!finished.isStuck(now: job.started.addingTimeInterval(9999)))
    let old = #"{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","worker":"kimi","title":"t","status":"running","started":0,"reviewRequired":false}"#
    #expect(try JSONDecoder().decode(TeamJob.self, from: Data(old.utf8)).timeout == nil, "records from before are still read")
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi]); try WorkshopStore(root: root).save(state)
    job.started = Date().addingTimeInterval(-1000); try TeamJobLog(root: root).save(job)
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = root; link.ownCopy = { _, _ in .init(elsewhere: true) }
    #expect(try await TeamHealth(link: link, works: { _ in true }, install: { _ in }).check().contains(TeamIssue(problem: .taskStuck, agent: .kimi)))
}

@Test func eachStepSaysReadyOnlyWhenItWasChecked() {
    let team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi])
    func readiness(_ issues: [TeamIssue]?, _ team: TeamSettings?) -> Readiness { Readiness(issues: issues, team: team) }
    #expect(Readiness.Step.allCases.allSatisfy { readiness(nil, team).status($0) == .checking } && !readiness(nil, team).complete)
    #expect(Readiness.Step.allCases.allSatisfy { readiness([], team).status($0) == .ready } && readiness([], team).complete)
    let second = readiness([TeamIssue(problem: .secondCopy)], team)
    #expect(second.status(.copies) == .needs([TeamIssue(problem: .secondCopy)]) && second.status(.assistants) == .waiting)
    let noTeam = readiness([TeamIssue(problem: .noTeam)], nil)
    #expect(noTeam.status(.assistants) == .needs([TeamIssue(problem: .noTeam)]) && noTeam.status(.connection) == .waiting && !noTeam.complete)
    #expect(readiness([TeamIssue(problem: .toolMissing, agent: .claude)], team).status(.connection) == .waiting)
    #expect(readiness([TeamIssue(problem: .toolMissing, agent: .kimi)], team).status(.connection) == .ready)
    let editor = TeamSettings(primary: .cursor, advisor: nil, workers: [.kimi]), gone = readiness([TeamIssue(problem: .primaryMissing, agent: .cursor)], editor)
    #expect(gone.status(.tools) == .needs([TeamIssue(problem: .primaryMissing, agent: .cursor)]) && gone.status(.connection) == .waiting, "nothing was connected to a program that is not here")
    #expect(!gone.steps.contains(.signIn) && readiness([], team).steps == Readiness.Step.allCases, "an editor's sign-in cannot be checked")
    #expect(readiness([TeamIssue(problem: .primaryMissing, agent: .claude)], team).status(.signIn) == .waiting)
    #expect(!readiness([TeamIssue(problem: .noWorkers)], team).complete && !readiness([TeamIssue(problem: .primarySignedOut, agent: .claude)], team).complete)
    #expect(readiness([TeamIssue(problem: .oldCopies)], team).complete)
    for problem in TeamIssue.Problem.allCases { #expect(Readiness.Step.allCases.contains(TeamIssue(problem: problem).step)) }
}

@Test func onlyANewProblemInterruptsTheUser() {
    let key = TeamIssue(problem: .keyUnreadable, agent: .minimax), limit = TeamIssue(problem: .limitReached, agent: .zai), old = TeamIssue(problem: .oldCopies)
    #expect(TeamIssue.fresh(in: [old, limit, key], known: []) == key, "what stops work comes first")
    #expect(TeamIssue.fresh(in: [old, limit, key], known: [key.key]) == limit)
    #expect(TeamIssue.fresh(in: [old, limit, key], known: [key.key, limit.key]) == nil)
}

@Test func aTeamWhoseWorkersAllWaitIsNotReady() async throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    var paused = APIAssistant.preset(.ollama); paused.model = "m"; paused.enabled = false
    try APIAssistantStore(root: root).save(paused)
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.ollama])
    state.usesDesktopPrimary = true
    try WorkshopStore(root: root).save(state)
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = root
    link.ownCopy = { _, _ in .init(command: root.appendingPathComponent("claude")) }
    link.execute = { _, _, _ in LoginReply(exitCode: 1, output: #"{"loggedIn":false}"#) }
    let health = TeamHealth(link: link, works: { _ in true }, install: { _ in })
    let issues = try await health.check()
    #expect(!issues.contains(TeamIssue(problem: .primarySignedOut, agent: .claude)), "the desktop app has its own sign-in")
    #expect(issues.contains(TeamIssue(problem: .assistantPaused, agent: .ollama)))
    try FileManager.default.createDirectory(at: root.appendingPathComponent("runtimes"), withIntermediateDirectories: true)
    let claude = root.appendingPathComponent("runtimes/claude"); try Data("x".utf8).write(to: claude)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)
    #expect(try await health.check().contains(TeamIssue(problem: .noReadyWorker)))
}

@Test func errorsAreShownInArabicAndNamesDoNotTurnTheSentence() {
    let missing = "No key is saved for this service. Enter it on the Accounts page."
    #expect(WorkshopCopy.report(missing, arabic: true) == "مفيش مفتاح محفوظ للخدمة دي. اكتبه من صفحة الحسابات.")
    #expect(WorkshopCopy.report(missing, arabic: false) == missing)
    #expect(WorkshopCopy.report(missing + " Review the workspace for partial edits.", arabic: true).hasSuffix("ممكن يكون فيه تعديلات ما كملتش."))
    let refused = WorkshopCopy.report("MiniMax returned HTTP 401. The service rejected the key. Check it on the Accounts page. It said: bad key", arabic: true)
    #expect(refused == "\u{200F}MiniMax رفضت الطلب (HTTP 401). الخدمة رفضت المفتاح. راجعه من صفحة الحسابات. وده ردها: bad key")
    #expect(TeamIssue(problem: .keyNeeded, agent: .zai).text(arabic: true) == "\u{200F}Z.AI (GLM) محتاج مفتاحك.")
    #expect(WorkshopCopy.ordered("اربط Kimi") == "اربط Kimi" && WorkshopCopy.ordered("Kimi") == "Kimi" && WorkshopCopy.ordered("3 مهام") == "3 مهام")
    #expect(WorkshopCopy.line(["Claude Code", "جولتين"], arabic: true) == "\u{200F}\u{2068}Claude Code\u{2069} · \u{2068}جولتين\u{2069}")
    #expect(WorkshopCopy.names(["Codex", "Zed"], arabic: true) == "\u{2068}Codex\u{2069}، \u{2068}Zed\u{2069}" && WorkshopCopy.names(["Codex", "Zed"], arabic: false) == "Codex, Zed")
    #expect(TeamIssue(problem: .hooksNeedApproval, agent: .codex).text(arabic: true).hasSuffix("اكتب \u{2066}/\u{2060}hooks\u{2069} في الـTerminal."), "a full stop right after the command would read as part of it")
    #expect(WorkshopCopy.line(["Claude Code", "2 rounds"], arabic: false) == "Claude Code · 2 rounds" && WorkshopCopy.number(4_000) == "4,000")
}

@Test func timesFollowTheWorkshopLanguage() {
    let date = Date(timeIntervalSince1970: 1_766_600_000)
    let arabic = WorkshopCopy.time(date, arabic: true)
    #expect(arabic.contains("ديسمبر") && arabic.contains("2025"))
    #expect(!arabic.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) })
    #expect(WorkshopCopy.time(date, arabic: false, year: false).contains("Dec"))
    #expect(!WorkshopCopy.time(date, arabic: true, year: false).contains("2025"))
}

@Test func anAssistantThatKeepsFailingIsNamed() {
    let now = Date()
    func job(_ minutes: Double, _ status: String, _ worker: EngineAgent = .kimi) -> TeamJob {
        var job = TeamJob(primary: .claude, worker: worker, title: "t"); job.started = now.addingTimeInterval(-60 * minutes); job.status = status; return job
    }
    let failed = [job(1, "running"), job(2, "failed"), job(3, "completed", .minimax), job(4, "failed"), job(5, "failed"), job(6, "completed")]
    #expect(TeamJobLog.keepsFailing(.kimi, failed, answered: nil, now: now))
    #expect(!TeamJobLog.keepsFailing(.minimax, failed, answered: nil, now: now))
    #expect(!TeamJobLog.keepsFailing(.kimi, failed, answered: now, now: now), "it answered a test since")
    #expect(!TeamJobLog.keepsFailing(.kimi, failed, answered: nil, now: now.addingTimeInterval(2 * 86_400)), "old news")
    #expect(!TeamJobLog.keepsFailing(.kimi, [job(1, "completed")] + failed.dropFirst(), answered: nil, now: now))
}

/// A project task that failed waits for the primary's review like one that worked, so
/// the worker's failure is kept beside its status.
@Test(arguments: [false, true]) func failedProjectTasksCountAsFailures(inProject: Bool) async throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-failing-project-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(project); defer { try? FileManager.default.removeItem(at: project) }
    let config = EngineConfiguration(root: root)
    _ = try config.allowWorkspace(project.path)
    var state = WorkshopState(); state.team = TeamSettings(primary: .codex, advisor: nil, workers: [.kimi])
    try WorkshopStore(root: root).save(state)
    func run(_ worker: @escaping @Sendable (EngineAgent, String, URL?, Int) async throws -> String) async throws {
        _ = try? await EngineBridge(configuration: config, client: .codex, worker: worker, ready: { _ in true })
            .delegate(brief: "x", cwd: inProject ? project.path : nil, provider: nil, timeout: 5)
    }
    let log = TeamJobLog(root: root)
    for _ in 0..<TeamJobLog.failuresInARow { try await run { _, _, _, _ in throw FawalyError.invalid("broken") } }
    #expect(TeamJobLog.keepsFailing(.kimi, try log.recent(), answered: nil))
    #expect(try log.recent().first?.status == (inProject ? "needs_handoff" : "failed"))
    try await run { _, _, _, _ in "done" }
    #expect(!TeamJobLog.keepsFailing(.kimi, try log.recent(), answered: nil))
}

@Test func aWorkerThatCannotStartSaysWhatTheUserCanDo() async throws {
    let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
    var paused = APIAssistant.preset(.ollama); paused.model = "m"; paused.enabled = false
    try APIAssistantStore(root: root).save(paused)
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.ollama])
    try WorkshopStore(root: root).save(state)
    let bridge = EngineBridge(configuration: EngineConfiguration(root: root), client: .claude)
    for provider in [nil, EngineAgent.ollama.providerID] {
        do {
            _ = try await bridge.delegate(brief: "x", cwd: nil, provider: provider, timeout: nil)
            Issue.record("a paused worker cannot start")
        } catch { #expect(error.localizedDescription.contains("is paused by the user.") && error.localizedDescription.contains("Check the system")) }
    }
}
