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
    let fixture = try LongFixture([.gemini, .minimax]); defer { fixture.remove() }
    let work = try fixture.save(12), seen = Seen()
    #expect(try await fixture.runner { agent, prompt, _ in await seen.add(agent, prompt); return "did it" }.run())
    let progress = try fixture.store.progress(work.id)
    #expect(progress.total == 12 && progress.done == 12 && progress.fraction == 1 && progress.secondsLeft == nil)
    #expect(try fixture.store.work(work.id)?.state == .finished && fixture.store.work(work.id)?.finished != nil)
    for number in 1...12 { #expect(await seen.times("Translate it.\n\ntext \(number).") == 1) }
    #expect(await Set(seen.agents) == [.gemini, .minimax], "it is split between the workers")
    #expect(try fixture.store.parts(work.id).allSatisfy { $0.result == "did it" && $0.job != nil })
}

@Test func whatWasFinishedBeforeAShutdownIsNotDoneAgain() async throws {
    let fixture = try LongFixture([.gemini, .minimax]); defer { fixture.remove() }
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
    let fixture = try LongFixture([.gemini, .codex]); defer { fixture.remove() }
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
    for agent in [EngineAgent.gemini, .codex] { try FileManager.default.removeItem(at: configuration.root.appendingPathComponent("cooldowns/\(agent.rawValue).json")) }
    #expect(try await running.value)
    #expect(try store.progress(work.id).done == 3 && store.work(work.id)?.waiting == nil)
}

@Test func aPartNobodyCanDoIsReportedAndTheRestIsDone() async throws {
    let fixture = try LongFixture([.gemini, .codex]); defer { fixture.remove() }
    let work = try fixture.save(4), seen = Seen()
    try await fixture.runner { agent, prompt, _ in
        await seen.add(agent, prompt)
        if prompt.contains("text 2.") { throw FawalyError.invalid("cannot read it") }
        return "ok"
    }.run()
    let progress = try fixture.store.progress(work.id)
    #expect(progress.done == 3 && progress.failed == 1 && progress.waiting == 0)
    let failed = try #require(try fixture.store.parts(work.id, .failed).first)
    #expect(failed.number == 2 && failed.result?.contains("Gemini: cannot read it") == true && failed.result?.contains("Codex: cannot read it") == true)
    #expect(await seen.times("text 2.") == 2 * LongWorkRunner.rounds)
    // The user fixes what was wrong and asks for it again.
    #expect(try fixture.store.retry(work.id) == 1)
    #expect(try fixture.store.move(work.id, from: [.finished], to: .running))
    try await fixture.runner { _, _, _ in "now it works" }.run()
    #expect(try fixture.store.progress(work.id).done == 4)
}

@Test func aLostConnectionIsNobodysFault() async throws {
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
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
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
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
    let fixture = try LongFixture([.gemini, .codex]); defer { fixture.remove() }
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
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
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
    let records = folder.appendingPathComponent("records"), work = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-worker-" + UUID().uuidString).resolvingSymlinksInPath()
    try Paths.ensurePrivateDirectory(work)
    defer { try? FileManager.default.removeItem(at: work) }
    let running = Task {
        try await WorkerContext.$processRecord.withValue(records.appendingPathComponent("a.json")) {
            try await WorkerProcess.run(program: "/bin/sleep", arguments: ["60"], environment: [:], directory: work, workingDirectory: work, prompt: "x", timeout: 60)
        }
    }
    #expect(try await eventually { FileManager.default.fileExists(atPath: records.appendingPathComponent("a.json").path) })
    // A record of a process that is long gone must not close the one that now has its number.
    // Nor may one that names a folder of someone else delete it.
    try Data(#"{"pid":\#(getpid()),"started":1,"folder":"\#(folder.path)"}"#.utf8).write(to: records.appendingPathComponent("old.json"))
    ProcessRecord.closeLeftovers(in: records)
    await #expect(throws: FawalyError.self) { try await running.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: records.path).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: work.path), "its temporary folder goes with it")
}

@Test func filesWrittenBeforeACrashStillBelongToTheirPart() async throws {
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
    let work = try fixture.save(1, files: true), store = fixture.store, file = fixture.project.appendingPathComponent("1.txt")
    let first = Task { try await fixture.runner { _, _, _ in try Data("done".utf8).write(to: file); try await Task.sleep(for: .seconds(60)); return "" }.run() }
    #expect(try await eventually { FileManager.default.fileExists(atPath: file.path) })
    first.cancel()
    _ = try? await first.value
    // The next worker finds the file finished and changes nothing.
    try await fixture.runner { _, _, _ in "it was already done" }.run()
    #expect(try store.parts(work.id).first?.changedFiles == ["1.txt"])
}

@Test func aStoppedRunnerIsNotCalledRunning() async throws {
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
    let work = try fixture.save(1), bridge = EngineBridge(configuration: fixture.configuration, client: .claude, worker: { _, _, _, _ in "" }, ready: { _ in true })
    #expect(try bridge.longWork(work.id, .status, from: 1).work.first?.nextStep?.contains("Nothing is being done right now") == true)
    let held = try #require(try fixture.configuration.lockLongWork()); defer { close(held) }
    #expect(try bridge.longWork(work.id, .status, from: 1).work.first?.nextStep?.contains("goes on by itself") == true)
}

@Test func thePrimaryHandsOverLongWorkAndReadsItLater() async throws {
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
    let server = EngineMCP(bridge: EngineBridge(configuration: fixture.configuration, client: .claude, worker: { _, _, _, _ in "" }, ready: { _ in true }))
    func call(_ name: String, _ arguments: [String: Any]) async throws -> (failed: Bool, value: [String: Any], text: String) {
        var initialized = true
        let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]] as [String: Any])
        let reply = await server.handle(frame, initialized: &initialized)
        let result = try #require(reply?["result"] as? [String: Any])
        return (result["isError"] as? Bool == true, result["structuredContent"] as? [String: Any] ?? [:], (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "")
    }
    func task(_ number: Int) -> [String: Any] { ["brief": "text \(number).", "files": ["out/\(number).txt"]] }

    let clash = try await call("delegate_long", ["cwd": fixture.project.path, "tasks": [task(1), ["brief": "b", "files": ["OUT"]]]])
    #expect(clash.failed && clash.text.contains("Parts 1 and 2 would both change"))
    let huge = try await call("delegate_long", ["cwd": fixture.project.path, "instructions": String(repeating: "i", count: 30_000), "tasks": [["brief": String(repeating: "x", count: 80_000)]]])
    #expect(huge.failed && huge.text.contains("under 100 KB"), "said now, not by every worker in turn")
    #expect(try fixture.store.recent().isEmpty)

    let started = try await call("delegate_long", ["title": "Many texts", "instructions": "Translate it.", "cwd": fixture.project.path, "tasks": (1...25).map(task)])
    #expect(!started.failed, "\(started.text)")
    let id = try #require(started.value["workId"] as? String), work = try #require(UUID(uuidString: id))
    let again = try await call("delegate_long", ["workId": id, "tasks": [task(3)]])
    #expect(again.failed && again.text.contains("Parts 3 and 26"), "a file belongs to one part, also in a later call")
    #expect(try await !call("delegate_long", ["workId": id, "tasks": [task(26)]]).failed)
    #expect(try fixture.store.progress(work).total == 26)

    try await fixture.runner { _, prompt, _ in if prompt.contains("text 7.") { throw FawalyError.invalid("cannot read it") }; return String(repeating: "x", count: 5_000) }.run()
    let roster = try await call("roster_get", [:])
    #expect(((roster.value["longWork"] as? [[String: Any]])?.first?["workId"] as? String) == id, "a new conversation finds it")
    let list = try await call("long_work", ["workId": id])
    let status = try #require((list.value["work"] as? [[String: Any]])?.first), parts = try #require(status["parts"] as? [[String: Any]])
    #expect(status["state"] as? String == "finished" && parts.count == 20 && status["nextFrom"] as? Int == 21)
    #expect((status["nextStep"] as? String)?.contains("1 parts were not finished") == true && list.text.utf8.count < 60_000)
    #expect(parts[6]["status"] as? String == "failed" && (parts[6]["result"] as? String)?.contains("cannot read it") == true)
    let rest = try await call("long_work", ["workId": id, "from": "21"])
    #expect((((rest.value["work"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])?.count) == 6)

    #expect(try await call("long_work", ["workId": id, "action": "pause"]).failed, "it is finished")
    let review = try await call("review", ["workId": id, "decision": "accepted", "summary": "Read them", "verification": "Compared five texts with the source."])
    #expect(review.value["reviewedParts"] as? Int == 25, "\(review.text)")
    #expect(try TeamJobLog(root: fixture.root).recent(limit: nil).filter { $0.status == "reviewed" }.count == 25)
    #expect(try await !call("long_work", ["workId": id, "action": "retry"]).failed)
    #expect(try fixture.store.work(work)?.state == .running && fixture.store.progress(work).waiting == 1)
}

@Test func longWorkIsStartedInAProcessOfItsOwn() async throws {
    let fixture = try LongFixture([.gemini]); defer { fixture.remove() }
    let host = LongWorkHost(configuration: fixture.configuration), launcher = ClientLauncher(root: fixture.root).url
    #expect(!host.ensureRunning(), "nothing to do")
    try fixture.save(1)
    #expect(!host.ensureRunning(), "the app has not prepared its launcher yet")
    try Paths.ensurePrivateDirectory(launcher.deletingLastPathComponent())
    let seen = fixture.root.appendingPathComponent("seen")
    try "#!/bin/sh\necho \"$1 $PWD $(ps -o sess= -p $$ | tr -d ' ') $$ [$SECRET]\" > '\(seen.path).new'\nmv '\(seen.path).new' '\(seen.path)'\n".write(to: launcher, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
    setenv("SECRET", "theirs", 1); defer { unsetenv("SECRET") }
    #expect(host.ensureRunning())
    #expect(try await eventually { FileManager.default.fileExists(atPath: seen.path) })
    let words = try String(contentsOf: seen, encoding: .utf8).trimmingCharacters(in: .newlines).split(separator: " ").map(String.init)
    #expect(words.first == "work" && words[1] == "/" && words.last == "[]", "it gets none of its starter's variables: \(words)")
    #expect(!host.ensureRunning(), "one that ends at once is not started again and again")
    host.forgetStart()
    let held = try #require(try fixture.configuration.lockLongWork())
    try FileManager.default.removeItem(at: seen)
    #expect(host.ensureRunning(), "someone does it already")
    try await Task.sleep(for: .milliseconds(200))
    #expect(!FileManager.default.fileExists(atPath: seen.path))
    close(held)
}

@Test func longWorkSpeaksTheWorkshopsLanguage() {
    func summary(_ seconds: Int) -> String {
        LongWorkStatus(work: LongWork(title: "t", primary: .claude, workspace: nil, timeout: 60), progress: LongWorkProgress(total: 9, done: 2, running: 1, waiting: 6, secondsLeft: seconds)).summary(arabic: true)
    }
    for (seconds, words) in [(60, "دقيقة"), (120, "دقيقتين"), (300, "5 دقايق"), (1_800, "30 دقيقة"), (7_200, "ساعتين"), (25_200, "7 ساعات"), (72_000, "20 ساعة"), (172_800, "يومين"), (432_000, "5 أيام")] {
        #expect(summary(seconds).hasSuffix("فاضل حوالي " + words), "\(summary(seconds))")
    }
    for (count, words) in [(1, "واحد شغّال دلوقتي · واحد ما نفعش · واحد اتوقف"), (2, "اتنين شغالين دلوقتي · اتنين ما نفعوش · اتنين اتوقفوا"), (3, "3 شغالين دلوقتي · 3 ما نفعوش · 3 اتوقفوا")] {
        let progress = LongWorkProgress(total: 9, done: 0, running: count, failed: count, skipped: count)
        #expect(LongWorkStatus(work: LongWork(title: "t", primary: .claude, workspace: nil, timeout: 60), progress: progress).summary(arabic: true) == "خلص 0 من 9 · " + words)
    }
    let wait = LongWait(reason: .limits, until: Date().addingTimeInterval(60))
    #expect(!wait.text(arabic: true).contains("M") && wait.text(arabic: true).contains("حوالي"))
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

@Test func kimisPlanIsKeptOutOfLongWork() async throws {
    let fixture = try LongFixture([.kimi, .codex]); defer { fixture.remove() }
    let work = try fixture.save(4), seen = Seen()
    try await fixture.runner { agent, prompt, _ in await seen.add(agent, prompt); return "ok" }.run()
    #expect(await Set(seen.agents) == [.codex])
    #expect(try fixture.store.progress(work.id).done == 4)

    let alone = try LongFixture([.kimi]); defer { alone.remove() }
    let bridge = EngineBridge(configuration: alone.configuration, client: .claude, worker: { _, _, _, _ in "" }, ready: { _ in true })
    #expect { try bridge.startLongWork(title: nil, instructions: nil, parts: [.init(brief: "a", title: nil, kind: nil, files: nil)], cwd: nil, timeout: nil, inOrder: false, adding: nil) } throws: {
        $0.localizedDescription == EngineBridge.onlyInteractive
    }
    #expect(try alone.store.recent().isEmpty, "said while the user is here, not after hours of waiting")
}
