import Foundation
import Testing
@testable import FawalyApp

private func healthRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-health-test-" + UUID().uuidString).resolvingSymlinksInPath()
    try Paths.ensurePrivateDirectory(root.appendingPathComponent("runtimes"))
    return root
}
private func fakeRuntime(_ agent: EngineAgent, _ root: URL) throws {
    let file = root.appendingPathComponent("runtimes/" + agent.rawValue)
    try Data("fixture".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
}
private actor Installed { var agents: [EngineAgent] = []; func add(_ agent: EngineAgent) { agents.append(agent) } }

@Test func aRepairInstallsMissingToolsEvenWhenOneFails() async throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    var state = WorkshopState()
    state.team = TeamSettings(primary: .claude, advisor: .codex, workers: [.kimi])
    try WorkshopStore(root: root).save(state)
    try fakeRuntime(.claude, root); try fakeRuntime(.codex, root)
    let installed = Installed()
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = root.appendingPathComponent("home"); link.ownCopy = { _, _ in .init(elsewhere: true) }
    let health = TeamHealth(link: link, works: { $0 != .codex }, install: { agent in
        await installed.add(agent)
        if agent == .codex { throw FawalyError.invalid("offline") }
        try fakeRuntime(agent, root)
    })
    let before = try await health.check()
    #expect(before.contains(TeamIssue(problem: .toolMissing, agent: .codex)) && before.contains(TeamIssue(problem: .toolMissing, agent: .kimi)))
    #expect(before.contains(TeamIssue(problem: .notConnected, agent: .claude)) && before.contains(TeamIssue(problem: .noProject)))
    let result = try await health.repair(unattended: true)
    #expect(await installed.agents == [.codex, .kimi])
    #expect(result.failures.map(\.message) == ["offline"])
    #expect(!result.issues.contains(TeamIssue(problem: .toolMissing, agent: .kimi)))
    #expect(result.issues.contains(TeamIssue(problem: .notConnected, agent: .claude)), "an unattended repair never makes the first connection")
}

@Test func anExistingConnectionWithoutHooksIsRepairedUnattended() async throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi])
    try WorkshopStore(root: root).save(state)
    try fakeRuntime(.claude, root); try fakeRuntime(.kimi, root)
    let home = root.appendingPathComponent("home"), launcher = ClientLauncher(root: root).url
    for folder in [home, launcher.deletingLastPathComponent()] { try Paths.ensurePrivateDirectory(folder) }
    try Data("#!/bin/sh\n".utf8).write(to: launcher); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
    func register(_ command: String) throws {
        let settings = ["mcpServers": ["fawaly_team": ["command": command, "args": ["mcp", "--client", "claude"]] as [String: Any]]]
        try JSONSerialization.data(withJSONObject: settings).write(to: home.appendingPathComponent(".claude.json"))
    }
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = home; link.ownCopy = { _, _ in .init(elsewhere: true) }
    let health = TeamHealth(link: link, works: { _ in true }, install: { _ in })
    try register("/usr/bin/true")
    #expect(try await health.check().contains(TeamIssue(problem: .connectedElsewhere, agent: .claude)))
    try register("/nowhere/Fawaly Rebuilt.app/Contents/MacOS/Fawaly Rebuilt")
    #expect(try await health.check().contains(TeamIssue(problem: .notConnected, agent: .claude)), "a deleted copy of this app may be replaced")
    try register(launcher.path)
    let unenforced = TeamIssue(problem: .delegationNotEnforced, agent: .claude)
    #expect(try await health.check().contains(unenforced))
    #expect(try await !health.repair(unattended: true).issues.contains(unenforced))
    #expect(HookFile(.claude, root: root, home: home)?.installed == true)
}

@Test func onlyTheReleaseExecutableIsTakenFromAnArchive() {
    #expect(RuntimeInstaller.executableEntry("kimi", listing: "kimi\n") == "kimi")
    #expect(RuntimeInstaller.executableEntry("kimi", listing: "kimi-code/\nkimi-code/LICENSE\nkimi-code/kimi\n") == "kimi-code/kimi")
    #expect(RuntimeInstaller.executableEntry("kimi", listing: "./kimi\n") == "./kimi")
    for listing in ["", "../kimi\n", "/kimi\n", "a/kimi\nb/kimi\n", "kimi/\n"] { #expect(RuntimeInstaller.executableEntry("kimi", listing: listing) == nil) }
}

@Test func aTaskThatMentionsARejectedKeyIsNotARejectedSignIn() {
    let kimi = #"{"role":"tool","content":"server.log: 401 Unauthorized, invalid api key"}"# + "\n" + #"{"role":"assistant","content":"The log says authentication failed."}"#
    #expect(!WorkerProcess.reportsRejectedSignIn(output: kimi, diagnostics: ""))
    #expect(!WorkerProcess.reportsRejectedSignIn(output: #"{"type":"turn.failed","error":{"message":"stream disconnected"}}"#, diagnostics: ""))
    #expect(WorkerProcess.reportsRejectedSignIn(output: "", diagnostics: "Error: Not logged in"))
    #expect(WorkerProcess.reportsRejectedSignIn(output: #"{"type":"turn.failed","error":{"message":"unexpected status 401 Unauthorized"}}"#, diagnostics: ""))
    #expect(WorkerProcess.reportsRejectedSignIn(output: #"{"is_error":true,"api_error_status":401,"result":"x"}"#, diagnostics: ""))
    #expect(WorkerProcess.reportsRejectedSignIn(output: "Not logged in. Run login first.", diagnostics: ""))
    for kimi in ["OAuth provider managed:kimi-code requires login before use", "error: Token refresh unauthorized (401)", "Your sign-in ended. Please run /login again.", "LLM not set, send \"/login\" to login"] {
        #expect(WorkerProcess.reportsRejectedSignIn(output: "", diagnostics: kimi))
    }
}

@Test func oneRejectedRequestDoesNotForceANewSignIn() throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let configuration = EngineConfiguration(root: root)
    try configuration.noteRejectedSignIn(.claude)
    #expect(!configuration.requiresNativeSignIn(.claude))
    configuration.noteAcceptedSignIn(.claude)
    try configuration.noteRejectedSignIn(.claude)
    #expect(!configuration.requiresNativeSignIn(.claude), "a success in between starts over")
    try configuration.noteRejectedSignIn(.claude)
    #expect(configuration.requiresNativeSignIn(.claude))
    try configuration.requireNativeSignIn(.claude, required: false)
    try configuration.noteRejectedSignIn(.claude)
    #expect(!configuration.requiresNativeSignIn(.claude), "a new sign-in starts over")
}

@Test func aKimiTaskKeepsOneDeviceAndOneRefreshLock() throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("official/kimi"), job = root.appendingPathComponent("job")
    for folder in [home.appendingPathComponent("credentials"), job] { try Paths.ensurePrivateDirectory(folder) }
    let credential = home.appendingPathComponent("credentials/kimi-code.json")
    try Data(#"{"access_token":"a"}"#.utf8).write(to: credential)
    try Data().write(to: home.appendingPathComponent("config.toml"))
    try Data("device-1".utf8).write(to: home.appendingPathComponent("device_id"))
    try KimiWorker.prepare(directory: job, authentication: home, workspace: nil)
    let copy = job.appendingPathComponent("kimi-config")
    #expect(try String(contentsOf: copy.appendingPathComponent("device_id"), encoding: .utf8) == "device-1")
    try Data().write(to: copy.appendingPathComponent("oauth/kimi-code"))
    #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("oauth/kimi-code").path), "every task takes the same lock")
    try Data(#"{"access_token":"","refresh_token":""}"#.utf8).write(to: credential)
    #expect(!KimiWorker.hasCredentials(home), "its own CLI gave up on this sign-in")
}

@Test func aPlanRunsThroughClaudeCodeWithOnlyItsOwnKey() throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let plan = try #require(APIAssistant.preset(.zai).billed(byPlan: true))
    try APIAssistantStore(root: root).save(plan)
    let configuration = EngineConfiguration(root: root)
    #expect(configuration.runner(.zai) == .claude && configuration.billingLabel(.zai) == "subscription")
    #expect(configuration.runner(.minimax) == nil && configuration.billingLabel(.minimax) == "provider_account")
    let invocation = try AgentWorker.invocation(.claude, executable: root, directory: root, workspace: nil, codexHome: root,
                                                model: plan.model, plan: .init(plan, key: "plan-key"))
    #expect(invocation.environment["ANTHROPIC_BASE_URL"] == "https://api.z.ai/api/anthropic")
    #expect(invocation.environment["ANTHROPIC_AUTH_TOKEN"] == "plan-key")
    #expect(invocation.environment["CLAUDE_CODE_OAUTH_TOKEN"] == nil)
    #expect(!invocation.arguments.contains { $0.contains("plan-key") })
}

@Test func aPlanUsesOnlyItsOfficialAddress() throws {
    #expect(APIAssistant.suggested(.zai).usesPlan && APIAssistant.suggested(.minimax).usesPlan && !APIAssistant.suggested(.deepseek).usesPlan)
    var plan = APIAssistant.suggested(.zai)
    try plan.validate()
    plan.endpoint = APIAssistant.preset(.zai).endpoint
    #expect(throws: FawalyError.self) { try plan.validate() }
    var other = APIAssistant.preset(.deepseek); other.subscription = true
    #expect(throws: FawalyError.self) { try other.validate() }
    #expect(APIAssistant.suggested(.zai).billed(byPlan: false)?.model == APIAssistant.preset(.zai).model)
}

@Test func aJobWhoseWorkerDiedIsClosedWhileOthersWork() throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let log = TeamJobLog(root: root), configuration = EngineConfiguration(root: root)
    var lost = TeamJob(primary: .claude, worker: .kimi, title: "lost"); lost.started = Date().addingTimeInterval(-300)
    let fresh = TeamJob(primary: .claude, worker: .kimi, title: "fresh")
    try log.save(lost); try log.save(fresh)
    let own = try configuration.lockAssistant(.kimi)
    log.recoverInterrupted(configuration)
    #expect(try log.recent().allSatisfy { $0.status == "running" }, "its worker still holds its lock")
    own.forEach { release(lock: $0) }
    let other = try configuration.lockAssistant(.zai); defer { other.forEach { release(lock: $0) } }
    log.recoverInterrupted(configuration)
    let jobs = try log.recent()
    #expect(jobs.first { $0.id == lost.id }?.status == "interrupted" && jobs.first { $0.id == lost.id }?.reviewRequired == true)
    #expect(jobs.first { $0.id == fresh.id }?.status == "running")
}

@Test func aLostJobIsClosedEvenWhileItsWorkerIsBusyWithTheNext() throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let log = TeamJobLog(root: root), configuration = EngineConfiguration(root: root)
    var lost = TeamJob(primary: .claude, worker: .zai, title: "lost"); lost.started = Date().addingTimeInterval(-3_000)
    var current = TeamJob(primary: .claude, worker: .zai, title: "current"); current.started = Date().addingTimeInterval(-120)
    var other = TeamJob(primary: .claude, worker: .kimi, title: "other"); other.started = Date().addingTimeInterval(-2_000)
    for job in [lost, current, other] { try log.save(job) }
    let locks = try [EngineAgent.zai, .kimi].flatMap(configuration.lockAssistant); defer { locks.forEach { release(lock: $0) } }
    log.recoverInterrupted(configuration)
    let jobs = try log.recent()
    #expect(jobs.first { $0.id == lost.id }?.status == "interrupted", "one worker has one job at a time")
    #expect(jobs.filter { $0.status == "running" }.count == 2)
}

@Test func aResultShowsWhatTheWorkerReallyChanged() async throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-changes-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: project) }
    try Paths.ensurePrivateDirectory(project.appendingPathComponent(".git"))
    for name in ["same.txt", "edited.txt", "removed.txt", ".git/config"] { try Data("a".utf8).write(to: project.appendingPathComponent(name)) }
    try JSONEncoder().encode([project.path]).write(to: root.appendingPathComponent("engine-workspaces.json"))
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi])
    try WorkshopStore(root: root).save(state)
    func delegate(_ worker: @escaping @Sendable () throws -> String) async throws -> EngineBridge.Result {
        try await EngineBridge(configuration: .init(root: root), client: .claude, worker: { _, _, _, _ in try worker() }, ready: { _ in true })
            .delegate(brief: "x", cwd: project.path, provider: nil, timeout: nil)
    }
    #expect(try await delegate { "All done, I edited everything." }.changedFiles == [], "a report without a change is caught")
    let result = try await delegate {
        try Data("longer".utf8).write(to: project.appendingPathComponent("edited.txt"))
        try Data("longer".utf8).write(to: project.appendingPathComponent(".git/config"))
        try FileManager.default.removeItem(at: project.appendingPathComponent("removed.txt"))
        throw FawalyError.invalid("cut off")
    }
    #expect(result.changedFiles == ["edited.txt", "removed.txt"] && result.changedFileCount == 2, "a failed worker's edits are listed too")
    #expect(try TeamJobLog(root: root).recent().first { $0.id == result.jobId }?.changedFiles == result.changedFiles)
    #expect(WorkspaceInventory(project, limit: 1) == nil, "a huge project is unknown, not unchanged")
}

@Test func paidWorkersWaitForTheUserWhileASubscriptionIsOnTheTeam() async throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkshopStore(root: root), assistants = APIAssistantStore(root: root)
    try assistants.save(.preset(.minimax))
    #expect(try assistants.load(.minimax)?.dailyRequestLimit == 5000)
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.minimax, .kimi])
    try store.save(state)
    func bridge(_ ready: Set<EngineAgent>) -> EngineBridge {
        EngineBridge(configuration: .init(root: root), client: .claude, worker: { _, _, _, _ in "ok" }, ready: { ready.contains($0) })
    }
    func provider(_ ready: Set<EngineAgent>, _ pinned: String? = nil) async throws -> String {
        try await bridge(ready).delegate(brief: "x", cwd: nil, provider: pinned, timeout: nil).provider
    }
    let all: Set<EngineAgent> = [.minimax, .kimi]
    #expect(try await provider(all) == EngineAgent.kimi.providerID, "the subscription goes first whatever the order")
    #expect(try bridge(all).projectWorkers() == [.kimi])
    #expect(try bridge(all).status().providers[EngineAgent.minimax.providerID]?.status == "paid_use_not_allowed")
    await #expect(throws: FawalyError.self) { try await provider([.minimax]) }
    await #expect(throws: FawalyError.self) { try await provider(all, EngineAgent.minimax.providerID) }
    state.allowPaidWorkers = true; try store.save(state)
    #expect(try await provider(all) == EngineAgent.minimax.providerID)
    state.allowPaidWorkers = nil; try store.save(state)
    try assistants.save(#require(APIAssistant.preset(.minimax).billed(byPlan: true)))
    #expect(try await provider(all) == EngineAgent.minimax.providerID, "a plan is not paid per use")
    try assistants.save(.preset(.minimax))
    state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.minimax]); try store.save(state)
    await #expect(throws: FawalyError.self, "a team of only paid workers waits for a yes too") { try await provider(all) }
}

@Test func aSecondCopyOfTheAppDoesNotTakeTheTeamFromTheInstalledOne() async throws {
    let root = try healthRoot(); defer { try? FileManager.default.removeItem(at: root) }
    // Outside the temporary folders a connection may not point to.
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-copy-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Paths.ensurePrivateDirectory(folder)
    let installed = folder.appendingPathComponent("it's installed"), copy = folder.appendingPathComponent("copy")
    for file in [installed, copy] {
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
    let launcher = ClientLauncher(root: root)
    try launcher.prepare(application: installed)
    let before = try String(contentsOf: launcher.url, encoding: .utf8)
    try launcher.follow(copy)
    #expect(throws: FawalyError.self) { try launcher.refuseSecondCopy(copy) }
    try launcher.refuseSecondCopy(installed)
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi])
    try WorkshopStore(root: root).save(state)
    let health = TeamHealth(link: ClientLink(root: root, application: copy), works: { _ in false }, install: { _ in Issue.record("a second copy repairs nothing") })
    #expect(try await health.repair(unattended: false).issues == [TeamIssue(problem: .secondCopy)])
    #expect(try String(contentsOf: launcher.url, encoding: .utf8) == before)
    try FileManager.default.removeItem(at: installed)
    try launcher.follow(copy)
    #expect(try String(contentsOf: launcher.url, encoding: .utf8).contains(copy.path), "the installed app is gone, so the launcher follows")
}

@Test func aStoppedWorkerSaysWhyWithoutQuotingTheTaskOrAKey() throws {
    let task = #"{"role":"tool","content":"error: the build failed"}"#
    func reason(_ output: String, _ diagnostics: String = "", _ secrets: [String] = []) -> String? {
        WorkerProcess.failureReason(output: output, diagnostics: diagnostics, secrets: secrets)
    }
    #expect(reason(task) == nil, "what the worker read is not its reason for stopping")
    #expect(reason(task + "\n" + #"{"type":"turn.failed","error":{"message":"You've hit your usage limit.\nTry again at 5 PM."}}"#) == "You've hit your usage limit. Try again at 5 PM.")
    #expect(reason(#"{"is_error":true,"result":"Quota used up"}"#, "a warning") == "Quota used up", "its own report comes first")
    #expect(reason(task, "\u{1B}[31mError: 403 membership expired\u{1B}[0m\nTo resume this session: kimi -r 1\n") == "Error: 403 membership expired")
    #expect(reason("", #"[claude-code:unrecognized_model] {"model":"MiniMax-M4[1m]"}"#) == nil, "it prints this when all is well too")
    #expect(reason("", "key plan-secret-1 was refused", ["plan-secret-1"]) == "key ••• was refused")
    #expect(reason("", String(repeating: "x", count: 900))?.count == 301)
    #expect(WorkerProcess.secrets(["ANTHROPIC_AUTH_TOKEN": "plan-secret-1", "PATH": "/usr/bin:/bin"]) == ["plan-secret-1"])

    let folder = try healthRoot(); defer { try? FileManager.default.removeItem(at: folder) }
    do {
        _ = try AgentWorker.answer(.claude, directory: folder, output: Data(#"{"is_error":true,"result":"Plan limit reached"}"#.utf8), name: "MiniMax")
        Issue.record("a reported failure is not an answer")
    } catch {
        #expect(error.localizedDescription == "The worker stopped. It reported: Plan limit reached")
        #expect(WorkshopCopy.report(error.localizedDescription + " Review the workspace for partial edits.", arabic: true).hasSuffix("Plan limit reached راجع المشروع، ممكن يكون فيه تعديلات ما كملتش."))
        #expect(WorkshopCopy.report(error.localizedDescription, arabic: false) == error.localizedDescription)
    }
}

@Test func aWorkerClosedFromOutsideIsNotBlamedOnItsLastWords() async throws {
    let folder = try healthRoot(); defer { try? FileManager.default.removeItem(at: folder) }
    do {
        _ = try await WorkerProcess.run(program: "/bin/sh", arguments: ["-c", "echo 'loading model' >&2; kill -KILL $$"], environment: ["PATH": "/usr/bin:/bin"], directory: folder, workingDirectory: folder, prompt: "Fixture", timeout: 5)
        Issue.record("it was killed")
    } catch { #expect(error.localizedDescription == "The worker was closed before it finished.") }
}

@Test func aConsultationCountsAsAnAnswer() {
    var record = ConsultRecord(caller: .human, reason: .plan, provider: EngineAgent.kimi.providerID, model: "k", modeAtStart: .important, question: "q", context: nil, rounds: [], created: Date())
    #expect(ConsultLog.lastAnswer(.kimi, [record]) == nil, "it was asked and has not answered")
    let answered = Date()
    record.rounds = [ConsultRound(index: 1, prompt: "q", advice: "a", status: "completed", startedAt: answered.addingTimeInterval(-5), finishedAt: answered)]
    #expect(ConsultLog.lastAnswer(.kimi, [record]) == answered)
    #expect(ConsultLog.lastAnswer(.minimax, [record]) == nil)
}

@Test func aRefusedRequestNamesTheProblemAndHidesTheKey() {
    let body = Data(#"{"error":{"message":"Insufficient balance for key service-key-1"}}"#.utf8)
    #expect(APIWorker.refusal(402, body, key: "service-key-1") == "The account has no balance left. It said: Insufficient balance for key •••")
    #expect(APIWorker.refusal(401, Data("<html>private</html>".utf8), key: "") == "The service rejected the key. Check it on the Accounts page.")
}
