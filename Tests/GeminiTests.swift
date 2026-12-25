import Foundation
import Testing
@testable import FawalyApp

private struct GeminiFixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-gemini-" + UUID().uuidString).resolvingSymlinksInPath()
    var root: URL { base.appendingPathComponent("it's data") }
    var home: URL { base.appendingPathComponent("home") }
    var project: URL { base.appendingPathComponent("project") }
    var link: GeminiLink { GeminiLink(root: root, home: home) }
    var servers: ServerFile { ServerFile(.gemini, home: home)! }
    func config(_ name: String) -> URL { home.appendingPathComponent(".gemini/config/" + name) }

    init(designer: EngineAgent? = nil) throws {
        for folder in [root, home, project] { try Paths.ensurePrivateDirectory(folder) }
        var state = WorkshopState()
        state.arabic = false
        state.team = TeamSettings(primary: .gemini, advisor: nil, workers: [.kimi], designer: designer)
        try WorkshopStore(root: root).save(state)
        try JSONEncoder().encode([project.path]).write(to: root.appendingPathComponent("engine-workspaces.json"))
    }
    func send(_ event: String, _ input: [String: Any] = [:]) throws -> [String: Any] {
        let common: [String: Any] = ["conversationId": "c-1", "rootConversationId": "r-1", "cwd": project.path, "lastUserInput": "x"]
        let bridge = EngineBridge(configuration: .init(root: root), client: .gemini, ready: { _ in true })
        return GeminiHookResponder(bridge: bridge).respond(event, input: try JSONSerialization.data(withJSONObject: common.merging(input) { $1 }))
    }
    func write(_ event: String = "pre-tool-use", _ path: String = "a.swift") throws -> [String: Any] {
        try send(event, ["toolCall": ["id": "1", "name": "write_file", "args": ["Path": path, "Content": "x"]]])
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

@Test func geminiRunsAsAWorkerWithNoWayAroundItsLimits() throws {
    let fixture = try GeminiFixture(); defer { fixture.remove() }
    let invocation = try AgentWorker.invocation(.gemini, executable: URL(fileURLWithPath: "/usr/bin/true"), directory: fixture.base, workspace: fixture.project,
                                                codexHome: fixture.root, model: "gemini-4-neon")
    #expect(invocation.environment["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true" && invocation.environment["GEMINI_API_KEY"] == nil)
    #expect(invocation.environment["DELEGATE_WORKER_DEPTH"] == "1")
    #expect(invocation.arguments.contains("--no-server") && !invocation.arguments.contains("--dangerously-skip-permissions"))
    #expect(Array(invocation.arguments.suffix(2)) == ["--model", "gemini-4-neon"])
    func settings(_ workspace: URL?) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(GeminiWorker.settings(directory: fixture.base, workspace: workspace, home: fixture.home).utf8)) as? [String: Any])
    }
    let edits = try settings(fixture.project), rules = try #require(edits["permissions"] as? [String: [String]])
    #expect(edits["useG1Credits"] as? Bool == false, "it never buys more use")
    #expect(rules["allow"]?.contains("write_file(\(fixture.project.path))") == true)
    for rule in ["command(*)", "mcp(*)", "read_url(*)", "read_file(\(fixture.home.path))"] { #expect(rules["deny"]?.contains(rule) == true, "\(rule)") }
    #expect((try settings(nil)["permissions"] as? [String: [String]])?["deny"]?.contains("write_file(*)") == true, "advice changes no files")
}

@Test func geminiAnswersAndFailuresAreToldApart() throws {
    let fixture = try GeminiFixture(); defer { fixture.remove() }
    let done = Data((#"{"conversation_id":"1","status":"SUCCESS","response":"GEMINI_OK\n","num_turns":1}"# + "\n").utf8)
    #expect(try AgentWorker.answer(.gemini, directory: fixture.base, output: done).hasPrefix("GEMINI_OK"))
    let failed = #"{"status":"ERROR","response":"","error":"5-hour usage limit reached"}"#
    #expect(WorkerProcess.failureReason(output: failed, diagnostics: "error: something else") == "5-hour usage limit reached")
    #expect(PlanLimit.names("5-hour usage limit reached"))
    #expect(throws: FawalyError.self) { try AgentWorker.answer(.gemini, directory: fixture.base, output: Data(failed.utf8)) }
    #expect(WorkerProcess.reportsRejectedSignIn(output: #"{"status":"ERROR","error":"authentication failed or timed out"}"#, diagnostics: ""))
    #expect(!WorkerProcess.reportsRejectedSignIn(output: #"{"status":"SUCCESS","response":"authentication failed is shown when"}"#, diagnostics: ""))
    #expect(GeminiWorker.models("Fetching available models...\ngemini-4-neon-high\tGemini 4 Neon (High)\ngemini-3.8-flash-low\tGemini 3.8 Flash (Low)\n") == ["gemini-4-neon-high", "gemini-3.8-flash-low"])
}

@Test func geminiSignInUsesItsOwnCommandAndIsNeverRead() async throws {
    let fixture = try GeminiFixture(); defer { fixture.remove() }
    try Paths.ensurePrivateDirectory(fixture.root.appendingPathComponent("runtimes"))
    let program = fixture.root.appendingPathComponent("runtimes/gemini")
    try Data("x".utf8).write(to: program); try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
    let configuration = EngineConfiguration(root: fixture.root)
    #expect(!configuration.isReady(.gemini))
    var service = NativeSignIn(configuration: configuration, execute: { command, _, _ in
        #expect(command.arguments == ["login", "--status"])
        return LoginReply(exitCode: 0, output: "Signed in", errorOutput: "")
    })
    #expect(try await service.verify(.gemini) && configuration.isReady(.gemini))
    // The CLI's own words, when the Mac woke without a network.
    service.execute = { _, _, _ in LoginReply(exitCode: 1, output: "", errorOutput: #"Error: could not verify saved credentials: Post "https://oauth2.googleapis.com/token": dial tcp: lookup oauth2.googleapis.com: no such host"#) }
    await #expect(throws: FawalyError.self) { try await service.verify(.gemini) }
    #expect(configuration.isReady(.gemini), "being offline does not sign anyone out")
    for ended in ["Error: not signed in; run 'agy login' to sign in", "Error: saved credentials are expired or revoked"] {
        try configuration.recordNativeSignIn(.gemini, connected: true)
        service.execute = { _, _, _ in LoginReply(exitCode: 1, output: "", errorOutput: ended) }
        #expect(try await !service.verify(.gemini))
        #expect(!configuration.isReady(.gemini))
    }
    #expect(LoginProcess.browserURLs(in: "visit:\n  https://accounts.google.com/o/oauth2/auth?a=b").count == 1)
}

@Test func theTeamJoinsGeminisSettingsAndLeavesTheRest() throws {
    let fixture = try GeminiFixture(); defer { fixture.remove() }
    #expect(!fixture.link.installed)
    try Paths.ensurePrivateDirectory(fixture.config("x").deletingLastPathComponent())
    try Data(#"{"mcpServers":{"mine":{"command":"/bin/mine"}},"other":1}"#.utf8).write(to: fixture.config("mcp_config.json"))
    try Data(#"{"lint":{"Stop":[{"command":"lint"}]}}"#.utf8).write(to: fixture.config("hooks.json"))
    try fixture.servers.register("/launcher", ["mcp", "--client", "gemini"])
    try fixture.link.install()
    #expect(fixture.link.installed)
    let servers = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.config("mcp_config.json"))) as? [String: Any])
    #expect(servers["other"] as? Int == 1 && (servers["mcpServers"] as? [String: Any])?["mine"] != nil)
    #expect(try fixture.servers.server()?["timeoutSeconds"] as? Int == -1, "a worker's task may take longer than three minutes")
    let hooks = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.config("hooks.json"))) as? [String: Any])
    #expect(hooks["lint"] != nil && Set((hooks["fawaly_team"] as? [String: Any] ?? [:]).keys) == ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"])
    try Data("{broken".utf8).write(to: fixture.config("hooks.json"))
    #expect(throws: FawalyError.self) { try fixture.link.install() }
    #expect(try String(contentsOf: fixture.config("hooks.json"), encoding: .utf8) == "{broken", "a file that cannot be read is left alone")
}

@Test func geminiAsPrimaryGetsTheSameOrdersInItsOwnWords() throws {
    let fixture = try GeminiFixture(); defer { fixture.remove() }
    func message(_ reply: [String: Any]) -> [String: Any]? { ((reply["injectSteps"] as? [[String: Any]])?.first)?["systemMessage"] as? [String: Any] }
    let start = try #require(message(fixture.send("session-start")))
    #expect((start["systemMessage"] as? String)?.contains("Workers ready now: Kimi") == true)
    #expect(((start["metadata"] as? [String: Any])?["user_markdown"] as? String)?.contains("Gemini will hand work to: Kimi") == true)
    #expect(try message(fixture.send("prompt", ["invocationNum": 0]))?["systemMessage"] != nil)
    #expect(try fixture.send("prompt", ["invocationNum": 3]).isEmpty, "the order is given once a turn, not before every model call")
    #expect(try fixture.write()["decision"] as? String == "deny")
    #expect(try fixture.write()["decision"] as? String == "force_ask", "an earlier always-allow must not answer for the user")
    #expect(try fixture.write("post-tool-use").isEmpty)
    #expect(try fixture.write()["decision"] == nil, "the user agreed")
}

@Test func geminiIsSentBackOnceWhenItSkipsTheDesignAdvisor() throws {
    let fixture = try GeminiFixture(designer: .codex); defer { fixture.remove() }
    _ = try fixture.send("session-start"); _ = try fixture.send("prompt", ["invocationNum": 0])
    #expect((try fixture.write("pre-tool-use", "Screen.css")["reason"] as? String)?.contains("design advisor") == true)
    var job = TeamJob(primary: .gemini, worker: .kimi, title: "t")
    job.status = "completed"; job.finished = Date(); job.interfaceFiles = ["Screen.css"]
    try TeamJobLog(root: fixture.root).save(job)
    let stop: [String: Any] = ["terminationReason": "NO_TOOL_CALL", "continuationActive": false]
    #expect(try fixture.send("stop", stop.merging(["terminationReason": "USER_CANCELED"]) { $1 }).isEmpty)
    #expect(try fixture.send("stop", stop)["decision"] as? String == "continue")
    #expect(try fixture.send("stop", stop.merging(["continuationActive": true]) { $1 }).isEmpty)
}

@Test func onlyGooglesOwnDownloadIsInstalled() throws {
    func official(_ url: String, _ sum: String = String(repeating: "a", count: 128)) throws -> Bool {
        try JSONDecoder().decode(RuntimeInstaller.GeminiManifest.self, from: JSONSerialization.data(withJSONObject: ["url": url, "sha512": sum, "version": "1"])).official
    }
    let good = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.4-1/darwin-arm/cli_mac_arm64.tar.gz"
    #expect(try official(good))
    for bad in ["http" + good.dropFirst(5), good.replacingOccurrences(of: "antigravity-public", with: "someone-else"), good.replacingOccurrences(of: "storage.googleapis.com", with: "example.com")] { #expect(try !official(bad), "\(bad)") }
    #expect(try !official(good, "abc"))
}

@Test func theGeminiKeyRouteIsPayPerUseAndUsesGooglesHostOnly() async throws {
    var assistant = APIAssistant.preset(.geminiAPI)
    try assistant.validate()
    #expect(EngineAgent.geminiAPI.billingLabel == "provider_account" && EngineAgent.gemini.billingLabel == "subscription")
    var worker = APIWorker(root: FileManager.default.temporaryDirectory)
    worker.credential = { _ in "k" }
    worker.transport = { request in
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/openai/models")
        return (Data(#"{"data":[{"id":"models/gemini-4-neon"},{"id":"models/gemini-embedding-001"},{"id":"models/gemini-3-pro-image-preview"},{"id":"models/veo-3"}]}"#.utf8), 200)
    }
    #expect(try await worker.models(assistant) == ["gemini-4-neon"])
    assistant.endpoint = URL(string: "https://example.com/v1/chat/completions")!
    #expect(throws: FawalyError.self) { try assistant.validate() }
}

@Test func aGeminiWorkerCannotChangeWhatTheUsersOwnSessionsRun() throws {
    let fixture = try GeminiFixture(); defer { fixture.remove() }
    let invocation = try AgentWorker.invocation(.gemini, executable: URL(fileURLWithPath: "/usr/bin/true"), directory: fixture.base, workspace: fixture.project, codexHome: fixture.root)
    let gemini = GeminiWorker.home(fixture.home)
    try Paths.ensurePrivateDirectory(gemini.appendingPathComponent("config"))
    let profile = AgentWorker.sandboxProfile(invocation: invocation, directory: fixture.base, workspace: fixture.project, codexHome: gemini,
                                             protected: GeminiWorker.protected(gemini), opensBrowser: false)
    let denied = try #require(profile.components(separatedBy: "\n").last { $0.hasPrefix("(deny file-write*") })
    for file in ["project/.git", ".gemini/config/hooks.json", ".gemini/config/mcp_config.json"] { #expect(denied.contains("/" + file + "\""), "\(file)") }
    #expect(profile.contains("(deny process-exec (literal \"/usr/bin/open\"))"))
}
