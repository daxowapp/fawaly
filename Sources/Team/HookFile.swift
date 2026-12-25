import Foundation

/// The team's hooks in the user's own settings of a program that can lead a team. MCP
/// instructions are only advice, and a model can skip them. These hooks give it its orders
/// when a conversation starts and with every request, hold its direct edits in an approved
/// project until it has delegated or the user has agreed, and look at who did the work.
struct HookFile {
    /// The program's own name for an event, the argument the engine receives, and the
    /// tools it covers.
    struct Event { var name: String, argument: String, matcher: String? }
    var file: UserSettingsFile
    let launcher: String
    var events: [Event]
    /// Comes before the event in the engine's arguments. Claude Code has none.
    var client: String?
    /// Some programs put the handlers of an event in groups, and others list them directly.
    var grouped = true
    var secondsKey = "timeout"
    /// Printed when the app was deleted by hand, so that no edit ends in an error.
    var otherwise = "true"
    /// The file belongs to this app alone.
    var own = false

    /// Nil for a program without such hooks.
    init?(_ client: EngineAgent, root: URL, home: URL) {
        func file(_ path: String) -> UserSettingsFile {
            UserSettingsFile(home.appendingPathComponent(path), unreadable: "\(client.label)'s settings file could not be read, so it was left as it is. Fix ~/\(path) and retry.")
        }
        func events(_ names: [String], _ matcher: String) -> [Event] {
            zip(names, ["session-start", "prompt", "pre-tool-use", "post-tool-use", "stop"]).map { Event(name: $0, argument: $1, matcher: $1.hasSuffix("tool-use") ? matcher : nil) }
        }
        let claudeNames = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]
        launcher = ClientLauncher(root: root).url.path
        self.client = client.rawValue
        switch client {
        case .claude:
            self.client = nil
            self.file = file(".claude/settings.json")
            self.events = events(claudeNames, "Edit|Write|MultiEdit|NotebookEdit")
        case .codex:
            self.file = file(".codex/hooks.json")
            self.events = events(claudeNames, "Edit|Write|apply_patch")
        case .devin:
            self.file = file(".config/devin/config.json")
            self.events = events(claudeNames, "^(write|edit|apply_patch|notebook_edit)$")
        case .cursor:
            self.file = file(".cursor/hooks.json")
            self.events = events(["sessionStart", "beforeSubmitPrompt", "preToolUse", "postToolUse", "stop"], "Write")
            grouped = false; otherwise = "echo '{}'"
        case .copilot:
            self.file = file(".copilot/hooks/fawaly-team.json")
            self.events = events(["sessionStart", "userPromptSubmitted", "preToolUse", "postToolUse", "agentStop"], "create|edit|str_replace_editor|apply_patch")
            grouped = false; secondsKey = "timeoutSec"; otherwise = "echo '{}'"; own = true
        default: return nil
        }
    }

    private var prefix: String { "'" + launcher.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private func command(_ argument: String) -> String {
        "[ -x \(prefix) ] && \(prefix) hook \(client.map { $0 + " " } ?? "")\(argument) 2>/dev/null || \(otherwise)"
    }

    private func isOurs(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.contains(prefix + " hook ") == true
    }

    /// Drops only this app's handlers, and a group or event only when that empties it.
    private func stripped(_ settings: [String: Any]) -> (settings: [String: Any], found: Bool) {
        guard var hooks = settings["hooks"] as? [String: Any] else { return (settings, false) }
        var found = false
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept = groups.compactMap { group -> [String: Any]? in
                guard let handlers = group["hooks"] as? [[String: Any]] else {
                    guard isOurs(group) else { return group }
                    found = true
                    return nil
                }
                let others = handlers.filter { !isOurs($0) }
                guard others.count != handlers.count else { return group }
                found = true
                var group = group
                group["hooks"] = others
                return others.isEmpty ? nil : group
            }
            hooks[event] = kept.isEmpty && !groups.isEmpty ? nil : kept
        }
        guard found else { return (settings, false) }
        var settings = settings
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return (settings, true)
    }

    func install() throws {
        guard try !isInstalled(file.read()) else { return }
        var settings = stripped(try file.read()).settings
        guard var hooks = (settings["hooks"] ?? [String: Any]()) as? [String: Any] else { throw file.unreadable }
        for event in events {
            var handler: [String: Any] = ["type": "command", "command": command(event.argument), secondsKey: 10]
            if grouped { handler = ["hooks": [handler]] }
            handler["matcher"] = event.matcher
            guard let others = (hooks[event.name] ?? [Any]()) as? [Any] else { throw file.unreadable }
            hooks[event.name] = others + [handler]
        }
        settings["hooks"] = hooks
        // The programs with a flat list refuse a file that does not say its version.
        if !grouped, settings["version"] == nil { settings["version"] = 1 }
        try file.write(settings)
    }

    var installed: Bool {
        guard let settings = try? file.read(), settings["disableAllHooks"] as? Bool != true else { return false }
        return isInstalled(settings)
    }

    private func isInstalled(_ settings: [String: Any]) -> Bool {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return events.allSatisfy { event in
            let groups = hooks[event.name] as? [[String: Any]] ?? []
            return groups.contains { group in
                group["matcher"] as? String == event.matcher
                    && (grouped ? group["hooks"] as? [[String: Any]] ?? [] : [group]).contains { $0["command"] as? String == command(event.argument) }
            }
        }
    }

    func remove() throws {
        let result = stripped(try file.read())
        guard result.found else { return }
        if own, result.settings["hooks"] == nil { try FileManager.default.removeItem(at: file.url) } else { try file.write(result.settings) }
    }
}
