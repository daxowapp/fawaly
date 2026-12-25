import Foundation

/// Takes the app off this Mac without leaving the user's own tools pointing at something
/// that is gone. Whatever in their settings is not this app's stays as it is.
struct AppRemoval: Sendable {
    let link: ClientLink
    private var configuration: EngineConfiguration { EngineConfiguration(root: link.root) }

    /// Pauses long work and waits for its process to end, and refuses while a task runs.
    func settle(patience: Duration = .seconds(20)) async throws {
        let works = LongWorkStore(root: link.root)
        for work in try works.open() { try works.move(work.id, from: [.running], to: .paused) }
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: patience)
        while true {
            if let lock = try configuration.lockLongWork() { release(lock: lock); break }
            guard clock.now < deadline else { throw FawalyError.invalid(Self.working) }
            try await Task.sleep(for: .milliseconds(250))
        }
        withExtendedLifetime(try WorkActivityLease(root: link.root)) {}
    }
    static let working = "Long work was paused, but a part of it is still under way. Try again when it finishes."

    /// Removes the team from every primary. Gives back those whose settings could not be changed.
    func disconnect() async -> [EngineAgent] {
        var failed: [EngineAgent] = []
        for primary in EngineAgent.primaryAgents {
            do { try await link.disconnect(primary) } catch { failed.append(primary) }
        }
        return failed
    }

    /// Signs out the accounts this app keeps for its workers. The user's own sign-ins, and
    /// Gemini's, which is theirs, stay.
    func signOut(_ signOut: @Sendable (EngineAgent) async throws -> Void) async {
        for agent in [EngineAgent.codex, .claude, .kimi] where configuration.hasNativeSignIn(agent) { try? await signOut(agent) }
    }
}
