import Foundation
import Testing
@testable import FawalyApp

private func job(_ worker: EngineAgent, _ status: String, ended: TimeInterval? = -60, files: Int? = nil, failed: Bool? = nil, change: (inout TeamJob) -> Void = { _ in }) -> TeamJob {
    var job = TeamJob(primary: .claude, worker: worker, title: worker.rawValue)
    job.status = status
    job.finished = ended.map { Date().addingTimeInterval($0) }
    job.changedFileCount = files
    job.failed = failed
    change(&job)
    return job
}

private func long(_ state: LongWork.State, waiting: LongWait.Reason? = nil, failed: Int = 0) -> LongWorkStatus {
    var work = LongWork(title: "Long", primary: .claude, workspace: nil, timeout: 60)
    work.state = state
    work.waiting = waiting.map { .init(reason: $0) }
    var progress = LongWorkProgress()
    progress.total = 5
    progress.failed = failed
    return LongWorkStatus(work: work, progress: progress)
}

@Test func whatWaitsForTheUserIsGatheredFromEverywhere() {
    let issues = [TeamIssue(problem: .keyNeeded, agent: .zai), TeamIssue(problem: .planLimit, agent: .kimi), TeamIssue(problem: .updateAvailable), TeamIssue(problem: .taskStuck, agent: .kimi)]
    let blocked = long(.running, waiting: .access), waiting = long(.running, waiting: .retry), gaps = long(.finished, failed: 2), whole = long(.finished)
    let broken = job(.kimi, "needs_handoff", files: 2, failed: true)
    let jobs = [broken, job(.kimi, "needs_handoff", files: 2), job(.kimi, "failed", files: 0, failed: true), job(.kimi, "handed_over", files: 1, failed: true) { $0.handedTo = .minimax },
                job(.kimi, "interrupted", ended: -5 * 86_400, files: 1), job(.kimi, "interrupted", files: 1) { $0.part = .init(batch: gaps.id, number: 1, of: 5) }]
    let needs = NeedsYou.list(issues: issues, longWork: [blocked, waiting, gaps, whole], jobs: jobs)
    #expect(needs == [.issue(issues[0]), .issue(issues[3]), .longWork(blocked), .longWork(gaps), .halfDone(broken)])
    #expect(NeedsYou.list(issues: issues, longWork: [blocked, gaps], jobs: jobs, settled: [NeedsYou.id(ofTask: broken.id), NeedsYou.longWork(gaps).id]).count == 3)
}

@Test func theWeekCountsEachTaskOnceAndOnlyWhatEnded() {
    func review(_ decision: TeamReview.Decision) -> (inout TeamJob) -> Void { { $0.reviews = [TeamReview(decision: decision, primary: .claude, summary: "s", verification: "v", score: nil)] } }
    let week = WeekReport([job(.kimi, "reviewed", change: review(.accepted)), job(.kimi, "changes_requested", change: review(.changesRequested)), job(.minimax, "completed"),
                           job(.zai, "handed_over", failed: true) { $0.handedTo = .kimi }, job(.zai, "needs_handoff", failed: true), job(.zai, "cancelled"),
                           job(.zai, "running", ended: nil), job(.kimi, "completed", ended: -8 * 86_400)])
    #expect(week.finished == 3 && week.unfinished == 1 && week.takenOver == 1 && week.reviewed == 2 && week.sentBack == 1)
    #expect(week.shares == [.init(worker: .kimi, tasks: 2), .init(worker: .minimax, tasks: 1)])
}

private struct Practice {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-first-" + UUID().uuidString).resolvingSymlinksInPath()
    let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().appendingPathComponent(".fawaly-first-" + UUID().uuidString)
    init(designer: EngineAgent? = nil) throws {
        try Paths.ensurePrivateDirectory(root)
        try Paths.ensurePrivateDirectory(home)
        var state = WorkshopState()
        state.team = TeamSettings(primary: .claude, advisor: .codex, workers: [.kimi, .minimax], designer: designer)
        state.advisors.mode = .important
        try WorkshopStore(root: root).save(state)
        try APIAssistantStore(root: root).save(APIAssistant.suggested(.minimax))
    }
    func bridge(ready: Set<EngineAgent> = Set(EngineAgent.allCases), _ work: @escaping @Sendable (EngineAgent, URL?) throws -> String) -> EngineBridge {
        EngineBridge(configuration: EngineConfiguration(root: root), client: .claude, worker: { agent, _, workspace, _ in try work(agent, workspace) }, ready: { ready.contains($0) })
    }
    func remove() { for url in [root, home] { try? FileManager.default.removeItem(at: url) } }
}

@Test func theFirstTaskReallyMakesThePageAndAnotherWorkerCanFinishIt() async throws {
    let practice = try Practice(); defer { practice.remove() }
    let made = try await FirstTask(home: practice.home).run(practice.bridge { agent, folder in
        if agent == .kimi { throw FawalyError.invalid("broken") }
        try Data("<h1>".utf8).write(to: folder!.appendingPathComponent("index.html"))
        return "I made a page."
    }, arabic: true)
    #expect(made.job.worker == .minimax && made.job.status == "completed" && made.job.byUser == true && !made.job.reviewRequired)
    #expect(FileManager.default.fileExists(atPath: made.page.path) && made.page.path.hasPrefix(practice.home.path))
    #expect(TeamPulse.read(root: practice.root, jobs: [made.job]).delegated == 0, "the primary did not hand it over")
}

@Test func aFirstTaskThatOnlySaysItIsDoneDidNotSucceed() async throws {
    let practice = try Practice(); defer { practice.remove() }
    await #expect(throws: FawalyError.self) { try await FirstTask(home: practice.home).run(practice.bridge { _, _ in "Done!" }, arabic: false) }
    await #expect(throws: FawalyError.self) { try await FirstTask(home: practice.home).run(practice.bridge { _, _ in throw FawalyError.invalid("broken") }, arabic: false) }
}

@Test func aFirstTaskThatLeavesALinkInPlaceOfThePageIsNotOpened() async throws {
    let practice = try Practice(); defer { practice.remove() }
    let other = practice.home.appendingPathComponent("other.html")
    try Data("other".utf8).write(to: other)
    await #expect(throws: FawalyError.self) {
        try await FirstTask(home: practice.home).run(practice.bridge { _, folder in
            try FileManager.default.createSymbolicLink(at: folder!.appendingPathComponent("index.html"), withDestinationURL: other)
            return "I made a page."
        }, arabic: false)
    }
}

@Test func theRelayFollowsTheRealChoiceAndSendsNothing() throws {
    let practice = try Practice(designer: .gemini); defer { practice.remove() }
    let bridge = practice.bridge { _, _ in Issue.record("nothing may be sent"); return "" }
    #expect(bridge.relay(.general).workers == [.kimi, .minimax] && bridge.relay(.general).end.isEmpty)
    #expect(bridge.relay(.design).workers == [.gemini], "nobody takes design work over")
    #expect(practice.bridge(ready: [.minimax]) { _, _ in "" }.relay(.code).workers == [.minimax])
    let nobody = practice.bridge(ready: []) { _, _ in "" }.relay(.code)
    #expect(nobody.workers.isEmpty && !nobody.end.isEmpty)
    #expect(try TeamJobLog(root: practice.root).recent().isEmpty)
}

@Test func everyPageBelongsToOneOfTheFivePlaces() {
    #expect(AppSection.allCases.flatMap(\.pages).sorted { $0.rawValue < $1.rawValue } == AppPage.allCases.sorted { $0.rawValue < $1.rawValue })
}

@Test func arabicCountsFilesInItsOwnWords() {
    #expect([1, 2, 3, 10, 11, 103, 200].map { WorkshopCopy.files($0, arabic: true) } == ["ملف واحد", "ملفين", "3 ملفات", "10 ملفات", "11 ملف", "103 ملفات", "200 ملف"])
    #expect([1, 2].map { WorkshopCopy.files($0, arabic: false) } == ["1 file", "2 files"])
}
