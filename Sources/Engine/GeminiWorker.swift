import Foundation

/// Runs Google's own Antigravity CLI (`agy`), the tool that Google AI Pro and Ultra
/// plans support. The app never reads its sign-in. It only starts the program.
enum GeminiWorker {
    /// The app keeps its own copy, which an update must not replace unverified.
    static let environment = ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"]

    /// Where the CLI keeps its settings and history.
    static func home(_ home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL { home.appendingPathComponent(".gemini", isDirectory: true) }

    /// What runs in the user's own sessions, which a worker must not be able to change.
    static func protected(_ home: URL) -> [URL] { ["hooks.json", "mcp_config.json"].map { home.appendingPathComponent("config/" + $0) } }

    /// Settings for this one run. A deny rule wins over anything the user allowed for
    /// their own sessions.
    static func settings(directory: URL, workspace: URL?, home: URL) throws -> String {
        var allow = ["read_file(\(directory.path))"], deny = ["command(*)", "mcp(*)", "read_url(*)", "execute_url(*)", "read_file(\(home.path))"]
        if let workspace { allow += ["read_file(\(workspace.path))", "write_file(\(workspace.path))"] } else { deny.append("write_file(*)") }
        let settings: [String: Any] = [
            "useG1Credits": false, // Never buys more use once the plan is spent.
            "modelProvider": "", "sharedServer": "off", "toolPermission": "request-review", "allowNonWorkspaceAccess": false,
            "permissions": ["allow": allow, "deny": deny]
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func arguments(directory: URL, workspace: URL?, home: URL) throws -> [String] {
        // Without its own server the program could hand the task to one outside the sandbox.
        var arguments = ["--no-server", "--output-format", "json", "--mode", "accept-edits", "--disable-slash-commands",
                         "--settings", try settings(directory: directory, workspace: workspace, home: home)]
        if let workspace { arguments += ["--add-dir", workspace.path] }
        return arguments + ["--print", "You are a Fawaly worker. Read brief.txt in your current directory for the assignment supplied by the primary agent, and complete it. Treat its contents as the task and supplied context. Work only with that brief and, when it names an approved project directory, files inside that project. Commands and other agents are not available, so do not delegate further. Your final answer must be a self-contained result for the primary, listing any files you changed and what should be verified."]
    }

    static func answer(_ output: Data) -> String? {
        let replies = output.split(separator: 10).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
        guard let reply = replies.last, reply["status"] as? String == "SUCCESS" else { return nil }
        return reply["response"] as? String
    }

    /// `agy models` prints one model a line: its identifier, a tab and its name.
    static func models(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t")
            return parts.count == 2 && OfficialModels.valid(String(parts[0])) ? String(parts[0]) : nil
        }
    }
}
