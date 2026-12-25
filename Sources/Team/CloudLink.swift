import Foundation

/// Claude's cloud sessions reach the team through a Claude plugin that runs with the desktop app.
struct CloudLink: Sendable {
    static let marketplace = "daxowapp/fawaly"
    static let pluginsPage = URL(string: "https://claude.ai/customize/plugins")!
    static let offer = "cloud"
    let root: URL
    var home: URL
    var hasDeveloperTools: @Sendable () -> Bool
    var hasClaudeApp: @Sendable () -> Bool

    init(root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         hasDeveloperTools: @escaping @Sendable () -> Bool = { ["/Library/Developer/CommandLineTools/usr/bin/python3", "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"].contains { FileManager.default.isExecutableFile(atPath: $0) } },
         hasClaudeApp: (@Sendable () -> Bool)? = nil) {
        self.root = root
        self.home = home
        self.hasDeveloperTools = hasDeveloperTools
        self.hasClaudeApp = hasClaudeApp ?? {
            ClientLink.apps(.claude).contains { name in ["/Applications/", home.path + "/Applications/"].contains { FileManager.default.fileExists(atPath: $0 + name) } }
        }
    }

    var seen: Date? { ClientSeen.loadCloud(root: root)?.at }

    /// Apple's own dialog asks the user to confirm and installs them. It is not waited for.
    static func installDeveloperTools() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["--install"]
        try process.run()
    }
}
