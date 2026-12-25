import Foundation

/// A settings file that belongs to the user. It is changed in place, keeps its
/// permissions, and is left alone when it cannot be read.
struct UserSettingsFile {
    let url: URL
    let unreadable: FawalyError

    /// Some people keep these files in a dotfiles folder and link to them.
    init(_ url: URL, unreadable: String) { self.url = url.resolvingSymlinksInPath(); self.unreadable = .invalid(unreadable) }

    func read() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { throw unreadable }
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [:] }
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unreadable }
        return settings
    }

    func write(_ settings: [String: Any]) throws {
        let permissions = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] ?? 0o600
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(10)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }
}

/// The team's place in the settings that Google's Antigravity CLI and app share.
struct GeminiLink: Sendable {
    let root: URL
    var home = FileManager.default.homeDirectoryForCurrentUser

    private static let unreadable = "Gemini's settings could not be read, so they were left as they are. Fix the files in ~/.gemini/config and retry."
    private func file(_ name: String) -> UserSettingsFile { UserSettingsFile(home.appendingPathComponent(".gemini/config/" + name), unreadable: Self.unreadable) }

    // MARK: The team's MCP server

    func server() throws -> [String: Any]? {
        (try file("mcp_config.json").read()["mcpServers"] as? [String: Any])?[ClientLink.serverName] as? [String: Any]
    }

    func register(_ command: String, _ arguments: [String]) throws {
        let file = file("mcp_config.json")
        var settings = try file.read()
        guard var servers = (settings["mcpServers"] ?? [String: Any]()) as? [String: Any] else { throw file.unreadable }
        // A tool call ends after three minutes unless told otherwise, and a worker's task
        // may take an hour. The engine has a time limit of its own.
        servers[ClientLink.serverName] = ["command": command, "args": arguments, "timeoutSeconds": -1] as [String: Any]
        settings["mcpServers"] = servers
        try file.write(settings)
    }

    func unregister() throws {
        let file = file("mcp_config.json")
        var settings = try file.read()
        guard var servers = settings["mcpServers"] as? [String: Any], servers.removeValue(forKey: ClientLink.serverName) != nil else { return }
        settings["mcpServers"] = servers
        try file.write(settings)
    }

    // MARK: Hooks

    private var hooks: [String: Any] {
        func handler(_ event: String) -> [String: Any] {
            let launcher = "'" + ClientLauncher(root: root).url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            // An app deleted by hand must not leave an error on every edit.
            return ["type": "command", "command": "[ -x \(launcher) ] && \(launcher) hook gemini \(event) 2>/dev/null || echo '{}'", "timeout": 10]
        }
        func onEdit(_ event: String) -> [[String: Any]] { [["matcher": "write_file|edit_file", "hooks": [handler(event)]]] }
        return ["SessionStart": [handler("session-start")], "PreInvocation": [handler("prompt")], "Stop": [handler("stop")],
                "PreToolUse": onEdit("pre-tool-use"), "PostToolUse": onEdit("post-tool-use")]
    }

    var installed: Bool {
        guard let saved = try? file("hooks.json").read()[ClientLink.serverName] as? [String: Any] else { return false }
        return NSDictionary(dictionary: saved).isEqual(to: hooks)
    }

    func install() throws {
        guard !installed else { return }
        let file = file("hooks.json")
        var settings = try file.read()
        settings[ClientLink.serverName] = hooks
        try file.write(settings)
    }

    func remove() throws {
        let file = file("hooks.json")
        var settings = try file.read()
        guard settings.removeValue(forKey: ClientLink.serverName) != nil else { return }
        try file.write(settings)
    }
}

/// Says the same things to Gemini as to Claude Code, in the shape its hooks use.
struct GeminiHookResponder {
    let bridge: EngineBridge

    /// Always an object, because its hooks must print one.
    func respond(_ event: String, input: Data) -> [String: Any] {
        guard let input = try? JSONSerialization.jsonObject(with: input) as? [String: Any], let translated = Self.translate(event, input),
              let data = try? JSONSerialization.data(withJSONObject: translated),
              let reply = ClaudeHookResponder(bridge: bridge).respond(event, input: data) else { return [:] }
        let output = reply["hookSpecificOutput"] as? [String: Any]
        switch event {
        case "session-start", "prompt":
            var message: [String: Any] = ["systemMessage": output?["additionalContext"] as? String ?? ""]
            // Shown to the user, and never read by the model.
            if let notice = reply["systemMessage"] as? String { message["metadata"] = ["user_markdown": notice] }
            return ["injectSteps": [["systemMessage": message]]]
        case "pre-tool-use":
            // A plain "ask" is answered by an earlier "always allow", so the user would not see it.
            guard let decision = output?["permissionDecision"] as? String else { return [:] }
            return ["decision": decision == "ask" ? "force_ask" : decision, "reason": output?["permissionDecisionReason"] as? String ?? ""]
        case "stop":
            return reply["decision"] as? String == "block" ? ["decision": "continue", "reason": reply["reason"] as? String ?? ""] : [:]
        default: return [:]
        }
    }

    /// Nil when there is nothing to answer.
    private static func translate(_ event: String, _ input: [String: Any]) -> [String: Any]? {
        // Work by its own subagents belongs to the conversation the user is in.
        var translated: [String: Any] = ["session_id": input["rootConversationId"] as? String ?? input["conversationId"] as? String ?? ""]
        translated["cwd"] = input["cwd"]
        switch event {
        // It runs before every model call. Only the first one of a turn follows a new request.
        case "prompt": guard input["invocationNum"] as? Int ?? 0 == 0 else { return nil }
        case "stop":
            guard input["terminationReason"] as? String == "NO_TOOL_CALL" else { return nil }
            translated["stop_hook_active"] = input["continuationActive"] as? Bool ?? false
        case "pre-tool-use", "post-tool-use":
            if event == "post-tool-use", let error = input["error"] as? String, !error.isEmpty { return nil }
            let arguments = (input["toolCall"] as? [String: Any])?["args"] as? [String: Any] ?? [:]
            var tool: [String: Any] = [:]
            for (theirs, ours) in ["Path": "file_path", "Content": "content", "Target": "old_string", "Replacement": "new_string"] { tool[ours] = arguments[theirs] }
            if let path = tool["file_path"] as? String, !path.hasPrefix("/"), let folder = input["cwd"] as? String { tool["file_path"] = folder + "/" + path }
            translated["tool_input"] = tool
        default: break
        }
        return translated
    }
}
