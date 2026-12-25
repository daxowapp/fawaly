import Foundation
import Testing
@testable import FawalyApp

private struct EditorFixture {
    let base: URL, root: URL, home: URL, project: URL

    init(_ primary: EngineAgent, arabic: Bool = false) throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-editor-test-" + UUID().uuidString).resolvingSymlinksInPath()
        root = base.appendingPathComponent("it's data"); home = base.appendingPathComponent("home"); project = base.appendingPathComponent("project")
        for folder in [root, home, project] { try Paths.ensurePrivateDirectory(folder) }
        var state = WorkshopState()
        state.arabic = arabic
        state.team = TeamSettings(primary: primary, advisor: nil, workers: [.kimi])
        try WorkshopStore(root: root).save(state)
        // The store refuses projects outside the home folder, and this one is temporary.
        try JSONEncoder().encode([project.path]).write(to: root.appendingPathComponent("engine-workspaces.json"))
    }
    func remove() { try? FileManager.default.removeItem(at: base) }

    func bridge(_ client: EngineAgent) -> EngineBridge { EngineBridge(configuration: .init(root: root), client: client, ready: { _ in true }) }
    func hook(_ arguments: String..., with input: [String: Any], environment: [String: String] = [:]) throws -> [String: Any]? {
        HookCommand.reply(arguments, input: try JSONSerialization.data(withJSONObject: input), environment: environment, bridge: bridge)
    }
    func file(_ path: String) -> URL { home.appendingPathComponent(path) }
    func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: file(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file(path))
    }
    func text(_ path: String) throws -> String { try String(contentsOf: file(path), encoding: .utf8) }
    func json(_ path: String) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file(path))) as? [String: Any]) }
}

private func patch(_ path: String, removing: Int = 0, adding: Int = 1) -> [String: Any] {
    let lines = Array(repeating: "-old", count: removing) + Array(repeating: "+new", count: adding)
    return ["command": "*** Begin Patch\n*** Update File: \(path)\n@@\n kept\n" + lines.joined(separator: "\n") + "\n*** End Patch"]
}

private extension SettingsText {
    func with(_ section: String, _ value: [String: Any]?) -> SettingsText? {
        var copy = self
        return copy.set(section, "fawaly_team", to: value) ? copy : nil
    }
}

@Test func editingSettingsLeavesCommentsAndEverythingElseAsItWas() throws {
    let original = """
    // My editor
    {
      "theme": "One", /* dark */
      "context_servers": {
        // mine, with a "}" in it
        "mine": { "command": "a // b", "args": ["x",], },
      },
      "url": "https://example.com", // last
    }

    """
    let added = try #require(SettingsText(original).with("context_servers", ["command": "/l", "args": ["mcp"]]))
    #expect(((added.object?["context_servers"] as? [String: Any])?["fawaly_team"] as? [String: Any])?["command"] as? String == "/l")
    for line in original.split(separator: "\n") { #expect(added.text.contains(line)) }
    let changed = try #require(added.with("context_servers", ["command": "/m"]))
    #expect(changed.text.contains("/m") && !changed.text.contains("\"/l\""))
    #expect(changed.with("context_servers", nil)?.text == original)
}

@Test func settingsOfEveryShapeTakeTheTeamAndGiveItBack() throws {
    let shapes = ["", "{}", "  {\n}\n", #"{"a":1}"#, #"{"mcpServers":{}}"#, #"{"mcpServers":{"x":{"command":"y"}},"b":[1,{"c":"\"}"}]}"#, "{\n  \"mcpServers\": {\n    \"x\": {}\n  }\n}", #"{"a":true/**/}"#, "\u{FEFF}{\"a\": null}"]
    for shape in shapes {
        let before = try #require(SettingsText(shape).object)
        let added = try #require(SettingsText(shape).with("mcpServers", ["command": "/l"]), "\(shape)")
        let servers = try #require(added.object?["mcpServers"] as? [String: Any])
        #expect(servers["fawaly_team"] != nil && servers.count == ((before["mcpServers"] as? [String: Any])?.count ?? 0) + 1)
        var after = try #require(added.with("mcpServers", nil)?.object)
        if before["mcpServers"] == nil { after["mcpServers"] = nil }
        #expect(try JSONSerialization.data(withJSONObject: after, options: .sortedKeys) == JSONSerialization.data(withJSONObject: before, options: .sortedKeys), "\(shape)")
    }
    for broken in ["{", "{broken", #"{"mcpServers":[]}"#, #"{"mcpServers":{"x":1}"#, "[]", #"{"mcpServers":{},"mcpServers":{"x":{}}}"#, #"{"mcpServers":{"fawaly_team":{},"fawaly_team":{"command":"y"}}}"#, "/* open"] {
        #expect(SettingsText(broken).with("mcpServers", ["command": "/l"]) == nil, "\(broken)")
    }
}

@Test(arguments: [EngineAgent.codex, .cursor, .copilot, .devin]) func hooksJoinTheUsersOwnAndLeaveWithoutATrace(_ client: EngineAgent) throws {
    let fixture = try EditorFixture(client); defer { fixture.remove() }
    let hooks = try #require(HookFile(client, root: fixture.root, home: fixture.home))
    let path = String(hooks.file.url.path.dropFirst(fixture.home.path.count + 1)), stop = hooks.events[4].name
    let mine = hooks.grouped ? #"{"hooks":[{"type":"command","command":"mine"}]}"# : #"{"command":"mine"}"#
    if client != .copilot { try fixture.write(path, #"{"other":1,"hooks":{"\#(stop)":[\#(mine)]}}"#) }
    #expect(!hooks.installed)
    try hooks.install(); try hooks.install()
    #expect(hooks.installed)
    let saved = try #require(fixture.json(path)["hooks"] as? [String: [[String: Any]]])
    #expect(Set(saved.keys) == Set(hooks.events.map(\.name)) && saved[stop]?.count == (client == .copilot ? 1 : 2), "installing twice adds nothing")
    let edit = try #require(saved[hooks.events[2].name]?.first)
    #expect(edit["matcher"] is String)
    let handler = hooks.grouped ? try #require((edit["hooks"] as? [[String: Any]])?.first) : edit
    #expect((handler["command"] as? String)?.contains("hook \(client.rawValue) pre-tool-use") == true)
    if [.cursor, .copilot].contains(client) { #expect(try fixture.json(path)["version"] as? Int == 1) }
    try hooks.remove()
    #expect(!hooks.installed)
    if client == .copilot { #expect(!FileManager.default.fileExists(atPath: hooks.file.url.path)) }
    else { #expect(try fixture.json(path)["other"] as? Int == 1 && (fixture.json(path)["hooks"] as? [String: Any])?.keys.sorted() == [stop]) }
}

@Test(arguments: [EngineAgent.cursor, .copilot, .devin, .zed]) func oneButtonConnectsAnEditorAndRemovalTakesItBack(_ client: EngineAgent) async throws {
    let fixture = try EditorFixture(client); defer { fixture.remove() }
    let servers = try #require(ServerFile(client, home: fixture.home))
    let path = String(servers.file.url.path.dropFirst(fixture.home.path.count + 1))
    let original = "{\n  // mine\n  \"\(servers.section)\": {\n    \"mine\": { \"command\": \"/bin/mine\" }\n  }\n}\n"
    try fixture.write(path, original)
    let application = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-editor-test-" + UUID().uuidString)
    try Data("#!/bin/sh\n".utf8).write(to: application); defer { try? FileManager.default.removeItem(at: application) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: application.path)
    var link = ClientLink(root: fixture.root, application: application, home: fixture.home)
    link.execute = { _, _, _ in
        let tools = ["roster_get", "consult", "delegate"].map { "{\"name\":\"\($0)\"}" }.joined(separator: ",")
        return LoginReply(exitCode: 0, output: "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":[\(tools)]}}\n", errorOutput: "")
    }
    #expect(await link.state(client) == .missing)
    try await link.connect(client)
    #expect(await link.state(client) == .connected)
    #expect(link.enforces(client) == client.takesDelegationRules)
    let server = try #require(try servers.server())
    #expect(server["args"] as? [String] == ["mcp", "--client", client.rawValue])
    if client == .zed { #expect(try fixture.text(".config/zed/AGENTS.md").contains("roster_get")) }
    try await link.disconnect(client)
    #expect(try fixture.text(path) == original)
    #expect(!FileManager.default.fileExists(atPath: fixture.file(".config/zed/AGENTS.md").path))
    try fixture.write(path, "{ \"\(servers.section)\": {\"fawaly_team\": {\"command\": \"/opt/other\", \"args\": []}} }")
    #expect(await link.state(client) == .connectedElsewhere)
    await #expect(throws: FawalyError.self) { try await link.connect(client) }
    try fixture.write(path, "{broken")
    #expect(await link.state(client) == .unreadable)
    await #expect(throws: FawalyError.self) { try await link.connect(client) }
    #expect(try fixture.text(path) == "{broken")
}

@Test func codexIsHeldUntilItDelegatesOrTheUserAgreesInTheChat() throws {
    let fixture = try EditorFixture(.codex); defer { fixture.remove() }
    func send(_ event: String, _ tool: [String: Any] = [:]) throws -> [String: Any]? {
        try fixture.hook("codex", event, with: ["session_id": "s_1", "cwd": fixture.project.path, "tool_name": "apply_patch", "tool_input": tool])
    }
    func decision(_ tool: [String: Any]) throws -> (String, String)? {
        guard let output = try send("pre-tool-use", tool)?["hookSpecificOutput"] as? [String: Any] else { return nil }
        return (output["permissionDecision"] as? String ?? "", output["permissionDecisionReason"] as? String ?? "")
    }
    func context() throws -> String { ((try send("prompt")?["hookSpecificOutput"] as? [String: Any])?["additionalContext"] as? String) ?? "" }
    #expect((try send("session-start")?["systemMessage"] as? String)?.contains("Codex will hand work to: Kimi") == true)
    #expect(try !context().contains("You asked the user"))
    #expect(try decision(patch("a.swift", removing: 2, adding: 2)) == nil, "a small edit goes through")
    let large = patch("src/a.swift", adding: 30)
    let first = try #require(try decision(large))
    #expect(first.0 == "deny" && first.1.contains("fawaly_team delegate tool") && first.1.contains(fixture.project.path))
    let second = try #require(try decision(large))
    #expect(second.0 == "deny" && second.1.contains("putting this question to the user"), "its hooks cannot ask, so the model does")
    #expect(try decision(large)?.0 == "deny", "trying again without an answer changes nothing")
    #expect(try context().contains("You asked the user"))
    #expect(try decision(large) == nil)
    #expect(try !context().contains("You asked the user"))
    #expect(try decision(large)?.0 == "deny", "the answer was for one request")
    #expect(try decision(patch("/tmp/elsewhere/a.swift", adding: 30)) == nil, "only approved projects are held")
}

@Test func aPatchIsReadFileByFile() {
    let text = "*** Begin Patch\n*** Add File: a.css\n+body {}\n*** Update File: /b.swift\n*** Move to: c.swift\n@@\n-x\n-y\n+z\n*** Delete File: d\n*** End Patch"
    let edits = HookEdit.read(["cwd": "/p", "tool_input": ["command": text]])
    #expect(edits.map(\.path) == ["/p/a.css", "/b.swift", "/p/d"] && edits.map(\.lines) == [nil, 2, nil])
    #expect(!ClaudeHookResponder.isSmall(["tool_input": ["command": text]]))
    #expect(HookEdit.read(["tool_input": ["command": "ls -la"]]).isEmpty)
    #expect(HookEdit.read(["tool_input": ["path": "/x", "old_str": "a", "new_str": "b\nc"]]).first?.lines == 2)
}

@Test func editorsGetTheSameOrdersInTheirOwnWords() throws {
    for client in [EngineAgent.cursor, .copilot, .devin] {
        let fixture = try EditorFixture(client); defer { fixture.remove() }
        let environment = client == .devin ? ["DEVIN_PROJECT_DIR": fixture.project.path] : [:]
        func send(_ event: String, _ more: [String: Any] = [:]) throws -> [String: Any] {
            let base: [String: Any] = switch client {
            case .cursor: ["conversation_id": "c-1", "cursor_version": "3", "workspace_roots": [fixture.project.path]]
            case .copilot: ["sessionId": "c-1", "cwd": fixture.project.path]
            default: ["session_id": "c-1"]
            }
            return try fixture.hook(client.rawValue, event, with: base.merging(more) { $1 }, environment: environment) ?? [:]
        }
        let tool: [String: Any] = switch client {
        case .cursor: ["tool_name": "Write", "tool_input": ["something_new": "x"]]
        case .copilot: ["toolName": "create", "toolArgs": "{\"path\":\"a.swift\",\"file_text\":\"x\"}"]
        default: ["tool_name": "write", "tool_input": ["file_path": "a.swift", "content": "x"]]
        }
        let start = try send("session-start")
        let context = (start["additional_context"] ?? start["additionalContext"] ?? (start["hookSpecificOutput"] as? [String: Any])?["additionalContext"]) as? String
        #expect(context?.contains("Workers ready now: Kimi") == true, "\(client)")
        _ = try send("prompt")
        func verdict() throws -> String? { let reply = try send("pre-tool-use", tool); return (reply["permission"] ?? reply["permissionDecision"] ?? reply["decision"]) as? String }
        let no = client == .devin ? "block" : "deny"
        #expect(try verdict() == no, "\(client)")
        #expect(try verdict() == (client == .copilot ? "ask" : no), "\(client)")
        _ = try send("prompt")
        #expect(try verdict() == (client == .copilot ? no : nil), "\(client)")
        #expect(try send("stop").isEmpty)
    }
}

@Test func hooksOfClaudeCodeStayQuietInsideOtherEditorsAndWorkers() throws {
    let fixture = try EditorFixture(.claude); defer { fixture.remove() }
    #expect(try fixture.hook("session-start", with: ["session_id": "a"]) != nil)
    #expect(try fixture.hook("session-start", with: ["session_id": "a", "cursor_version": "3"]) == nil)
    #expect(try fixture.hook("session-start", with: ["session_id": "a"], environment: ["DEVIN_PROJECT_DIR": "/p"]) == nil)
    #expect(try fixture.hook("session-start", with: ["session_id": "a"], environment: ["DELEGATE_WORKER_DEPTH": "1"]) == nil)
    #expect(try fixture.hook("cursor", "session-start", with: ["conversation_id": "a"])?.isEmpty == true, "Cursor needs an object even when it does not lead the team")
    #expect(try fixture.hook("codex", "session-start", with: ["session_id": "a"]) == nil)
}

@Test func aProgramThatStopsWaitingGetsTheResultLater() async throws {
    let fixture = try EditorFixture(.otherTool); defer { fixture.remove() }
    var bridge = fixture.bridge(.otherTool)
    bridge = EngineBridge(configuration: bridge.configuration, client: .otherTool, worker: { _, prompt, _, _ in try await Task.sleep(for: .milliseconds(900)); return "done" }, ready: { _ in true })
    let server = EngineMCP(bridge: bridge, patience: .milliseconds(200))
    var ready = false
    func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return try #require(await server.handle(frame, initialized: &ready)?["result"] as? [String: Any])
    }
    func tool(_ name: String, _ arguments: [String: Any]) async throws -> [String: Any] { try await call("tools/call", ["name": name, "arguments": arguments])["structuredContent"] as? [String: Any] ?? [:] }
    _ = try await call("initialize", ["protocolVersion": "2025-11-25", "clientInfo": ["name": ClientSeen.setup]])
    #expect(ClientSeen.load(.otherTool, root: fixture.root) == nil, "the app's own check is not the user's program")
    _ = try await call("initialize", ["protocolVersion": "2025-11-25", "clientInfo": ["name": "some-editor", "title": "Some Editor"]])
    #expect(ClientSeen.load(.otherTool, root: fixture.root)?.name == "Some Editor")
    let names = (try await call("tools/list", [:])["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    #expect(names.contains("wait"))
    var reply = try await tool("delegate", ["brief": "write"])
    let id = try #require(reply["callId"] as? String)
    #expect(reply["status"] as? String == "running")
    for _ in 0..<40 where reply["status"] as? String == "running" { reply = try await tool("wait", ["callId": id]) }
    #expect(reply["jobId"] != nil && reply["status"] as? String != "running")
    #expect(try await call("tools/call", ["name": "wait", "arguments": ["callId": id]])["isError"] as? Bool == true)
    #expect(!EngineMCP.tools.contains { $0["name"] as? String == "wait" }, "programs that wait do not see it")
}

@Test func theCheckKnowsProgramsItCannotInstall() async throws {
    let fixture = try EditorFixture(.otherTool); defer { fixture.remove() }
    var link = ClientLink(root: fixture.root, application: fixture.root.appendingPathComponent("app"), home: fixture.home)
    func problems(_ primary: EngineAgent) async throws -> [TeamIssue.Problem] {
        var state = try WorkshopStore(root: fixture.root).load(); state.team = TeamSettings(primary: primary, advisor: nil, workers: [.kimi])
        try WorkshopStore(root: fixture.root).save(state)
        var health = TeamHealth(link: link, works: { _ in true }, install: { _ in }); health.placement = { AppPlacement() }
        return try await health.check().filter { $0.agent == primary }.map(\.problem)
    }
    #expect(try await problems(.otherTool) == [.addToTool])
    ClientSeen.note(.otherTool, ["name": "x"], root: fixture.root)
    #expect(try await problems(.otherTool).isEmpty)
    #expect(try await problems(.cursor) == [.primaryMissing], "nothing to connect before the editor is there")
    link.ownCopy = { _, _ in .init(elsewhere: true) }
    #expect(try await problems(.cursor) == [.notConnected])
}

@Test func theGuideGivesSettingsThatStartTheTeam() throws {
    let guide = ToolGuide(root: URL(fileURLWithPath: "/Users/o'neil/Library/Application Support/F"))
    let servers = (try JSONSerialization.jsonObject(with: Data(guide.settings.utf8)) as? [String: Any])?["mcpServers"] as? [String: Any]
    #expect((servers?["fawaly_team"] as? [String: Any])?["args"] as? [String] == ["mcp", "--client", "other"])
    #expect(guide.command == #"'/Users/o'\''neil/Library/Application Support/F/launchers/fawaly-team' mcp --client other"#)
    for agent in EngineAgent.primaryAgents {
        #expect(TeamSettings(primary: agent, advisor: nil).supporters.isEmpty && agent.honesty(arabic: true) != agent.honesty(arabic: false))
        #expect(EngineAgent.allCases.contains(agent) != agent.isLeadOnly)
    }
}

@Test func theCloudPluginIsSeenApartFromTheDesktopClient() throws {
    let fixture = try EditorFixture(.claude); defer { fixture.remove() }
    ClientSeen.note(.claude, ["name": ClientSeen.cloud], root: fixture.root)
    #expect(ClientSeen.loadCloud(root: fixture.root)?.name == ClientSeen.cloud)
    #expect(ClientSeen.load(.claude, root: fixture.root) == nil, "a cloud session is not the user's own Claude opening the connection")
    ClientSeen.note(.claude, ["name": "claude-code"], root: fixture.root)
    #expect(ClientSeen.load(.claude, root: fixture.root)?.name == "claude-code")
    #expect(ClientSeen.loadCloud(root: fixture.root)?.name == ClientSeen.cloud, "neither overwrites the other")
}

@Test func cloudLinkReportsMissingToolsThroughItsClosures() throws {
    let fixture = try EditorFixture(.claude); defer { fixture.remove() }
    var link = CloudLink(root: fixture.root, home: fixture.home, hasDeveloperTools: { false }, hasClaudeApp: { false })
    #expect(!link.hasDeveloperTools() && !link.hasClaudeApp() && link.seen == nil)
    #expect(CloudLink.marketplace == "daxowapp/fawaly" && CloudLink.offer == "cloud")
    ClientSeen.note(.claude, ["name": ClientSeen.cloud], root: fixture.root)
    link.hasDeveloperTools = { true }; link.hasClaudeApp = { true }
    #expect(link.hasDeveloperTools() && link.hasClaudeApp() && link.seen != nil)
}
