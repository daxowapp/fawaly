import Foundation
import Testing
@testable import FawalyApp

/// Long work in a team whose workers do what each test says.
private struct LongFixture {
    typealias Work = @Sendable (EngineAgent, String, URL?) async throws -> String
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-long-" + UUID().uuidString).resolvingSymlinksInPath()
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-long-project-" + UUID().uuidString)
    var configuration: EngineConfiguration { .init(root: root) }
    var store: LongWorkStore { .init(root: root) }

    init(_ workers: [EngineAgent], designer: EngineAgent? = nil) throws {
        try Paths.ensurePrivateDirectory(root)
        try Paths.ensurePrivateDirectory(project)
        _ = try configuration.allowWorkspace(project.path)
        var state = WorkshopState()
        state.team = TeamSettings(primary: .claude, advisor: nil, workers: workers, designer: designer)
        try WorkshopStore(root: root).save(state)
        for agent in workers where !agent.isNative { try APIAssistantStore(root: root).save(APIAssistant.suggested(agent)) }
    }
    func runner(online: @escaping @Sendable () -> Bool = { true }, rest: TimeInterval = 0, _ work: @escaping Work) -> LongWorkRunner {
        let configuration = configuration
        var runner = LongWorkRunner(configuration: configuration, bridge: { primary in
            EngineBridge(configuration: configuration, client: primary, worker: { agent, prompt, workspace, _ in try await work(agent, prompt, workspace) }, ready: { _ in true })
        })
        runner.online = online
        runner.tick = .milliseconds(20)
        runner.rest = rest
        return runner
    }
    @discardableResult
    func save(_ count: Int, inOrder: Bool = false, files: Bool = false, kind: String? = nil) throws -> LongWork {
        let work = LongWork(title: "Translate", primary: .claude, workspace: files ? project.path : nil, instructions: "Translate it.", timeout: 60, inOrder: inOrder)
        try store.create(work, parts: (1...count).map { LongPart(number: $0, title: "Text \($0)", brief: "text \($0).", kind: kind, files: files ? ["\($0).txt"] : nil) })
        return work
    }
    func remove() { for url in [root, project] { try? FileManager.default.removeItem(at: url) } }
}

private actor Seen {
    private(set) var briefs: [String] = [], agents: [EngineAgent] = []
    func add(_ agent: EngineAgent, _ prompt: String) { agents.append(agent); briefs.append(prompt) }
    func times(_ text: String) -> Int { briefs.filter { $0.contains(text) }.count }
}

private let usedUp = FawalyError.invalid(WorkerProcess.stoppedPrefix + "You've reached your 5-hour usage limit.")

/// Waits for something another task does, but never for ever.
private func eventually(_ check: @Sendable () async throws -> Bool) async throws -> Bool {
    for _ in 0..<500 { if try await check() { return true }; try await Task.sleep(for: .milliseconds(10)) }
    return false
}

@Test func longWorkIsDoneWithoutAConversationAndEveryPartOnce() async throws {
    let fixture = try LongFixture([.kimi, .minimax]); defer { fixture.remove() }
    let work = try fixture.save(12), seen = Seen()
    #expect(try await fixture.runner { agent, prompt, _ in await seen.add(agent, prompt); return "did it" }.run())
    let progress = try fixture.store.progress(work.id)
    #expect(progress.total == 12 && progress.done == 12 && progress.fraction == 1 && progress.secondsLeft == nil)
    #expect(try fixture.store.work(work.id)?.state == .finished && fixture.store.work(work.id)?.finished != nil)
    for number in 1...12 { #expect(await seen.times("Translate it.\n\ntext \(number).") == 1) }
    #expect(await Set(seen.agents) == [.kimi, .minimax], "it is split between the workers")
    #expect(try fixture.store.parts(work.id).allSatisfy { $0.result == "did it" && $0.job != nil })
}

@Test func whatWasFinishedBeforeAShutdownIsNotDoneAgain() async throws {
    let fixture = try LongFixture([.kimi, .minimax]); defer { fixture.remove() }
    let work = try fixture.save(8, files: true), seen = Seen(), store = fixture.store
    // Two parts are finished, and then everything is closed in the middle of others.
    let first = Task { try await fixture.runner { agent, prompt, _ in
        await seen.add(agent, prompt)
        if await seen.briefs.count > 2 { try await Task.sleep(for: .seconds(60)) }
        return "before"
    }.run() }
    #expect(try await eventually { try store.progress(work.id).done == 2 && store.progress(work.id).running > 0 })
    first.cancel()
    _ = try? await first.value
    #expect(try store.progress(work.id).running > 0, "nobody was left to say that they stopped")

    let later = Seen()
    #expect(try await fixture.runner { agent, prompt, _ in await later.add(agent, prompt); return "after" }.run())
    #expect(try store.progress(work.id).done == 8 && store.work(work.id)?.state == .finished)
    #expect(await later.briefs.count == 6)
    #expect(try store.parts(work.id).filter { $0.result == "before" }.count == 2)
    #expect(await later.times("started before and interrupted") > 0, "its worker is told to look at what is already there")
    #expect(try TeamJobLog(root: fixture.root).recent().filter { $0.status == "running" }.isEmpty)
}

@Test func whenEveryoneReachedALimitTheWorkWaitsAndThenGoesOn() async throws {
    let fixture = try LongFixture([.kimi, .codex]); defer { fixture.remove() }
    let work = try fixture.save(3), store = fixture.store, configuration = fixture.configuration, seen = Seen()
    let running = Task { try await fixture.runner { agent, prompt, _ in
        await seen.add(agent, prompt)
        if await seen.briefs.count <= 2 { throw usedUp }
        return "ok"
    }.run() }
    #expect(try await eventually { try store.work(work.id)?.waiting?.reason == .limits })
    let waiting = try #require(try store.work(work.id)?.waiting)
    #expect(waiting.until.map { $0 > Date() } == true && !waiting.needsUser && waiting.text(arabic: true).contains("هيكمّل لوحده"))
    #expect(try store.progress(work.id).failed == 0 && store.work(work.id)?.state == .running)
    // The plans are renewed.
    for agent in [EngineAgent.kimi, .codex] { try FileManager.default.removeItem(at: configuration.root.appendingPathComponent("cooldowns/\(agent.rawValue).json")) }
    #expect(try await running.value)
    #expect(try store.progress(work.id).done == 3 && store.work(work.id)?.waiting == nil)
}

@Test func aPartNobodyCanDoIsReportedAndTheRestIsDone() async throws {
    let fixture = try LongFixture([.kimi, .codex]); defer { fixture.remove() }
    let work = try fixture.save(4), seen = Seen()
    try await fixture.runner { agent, prompt, _ in
        await seen.add(agent, prompt)
        if prompt.contains("text 2.") { throw FawalyError.invalid("cannot read it") }
        return "ok"
    }.run()
    let progress = try fixture.store.progress(work.id)
    #expect(progress.done == 3 && progress.failed == 1 && progress.waiting == 0)
    let failed = try #require(try fixture.store.parts(work.id, .failed).first)
    #expect(failed.number == 2 && failed.result?.contains("Kimi: cannot read it") == true && failed.result?.contains("Codex: cannot read it") == true)
    #expect(await seen.times("text 2.") == 2 * LongWorkRunner.rounds)
    // The user fixes what was wrong and asks for it again.
    #expect(try fixture.store.retry(work.id) == 1)
    #expect(try fixture.store.move(work.id, from: [.finished], to: .running))
    try await fixture.runner { _, _, _ in "now it works" }.run()
    #expect(try fixture.store.progress(work.id).done == 4)
}

@Test func aLostConnectionIsNobodysFault() async throws {
    let fixture = try LongFixture([.kimi]); defer { fixture.remove() }
    let work = try fixture.save(2), store = fixture.store, seen = Seen()
    let online = Flag(false)
    let running = Task { try await fixture.runner(online: { online.value }) { agent, prompt, _ in
        await seen.add(agent, prompt)
        guard online.value else { throw FawalyError.invalid("The network connection was lost.") }
        return "ok"
    }.run() }
    #expect(try await eventually { try store.work(work.id)?.waiting?.reason == .offline })
    let tries = await seen.briefs.count
    try await Task.sleep(for: .milliseconds(200))
    #expect(await seen.briefs.count == tries, "nothing is sent while there is no internet")
    online.value = true
    #expect(try await running.value)
    #expect(try store.progress(work.id).done == 2 && store.parts(work.id).allSatisfy { $0.rounds == 0 })
}

@Test func pausingLetsTheCurrentPartsFinishAndResumingGoesOn() async throws {
    let fixture = try LongFixture([.kimi]); defer { fixture.remove() }
    let work = try fixture.save(5), store = fixture.store, seen = Seen()
    let slow: LongFixture.Work = { agent, prompt, _ in await seen.add(agent, prompt); try await Task.sleep(for: .milliseconds(50)); return "ok" }
    let running = Task { try await fixture.runner(slow).run() }
    #expect(try await eventually { try store.progress(work.id).done == 1 })
    #expect(try store.move(work.id, from: [.running], to: .paused))
    #expect(try await running.value, "a paused runner has nothing to do and ends")
    let halfway = try store.progress(work.id)
    #expect(halfway.running == 0 && halfway.waiting > 0 && halfway.done + halfway.waiting == 5)
    #expect(try store.move(work.id, from: [.paused, .stopped], to: .running))
    try await fixture.runner(slow).run()
    #expect(try store.progress(work.id).done == 5)
    #expect(await seen.briefs.count == 5)
    #expect(try !store.move(work.id, from: [.running], to: .paused), "a late click does not undo that it is finished")
}

@Test func onlyOneProcessDoesTheWorkAndPartsInOrderStayInOrder() async throws {
    let fixture = try LongFixture([.kimi, .codex]); defer { fixture.remove() }
    let work = try fixture.save(4, inOrder: true), seen = Seen()
    let held = try #require(try fixture.configuration.lockLongWork())
    #expect(try await !fixture.runner { _, _, _ in Issue.record("someone else has it"); return "" }.run())
    close(held)
    try await fixture.runner { agent, prompt, _ in
        await seen.add(agent, prompt)
        if prompt.contains("text 3.") { throw FawalyError.invalid("broken") }
        return "ok"
    }.run()
    let order = await seen.briefs.map { String($0.split(separator: "\n").last { $0.hasPrefix("text ") } ?? "") }
    #expect(Array(order.prefix(3)) == ["text 1.", "text 2.", "text 3."] && !order.contains("text 4."), "a part may need the one before it")
    let progress = try fixture.store.progress(work.id)
    #expect(progress.done == 2 && progress.failed == 1 && progress.waiting == 1)
    #expect(try fixture.store.work(work.id)?.state == .finished)
}

@Test func workInAProjectTheUserClosedWaitsForThem() async throws {
    let fixture = try LongFixture([.kimi]); defer { fixture.remove() }
    let work = try fixture.save(2, files: true), store = fixture.store, project = fixture.project
    try fixture.configuration.denyWorkspace(project.path)
    let running = Task { try await fixture.runner { _, _, _ in "ok" }.run() }
    #expect(try await eventually { try store.work(work.id)?.waiting?.needsUser == true })
    _ = try fixture.configuration.allowWorkspace(project.path)
    #expect(try await running.value)
    #expect(try store.progress(work.id).done == 2)
}

@Test func aWorkerLeftBehindByACrashIsClosed() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-left-" + UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: folder) }
    let records = folder.appendingPathComponent("records"), work = folder.appendingPathComponent("work")
    try Paths.ensurePrivateDirectory(work)
    let running = Task {
        try await WorkerContext.$processRecord.withValue(records.appendingPathComponent("a.json")) {
            try await WorkerProcess.run(program: "/bin/sleep", arguments: ["60"], environment: [:], directory: work, workingDirectory: work, prompt: "x", timeout: 60)
        }
    }
    #expect(try await eventually { FileManager.default.fileExists(atPath: records.appendingPathComponent("a.json").path) })
    // A record of a process that is long gone must not close the one that now has its number.
    try Data(#"{"pid":\#(getpid()),"started":1}"#.utf8).write(to: records.appendingPathComponent("old.json"))
    ProcessRecord.closeLeftovers(in: records)
    await #expect(throws: FawalyError.self) { try await running.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: records.path).isEmpty)
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var state: Bool
    init(_ state: Bool) { self.state = state }
    var value: Bool {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }
}
