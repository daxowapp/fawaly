import Foundation

/// The setup check as the steps a user goes through, each with what it still needs.
struct Readiness: Equatable, Sendable {
    enum Step: CaseIterable, Sendable { case copies, tools, connection, signIn, assistants, project }
    enum Status: Equatable, Sendable {
        case checking
        /// Not looked at yet, because an earlier step decides it.
        case waiting
        case ready
        case needs([TeamIssue])
    }
    /// Nil until the first check.
    let issues: [TeamIssue]?
    let team: TeamSettings?

    /// Editors keep their sign-in to themselves, so nothing is said about it.
    var steps: [Step] { Step.allCases.filter { $0 != .signIn || team?.primary.isLeadOnly != true } }

    func status(_ step: Step) -> Status {
        guard let issues else { return .checking }
        let found = issues.filter { $0.step == step }
        if !found.isEmpty { return .needs(found) }
        // Nothing past these was checked, so nothing past them can be called ready.
        if step != .copies, team == nil || issues.contains(where: \.aboutThisCopy) { return .waiting }
        let missing = Set(issues.filter { $0.agent == team?.primary }.map(\.problem))
        if step == .connection, missing.contains(.toolMissing) || (missing.contains(.primaryMissing) && team?.primary.isLeadOnly == true) { return .waiting }
        if step == .signIn, missing.contains(.primaryMissing) { return .waiting }
        return .ready
    }

    /// Nothing keeps the team from working. A connection test is the proof.
    var complete: Bool { issues?.allSatisfy(\.advisory) == true && team != nil }
}

extension TeamIssue {
    var step: Readiness.Step {
        switch problem {
        case .misplaced, .olderInstalled, .secondCopy, .oldCopies, .updateAvailable: .copies
        case .toolMissing, .primaryMissing: .tools
        case .launcherMissing, .notConnected, .connectedElsewhere, .settingsUnreadable, .delegationNotEnforced, .hooksNeedApproval, .addToTool: .connection
        case .primarySignedOut: .signIn
        case .noProject: .project
        case .noTeam, .noWorkers, .noReadyWorker, .signInNeeded, .keyNeeded, .keyUnreadable, .assistantPaused, .paidUse, .planAvailable, .limitReached, .planLimit, .paidTeam, .taskStuck, .failing: .assistants
        }
    }

    /// Worth interrupting the user for when it appears while the app runs.
    var alerts: Bool { ![.oldCopies, .assistantPaused].contains(problem) }

    /// Whether there is anything to do about it. A plan's limit only takes time.
    var fixable: Bool { problem != .planLimit }

    /// The first problem that was not there at the last check.
    static func fresh(in issues: [TeamIssue], known: Set<String>) -> TeamIssue? {
        let new = issues.filter { $0.alerts && !known.contains($0.key) }
        return new.first { !$0.advisory } ?? new.first
    }
}
