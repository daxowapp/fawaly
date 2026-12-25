import Foundation
import Darwin

struct NativeSignIn: Sendable {
    let configuration: EngineConfiguration
    var execute: @Sendable (LoginCommand, TimeInterval, @escaping @Sendable (URL) -> Void) async throws -> LoginReply = { command, timeout, onURL in
        try await LoginProcess.run(command, timeout: timeout, onURL: onURL)
    }

    func command(_ agent: EngineAgent, login: Bool, region: KimiRegion = .global) throws -> LoginCommand {
        guard let executable = agent.executable(root: configuration.root) else {
            throw FawalyError.invalid("This service needs to be prepared first.")
        }
        try configuration.prepareAuthDirectory(agent)
        let directory = configuration.nativeAuthDirectory(agent)
        var environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "TERM": "dumb", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "DISABLE_AUTOUPDATER": "1"
        ]
        let arguments: [String]
        if agent == .codex {
            environment["CODEX_HOME"] = directory.path
            arguments = (login ? ["login"] : ["login", "status"]) + ["-c", "cli_auth_credentials_store=\"file\""]
        } else if agent == .kimi {
            environment["KIMI_CODE_HOME"] = directory.path
            environment["KIMI_DISABLE_TELEMETRY"] = "1"
            arguments = login ? ["login", "--region", region.rawValue] : ["provider", "list", "--json"]
        } else if agent == .gemini {
            environment.merge(GeminiWorker.environment) { _, new in new }
            arguments = login ? ["login"] : ["login", "--status"]
        } else {
            environment["CLAUDE_CONFIG_DIR"] = directory.path
            arguments = login ? ["auth", "login", "--claudeai"] : ["auth", "status", "--json"]
        }
        return LoginCommand(executable: executable, arguments: arguments, environment: environment, directory: directory)
    }

    func signIn(_ agent: EngineAgent, region: KimiRegion = .global, onURL: @escaping @Sendable (URL) -> Void) async throws {
        let result = try await execute(command(agent, login: true, region: region), 600, onURL)
        guard result.exitCode == 0 else { throw FawalyError.invalid("Sign-in was not completed. You can retry from this screen.") }
        try configuration.requireNativeSignIn(agent, required: false)
        if agent == .kimi { try configuration.recordNativeSignIn(agent, connected: true) }
        do {
            guard try await verify(agent) else { throw FawalyError.invalid("The service has not confirmed your sign-in yet.") }
        } catch {
            try? configuration.recordNativeSignIn(agent, connected: false)
            throw error
        }
    }

    @discardableResult
    func verify(_ agent: EngineAgent) async throws -> Bool {
        guard !configuration.requiresNativeSignIn(agent) else {
            try configuration.recordNativeSignIn(agent, connected: false)
            return false
        }
        let result = try await execute(command(agent, login: false), 20, { _ in })
        // Only a clear answer says something about the account. A check that was killed, as
        // when the app quits to update itself, or that failed because the Mac just woke
        // without a network, leaves the sign-in as it was.
        let unclear = FawalyError.invalid("The sign-in check did not finish. Check again.")
        guard !(129...159).contains(result.exitCode) else { throw unclear }
        let said = (result.output + "\n" + result.errorOutput).lowercased()
        let connected: Bool
        switch agent {
        case .codex:
            let lines = (result.output + "\n" + result.errorOutput).components(separatedBy: .newlines)
            connected = result.exitCode == 0 && lines.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("logged in")
            }
            guard connected || said.contains("not logged in") else { throw unclear }
        case .kimi:
            // Signed out, it lists nothing and still ends well.
            guard result.exitCode == 0 || !KimiWorker.hasCredentials(configuration.nativeAuthDirectory(.kimi)) else { throw unclear }
            let object = try? JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any]
            let providers = object?["providers"] as? [String: Any] ?? [:]
            connected = result.exitCode == 0 && !providers.isEmpty && configuration.hasNativeSignIn(.kimi)
                && KimiWorker.hasCredentials(configuration.nativeAuthDirectory(.kimi))
        case .claude:
            let data = Data(result.output.utf8)
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let loggedIn = object?["loggedIn"] as? Bool, result.exitCode == 0 || !loggedIn else { throw unclear }
            connected = loggedIn
        case .gemini:
            connected = result.exitCode == 0
            // Offline it says "could not verify saved credentials", with the same exit code.
            guard connected || said.contains("not signed in") || said.contains("expired or revoked") else { throw unclear }
        default: throw FawalyError.invalid("Configure API assistants from the app’s API services section.")
        }
        try configuration.recordNativeSignIn(agent, connected: connected)
        return connected
    }

    func signOut(_ agent: EngineAgent) async throws {
        let locks = try configuration.lockAssistant(agent)
        defer { locks.forEach { release(lock: $0) } }
        if agent == .kimi {
            try configuration.prepareAuthDirectory(.kimi)
            // Remove this app's complete native profile, including any provider keys
            // or session caches, rather than only one credential subdirectory.
            try FileManager.default.removeItem(at: configuration.nativeAuthDirectory(.kimi))
            try configuration.recordNativeSignIn(.kimi, connected: false)
            return
        }
        let base = try command(agent, login: false)
        let args = agent == .codex ? ["logout", "-c", "cli_auth_credentials_store=\"file\""] : agent == .gemini ? ["logout"] : ["auth", "logout"]
        let command = LoginCommand(executable: base.executable, arguments: args, environment: base.environment, directory: base.directory)
        let reply = try await execute(command, 20, { _ in })
        guard reply.exitCode == 0 else { throw FawalyError.invalid("Sign-out could not be completed. Please retry.") }
        try configuration.recordNativeSignIn(agent, connected: false)
        if agent == .claude { try EngineKeychain.forgetClaudeToken() }
    }
}

extension EngineConfiguration {
    func requiresNativeSignIn(_ agent: EngineAgent) -> Bool {
        let file = nativeAuthDirectory(agent).appendingPathComponent("fawaly-reauth-required.json")
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return errno != ENOENT }
        // Corrupt/link markers fail closed rather than reviving a rejected session.
        return (try? JSONDecoder().decode(Bool.self, from: WorkerFiles.read(file, limit: 128))) ?? true
    }

    func requireNativeSignIn(_ agent: EngineAgent, required: Bool) throws {
        guard agent.isNative else { return }
        try prepareAuthDirectory(agent)
        try JSONEncoder().encode(required).write(to: nativeAuthDirectory(agent).appendingPathComponent("fawaly-reauth-required.json"), options: .atomic)
        noteAcceptedSignIn(agent)
    }

    private func rejectionFile(_ agent: EngineAgent) -> URL { nativeAuthDirectory(agent).appendingPathComponent("fawaly-rejections.json") }

    /// One rejected request can be a service hiccup or a token refreshed at the same
    /// moment, so only a second one in a row asks the user to sign in again. A Kimi
    /// sign-in its own CLI has already given up on cannot recover and asks at once.
    func noteRejectedSignIn(_ agent: EngineAgent) throws {
        guard agent.isNative else { return }
        let revoked = agent == .kimi && !KimiWorker.hasCredentials(nativeAuthDirectory(.kimi))
        if revoked || FileManager.default.fileExists(atPath: rejectionFile(agent).path) {
            try requireNativeSignIn(agent, required: true)
        } else {
            try prepareAuthDirectory(agent)
            try Data("1".utf8).write(to: rejectionFile(agent), options: .atomic)
        }
    }

    func noteAcceptedSignIn(_ agent: EngineAgent) { try? FileManager.default.removeItem(at: rejectionFile(agent)) }

    func nativeAuthDirectory(_ agent: EngineAgent) -> URL {
        root.appendingPathComponent("official", isDirectory: true).appendingPathComponent(agent.rawValue, isDirectory: true)
    }

    func prepareAuthDirectory(_ agent: EngineAgent) throws {
        if agent == .codex { try prepareCodexHome(); return }
        let directory = nativeAuthDirectory(agent)
        try Paths.ensurePrivateDirectory(directory)
        guard directory.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("official/" + agent.rawValue).path else {
            throw FawalyError.invalid("The service sign-in folder could not be prepared.")
        }
    }

    func recordNativeSignIn(_ agent: EngineAgent, connected: Bool) throws {
        try prepareAuthDirectory(agent)
        let marker = nativeAuthDirectory(agent).appendingPathComponent("fawaly-verified.json")
        try JSONEncoder().encode(NativeSignInRecord(connected: connected, checked: Date())).write(to: marker, options: .atomic)
    }

    func hasNativeSignIn(_ agent: EngineAgent) -> Bool {
        let directory = nativeAuthDirectory(agent)
        guard directory.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("official/" + agent.rawValue).path,
              let data = try? Data(contentsOf: directory.appendingPathComponent("fawaly-verified.json")),
              let record = try? JSONDecoder().decode(NativeSignInRecord.self, from: data) else { return false }
        return record.connected
    }

    /// Team members whose last check said signed out. They are asked again now and then,
    /// because someone may have signed in again outside the app.
    func signedOutMembers(_ state: WorkshopState) -> [EngineAgent] {
        (state.team?.supporters ?? []).filter { agent in
            agent.isNative && !isReady(agent) && !requiresNativeSignIn(agent) && agent.executable(root: root) != nil
                && FileManager.default.fileExists(atPath: nativeAuthDirectory(agent).appendingPathComponent("fawaly-verified.json").path)
        }
    }

    private struct NativeSignInRecord: Codable {
        let connected: Bool
        let checked: Date
    }
}
