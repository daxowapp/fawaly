import Foundation
import Testing
@testable import FawalyApp

private struct DesignFixture {
    let base: URL, root: URL, project: URL
    var state = WorkshopState()

    init(designer: EngineAgent? = .codex, workers: [EngineAgent] = [.kimi]) throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-design-" + UUID().uuidString).resolvingSymlinksInPath()
        root = base.appendingPathComponent("data"); project = base.appendingPathComponent("project")
        for folder in [root, project] { try Paths.ensurePrivateDirectory(folder) }
        state.arabic = false
        state.team = TeamSettings(primary: .claude, advisor: nil, workers: workers, designer: designer)
        try save()
        // The store refuses projects outside the home folder, and this one is temporary.
        try JSONEncoder().encode([project.path]).write(to: root.appendingPathComponent("engine-workspaces.json"))
    }
    func save() throws { try WorkshopStore(root: root).save(state) }
    func remove() { try? FileManager.default.removeItem(at: base) }

    func bridge(ready: @escaping @Sendable (EngineAgent) -> Bool = { _ in true }) -> EngineBridge {
        EngineBridge(configuration: .init(root: root), client: .claude, worker: { agent, prompt, _, _ in agent.rawValue + "|" + prompt }, ready: ready)
    }
    func send(_ event: String, _ tool: [String: Any] = [:], extra: [String: Any] = [:], ready: @escaping @Sendable (EngineAgent) -> Bool = { _ in true }) throws -> [String: Any]? {
        ClaudeHookResponder(bridge: bridge(ready: ready)).respond(event, input: try JSONSerialization.data(withJSONObject: ["session_id": "s-1", "tool_input": tool].merging(extra) { $1 }))
    }
    func edit(_ name: String, _ content: String = "x", event: String = "pre-tool-use", ready: @escaping @Sendable (EngineAgent) -> Bool = { _ in true }) throws -> (decision: String, reason: String)? {
        let reply = try send(event, ["file_path": project.appendingPathComponent(name).path, "content": content], ready: ready)?["hookSpecificOutput"] as? [String: Any]
        return (reply?["permissionDecision"] as? String).map { ($0, reply?["permissionDecisionReason"] as? String ?? "") }
    }
    func order(_ event: String, ready: @escaping @Sendable (EngineAgent) -> Bool = { _ in true }) throws -> String {
        (try send(event, ready: ready)?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String ?? ""
    }
    func log(_ worker: EngineAgent, kind: String, files: [String]? = nil) throws {
        var job = TeamJob(primary: .claude, worker: worker, title: "t")
        job.status = "completed"; job.finished = Date(); job.kind = kind; job.interfaceFiles = files
        try TeamJobLog(root: root).save(job)
        Thread.sleep(forTimeInterval: 0.005)
    }
}

@Test func theDesignAdvisorIsARoleOfItsOwn() throws {
    let old = try JSONDecoder().decode(TeamSettings.self, from: Data(#"{"primary":"claude","advisor":"codex","workers":["kimi"]}"#.utf8))
    #expect(old.designer == nil, "a team saved before the role existed still opens")
    var team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi], designer: .codex)
    try team.validate()
    #expect(team.supporters.contains(.codex) && team.taskTakers == [.kimi, .codex])
    team.workers.append(.codex)
    try team.validate()
    #expect(team.taskTakers == [.kimi, .codex], "one assistant may hold both roles")
    team.choosePrimary(.codex)
    #expect(team.designer == nil && !team.workers.contains(.codex))
    team.designer = .codex
    #expect(throws: FawalyError.self) { try team.validate() }
}

@Test func designWorkGoesToTheDesignAdvisorOnly() async throws {
    var fixture = try DesignFixture(); defer { fixture.remove() }
    let bridge = fixture.bridge()
    let design = try await bridge.delegate(brief: "Checkout screen", cwd: nil, provider: nil, timeout: nil, kind: "design")
    #expect(design.provider == EngineAgent.codex.providerID)
    #expect(design.finalMessage.contains("UI/UX design advisor") && design.finalMessage.hasSuffix("Checkout screen"))
    #expect(try TeamJobLog(root: fixture.root).recent().first?.isDesign == true)
    #expect(try await bridge.delegate(brief: "Parser", cwd: nil, provider: nil, timeout: nil, kind: "code").finalMessage == "kimi|Parser")
    #expect(try await bridge.delegate(brief: "Parser", cwd: nil, provider: EngineAgent.codex.providerID, timeout: nil).finalMessage == "codex|Parser", "asked by name, it takes other work")
    await #expect(throws: FawalyError.self) { try await bridge.delegate(brief: "x", cwd: nil, provider: EngineAgent.kimi.providerID, timeout: nil, kind: "design") }
    // Nobody steps in for it in silence.
    do {
        _ = try await fixture.bridge(ready: { $0 != .codex }).delegate(brief: "x", cwd: nil, provider: nil, timeout: nil, kind: "design")
        Issue.record("another worker took the design")
    } catch { #expect(error.localizedDescription.contains("Tell the user now")) }
    fixture.state.team?.designer = nil; try fixture.save()
    #expect(try await bridge.delegate(brief: "x", cwd: nil, provider: nil, timeout: nil, kind: "design").finalMessage == "kimi|x", "without the role it is ordinary work")
}

@Test func interfaceFilesAreRecognised() throws {
    for file in ["a/style.CSS", "Button.tsx", "index.html", "Card.vue", "Main.storyboard", "app/res/layout/main.xml"] { #expect(DesignWork.isInterface("/none/" + file)) }
    for file in ["a.json", "server.go", "values.xml", "notes.md", "model.swift", "api.ts", "vite.config.ts"] { #expect(!DesignWork.isInterface("/none/" + file)) }
    #expect(DesignWork.isInterface("/none/HomeView.swift", content: "var body: some View"))
    #expect(!DesignWork.isInterface("/none/HomeViewTests.swift", content: "var body: some View"))
    let fixture = try DesignFixture(); defer { fixture.remove() }
    try Data("var body: some View\n".utf8).write(to: fixture.project.appendingPathComponent("Home.swift"))
    try Data("struct A {}\n".utf8).write(to: fixture.project.appendingPathComponent("A.swift"))
    #expect(DesignWork.interfaceFiles(["Home.swift", "A.swift", "gone.css"], in: fixture.project) == ["Home.swift", "gone.css"])
}

@Test func claudeCodeIsToldToSplitOutTheDesign() throws {
    let fixture = try DesignFixture(); defer { fixture.remove() }
    #expect(try fixture.order("session-start").contains("design advisor is Codex"))
    #expect(try fixture.order("prompt").contains("kind \"design\""))
    #expect((try fixture.send("session-start")?["systemMessage"] as? String)?.contains("UI/UX work goes to Codex") == true)
    let down: @Sendable (EngineAgent) -> Bool = { $0 != .codex }
    #expect(try fixture.order("prompt", ready: down).contains("tell the user so before anything else"))
    #expect(try fixture.order("prompt", ready: { _ in false }).contains("cannot take work now"), "also when nobody else is ready")
    #expect((try fixture.send("session-start", ready: down)?["systemMessage"] as? String)?.contains("design advisor is not available") == true)
}

@Test func interfaceEditsWaitForTheDesignAdvisor() throws {
    let fixture = try DesignFixture(); defer { fixture.remove() }
    _ = try fixture.send("session-start"); _ = try fixture.send("prompt")
    try fixture.log(.kimi, kind: "code")
    #expect(try fixture.edit("server.go") == nil, "the logic was handed over")
    let first = try #require(try fixture.edit("app.css"))
    #expect(first.decision == "deny" && first.reason.contains("Codex") && first.reason.contains("kind \"design\""))
    #expect(try fixture.edit("app.css")?.decision == "ask")
    _ = try fixture.edit("app.css", event: "post-tool-use")
    #expect(try fixture.edit("app.css") == nil, "the user agreed")
    _ = try fixture.send("prompt")
    #expect(try fixture.edit("app.css")?.decision == "deny", "the next request is new work")
    try fixture.log(.codex, kind: "design")
    #expect(try fixture.edit("app.css") == nil)
}

@Test func theUserDecidesWhenTheDesignAdvisorIsDown() throws {
    var fixture = try DesignFixture(); defer { fixture.remove() }
    let down: @Sendable (EngineAgent) -> Bool = { $0 != .codex }
    _ = try fixture.send("prompt", ready: down)
    let asked = try #require(try fixture.edit("app.css", ready: down))
    #expect(asked.decision == "ask" && asked.reason.contains("not available"))
    _ = try fixture.edit("app.css", event: "post-tool-use", ready: down)
    #expect(try fixture.edit("app.css", ready: down) == nil)
    #expect((try fixture.send("stop", ready: down)?["systemMessage"] as? String)?.contains("did not go to your design advisor (Codex), because") == true)
    fixture.state.arabic = true; try fixture.save()
    #expect((try fixture.send("stop", ready: down)?["systemMessage"] as? String)?.contains("جزء التصميم ما راحش") == true)
}

@Test func aFinishedReplyIsSentBackOnceForTheDesign() throws {
    let fixture = try DesignFixture(); defer { fixture.remove() }
    _ = try fixture.send("prompt")
    try fixture.log(.kimi, kind: "code", files: ["app.css"])
    #expect(try fixture.send("stop")?["decision"] as? String == "block")
    #expect((try fixture.send("stop")?["systemMessage"] as? String)?.contains("did not go to your design advisor") == true, "never twice")
    _ = try fixture.send("prompt")
    try fixture.log(.kimi, kind: "code", files: ["app.css"])
    #expect(try fixture.send("stop", extra: ["stop_hook_active": true])?["decision"] == nil)
    try fixture.log(.codex, kind: "design")
    let done = try fixture.send("stop")?["systemMessage"] as? String
    #expect(done?.contains("Codex × 1 (design 1)") == true && done?.contains("⚠️") == false)
    _ = try fixture.send("prompt")
    try fixture.log(.kimi, kind: "code")
    #expect(try fixture.send("stop")?["decision"] == nil, "nothing on screen changed")
}

@Test func aWorkersInterfaceChangesPointToTheDesignAdvisor() async throws {
    let fixture = try DesignFixture(); defer { fixture.remove() }
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-design-project-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(project); defer { try? FileManager.default.removeItem(at: project) }
    let config = EngineConfiguration(root: fixture.root)
    _ = try config.allowWorkspace(project.path)
    let bridge = EngineBridge(configuration: config, client: .claude, worker: { agent, _, workspace, _ in
        try Data(agent.rawValue.utf8).write(to: workspace!.appendingPathComponent("app.css")); return "done"
    }, ready: { _ in true })
    let code = try await bridge.delegate(brief: "x", cwd: project.path, provider: nil, timeout: 5, kind: "code")
    #expect(code.nextStep?.contains("app.css") == true && code.nextStep?.contains("Codex") == true)
    #expect(try await bridge.delegate(brief: "x", cwd: project.path, provider: nil, timeout: 5, kind: "design").nextStep == nil)
}

@Test func aBrokenDesignAdvisorShowsInTheCheck() async throws {
    let fixture = try DesignFixture(designer: .minimax); defer { fixture.remove() }
    var link = ClientLink(root: fixture.root, application: fixture.root.appendingPathComponent("app")); link.home = fixture.base
    link.ownCopy = { _, _ in .init(elsewhere: true) }
    let issues = try await TeamHealth(link: link, works: { _ in true }, install: { _ in }).check()
    #expect(issues.contains(TeamIssue(problem: .keyNeeded, agent: .minimax)))
}
