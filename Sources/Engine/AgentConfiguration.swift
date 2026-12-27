import Darwin
import Foundation
import CryptoKit
import LocalAuthentication
import Security

enum EngineAgent: String, CaseIterable, Codable, Sendable {
    case codex, claude, kimi, gemini
    case zai, minimax, deepseek, geminiAPI, openrouter, anthropicAPI, openAIAPI, ollama, lmstudio
    /// Programs that only lead a team. They take no work, so `allCases` leaves them out.
    case cursor, copilot, devin, zed, otherTool = "other"

    static let nativeAgents: [EngineAgent] = [.codex, .claude, .kimi, .gemini]
    static let allCases = nativeAgents + [.zai, .minimax, .deepseek, .geminiAPI, .openrouter, .anthropicAPI, .openAIAPI, .ollama, .lmstudio]
    static let leadOnly: [EngineAgent] = [.cursor, .copilot, .devin, .zed, .otherTool]
    var isLeadOnly: Bool { Self.leadOnly.contains(self) }
    var isNative: Bool { Self.nativeAgents.contains(self) }
    var billingLabel: String { isNative ? "subscription" : [.ollama, .lmstudio].contains(self) ? "local_endpoint" : "provider_account" }

    static let primaryAgents: [EngineAgent] = [.codex, .claude, .gemini] + leadOnly
    /// Primaries whose hooks can hold an edit until the team has the work. The others only
    /// get instructions, and a model can skip those.
    var takesDelegationRules: Bool { Self.primaryAgents.contains(self) && ![.zed, .otherTool].contains(self) }
    /// Whether a hook can put a question to the user about one edit. In the others the edit
    /// is refused, and the model asks in the chat.
    var asksAboutEdits: Bool { [.claude, .gemini, .copilot].contains(self) }
    /// Seconds a tool call may take before the program stops waiting for its answer. Nil
    /// where this app sets a longer limit itself, or the program waits long enough.
    var patience: Int? {
        switch self {
        // Zed waits ten minutes at most, whatever its settings ask for.
        case .zed: 580
        // Most programs built on the official MCP libraries stop after a minute.
        case .devin, .otherTool: 50
        default: nil
        }
    }
    /// The program's name on the user's Mac.
    var command: String { self == .gemini ? "agy" : rawValue }

    var providerID: String { rawValue + "-official" }
    var label: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .kimi: "Kimi"
        case .gemini: "Gemini"
        case .geminiAPI: "Gemini API"
        case .zai: "Z.AI (GLM)"
        case .minimax: "MiniMax"
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        case .anthropicAPI: "Anthropic-compatible API"
        case .openAIAPI: "OpenAI-compatible API"
        case .ollama: "Ollama"
        case .lmstudio: "LM Studio"
        case .cursor: "Cursor (Grok Build)"
        case .copilot: "VS Code (Copilot)"
        case .devin: "Devin Desktop (Windsurf)"
        case .zed: "Zed"
        case .otherTool: "MCP app"
        }
    }
    var caller: Rater {
        Rater(rawValue: rawValue)!
    }
    var modelLabel: String { "default" }

    init?(provider: String) {
        guard let agent = Self.allCases.first(where: { $0.providerID == provider || $0.rawValue == provider }) else { return nil }
        self = agent
    }

    func executable(home: URL = FileManager.default.homeDirectoryForCurrentUser, root: URL = Paths.rebuiltRoot()) -> URL? {
        guard isNative else { return nil }
        if self == .kimi {
            let managed = root.appendingPathComponent("runtimes/kimi")
            return FileManager.default.isExecutableFile(atPath: managed.path) ? managed.resolvingSymlinksInPath() : nil
        }
        let paths = [home.appendingPathComponent(".local/bin/" + command).path, "/opt/homebrew/bin/" + command,
                     "/usr/local/bin/" + command]
        var candidates = [root.appendingPathComponent("runtimes/" + rawValue)] + paths.map { URL(fileURLWithPath: $0) }
        if self == .codex {
            candidates.append(URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"))
        } else if self == .claude {
            let directory = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
            let children = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            let bundled = (children?.allObjects as? [URL] ?? []).filter { $0.path.hasSuffix("/claude.app/Contents/MacOS/claude") }
            candidates += bundled.sorted { $0.path.compare($1.path, options: .numeric) == .orderedDescending }
        }
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })?.resolvingSymlinksInPath()
    }
}

struct EngineConfiguration: Sendable {
    let root: URL

    var codexHome: URL { Paths.officialSignIn(.codex, root: root).standardizedFileURL }
    private var workspaces: URL { root.appendingPathComponent("engine-workspaces.json") }

    func prepareCodexHome() throws {
        try Paths.ensurePrivateDirectory(codexHome)
        guard codexHome.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("official/codex").path else {
            throw FawalyError.invalid("The Fawaly Codex sign-in folder must not be a link.")
        }
        let auth = codexHome.appendingPathComponent("auth.json")
        if (try? auth.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw FawalyError.invalid("The Fawaly Codex sign-in file must not be a link.")
        }
    }

    func isReady(_ agent: EngineAgent) -> Bool {
        if !agent.isNative {
            guard let assistant = try? APIAssistantStore(root: root).load(agent), assistant.enabled else { return false }
            if assistant.usesPlan && EngineAgent.claude.executable(root: root) == nil { return false }
            return assistant.local || APIAssistantKeychain.usable(assistant)
        }
        guard !requiresNativeSignIn(agent) else { return false }
        guard agent.executable(root: root) != nil else { return false }
        switch agent {
        case .codex:
            let auth = codexHome.appendingPathComponent("auth.json")
            let real = auth.resolvingSymlinksInPath()
            guard real.path == root.resolvingSymlinksInPath().appendingPathComponent("official/codex/auth.json").path,
                  let values = try? auth.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
            return values.isRegularFile == true && (values.fileSize ?? 0) > 0
        case .claude:
            return hasNativeSignIn(.claude)
        case .kimi:
            return hasNativeSignIn(.kimi) && KimiWorker.hasCredentials(nativeAuthDirectory(.kimi))
        case .gemini: return hasNativeSignIn(.gemini)
        default: return false
        }
    }

    /// The official CLI that carries this assistant's work. Nil means the app calls
    /// the service itself.
    func runner(_ agent: EngineAgent) -> EngineAgent? {
        agent.isNative ? agent : usesPlan(agent) ? .claude : nil
    }

    func billingLabel(_ agent: EngineAgent) -> String { usesPlan(agent) ? "subscription" : agent.billingLabel }

    private func paid(_ agent: EngineAgent) -> Bool { billingLabel(agent) == "provider_account" }

    /// Whether workers billed per use take tasks. Only the user can say so, whoever is on the team.
    func paidWorkersAllowed(_ state: WorkshopState) -> Bool { state.allowPaidWorkers == true }

    func waitsForPaidApproval(_ agent: EngineAgent, _ state: WorkshopState) -> Bool {
        state.team?.taskTakers.contains(agent) == true && paid(agent) && !paidWorkersAllowed(state)
    }

    /// A worker without a subscription, on a team whose user chose subscriptions only. It
    /// stays idle because they want it to, so nothing about it needs their attention.
    func isSetAside(_ agent: EngineAgent, _ state: WorkshopState) -> Bool {
        state.allowPaidWorkers == false && agent != state.team?.designer && APIAssistant.plan(agent) == nil && waitsForPaidApproval(agent, state)
    }

    private func usesPlan(_ agent: EngineAgent) -> Bool {
        !agent.isNative && (try? APIAssistantStore(root: root).load(agent))?.usesPlan == true
    }

    func approvedWorkspaces() throws -> [String] { try readWorkspaces().sorted() }

    func approvedWorkspace(_ path: String) throws -> URL {
        let directory = try canonicalWorkspace(path)
        guard try readWorkspaces().contains(directory.path) else {
            throw FawalyError.invalid("Workspace access is off. Choose and approve this project folder from the Fawaly home screen first.")
        }
        return directory
    }

    func allowWorkspace(_ path: String) throws -> URL {
        let directory = try canonicalWorkspace(path)
        try changeWorkspaces { $0.insert(directory.path) }
        return directory
    }

    func denyWorkspace(_ path: String) throws {
        guard path.hasPrefix("/") else { throw FawalyError.invalid("Pass the absolute path of one project directory.") }
        let directory = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        try changeWorkspaces { $0.remove(directory.path) }
    }
    
    private func canonicalWorkspace(_ path: String) throws -> URL {
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let ownState = root.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let broad = ["/", "/Users", home, home + "/Documents", home + "/Desktop", home + "/Downloads", home + "/Library"]
        let sensitive = [home + "/.codex", home + "/.claude", home + "/.ssh", home + "/Library", ownState]
        guard path.hasPrefix("/"), !broad.contains(directory.path),
              directory.path.hasPrefix(home + "/") || directory.path.hasPrefix("/Volumes/"),
              !ownState.hasPrefix(directory.path + "/"),
              !sensitive.contains(where: { directory.path == $0 || directory.path.hasPrefix($0 + "/") }),
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw FawalyError.invalid("Choose a specific, existing project folder.")
        }
        return directory
    }

    private func readWorkspaces() throws -> Set<String> {
        do {
            return Set(try JSONDecoder().decode([String].self, from: Data(contentsOf: workspaces)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    func lockWorkerAccess() throws -> Int32 {
        try Paths.ensurePrivateDirectory(root)
        let fd = open(root.appendingPathComponent("engine.lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FawalyError.invalid("The engine access lock could not be opened.") }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else {
            close(fd)
            throw FawalyError.busy("Fawaly is changing its configuration. Retry after setup finishes.")
        }
        return fd
    }

    static let projectInUse = "This project is already in use by another task. Retry when it finishes."

    func lockWorker(_ agent: EngineAgent, workspace: URL?) throws -> [Int32] {
        let own = try lockWork("agent-" + agent.rawValue, busy: .busy("This assistant is already in use. Retry when its current task finishes."))
        do { return try [own] + (workspace.map { [try lockProject($0)] } ?? []) }
        catch { release(lock: own); throw error }
    }

    func lockProject(_ workspace: URL) throws -> Int32 {
        var info = stat()
        guard stat(workspace.path, &info) == 0 else { throw FawalyError.invalid("The project folder is unavailable.") }
        let digest = SHA256.hash(data: Data("\(info.st_dev):\(info.st_ino)".utf8)).map { String(format: "%02x", $0) }.joined()
        return try lockWork("project-" + digest, busy: .invalid(Self.projectInUse))
    }

    func lockWork(_ name: String, busy: FawalyError) throws -> Int32 {
        let folder = root.appendingPathComponent("work-locks")
        try Paths.ensurePrivateDirectory(folder)
        let fd = open(folder.appendingPathComponent(name + ".lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FawalyError.invalid("The worker lock could not be opened.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw busy }
        return fd
    }

    /// Held while one assistant's settings, key or sign-in change. It waits only for
    /// that assistant's own task. The others keep working.
    func lockAssistant(_ agent: EngineAgent) throws -> [Int32] {
        let access = try lockWorkerAccess()
        do { return try [access] + lockWorker(agent, workspace: nil) }
        catch { release(lock: access); throw error }
    }

    func isWorking(_ agent: EngineAgent) -> Bool {
        let fd = open(root.appendingPathComponent("work-locks/agent-" + agent.rawValue + ".lock").path, O_NOFOLLOW | O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { release(lock: fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }

    func lockJob() throws -> Int32 {
        try Paths.ensurePrivateDirectory(root)
        let fd = open(root.appendingPathComponent("engine.lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FawalyError.invalid("The engine job lock could not be opened.") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw FawalyError.invalid("A task is running, and this change affects the whole team. Wait for it to finish, or stop it from the Work page, then try again.")
        }
        return fd
    }

    /// Never waits for a worker: access must be removable at any time. A task that is
    /// already running keeps what it was given until it ends or is stopped.
    private func changeWorkspaces(_ change: (inout Set<String>) -> Void) throws {
        try Paths.ensurePrivateDirectory(root)
        let fd = open(root.appendingPathComponent("workspaces.lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX) == 0 else { throw FawalyError.invalid("The list of approved projects could not be opened.") }
        defer { release(lock: fd) }
        var current = try readWorkspaces()
        change(&current)
        try JSONEncoder().encode(current.sorted()).write(to: workspaces, options: .atomic)
    }
}

/// A program that starts at this moment holds a copy of every open file until it runs, and
/// with it a lock that was only closed. So the lock is given back first.
func release(lock: Int32) {
    flock(lock, LOCK_UN)
    close(lock)
}

enum EngineKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AppIdentity.bundle + ".engine",
         kSecAttrAccount as String: "claude-setup-token"]
    }

    static func defaultKeychainFile() -> URL? {
        var keychain: SecKeychain?
        guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain else { return nil }
        var length: UInt32 = 4096
        var path = [CChar](repeating: 0, count: Int(length))
        guard SecKeychainGetPath(keychain, &length, &path) == errSecSuccess else { return nil }
        return URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
    }

    /// Early versions could keep a Claude Code token. Nothing reads one any more, and one
    /// that is left is deleted.
    static func forgetClaudeToken() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FawalyError.invalid("Fawaly could not remove its token from Keychain.")
        }
    }

    /// Every key and token this app ever saved, also those of services removed since.
    static func forgetEverything() throws {
        for service in [".engine", ".api"] {
            let all: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AppIdentity.bundle + service]
            var status = errSecSuccess
            for _ in 0..<100 where status == errSecSuccess { status = SecItemDelete(all as CFDictionary) }
            guard status == errSecItemNotFound else { throw FawalyError.invalid("The saved keys could not be removed from Keychain. Remove them in Keychain Access.") }
        }
    }
}
