import Foundation

@MainActor
final class SetupCoordinator: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, team, prepare, accounts, finish }
    enum Phase: Equatable {
        case missing, available, preparing, signingIn, verifying, connected
        case failed(String)
    }

    struct Dependencies: Sendable {
        var executable: @Sendable (EngineAgent) -> URL?
        var install: @Sendable (EngineAgent) async throws -> URL
        var signIn: @Sendable (EngineAgent, KimiRegion, @escaping @Sendable (URL) -> Void) async throws -> Void
        var verify: @Sendable (EngineAgent) async throws -> Bool
        var signOut: @Sendable (EngineAgent) async throws -> Void
        /// Signs in the command the user starts themselves.
        var signInPrimary: @Sendable (EngineAgent, @escaping @Sendable (URL) -> Void) async throws -> Void = { _, _ in }
        var integrate: @Sendable (EngineAgent) async throws -> Void = { _ in }
        var apiReady: @Sendable (EngineAgent) -> Bool = { _ in false }
        /// Whether an installed service is intact.
        var works: @Sendable (EngineAgent) async -> Bool = { _ in true }
        /// The official CLI an assistant's work runs on, if any.
        var runner: @Sendable (EngineAgent) -> EngineAgent? = { $0.isNative ? $0 : nil }
        /// Whether the user has this primary on their Mac.
        var present: @Sendable (EngineAgent) -> Bool = { _ in true }

        static func live(root: URL) -> Self {
            let service = NativeSignIn(configuration: EngineConfiguration(root: root))
            return Self(executable: { $0.executable(root: root) },
                        install: { try await RuntimeInstaller(root: root).repair($0) },
                        signIn: { try await service.signIn($0, region: $1, onURL: $2) },
                        verify: { try await service.verify($0) },
                        signOut: { try await service.signOut($0) },
                        signInPrimary: { try await ClientLink(root: root, application: Bundle.main.executableURL ?? root).signIn($0, onURL: $1) },
                        integrate: { primary in
                            guard let executable = Bundle.main.executableURL else { throw FawalyError.invalid("The Fawaly application could not be located.") }
                            try await ClientLink(root: root, application: executable).connect(primary)
                        }, apiReady: { EngineConfiguration(root: root).isReady($0) },
                        works: { await RuntimeInstaller(root: root).works($0) },
                        runner: { EngineConfiguration(root: root).runner($0) },
                        present: { agent in
                            let link = ClientLink(root: root, application: root)
                            let own = link.ownCopy(agent, link.home)
                            return own.command != nil || own.elsewhere
                        })
        }
    }

    @Published var step = Step.welcome
    @Published var editingTeam = false
    @Published var selected = Set(EngineAgent.nativeAgents)
    @Published var team = TeamSettings()
    @Published var advisorMode = AdvisorMode.important
    @Published var kimiRegion = KimiRegion.global
    @Published private(set) var integrationReady = false
    @Published private(set) var integrationIssue: String?
    /// The primaries on this Mac, as of the last scan.
    @Published private(set) var found: [EngineAgent] = []
    @Published private(set) var phases: [EngineAgent: Phase] = [:]
    @Published private(set) var activeAgent: EngineAgent?
    @Published private(set) var browserURL: URL?
    @Published private(set) var busy = false
    @Published private(set) var primarySigningIn = false
    @Published private(set) var primaryIssue: String?
    private let dependencies: Dependencies
    private var operation: Task<Void, Never>?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        scan()
    }

    var connected: [EngineAgent] { EngineAgent.allCases.filter { phases[$0] == .connected } }
    /// The team can be connected as soon as its primary is installed. One assistant
    /// that is not ready must not keep the others from working.
    var teamReady: Bool { team.primary == .otherTool || (team.primary.isLeadOnly ? dependencies.present(team.primary) : dependencies.executable(team.primary) != nil) }
    /// An editor is the user's to install. The app only installs what its workers run on.
    var missingEditor: EngineAgent? { team.primary.isLeadOnly && !teamReady ? team.primary : nil }
    var missingSupporters: [EngineAgent] { team.supporters.filter { phases[$0] != .connected } }
    /// Where a first setup starts: with a primary the user already has. The first ones in
    /// the list are held to the team best.
    func suggestedTeam() -> TeamSettings {
        let present = EngineAgent.primaryAgents.filter(dependencies.present)
        guard let first = present.first, !present.contains(.codex) || !present.contains(.claude) else { return TeamSettings() }
        return TeamSettings(primary: first, advisor: nil)
    }
    func needsInstall(_ agent: EngineAgent) -> Bool { agent.isNative && dependencies.executable(agent) == nil }
    var selectedConnected: [EngineAgent] { connected.filter { selected.contains($0) } }

    func scan() {
        guard !busy else { return }
        found = EngineAgent.primaryAgents.filter(dependencies.present)
        for agent in EngineAgent.allCases {
            if !agent.isNative { phases[agent] = dependencies.apiReady(agent) ? .connected : .missing; continue }
            if dependencies.executable(agent) == nil { phases[agent] = .missing }
            else if phases[agent] != .connected { phases[agent] = .available }
        }
    }

    /// Installs what the chosen services need, or one of them from outside the setup.
    func prepare(only: EngineAgent? = nil) {
        let services = only.map { [$0] } ?? selected
        guard !busy, !services.isEmpty else { return }
        begin()
        operation = Task { [weak self] in
            guard let self else { return }
            defer { finishOperation() }
            let needed = Set(services.compactMap(dependencies.runner))
            for agent in EngineAgent.nativeAgents where needed.contains(agent) {
                activeAgent = agent
                do {
                    var usable = dependencies.executable(agent) != nil
                    if usable { usable = await dependencies.works(agent) }
                    if !usable {
                        phases[agent] = .preparing
                        _ = try await dependencies.install(agent)
                    }
                    try Task.checkCancellation()
                    guard dependencies.executable(agent) != nil else { throw FawalyError.invalid("The service could not be located after preparation.") }
                    phases[agent] = .verifying
                    phases[agent] = try await dependencies.verify(agent) ? .connected : .available
                } catch is CancellationError {
                    phases[agent] = .available
                    scanAfterCancellation()
                    return
                } catch {
                    // One service that cannot be prepared must not stop the others.
                    phases[agent] = .failed(error.localizedDescription)
                }
            }
            if only == nil, teamReady { step = .accounts }
        }
    }

    func connect(_ agent: EngineAgent) {
        guard !busy, dependencies.executable(agent) != nil else { return }
        begin()
        activeAgent = agent
        phases[agent] = .signingIn
        operation = Task { [weak self] in
            guard let self else { return }
            defer { finishOperation() }
            do {
                try await dependencies.signIn(agent, kimiRegion) { [weak self] url in
                    Task { @MainActor in
                        guard let self, self.activeAgent == agent, self.busy else { return }
                        self.browserURL = url
                    }
                }
                phases[agent] = .verifying
                guard try await dependencies.verify(agent) else { throw FawalyError.invalid("Sign-in has not been confirmed. Please retry.") }
                try Task.checkCancellation()
                phases[agent] = .connected
            } catch is CancellationError {
                phases[agent] = .available
            } catch {
                phases[agent] = .failed(error.localizedDescription)
            }
        }
    }

    func signInPrimary(_ agent: EngineAgent) {
        guard !busy else { return }
        begin()
        primarySigningIn = true
        primaryIssue = nil
        operation = Task { [weak self] in
            guard let self else { return }
            defer { primarySigningIn = false; finishOperation() }
            do {
                try await dependencies.signInPrimary(agent) { [weak self] url in
                    Task { @MainActor in
                        guard let self, self.primarySigningIn else { return }
                        self.browserURL = url
                    }
                }
            } catch is CancellationError {} catch { primaryIssue = error.localizedDescription }
        }
    }

    /// A check outside this screen found that a saved sign-in no longer works.
    func noteSignedOut(_ agent: EngineAgent) { if !busy, phases[agent] == .connected { phases[agent] = .available } }

    func verifyConnections(only: EngineAgent? = nil) {
        guard !busy, only.map({ dependencies.executable($0) != nil }) ?? true else { return }
        begin()
        operation = Task { [weak self] in
            guard let self else { return }
            defer { finishOperation() }
            for agent in EngineAgent.nativeAgents where (only ?? agent) == agent && dependencies.executable(agent) != nil {
                activeAgent = agent
                phases[agent] = .verifying
                do { phases[agent] = try await dependencies.verify(agent) ? .connected : .available }
                catch is CancellationError { phases[agent] = .available; return }
                catch { phases[agent] = .failed(error.localizedDescription) }
            }
        }
    }

    func disconnect(_ agent: EngineAgent) {
        guard !busy else { return }
        begin()
        activeAgent = agent
        operation = Task { [weak self] in
            guard let self else { return }
            defer { finishOperation() }
            do { try await dependencies.signOut(agent); phases[agent] = .available }
            catch { phases[agent] = .failed(error.localizedDescription) }
        }
    }

    func resetIntegration() {
        guard !busy else { return }
        integrationReady = false
        integrationIssue = nil
    }

    func integrateTeam() {
        guard !busy, teamReady else { return }
        begin()
        integrationIssue = nil
        integrationReady = false
        operation = Task { [weak self] in
            guard let self else { return }
            defer { finishOperation() }
            do {
                try team.validate()
                try await dependencies.integrate(team.primary)
                integrationReady = true
            } catch is CancellationError { integrationIssue = "Connection cancelled. You can retry." }
            catch { integrationIssue = error.localizedDescription }
        }
    }

    func cancel() {
        operation?.cancel()
        browserURL = nil
    }

    private func begin() { busy = true; browserURL = nil }
    private func finishOperation() { busy = false; activeAgent = nil; operation = nil; browserURL = nil }
    private func scanAfterCancellation() {
        for agent in EngineAgent.nativeAgents where phases[agent] != .connected {
            phases[agent] = dependencies.executable(agent) == nil ? .missing : .available
        }
    }
}
