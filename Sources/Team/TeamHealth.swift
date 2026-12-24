import Foundation

/// One thing that keeps the team from working.
struct TeamIssue: Equatable, Hashable, Sendable {
    enum Problem: Sendable {
        /// An official CLI the team needs is not on this Mac, or is damaged.
        case toolMissing
        case launcherMissing, notConnected
        /// The primary has a team connection that belongs to something else.
        case connectedElsewhere
        /// The primary's own settings file cannot be read.
        case settingsUnreadable
        /// Claude Code is connected but may skip the team.
        case delegationNotEnforced
        case signInNeeded, keyNeeded, keyUnreadable, assistantPaused, noProject
    }
    let problem: Problem
    var agent: EngineAgent?

    /// The app can repair this itself. Signing in and entering keys stay with the user.
    var automatic: Bool { [.toolMissing, .launcherMissing, .notConnected, .delegationNotEnforced, .keyUnreadable].contains(problem) }
    /// Repaired at launch without asking. It installs the app's own tools and keeps a
    /// connection the user already made working. Never shows a prompt.
    var unattended: Bool { [.toolMissing, .launcherMissing, .delegationNotEnforced].contains(problem) }

    func text(arabic: Bool) -> String {
        let name = agent?.label ?? ""
        func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
        switch problem {
        case .toolMissing: return text("\(name) مش متسطّب أو نسخته تالفة. هنسطّبه.", "\(name) is missing or damaged. The app will install it.")
        case .launcherMissing: return text("ملف تشغيل الفريق ناقص. هنرجّعه.", "The team's launcher is missing. The app will restore it.")
        case .notConnected: return text("الفريق مش متوصل بـ\(name).", "The team is not connected to \(name).")
        case .connectedElsewhere: return text("\(name) عنده ربط باسم fawaly_team من مكان تاني. راجعه في إعدادات MCP.", "\(name) has a fawaly_team connection that belongs to something else. Review it in its MCP settings.")
        case .settingsUnreadable: return text("إعدادات \(name) ما اتقرتش. افتح \(name) وراجع ملف إعداداته.", "\(name)'s settings could not be read. Open \(name) and check its settings file.")
        case .delegationNotEnforced: return text("Claude Code متوصل، بس لسه يقدر يتخطّى الفريق.", "Claude Code is connected but can still skip the team.")
        case .signInNeeded: return text("\(name) محتاج تسجيل دخول.", "\(name) needs you to sign in.")
        case .keyNeeded: return text("\(name) محتاج مفتاحك.", "\(name) needs your key.")
        case .keyUnreadable: return text("مفتاح \(name) محفوظ بس الماك مش سامح نقراه. وافق على الطلب اللي هيظهر.", "\(name)'s key is saved, but this Mac will not let the app read it. Approve the request that appears.")
        case .assistantPaused: return text("\(name) متوقف.", "\(name) is paused.")
        case .noProject: return text("لسه ما وافقتش على فولدر مشروع، فالعمال مش هيقدروا يعدّلوا ملفات.", "No project folder is approved yet, so workers cannot edit files.")
        }
    }
}

struct TeamRepair: Sendable {
    struct Failure: Equatable, Hashable, Sendable { let issue: TeamIssue; let message: String }
    var issues: [TeamIssue] = []
    var failures: [Failure] = []
}

/// Finds what keeps the team from working, and repairs what the app may repair.
struct TeamHealth: Sendable {
    let link: ClientLink
    var works: @Sendable (EngineAgent) async -> Bool
    var install: @Sendable (EngineAgent) async throws -> Void
    private var root: URL { link.root }
    private var configuration: EngineConfiguration { EngineConfiguration(root: root) }
    private var hook: ClaudeHook { ClaudeHook(root: root, home: link.home) }

    init(link: ClientLink, works: (@Sendable (EngineAgent) async -> Bool)? = nil, install: (@Sendable (EngineAgent) async throws -> Void)? = nil) {
        self.link = link
        let installer = RuntimeInstaller(root: link.root)
        self.works = works ?? { await installer.works($0) }
        self.install = install ?? { _ = try await installer.repair($0) }
    }

    /// Official CLIs this team runs on, each once. A plan-backed assistant uses Claude Code.
    func toolsNeeded(_ team: TeamSettings) -> [EngineAgent] {
        let needed = Set(([team.primary] + team.supporters).compactMap(configuration.runner))
        return EngineAgent.nativeAgents.filter(needed.contains)
    }

    private func assistantProblem(_ agent: EngineAgent) -> TeamIssue.Problem? {
        if agent.isNative { return configuration.executable(agent) == nil || configuration.isReady(agent) ? nil : .signInNeeded }
        guard let assistant = try? APIAssistantStore(root: root).load(agent) else { return .keyNeeded }
        if !assistant.enabled { return .assistantPaused }
        if assistant.local { return nil }
        guard APIAssistantKeychain.contains(assistant) else { return .keyNeeded }
        return APIAssistantKeychain.readableQuietly(assistant) ? nil : .keyUnreadable
    }

    func check() async throws -> [TeamIssue] {
        let state = try WorkshopStore(root: root).load()
        guard let team = state.team else { return [] }
        var issues: [TeamIssue] = []
        for agent in toolsNeeded(team) {
            var usable = configuration.executable(agent) != nil
            if usable { usable = await works(agent) }
            if !usable { issues.append(TeamIssue(problem: .toolMissing, agent: agent)) }
        }
        if configuration.executable(team.primary) != nil {
            switch await link.state(team.primary) {
            case .missing: issues.append(TeamIssue(problem: .notConnected, agent: team.primary))
            case .connectedElsewhere: issues.append(TeamIssue(problem: .connectedElsewhere, agent: team.primary))
            case .unreadable: issues.append(TeamIssue(problem: .settingsUnreadable, agent: team.primary))
            case .connected:
                if !FileManager.default.isExecutableFile(atPath: ClientLauncher(root: root).url.path) { issues.append(TeamIssue(problem: .launcherMissing)) }
                if team.primary == .claude, state.allowDirectEdits != true, !hook.installed {
                    issues.append(TeamIssue(problem: .delegationNotEnforced, agent: .claude))
                }
            }
        }
        issues += team.supporters.compactMap { agent in assistantProblem(agent).map { TeamIssue(problem: $0, agent: agent) } }
        if try configuration.approvedWorkspaces().isEmpty { issues.append(TeamIssue(problem: .noProject)) }
        return issues
    }

    /// Tries every repair even when one fails.
    func repair(unattended: Bool, progress: @Sendable (TeamIssue) async -> Void = { _ in }) async throws -> TeamRepair {
        var result = TeamRepair()
        // The connection needs a tool installed first, so tools come in a round of their own.
        for tools in [true, false] {
            for issue in try await check() where (issue.problem == .toolMissing) == tools && (unattended ? issue.unattended : issue.automatic) {
                try Task.checkCancellation()
                await progress(issue)
                do { try await fix(issue) }
                catch is CancellationError { throw CancellationError() }
                catch { result.failures.append(.init(issue: issue, message: error.localizedDescription)) }
            }
        }
        result.issues = try await check()
        return result
    }

    private func fix(_ issue: TeamIssue) async throws {
        switch (issue.problem, issue.agent) {
        case (.toolMissing, let agent?): try await install(agent)
        case (.launcherMissing, _): try ClientLauncher(root: root).prepare(application: link.application)
        case (.notConnected, let agent?): try await link.connect(agent)
        case (.delegationNotEnforced, _): try hook.install()
        case (.keyUnreadable, let agent?):
            guard let assistant = try APIAssistantStore(root: root).load(agent) else { return }
            try APIAssistantKeychain.restoreAccess(assistant)
        default: return
        }
    }
}

private extension EngineConfiguration {
    func executable(_ agent: EngineAgent) -> URL? { agent.executable(root: root) }
}
