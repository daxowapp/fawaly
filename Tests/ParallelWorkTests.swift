import Foundation
import Testing
@testable import FawalyApp

/// A team in an approved project, whose workers do what each test says.
private struct CrewFixture {
    typealias Work = @Sendable (EngineAgent, String, URL?) async throws -> String
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-crew-" + UUID().uuidString).resolvingSymlinksInPath()
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-crew-project-" + UUID().uuidString)
    var configuration: EngineConfiguration { .init(root: root) }

    init(_ workers: [EngineAgent], designer: EngineAgent? = nil, policy: DelegationPolicy? = nil, change: (inout WorkshopState) -> Void = { _ in }) throws {
        try Paths.ensurePrivateDirectory(root)
        try Paths.ensurePrivateDirectory(project)
        _ = try configuration.allowWorkspace(project.path)
        var state = WorkshopState()
        state.team = TeamSettings(primary: .claude, advisor: nil, workers: workers, designer: designer)
        state.delegationPolicy = policy
        change(&state)
        try WorkshopStore(root: root).save(state)
        // Everyone here runs on a subscription, unless a test says otherwise.
        for agent in workers where !agent.isNative { try APIAssistantStore(root: root).save(APIAssistant.suggested(agent)) }
    }
    func bridge(_ work: @escaping Work) -> EngineBridge {
        EngineBridge(configuration: configuration, client: .claude, worker: { agent, prompt, workspace, _ in try await work(agent, prompt, workspace) }, ready: { _ in true })
    }
    func jobs() throws -> [TeamJob] { try TeamJobLog(root: root).recent() }
    func text(_ file: String) -> String? { try? String(contentsOf: project.appendingPathComponent(file), encoding: .utf8) }
    func remove() { for url in [root, project] { try? FileManager.default.removeItem(at: url) } }
}

private let rateLimited = FawalyError.invalid("Kimi returned HTTP 429. The account reached a limit at the service, or its balance ran out.")

/// Counts how many workers are busy at the same moment.
private actor Overlap {
    private(set) var now = 0, most = 0
    private(set) var order: [String] = []
    func begin(_ name: String) { now += 1; most = max(most, now); order.append(name) }
    func end() { now -= 1 }
}

// MARK: One worker after the other

@Test func aRateLimitMovesTheTaskToTheNextWorkerAtOnceAndItFinishes() async throws {
    let fixture = try CrewFixture([.kimi, .minimax, .zai]); defer { fixture.remove() }
    let file = fixture.project.appendingPathComponent("page.txt")
    let bridge = fixture.bridge { agent, _, _ in
        if agent == .kimi { throw rateLimited }
        try Data("done by \(agent.rawValue)".utf8).write(to: file)
        return "finished"
    }
    let begun = Date()
    let result = try await bridge.delegate(brief: "Write page.txt", cwd: fixture.project.path, provider: nil, timeout: 60, title: "Page")
    #expect(Date().timeIntervalSince(begun) < 5, "nobody waits for the limit to end")
    #expect(result.status == "needs_handoff" && result.provider == EngineAgent.minimax.providerID && result.finalMessage == "finished")
    #expect(result.handedOverBy?.map(\.provider) == [EngineAgent.kimi.providerID] && result.changedFiles == ["page.txt"])
    #expect(fixture.text("page.txt") == "done by minimax")
    let jobs = try fixture.jobs()
    let first = try #require(jobs.first { $0.worker == .kimi }), second = try #require(jobs.first { $0.worker == .minimax })
    #expect(jobs.count == 2 && first.status == "handed_over" && first.handedTo == .minimax && !first.reviewRequired)
    #expect(second.takenFrom == .kimi && second.reviewRequired && second.note(arabic: true)?.contains("استلمها مكان Kimi") == true)

    let rest = try #require(fixture.configuration.cooldown(.kimi))
    #expect(rest.reason == .rate && rest.until > Date())
    #expect(fixture.configuration.cooldown(.kimi, now: rest.until.addingTimeInterval(1)) == nil, "it comes back by itself")
    let state = try WorkshopStore(root: fixture.root).load()
    let crew = CrewMember.crew(state.team!, policy: nil, jobs: jobs, cooldowns: [.kimi: rest], issues: [])
    #expect(crew.map(\.agent) == [.kimi, .minimax, .zai] && crew[0].doing == .resting(rest) && crew[0].replacedBy == .minimax && crew[1].doing == .ready)
    #expect(crew[0].text(arabic: true).contains("شغله راح لـMiniMax"))
}

@Test func theNextWorkerGetsTheHalfDoneFilesOfTheOneThatFailed() async throws {
    let fixture = try CrewFixture([.kimi, .codex]); defer { fixture.remove() }
    let file = fixture.project.appendingPathComponent("half.txt")
    let bridge = fixture.bridge { agent, prompt, _ in
        if agent == .kimi {
            try Data("half".utf8).write(to: file)
            throw FawalyError.invalid("The worker exceeded its time limit.")
        }
        #expect(prompt.hasPrefix("Write it") && prompt.contains("half done: half.txt"))
        try Data("whole".utf8).write(to: file)
        return "finished"
    }
    let result = try await bridge.delegate(brief: "Write it", cwd: fixture.project.path, provider: nil, timeout: 60)
    #expect(result.status == "needs_handoff" && result.provider == EngineAgent.codex.providerID && fixture.text("half.txt") == "whole")
    // One that failed is not away. It only comes after the others for a while.
    #expect(fixture.configuration.cooldown(.kimi)?.reason == .failure)
    #expect(try bridge.select(nil) == .codex)
    #expect(try bridge.select(nil, taken: [.codex]) == .kimi)
}

@Test func theUsersOrderDecidesWhoIsNextAndEveryoneGetsOneTry() async throws {
    let fixture = try CrewFixture([.kimi, .minimax, .codex], policy: DelegationPolicy(orders: ["code": [.minimax, .codex, .kimi]])); defer { fixture.remove() }
    let seen = Overlap()
    let bridge = fixture.bridge { agent, _, _ in await seen.begin(agent.rawValue); await seen.end(); throw FawalyError.invalid("\(agent.rawValue) broke") }
    do {
        _ = try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: 60, kind: "code")
        Issue.record("nobody finished it")
    } catch {
        #expect(error.localizedDescription.hasPrefix("No worker could finish this task."))
        for name in ["minimax", "codex", "kimi"] { #expect(error.localizedDescription.contains("\(name) broke")) }
    }
    #expect(await seen.order == ["minimax", "codex", "kimi"])
}

@Test func workNeverMovesToAWorkerThatBillsPerUseWithoutPermission() async throws {
    let fixture = try CrewFixture([.kimi, .minimax]) { $0.allowPaidWorkers = false }; defer { fixture.remove() }
    try APIAssistantStore(root: fixture.root).save(APIAssistant.preset(.minimax))
    #expect(fixture.configuration.billingLabel(.minimax) != "subscription")
    let seen = Overlap()
    let bridge = fixture.bridge { agent, _, _ in await seen.begin(agent.rawValue); await seen.end(); throw FawalyError.invalid(WorkerProcess.stoppedPrefix + "You've reached your 5-hour usage limit.") }
    await #expect(throws: FawalyError.self) { try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: 60) }
    #expect(await seen.order == ["kimi"])
}

@Test func theUsersOwnStopIsNotHandedToSomeoneElse() async throws {
    let fixture = try CrewFixture([.kimi, .codex]); defer { fixture.remove() }
    let result = try await fixture.bridge { _, _, _ in throw WorkerStopped() }.delegate(brief: "x", cwd: nil, provider: nil, timeout: 60)
    #expect(result.status == "cancelled" && result.provider == EngineAgent.kimi.providerID)
    #expect(try fixture.jobs().count == 1 && fixture.configuration.lastCooldown(.kimi) == nil)
}

@Test func aServicesOwnRenewalTimeIsRead() {
    let now = Date(timeIntervalSince1970: 1_766_600_000)
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
    #expect(Cooldown.renewal("Claude AI usage limit reached|1766603600", now: now) == Date(timeIntervalSince1970: 1_766_603_600))
    #expect(Cooldown.renewal("Try again in 2h 5m", now: now) == now.addingTimeInterval(7_500))
    #expect(Cooldown.renewal("Rate limited. Retry after 45 seconds", now: now) == now.addingTimeInterval(45))
    let clock = Cooldown.renewal("Your limit resets 11pm", now: now, calendar: calendar)
    #expect(clock.map { calendar.component(.hour, from: $0) } == 23 && clock.map { $0 > now } == true)
    #expect(Cooldown.renewal("Your quota will reset when the current 5-hour window ends.", now: now) == nil)
    // A wrong or far time never keeps a worker away for long, or not at all.
    #expect(Cooldown(reason: .plan, since: now, until: now.addingTimeInterval(9 * 86_400)).until == now.addingTimeInterval(6 * 3_600))
    #expect(Cooldown(reason: .plan, since: now, until: now.addingTimeInterval(-9)).until == now.addingTimeInterval(60))
}

// MARK: Several at once

@Test func aSplitTaskRunsOnTwoWorkersAtTheSameTimeAndComesBackWhole() async throws {
    let fixture = try CrewFixture([.kimi, .minimax]); defer { fixture.remove() }
    let seen = Overlap(), project = fixture.project
    let bridge = fixture.bridge { agent, prompt, _ in
        await seen.begin(agent.rawValue)
        // Each waits for the other, which only works when both really run together.
        for _ in 0..<500 where await seen.most < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let name = String(prompt.prefix(2))
        try Data("\(name) by \(agent.rawValue)".utf8).write(to: project.appendingPathComponent(name + ".txt"))
        await seen.end()
        return "translated " + name
    }
    let result = try await bridge.delegate(parts: [.init(brief: "ar texts", files: ["ar.txt"]), .init(brief: "tr texts", files: ["tr.txt"])], cwd: project.path, timeout: 60)
    #expect(await seen.most == 2)
    #expect(result.status == "complete" && result.finished == 2 && result.unexpectedChanges.isEmpty)
    #expect(result.parts.map(\.finalMessage) == ["translated ar", "translated tr"], "in the order they were asked for")
    #expect(result.parts.map(\.changedFiles) == [["ar.txt"], ["tr.txt"]], "each part lists only its own files")
    #expect(Set(result.parts.compactMap(\.provider)) == [EngineAgent.kimi.providerID, EngineAgent.minimax.providerID])
    #expect(fixture.text("ar.txt")?.hasPrefix("ar by") == true && fixture.text("tr.txt")?.hasPrefix("tr by") == true)
    let jobs = try fixture.jobs()
    #expect(jobs.count == 2 && Set(jobs.compactMap(\.part?.number)) == [1, 2] && Set(jobs.compactMap(\.part?.batch)) == [result.batchId])
}

@Test func thePartsOfAWorkerThatHitsItsLimitGoToTheOthers() async throws {
    let fixture = try CrewFixture([.kimi, .minimax, .zai]); defer { fixture.remove() }
    let bridge = fixture.bridge { agent, prompt, _ in
        if agent == .kimi { throw rateLimited }
        try await Task.sleep(for: .milliseconds(30))
        return agent.rawValue + " did " + prompt.prefix(1)
    }
    let result = try await bridge.delegate(parts: (1...6).map { .init(brief: "\($0) of the texts") }, cwd: nil, timeout: 60)
    #expect(result.status == "complete" && result.parts.count == 6)
    for (index, part) in result.parts.enumerated() {
        #expect(part.status == "completed" && part.finalMessage.hasSuffix("did \(index + 1)") && part.provider != EngineAgent.kimi.providerID)
    }
    #expect(result.parts.filter { $0.handedOverBy != nil }.count == 1, "it gets no second part while it rests")
    #expect(try fixture.jobs().filter { $0.worker == .kimi }.map(\.status) == ["handed_over"])
}

@Test func aPartNobodyCanFinishIsNamedAndTheRestIsKept() async throws {
    let fixture = try CrewFixture([.kimi, .minimax]); defer { fixture.remove() }
    let bridge = fixture.bridge { _, prompt, _ in
        if prompt.hasPrefix("bad") { throw FawalyError.invalid("cannot do this one") }
        return "good"
    }
    let result = try await bridge.delegate(parts: [.init(brief: "bad", title: "Hard one"), .init(brief: "fine")], cwd: nil, timeout: 60)
    #expect(result.status == "incomplete" && result.finished == 1)
    #expect(result.parts[0].status == "unfinished" && result.parts[0].finalMessage.contains("cannot do this one") && result.parts[1].finalMessage == "good")
    #expect(result.nextStep.contains("part 1 (Hard one)"))
}

@Test func oneAtATimeAndInOrderNeverOverlap() async throws {
    for inOrder in [true, false] {
        let fixture = try CrewFixture([.kimi, .minimax, .zai], policy: DelegationPolicy(oneAtATime: inOrder ? nil : true)); defer { fixture.remove() }
        let seen = Overlap()
        let bridge = fixture.bridge { _, prompt, _ in
            await seen.begin(String(prompt.prefix(1)))
            try await Task.sleep(for: .milliseconds(30))
            await seen.end()
            return "ok"
        }
        let result = try await bridge.delegate(parts: (1...3).map { .init(brief: "\($0)") }, cwd: nil, timeout: 60, inOrder: inOrder)
        #expect(result.status == "complete")
        #expect(await seen.most == 1)
        #expect(await seen.order == ["1", "2", "3"])
    }
}

@Test func inOrderNothingRunsAfterAPartThatWasNotFinished() async throws {
    let fixture = try CrewFixture([.kimi]); defer { fixture.remove() }
    let seen = Overlap()
    let bridge = fixture.bridge { _, prompt, _ in await seen.begin(prompt); await seen.end(); throw FawalyError.invalid("broke") }
    let result = try await bridge.delegate(parts: [.init(brief: "first"), .init(brief: "second")], cwd: nil, timeout: 60, inOrder: true)
    #expect(result.status == "incomplete" && result.finished == 0)
    #expect(await seen.order == ["first"])
    #expect(result.parts[1].finalMessage == "Not started.")
}

@Test func partsMayNotShareAFileAndStrayChangesAreReported() async throws {
    let fixture = try CrewFixture([.kimi, .minimax]); defer { fixture.remove() }
    let project = fixture.project
    let quiet = fixture.bridge { _, _, _ in Issue.record("nothing may start"); return "" }
    for files in [["src/a.txt", "src"], ["A.txt", "a.txt"], ["../x", "b"], ["*.txt", "b"], ["/etc/hosts", "b"], [".git/config", "b"]] {
        await #expect(throws: FawalyError.self) {
            try await quiet.delegate(parts: files.map { .init(brief: "x", files: [$0]) }, cwd: project.path, timeout: 60)
        }
    }
    await #expect(throws: FawalyError.self) { try await quiet.delegate(parts: [.init(brief: "x", files: ["a"]), .init(brief: "y")], cwd: nil, timeout: 60) }
    let bridge = fixture.bridge { _, prompt, _ in
        if prompt.hasPrefix("one") { for file in ["one.txt", "stray.txt"] { try Data("x".utf8).write(to: project.appendingPathComponent(file)) } }
        return "ok"
    }
    let result = try await bridge.delegate(parts: [.init(brief: "one", files: [project.path + "/one.txt"]), .init(brief: "two")], cwd: project.path, timeout: 60)
    #expect(result.parts.map(\.changedFiles) == [["one.txt"], []] && result.unexpectedChanges == ["stray.txt"])
    #expect(result.nextStep.contains("outside every part"))
}

@Test func theProjectIsHeldForTheWholeSplitTask() async throws {
    let fixture = try CrewFixture([.kimi, .minimax]); defer { fixture.remove() }
    let configuration = fixture.configuration, project = fixture.project
    let bridge = fixture.bridge { _, _, _ in
        #expect(throws: FawalyError.self) { _ = try configuration.lockProject(project) }
        return "ok"
    }
    #expect(try await bridge.delegate(parts: [.init(brief: "a", files: ["a"]), .init(brief: "b", files: ["b"])], cwd: project.path, timeout: 60).status == "complete")
    let descriptor = try configuration.lockProject(project)
    close(descriptor)
}

@Test func theDesignPartOfASplitTaskStaysWithTheDesignAdvisor() async throws {
    let fixture = try CrewFixture([.kimi, .minimax], designer: .codex); defer { fixture.remove() }
    let working = fixture.bridge { agent, _, _ in agent.rawValue }
    let parts: [EngineBridge.BatchPart] = [.init(brief: "a screen", kind: "design"), .init(brief: "code", kind: "code")]
    let result = try await working.delegate(parts: parts, cwd: nil, timeout: 60)
    #expect(result.parts.map(\.finalMessage) == ["codex", "kimi"])
    let limited = fixture.bridge { agent, _, _ in if agent == .codex { throw rateLimited }; return agent.rawValue }
    let held = try await limited.delegate(parts: parts, cwd: nil, timeout: 60)
    #expect(held.status == "incomplete" && held.parts[1].isFinished && held.parts[0].finalMessage.contains("design part is waiting"))
}

@Test func thePrimaryCanSplitWorkOverMCP() async throws {
    let fixture = try CrewFixture([.kimi, .minimax]); defer { fixture.remove() }
    let server = EngineMCP(bridge: fixture.bridge { _, prompt, _ in "did " + prompt })
    var initialized = false
    _ = await server.handle(Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.utf8), initialized: &initialized)
    func call(_ arguments: String) async throws -> [String: Any] {
        let reply = await server.handle(Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"delegate_batch","arguments":\#(arguments)}}"#.utf8), initialized: &initialized)
        return try #require(reply?["result"] as? [String: Any])
    }
    let good = try await call(#"{"tasks":[{"brief":"one","title":"One"},{"brief":"two","kind":"research"}],"timeout":"5m"}"#)
    #expect(good["isError"] as? Bool != true)
    let content = try #require((good["content"] as? [[String: Any]])?.first?["text"] as? String)
    let body = try #require(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
    #expect(body["status"] as? String == "complete" && (body["parts"] as? [[String: Any]])?.compactMap { $0["finalMessage"] as? String } == ["did one", "did two"])
    for wrong in [#"{"tasks":[{"brief":"only one"}]}"#, #"{"tasks":"x"}"#, #"{"tasks":[{"brief":"a"},{"title":"no brief"}]}"#, #"{"tasks":[{"brief":"a"},{"brief":"b","files":"x"}]}"#, "{}"] {
        #expect(try await call(wrong)["isError"] as? Bool == true, "\(wrong)")
    }
}

// MARK: What the user sees

@Test func theTeamCardShowsWhoWorksWhoRestsAndWhoNeedsTheUser() {
    let team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi, .minimax, .zai, .codex], designer: .openrouter)
    let now = Date(), batch = UUID()
    var job = TeamJob(primary: .claude, worker: .minimax, title: "Translate")
    job.part = .init(batch: batch, number: 2, of: 5)
    let failed = Cooldown(reason: .failure, since: now), over = Cooldown(reason: .plan, since: now.addingTimeInterval(-4_000))
    let crew = CrewMember.crew(team, policy: DelegationPolicy(orders: ["general": [.zai, .kimi, .minimax, .codex]]), jobs: [job],
                               cooldowns: [.zai: over, .codex: failed], issues: [TeamIssue(problem: .signInNeeded, agent: .kimi)], now: now)
    #expect(crew.map(\.agent) == [.zai, .kimi, .minimax, .codex, .openrouter] && crew.map(\.place) == [1, 2, 3, 4, nil])
    #expect(crew.map(\.doing) == [.ready, .needsUser(TeamIssue(problem: .signInNeeded, agent: .kimi)), .working(job), .waitingTurn(failed), .ready])
    #expect(crew[1].text(arabic: true, named: true) == "محتاج تسجيل دخول." && crew[1].text(arabic: false, named: true) == "Needs you to sign in.")
    #expect(crew[1].text(arabic: false) == "Kimi needs you to sign in.")
    #expect(job.note(arabic: true) == "جزء 2 من 5" && job.note(arabic: false) == "Part 2 of 5")
}
