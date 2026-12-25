import Foundation

struct ClientLink: Sendable {
    static let serverName = "fawaly_team"
    let root: URL
    let application: URL
    var home = FileManager.default.homeDirectoryForCurrentUser
    var execute: @Sendable (LoginCommand, TimeInterval, @escaping @Sendable (URL) -> Void) async throws -> LoginReply = { command, timeout, callback in
        try await LoginProcess.run(command, timeout: timeout, onURL: callback)
    }

    /// The primary as the user has it, apart from the copy this app keeps for its workers.
    struct OwnCopy: Sendable {
        var command: URL?
        /// A desktop app, or past sessions of a command installed somewhere unusual.
        var elsewhere = false
    }
    var ownCopy: @Sendable (EngineAgent, URL) -> OwnCopy = { agent, home in
        let files = FileManager.default
        let command = [home.path + "/.local/bin/", "/opt/homebrew/bin/", "/usr/local/bin/"].map { URL(fileURLWithPath: $0 + agent.command) }
            .first { files.isExecutableFile(atPath: $0.path) }
        let names = switch agent { case .codex: ["Codex.app", "ChatGPT.app"]; case .gemini: ["Antigravity.app"]; default: ["Claude.app"] }
        let apps = ["/Applications/", home.path + "/Applications/"].flatMap { folder in names.map { folder + $0 } }
        let sessions = home.path + (agent == .codex ? "/.codex/sessions" : agent == .gemini ? "/.gemini/antigravity-cli/brain" : "/.claude/projects")
        return OwnCopy(command: command, elsewhere: (apps + [sessions]).contains(where: files.fileExists))
    }

    enum Access: Equatable, Sendable { case ready, signedOut, missing }

    /// Whether the user can give this primary work. Only a clear answer counts as signed out.
    func access(_ primary: EngineAgent) async -> Access {
        let own = ownCopy(primary, home)
        guard let command = own.command else { return own.elsewhere ? .ready : .missing }
        let arguments = switch primary { case .codex: ["login", "status"]; case .gemini: ["login", "--status"]; default: ["auth", "status", "--json"] }
        guard let reply = try? await execute(LoginCommand(executable: command, arguments: arguments, environment: environment, directory: home), 20, { _ in }) else { return .ready }
        if primary == .codex { return (reply.output + reply.errorOutput).lowercased().contains("not logged in") ? .signedOut : .ready }
        if primary == .gemini { return reply.exitCode != 0 && (reply.output + reply.errorOutput).lowercased().contains("not signed in") ? .signedOut : .ready }
        let answer = try? JSONSerialization.jsonObject(with: Data(reply.output.utf8)) as? [String: Any]
        return answer?["loggedIn"] as? Bool == false ? .signedOut : .ready
    }

    /// Signs the user's own command in through the browser, as its login command does in Terminal.
    func signIn(_ primary: EngineAgent, onURL: @escaping @Sendable (URL) -> Void) async throws {
        guard let command = ownCopy(primary, home).command else { throw FawalyError.invalid("Prepare your primary agent first.") }
        let arguments = primary == .claude ? ["auth", "login", "--claudeai"] : ["login"]
        let reply = try await execute(LoginCommand(executable: command, arguments: arguments, environment: environment, directory: home), 600, onURL)
        guard reply.exitCode == 0, await access(primary) == .ready else { throw FawalyError.invalid("Sign-in was not completed. You can retry from this screen.") }
    }

    private var environment: [String: String] {
        ["HOME": home.path, "USER": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
         "CODEX_HOME": home.appendingPathComponent(".codex").path, "TERM": "dumb"].merging(GeminiWorker.environment) { $1 }
    }

    func connect(_ primary: EngineAgent) async throws {
        guard EngineAgent.primaryAgents.contains(primary), FileManager.default.isExecutableFile(atPath: application.path),
              let binary = primary.executable(root: root) else { throw FawalyError.invalid("Prepare your primary agent first.") }
        try Paths.ensurePrivateDirectory(root)
        let lease = try WorkActivityLease(root: root)
        defer { withExtendedLifetime(lease) {} }
        let launcher = ClientLauncher(root: root)
        try launcher.refuseSecondCopy(application)
        let expected = ["mcp", "--client", primary.rawValue]
        var savedEntry = try await entry(primary, executable: binary)
        if let existing = savedEntry, !isDeadCopy(existing, expected: expected) {
            guard [application.path, launcher.url.path].contains(existing.command) || Self.ownsApplicationExecutable(existing.command), existing.arguments == expected,
                  existing.environment.isEmpty else {
                throw FawalyError.invalid("A different Fawaly team connection already exists. Open your agent’s MCP settings to review it before reconnecting.")
            }
        }
        try launcher.prepare(application: application)
        if primary == .claude { try migrateOwnedDesktopOverride() }
        // Migrate only our exact previous registration, preserving unrelated servers.
        if primary == .gemini {
            if savedEntry?.command != launcher.url.path || savedEntry?.disabled == true { try gemini.register(launcher.url.path, expected) }
            savedEntry = try await entry(primary, executable: binary)
        } else if let previous = savedEntry, previous.command != launcher.url.path {
            let arguments = primary == .codex ? ["mcp", "remove", Self.serverName] : ["mcp", "remove", "--scope", "user", Self.serverName]
            let reply = try await execute(LoginCommand(executable: binary, arguments: arguments, environment: environment, directory: root), 30, { _ in })
            guard reply.exitCode == 0 else { throw FawalyError.invalid("The previous team connection could not be migrated. Please retry.") }
            savedEntry = nil
        }
        if savedEntry == nil {
            let arguments = primary == .codex
                ? ["mcp", "add", Self.serverName, "--", launcher.url.path] + expected
                : ["mcp", "add", "--scope", "user", "--transport", "stdio", Self.serverName, "--", launcher.url.path] + expected
            let reply = try await execute(LoginCommand(executable: binary, arguments: arguments, environment: environment, directory: root), 30, { _ in })
            guard reply.exitCode == 0 else { throw FawalyError.invalid("The team connection could not be saved in your primary agent. Please retry.") }
        }
        guard let saved = try await entry(primary, executable: binary), saved.command == launcher.url.path,
              saved.arguments == expected else { throw FawalyError.invalid("The primary agent has not confirmed its team settings. Please retry.") }
        if primary == .codex {
            try await CodexSettingsWriter.setTeamTimeout(executable: binary, home: home, directory: root, environment: environment)
        }
        try await checkEngine(primary)
        // The team works without this. The health check reports it if it is missing.
        try? installRules(primary)
    }

    /// Undoes `connect`, and leaves a connection that is not this app's alone.
    func disconnect(_ primary: EngineAgent) async throws {
        switch primary {
        case .claude:
            try ClaudeHook(root: root, home: home).remove()
            try migrateOwnedDesktopOverride(remove: true)
        case .gemini: try gemini.remove()
        default: break
        }
        // Without its program there is no connection it could use. Gemini's is only a file.
        guard let binary = primary.executable(root: root) ?? (primary == .gemini ? application : nil) else { return }
        try Paths.ensurePrivateDirectory(root)
        guard let saved = try await entry(primary, executable: binary) else { return }
        let expected = ["mcp", "--client", primary.rawValue]
        guard saved.arguments == expected, [application.path, ClientLauncher(root: root).url.path].contains(saved.command)
                || Self.ownsApplicationExecutable(saved.command) || isDeadCopy(saved, expected: expected) else { return }
        if primary == .gemini { return try gemini.unregister() }
        let arguments = primary == .codex ? ["mcp", "remove", Self.serverName] : ["mcp", "remove", "--scope", "user", Self.serverName]
        let reply = try await execute(LoginCommand(executable: binary, arguments: arguments, environment: environment, directory: root), 30, { _ in })
        guard reply.exitCode == 0 else { throw FawalyError.invalid("The team connection could not be removed from your primary agent.") }
    }

    private var gemini: GeminiLink { GeminiLink(root: root, home: home) }

    /// Whether the primary's own hooks hold it to the team.
    func enforces(_ primary: EngineAgent) -> Bool { primary == .gemini ? gemini.installed : ClaudeHook(root: root, home: home).installed }

    func installRules(_ primary: EngineAgent) throws {
        if primary == .claude { try ClaudeHook(root: root, home: home).install() }
        if primary == .gemini { try gemini.install() }
    }

    enum State: Equatable, Sendable { case connected, missing, connectedElsewhere, unreadable }

    /// What the primary's own settings say about this team. Changes nothing.
    func state(_ primary: EngineAgent) async -> State {
        guard let binary = primary.executable(root: root) else { return .missing }
        do {
            try Paths.ensurePrivateDirectory(root)
            guard let entry = try await entry(primary, executable: binary) else { return .missing }
            let expected = ["mcp", "--client", primary.rawValue]
            if entry.command == ClientLauncher(root: root).url.path, entry.arguments == expected { return entry.disabled ? .missing : .connected }
            // `connect` migrates this app's own earlier registrations and refuses any other.
            let ours = entry.command == application.path || Self.ownsApplicationExecutable(entry.command) || isDeadCopy(entry, expected: expected)
            return ours ? .missing : .connectedElsewhere
        } catch { return .unreadable }
    }

    /// A registration this app wrote earlier, whose program has since been deleted.
    /// It can never start, so replacing it takes nothing away from the user.
    private func isDeadCopy(_ entry: Entry, expected: [String]) -> Bool {
        entry.command.hasPrefix("/") && ["fawaly-team", "Fawaly Rebuilt", application.lastPathComponent].contains(URL(fileURLWithPath: entry.command).lastPathComponent)
            && entry.arguments == expected && entry.environment.isEmpty && !FileManager.default.fileExists(atPath: entry.command)
    }

    func checkEngine(_ primary: EngineAgent) async throws {
        let requests: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "fawaly-setup", "version": AppIdentity.version]]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"]
        ]
        let input = try requests.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        let command = LoginCommand(executable: application, arguments: ["mcp", "--client", primary.rawValue],
                                   environment: environment, directory: root, input: input)
        let reply = try await execute(command, 15, { _ in })
        let replies = reply.output.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let listing = replies.first { $0["id"] as? Int == 2 }?["result"] as? [String: Any]
        let tools = listing?["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        guard reply.exitCode == 0, Set(["roster_get", "consult", "delegate"]).isSubset(of: names) else {
            throw FawalyError.invalid("The team connection was saved, but its engine check failed. Please retry.")
        }
    }

    private struct Entry {
        let command: String
        let arguments: [String]
        let environment: [String: String]
        /// Turned off in the primary's own settings.
        var disabled = false
    }

    static func ownsApplicationExecutable(_ command: String) -> Bool {
        let binary = URL(fileURLWithPath: command)
        let bundleURL = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard bundleURL.pathExtension == "app", let bundle = Bundle(url: bundleURL),
              bundle.bundleIdentifier == AppIdentity.bundle,
              bundle.executableURL?.resolvingSymlinksInPath() == binary.resolvingSymlinksInPath() else { return false }
        return FileManager.default.isExecutableFile(atPath: command)
    }

    /// Local Code-tab sessions give this file precedence over Claude Code's
    /// user scope. Migrate only a matching Fawaly registration, never another
    /// server that happens to use our name.
    func migrateOwnedDesktopOverride(remove: Bool = false) throws {
        let file = home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        var coordinationError: NSError?, bodyError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw FawalyError.invalid("Claude Desktop settings must be a regular file.") }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 1_048_577) ?? Data()
                guard data.count <= 1_048_576, var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FawalyError.invalid("Claude Desktop settings could not be read safely.") }
                guard settings["mcpServers"] != nil else { return }
                guard var servers = settings["mcpServers"] as? [String: Any] else { throw FawalyError.invalid("Claude Desktop has invalid MCP settings. Review them before reconnecting.") }
                guard servers[Self.serverName] != nil else { return }
                guard var entry = servers[Self.serverName] as? [String: Any] else { throw FawalyError.invalid("Claude Desktop has an invalid Fawaly connection.") }
                let command = entry["command"] as? String ?? ""
                let launcher = ClientLauncher(root: root).url.path
                guard entry["args"] as? [String] == ["mcp", "--client", "claude"],
                      entry["env"] == nil || (entry["env"] as? [String: String])?.isEmpty == true,
                      command == launcher || command == application.path || Self.ownsApplicationExecutable(command) else {
                    if remove { return }
                    throw FawalyError.invalid("Claude Desktop has a different Fawaly connection that overrides the Code tab. Review that named connection in Claude’s settings before reconnecting; other connections were preserved.")
                }
                guard remove || command != launcher else { return }
                entry["command"] = launcher; servers[Self.serverName] = remove ? nil : entry; settings["mcpServers"] = servers
                try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch { bodyError = error }
        }
        if let bodyError { throw bodyError }
        if let coordinationError { throw coordinationError }
    }

    private func entry(_ primary: EngineAgent, executable: URL) async throws -> Entry? {
        let value: [String: Any]?
        if primary == .codex {
            let command = LoginCommand(executable: executable, arguments: ["mcp", "get", Self.serverName, "--json"], environment: environment, directory: root)
            let reply = try await execute(command, 15, { _ in })
            if reply.exitCode != 0 {
                guard (reply.output + reply.errorOutput).contains("No MCP server named") else {
                    throw FawalyError.invalid("Codex settings could not be read. Check your agent’s settings and retry.")
                }
                return nil
            }
            value = (try JSONSerialization.jsonObject(with: Data(reply.output.utf8)) as? [String: Any])?["transport"] as? [String: Any]
        } else if primary == .gemini {
            value = try gemini.server()
        } else {
            let file = home.appendingPathComponent(".claude.json")
            do {
                let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
                value = (settings?["mcpServers"] as? [String: Any])?[Self.serverName] as? [String: Any]
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        }
        guard let value else { return nil }
        return Entry(command: value["command"] as? String ?? "", arguments: value["args"] as? [String] ?? [], environment: value["env"] as? [String: String] ?? [:], disabled: value["disabled"] as? Bool ?? false)
    }
}
