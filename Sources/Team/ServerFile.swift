import Foundation

/// The team's MCP server in the settings of a program that has no command for adding one.
struct ServerFile {
    let file: UserSettingsFile
    /// The key all servers are under.
    let section: String
    /// What this program needs beyond the command and its arguments.
    let extra: [String: Any]

    /// Nil for programs that add it through their own command, or by the user's hand.
    init?(_ client: EngineAgent, home: URL) {
        let path: String
        switch client {
        // A tool call ends after a few minutes in most programs unless told otherwise, and a
        // worker's task may take an hour. The engine has a time limit of its own.
        case .gemini: (path, extra) = (".gemini/config/mcp_config.json", ["timeoutSeconds": -1])
        case .cursor: (path, extra) = (".cursor/mcp.json", ["type": "stdio"])
        case .copilot: (path, extra) = (".copilot/mcp-config.json", ["type": "local", "tools": ["*"], "timeout": 3_610_000])
        case .devin: (path, extra) = (".config/devin/mcp_config.json", [:])
        case .zed: (path, extra) = (".config/zed/settings.json", ["timeout": 600])
        default: return nil
        }
        section = client == .zed ? "context_servers" : "mcpServers"
        file = UserSettingsFile(home.appendingPathComponent(path), unreadable: "\(client.label)'s settings could not be read, so they were left as they are. Fix ~/\(path) and retry.")
    }

    func server() throws -> [String: Any]? {
        guard let settings = try text().object else { throw file.unreadable }
        return (settings[section] as? [String: Any])?[ClientLink.serverName] as? [String: Any]
    }

    func register(_ command: String, _ arguments: [String]) throws {
        try save(extra.merging(["command": command, "args": arguments]) { $1 })
    }

    func unregister() throws {
        if try server() != nil { try save(nil) }
    }

    private func save(_ server: [String: Any]?) throws {
        var text = try text()
        guard text.set(section, ClientLink.serverName, to: server) else { throw file.unreadable }
        try file.write(Data(text.text.utf8))
    }

    private func text() throws -> SettingsText {
        guard FileManager.default.fileExists(atPath: file.url.path) else { return SettingsText("") }
        guard let text = try? String(contentsOf: file.url, encoding: .utf8) else { throw file.unreadable }
        return SettingsText(text)
    }
}
