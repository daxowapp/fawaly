import Foundation

/// What a user should know about a program before they choose it to lead their team.
extension EngineAgent {
    /// Its name in the app's own text.
    func name(arabic: Bool) -> String { self == .otherTool ? WorkshopCopy.text("أداة تانية", "Another tool", arabic: arabic) : label }

    /// Whether anything but the model's own goodwill makes it use the team.
    func honesty(arabic: Bool) -> String {
        func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
        if self == .otherTool { return text("أي برنامج بيدعم MCP. هنديك خطوات جاهزة، والتوزيع فيه بالتعليمات بس، فممكن يتخطّى الفريق.", "Any program that supports MCP. You get ready steps. It only has instructions to follow, so it can skip the team.") }
        guard takesDelegationRules else { return text("بالتعليمات بس. البرنامج ده مفيهوش طريقة توقف تعديله، فممكن يتخطّى الفريق.", "Instructions only. This program has no way to hold its edits, so it can skip the team.") }
        if self == .codex { return text("بيلتزم بالتوزيع بعد ما توافق على القواعد مرة واحدة جوّه Codex.", "Held to the team once you approve the hooks in Codex, one time.") }
        return text("بيلتزم بالتوزيع: تعديلاته بتستنى لحد ما يوزّع أو إنت توافق.", "Held to the team: its edits wait until it has delegated or you agree.")
    }

    var downloadPage: URL {
        let page = switch self {
        case .codex: "https://openai.com/codex/"
        case .gemini: "https://antigravity.google/product/antigravity-cli"
        case .cursor: "https://cursor.com/download"
        case .copilot: "https://code.visualstudio.com/download"
        case .devin: "https://devin.ai/"
        case .zed: "https://zed.dev/download"
        default: "https://claude.com/download"
        }
        return URL(string: page)!
    }
}

/// What the user adds to a program this app does not know.
struct ToolGuide {
    let root: URL
    private var launcher: String { ClientLauncher(root: root).url.path }
    private let arguments = ["mcp", "--client", EngineAgent.otherTool.rawValue]

    /// The form most programs take.
    var settings: String {
        let servers = ["mcpServers": [ClientLink.serverName: ["command": launcher, "args": arguments] as [String: Any]]]
        let data = try? JSONSerialization.data(withJSONObject: servers, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    /// For programs that ask for one command.
    var command: String { "'" + launcher.replacingOccurrences(of: "'", with: "'\\''") + "' " + arguments.joined(separator: " ") }

    static let instructions = """
    ## Fawaly team
    The user set up a team of AI workers and wants it used. You reach it through the fawaly_team MCP tools.
    - For any request that changes files or needs real investigation, call roster_get first, then hand the work out with delegate or delegate_batch before you edit anything yourself.
    - When a result says it is running, call wait with its callId until it is finished.
    - Then read the changed files, run checks and record a review.
    - Answer questions and make one-line changes directly.
    - If the fawaly_team tools are missing, tell the user to open Sudo Interns and check the connection.
    """
}

/// The team's instructions inside a file of the user's own, between two marks.
struct InstructionBlock {
    private static let start = "<!-- fawaly-team:start -->", end = "<!-- fawaly-team:end -->"
    let url: URL

    /// Nil for programs that get their instructions another way.
    init?(_ client: EngineAgent, home: URL) {
        guard client == .zed else { return nil }
        url = home.appendingPathComponent(".config/zed/AGENTS.md").resolvingSymlinksInPath()
    }

    func install() throws {
        let others = try without()
        try write((others.isEmpty ? "" : others + "\n\n") + Self.start + "\n" + ToolGuide.instructions + "\n" + Self.end + "\n")
    }

    func remove() throws {
        guard FileManager.default.fileExists(atPath: url.path), try String(contentsOf: url, encoding: .utf8).contains(Self.start) else { return }
        let others = try without()
        if others.isEmpty { try FileManager.default.removeItem(at: url) } else { try write(others + "\n") }
    }

    private func without() throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        var text = try String(contentsOf: url, encoding: .utf8)
        if let start = text.range(of: Self.start), let end = text.range(of: Self.end, range: start.upperBound..<text.endIndex) { text.removeSubrange(start.lowerBound..<end.upperBound) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
