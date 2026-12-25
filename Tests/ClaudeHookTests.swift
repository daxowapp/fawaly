import Foundation
import Testing
@testable import FawalyApp

private struct HookFixture {
    let base: URL, root: URL, home: URL, project: URL
    let responder: ClaudeHookResponder
    var hook: HookFile { HookFile(.claude, root: root, home: home)! }
    var settings: URL { home.appendingPathComponent(".claude/settings.json") }

    init(ready: Bool = true, arabic: Bool = false, allowDirectEdits: Bool? = nil) throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-hook-test-" + UUID().uuidString).resolvingSymlinksInPath()
        root = base.appendingPathComponent("it's data"); home = base.appendingPathComponent("home"); project = base.appendingPathComponent("project")
        for folder in [root, home, project] { try Paths.ensurePrivateDirectory(folder) }
        var state = WorkshopState()
        state.arabic = arabic
        state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi])
        state.allowDirectEdits = allowDirectEdits
        try WorkshopStore(root: root).save(state)
        // The store refuses projects outside the home folder, and this one is temporary.
        try JSONEncoder().encode([project.path]).write(to: root.appendingPathComponent("engine-workspaces.json"))
        responder = ClaudeHookResponder(bridge: EngineBridge(configuration: .init(root: root), client: .claude, ready: { _ in ready }))
    }

    func send(_ event: String, _ tool: [String: Any] = [:], in folder: URL? = nil) throws -> [String: Any]? {
        var input: [String: Any] = ["session_id": "s-1", "tool_input": tool]
        input["cwd"] = folder?.path
        return responder.respond(event, input: try JSONSerialization.data(withJSONObject: input))
    }
    func edit(_ event: String = "pre-tool-use", _ path: String? = nil) throws -> String? {
        let file = path ?? project.appendingPathComponent("new/a.txt").path
        return (try send(event, ["file_path": file, "content": "x"])?["hookSpecificOutput"] as? [String: Any])?["permissionDecision"] as? String
    }
    func notice(_ event: String) throws -> String? { try send(event)?["systemMessage"] as? String }
    func handOver() throws {
        var job = TeamJob(primary: .claude, worker: .kimi, title: "t")
        job.status = "failed"; job.finished = Date()
        try TeamJobLog(root: root).save(job)
        Thread.sleep(forTimeInterval: 0.005)
    }
}

@Test func claudeCodeGetsItsOrdersAndTheUserSeesThem() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    let start = try #require(try fixture.send("session-start"))
    let context = try #require((start["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String)
    #expect(context.contains("Workers ready now: Kimi") && context.contains("delegate"))
    #expect((start["systemMessage"] as? String)?.contains("Claude will hand work to: Kimi") == true)
    let prompt = try #require((try fixture.send("prompt")?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String)
    #expect(prompt.contains("fawaly_team delegate tool (Kimi)"))
}

@Test func workersWriteInTheApprovedFolderTheChatRunsIn() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    let inside = fixture.project.appendingPathComponent("src")
    try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
    func order(_ event: String, _ folder: URL) throws -> String {
        try #require((try fixture.send(event, in: folder)?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String)
    }
    for event in ["session-start", "prompt"] {
        #expect(try order(event, fixture.project).contains("cwd \"\(fixture.project.path)\""))
        #expect(try order(event, inside).contains("cwd \"\(fixture.project.path)\""), "a delegate cwd is the approved folder itself")
        #expect(try order(event, fixture.home).contains("has not approved this folder"))
    }
    #expect((try fixture.send("session-start", in: fixture.home)?["systemMessage"] as? String)?.contains("may not edit this folder yet") == true)
    #expect((try fixture.send("session-start", in: fixture.project)?["systemMessage"] as? String)?.contains("may not edit") == false)
    #expect(try fixture.responder.bridge.status().approvedProjects == [fixture.project.path])
}

@Test func theUserIsToldWhenNoWorkerIsReady() throws {
    let fixture = try HookFixture(ready: false); defer { try? FileManager.default.removeItem(at: fixture.base) }
    #expect(try fixture.notice("session-start")?.contains("no worker is ready") == true)
    #expect(try fixture.send("prompt") == nil)
    #expect(try fixture.edit() == nil, "nobody could take the work, so it is not held")
}

@Test func directEditsWaitForDelegationOrTheUsersAgreement() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    _ = try fixture.send("session-start"); _ = try fixture.send("prompt")
    #expect(try fixture.edit("pre-tool-use", fixture.base.appendingPathComponent("elsewhere.txt").path) == nil)
    #expect(try fixture.edit() == "deny")
    #expect(try fixture.edit() == "ask")
    _ = try fixture.edit("post-tool-use")
    #expect(try fixture.edit() == nil, "the user agreed")
    _ = try fixture.send("prompt")
    #expect(try fixture.edit() == "deny", "the next request is new work")
    try fixture.handOver()
    #expect(try fixture.edit() == nil, "even a failed hand-over must not block the work")
}

@Test func enforcementCanBeTurnedOff() throws {
    let fixture = try HookFixture(allowDirectEdits: true); defer { try? FileManager.default.removeItem(at: fixture.base) }
    _ = try fixture.send("prompt")
    #expect(try fixture.edit() == nil)
}

@Test func aFewSmallEditsDoNotNeedAWorker() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    _ = try fixture.send("prompt")
    let small = ["file_path": fixture.project.appendingPathComponent("a.txt").path, "old_string": "a", "new_string": "b"]
    for _ in 0..<ClaudeHookResponder.smallEditsPerRequest {
        #expect(try fixture.send("pre-tool-use", small) == nil)
        _ = try fixture.send("post-tool-use", small)
    }
    #expect(try fixture.send("pre-tool-use", small) != nil, "many small edits are one large one")
}

@Test func theUserSeesWhoDidTheWork() throws {
    let fixture = try HookFixture(arabic: true); defer { try? FileManager.default.removeItem(at: fixture.base) }
    #expect(TeamPulse.read(root: fixture.root, jobs: []).lastSeen == nil)
    _ = try fixture.send("session-start"); _ = try fixture.send("prompt")
    #expect(try fixture.notice("stop") == nil, "a plain answer needs no report")
    _ = try fixture.edit("post-tool-use")
    #expect(try fixture.notice("stop")?.contains("ما اتوزّعش") == true)
    try fixture.handOver()
    #expect(try fixture.notice("stop")?.contains("Kimi × 1") == true)
    let pulse = TeamPulse.read(root: fixture.root, jobs: try TeamJobLog(root: fixture.root).recent())
    #expect(pulse.lastSeen != nil && pulse.delegated == 1 && pulse.directEdits == 1)
    _ = try fixture.send("prompt")
    #expect(try fixture.notice("stop") == nil, "each request is reported once")
}

@Test func anotherPrimaryAndUnsafeInputAreLeftAlone() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    #expect(fixture.responder.respond("pre-tool-use", input: Data("not json".utf8)) == nil)
    #expect(ClaudeSession.file("../escape", root: fixture.root) == nil)
    var state = try WorkshopStore(root: fixture.root).load()
    state.team = TeamSettings(primary: .codex, advisor: nil, workers: [.kimi]); try WorkshopStore(root: fixture.root).save(state)
    #expect(try fixture.send("session-start") == nil)
}

@Test func installingHooksKeepsTheUsersOwnSettings() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    #expect(!fixture.hook.installed)
    try fixture.hook.install()
    #expect(fixture.hook.installed)
    try fixture.hook.remove()
    #expect(!fixture.hook.installed)

    let own: [String: Any] = ["model": "opus", "hooks": ["Stop": [["hooks": [["type": "command", "command": "say done"]]]],
                                                         "PreToolUse": [["matcher": "Bash", "hooks": [["type": "command", "command": "check"]]]]]]
    try JSONSerialization.data(withJSONObject: own).write(to: fixture.settings)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.settings.path)
    try fixture.hook.install()
    let once = try Data(contentsOf: fixture.settings)
    try fixture.hook.install()
    #expect(try Data(contentsOf: fixture.settings) == once)
    #expect(fixture.hook.installed)
    #expect((try FileManager.default.attributesOfItem(atPath: fixture.settings.path)[.posixPermissions] as? NSNumber)?.intValue == 0o644)
    try fixture.hook.remove()
    let left = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture.settings)) as? NSDictionary
    #expect(left == own as NSDictionary)
}

@Test func anUnreadableSettingsFileIsNeverOverwritten() throws {
    let fixture = try HookFixture(); defer { try? FileManager.default.removeItem(at: fixture.base) }
    try Paths.ensurePrivateDirectory(fixture.settings.deletingLastPathComponent())
    for text in ["{ broken", #"{"hooks": "text"}"#] {
        try Data(text.utf8).write(to: fixture.settings)
        #expect(throws: FawalyError.self) { try fixture.hook.install() }
        #expect(try String(contentsOf: fixture.settings, encoding: .utf8) == text)
    }
}

@Test func teamToolsStayVisibleToClaudeCode() {
    let visible = EngineMCP.tools.filter { ($0["_meta"] as? [String: Any])?["anthropic/alwaysLoad"] as? Bool == true }.compactMap { $0["name"] as? String }
    #expect(Set(visible) == ["roster_get", "delegate", "delegate_batch", "delegate_long", "consult", "review"])
}
