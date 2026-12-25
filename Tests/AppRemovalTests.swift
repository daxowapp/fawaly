import Foundation
import Testing
@testable import FawalyApp

private final class Commands: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [[String]] = []
    func add(_ arguments: [String]) { lock.lock(); all.append(arguments); lock.unlock() }
    var saved: [[String]] { lock.lock(); defer { lock.unlock() }; return all }
}

private struct RemovalFixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-removal-" + UUID().uuidString).resolvingSymlinksInPath()
    let commands = Commands()
    var root: URL { base.appendingPathComponent("root") }
    var home: URL { base.appendingPathComponent("home") }
    var launcher: String { ClientLauncher(root: root).url.path }

    init() throws {
        for folder in ["root/runtimes", "home/.claude", "home/.gemini/config"] { try Paths.ensurePrivateDirectory(base.appendingPathComponent(folder)) }
        for tool in ["claude", "codex"] {
            let file = root.appendingPathComponent("runtimes/" + tool)
            try Data("#!/bin/sh\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
    /// Codex answers with its connection, and every other command succeeds.
    func removal(codex: String) -> AppRemoval {
        let commands = commands
        return AppRemoval(link: ClientLink(root: root, application: root.appendingPathComponent("app"), home: home, execute: { command, _, _ in
            commands.add(command.arguments)
            guard command.arguments.contains("get") else { return LoginReply(exitCode: 0, output: "") }
            return LoginReply(exitCode: 0, output: #"{"transport":{"command":""# + codex + #"","args":["mcp","--client","codex"]}}"#)
        }))
    }
    func json(_ path: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: home.appendingPathComponent(path))) as? [String: Any])
    }
    func claude(_ command: String) throws {
        let entry: [String: Any] = ["command": command, "args": ["mcp", "--client", "claude"]]
        try JSONSerialization.data(withJSONObject: ["mcpServers": [ClientLink.serverName: entry]]).write(to: home.appendingPathComponent(".claude.json"))
    }
}

@Test func removingTheAppTakesBackItsOwnConnectionsAndNothingElse() async throws {
    let fixture = try RemovalFixture(); defer { fixture.remove() }
    try Data(#"{"model":"mine","hooks":{"Stop":[{"hooks":[{"type":"command","command":"my-hook"}]}]}}"#.utf8).write(to: fixture.home.appendingPathComponent(".claude/settings.json"))
    try Data(#"{"mcpServers":{"mine":{"command":"/bin/mine"}}}"#.utf8).write(to: fixture.home.appendingPathComponent(".gemini/config/mcp_config.json"))
    try HookFile(.claude, root: fixture.root, home: fixture.home)?.install()
    let gemini = GeminiLink(root: fixture.root, home: fixture.home)
    try ServerFile(.gemini, home: fixture.home)?.register(fixture.launcher, ["mcp", "--client", "gemini"])
    try gemini.install()
    try fixture.claude(fixture.launcher)
    #expect(await fixture.removal(codex: fixture.launcher).disconnect().isEmpty)
    let settings = try fixture.json(".claude/settings.json")
    #expect(settings["model"] as? String == "mine")
    #expect(((settings["hooks"] as? [String: Any])?["Stop"] as? [Any])?.count == 1 && (settings["hooks"] as? [String: Any])?.count == 1)
    #expect(try (fixture.json(".gemini/config/mcp_config.json")["mcpServers"] as? [String: Any])?.keys.sorted() == ["mine"])
    #expect(try fixture.json(".gemini/config/hooks.json").isEmpty)
    #expect(fixture.commands.saved.contains(["mcp", "remove", "--scope", "user", ClientLink.serverName]))
    #expect(fixture.commands.saved.contains(["mcp", "remove", ClientLink.serverName]))
}

@Test func aConnectionThatIsNotTheAppsIsLeftAlone() async throws {
    let fixture = try RemovalFixture(); defer { fixture.remove() }
    try fixture.claude("/opt/other/tool")
    #expect(await fixture.removal(codex: "/opt/other/tool").disconnect().isEmpty)
    #expect(!fixture.commands.saved.contains { $0.contains("remove") })
}

@Test func theAppStaysWhenASettingsFileCannotBeRead() async throws {
    let fixture = try RemovalFixture(); defer { fixture.remove() }
    try Data("{broken".utf8).write(to: fixture.home.appendingPathComponent(".claude/settings.json"))
    #expect(await fixture.removal(codex: "/opt/other/tool").disconnect() == [.claude])
    #expect(try String(contentsOf: fixture.home.appendingPathComponent(".claude/settings.json"), encoding: .utf8) == "{broken")
}

@Test func removingTheAppPausesLongWorkAndWaitsForARunningTask() async throws {
    let fixture = try RemovalFixture(); defer { fixture.remove() }
    let works = LongWorkStore(root: fixture.root), work = LongWork(title: "Long", primary: .claude, workspace: nil, timeout: 60)
    try works.create(work, parts: [LongPart(number: 1, title: "Part", brief: "Brief")])
    let removal = fixture.removal(codex: "/opt/other/tool"), configuration = EngineConfiguration(root: fixture.root)
    let locks = try configuration.lockAssistant(.kimi)
    await #expect(throws: FawalyError.self) { try await removal.settle(patience: .zero) }
    #expect(try works.work(work.id)?.state == .paused, "it goes on when the user resumes it")
    locks.forEach { release(lock: $0) }
    try await removal.settle(patience: .zero)
}
