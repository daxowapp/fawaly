import Foundation

/// One thing that keeps the team from working.
struct TeamIssue: Equatable, Hashable, Sendable {
    enum Problem: String, CaseIterable, Sendable {
        /// This copy runs from a download or a disk image. `olderInstalled` when it can
        /// replace an older installed copy.
        case misplaced, olderInstalled
        /// Another, installed copy of the app runs this team.
        case secondCopy
        /// Copies this app left behind or replaced are still on the Mac.
        case oldCopies
        case noTeam
        /// The team has nobody to hand work to.
        case noWorkers
        /// Each worker is paused, out of requests or waiting for paid use.
        case noReadyWorker
        /// The user has no primary of their own to give work to.
        case primaryMissing
        /// The primary's own command, which the user starts, has no sign-in.
        case primarySignedOut
        /// An official CLI the team needs is not on this Mac, or is damaged.
        case toolMissing
        case launcherMissing, notConnected
        /// The primary has a team connection that belongs to something else.
        case connectedElsewhere
        /// The primary's own settings file cannot be read.
        case settingsUnreadable
        /// The primary is connected but may skip the team.
        case delegationNotEnforced
        /// The primary has the team's hooks, and runs them once the user has approved them.
        case hooksNeedApproval
        /// A program this app does not know has not opened the team's connection yet.
        case addToTool
        case signInNeeded, keyNeeded, keyUnreadable, assistantPaused, noProject, paidUse, planAvailable, limitReached
        /// A plan or a rate limit of the service. It rests and comes back by itself.
        case planLimit
        /// Every worker bills per use, and the user has not allowed that, so none takes work.
        case paidTeam
        /// A task runs past the time its worker was given.
        case taskStuck
        /// Its latest tasks failed, one after the other.
        case failing
        case updateAvailable
    }
    let problem: Problem
    var agent: EngineAgent?

    /// The app can repair this itself. Signing in and entering keys stay with the user.
    var automatic: Bool { [.toolMissing, .launcherMissing, .notConnected, .delegationNotEnforced, .keyUnreadable].contains(problem) }
    /// Repaired at launch without asking. It installs the app's own tools and keeps a
    /// connection the user already made working. Never shows a prompt.
    var unattended: Bool { [.toolMissing, .launcherMissing, .delegationNotEnforced].contains(problem) }

    /// Worth telling, but the team works without it.
    var advisory: Bool { [.oldCopies, .assistantPaused, .paidUse, .planAvailable, .limitReached, .planLimit, .taskStuck, .failing, .updateAvailable].contains(problem) }
    /// Its assistant gets no work until this is settled.
    var stopsItsAgent: Bool { [.toolMissing, .signInNeeded, .keyNeeded, .keyUnreadable, .assistantPaused, .paidUse, .limitReached].contains(problem) }
    /// Decides which copy of the app runs, so it comes before any setup.
    var aboutThisCopy: Bool { [.misplaced, .olderInstalled, .secondCopy].contains(problem) }
    var key: String { problem.rawValue + ":" + (agent?.rawValue ?? "") }

    /// What the user can do about it right where they read it.
    enum Action: Sendable { case repair, install, openInstalled, removeCopies, buildTeam, getPrimary, signInPrimary, signIn, editAssistant, chooseProject, rules, stopTask, test, update, approveHooks, guide }
    var action: Action? {
        switch problem {
        case .toolMissing, .launcherMissing, .notConnected, .delegationNotEnforced, .keyUnreadable: .repair
        case .misplaced, .olderInstalled: .install
        case .secondCopy: .openInstalled
        case .oldCopies: .removeCopies
        case .noTeam, .noWorkers, .noReadyWorker: .buildTeam
        case .primaryMissing: .getPrimary
        case .primarySignedOut: .signInPrimary
        case .signInNeeded: .signIn
        case .keyNeeded, .assistantPaused, .planAvailable, .limitReached: .editAssistant
        case .paidUse: hasPlan ? .editAssistant : .rules
        case .paidTeam: .rules
        case .taskStuck: .stopTask
        case .failing, .planLimit: .test
        case .updateAvailable: .update
        case .noProject: .chooseProject
        case .hooksNeedApproval: .approveHooks
        case .addToTool: .guide
        case .connectedElsewhere, .settingsUnreadable: nil
        }
    }
    /// Its settings open ready for the subscription.
    var offersPlan: Bool { [.paidUse, .planAvailable].contains(problem) && hasPlan }
    private var hasPlan: Bool { agent.flatMap(APIAssistant.plan) != nil }

    func text(arabic: Bool) -> String {
        let name = agent?.label ?? ""
        func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
        switch problem {
        case .secondCopy: return text("دي نسخة تانية من التطبيق، والفريق متوصل بالمتسطّبة. اقفل دي وافتح المتسطّبة.", "This is a second copy of the app, and your team runs on the installed one. Quit this copy and open that one.")
        case .misplaced: return text("التطبيق شغّال من مكان مؤقت. هننقله لفولدر Applications ونفتحه من هناك.", "The app is running from a temporary place. It will move to Applications and open from there.")
        case .olderInstalled: return text("عندك نسخة أقدم متسطّبة. هنحط دي مكانها، والقديمة هتروح الـTrash. إعداداتك ومفاتيحك هتفضل زي ما هي.", "An older version is installed. This one will take its place and the old one goes to the Trash. Your settings and keys stay.")
        case .oldCopies: return text("فيه نسخ قديمة من التطبيق على الماك، وممكن تتفتح بالغلط. هننقلها للـTrash من غير ما نلمس إعداداتك.", "Old copies of the app are on this Mac and could be opened by mistake. They will move to the Trash. Your settings are not touched.")
        case .noTeam: return text("لسه ما اخترتش فريقك.", "You have not chosen your team yet.")
        case .noWorkers: return text("فريقك مفيهوش فواعلي، فمفيش شغل هيتوزّع. ضيف واحد على الأقل.", "Your team has no workers, so no work will be handed over. Add at least one.")
        case .noReadyWorker: return text("مفيش ولا واحد من الفواعلي يقدر ياخد شغل دلوقتي. حل واحدة من الملاحظات اللي تحت، أو ضيف مساعد تاني.", "None of your workers can take work right now. Settle one of the notes below, or add another assistant.")
        case .primaryMissing: return text("ما لقيناش \(name) على الماك. ده البرنامج اللي هتكتب فيه شغلك. نزّله وسجّل دخولك، وارجع هنا.", "\(name) was not found on this Mac. It is where you write your requests. Install it, sign in, and come back.")
        case .primarySignedOut: return text("أمر \(name) في الـTerminal محتاج تسجيل دخول. لو بتستخدم تطبيق سطح المكتب بس، دخوله منفصل.", "The \(name) command in Terminal needs you to sign in. If you only use the desktop app, it has its own sign-in.")
        case .toolMissing: return text("\(name) مش متسطّب أو نسخته تالفة. هنسطّبه.", "\(name) is missing or damaged. The app will install it.")
        case .launcherMissing: return text("ملف تشغيل الفريق ناقص. هنرجّعه.", "The team's launcher is missing. The app will restore it.")
        case .notConnected: return text("الفريق مش متوصل بـ\(name).", "The team is not connected to \(name).")
        case .connectedElsewhere: return text("\(name) عنده ربط باسم fawaly_team من مكان تاني. راجعه في إعدادات MCP.", "\(name) has a fawaly_team connection that belongs to something else. Review it in its MCP settings.")
        case .settingsUnreadable: return text("إعدادات \(name) ما اتقرتش. افتح \(name) وراجع ملف إعداداته.", "\(name)'s settings could not be read. Open \(name) and check its settings file.")
        case .delegationNotEnforced: return text("\(name) متوصل، بس لسه يقدر يتخطّى الفريق.", "\(name) is connected but can still skip the team.")
        case .hooksNeedApproval: return text("\(name) مستني موافقتك على قواعد التوزيع، ولحد ما توافق يقدر يتخطّى الفريق. افتح \(name)، ومن Settings ادخل Hooks ووافق على \(WorkshopCopy.whole("fawaly-team")). أو اكتب \(WorkshopCopy.whole("/hooks")) في الـTerminal.", "\(name) is waiting for you to approve the delegation hooks, and can skip the team until you do. Open \(name), go to Settings, then Hooks, and approve \(WorkshopCopy.whole("fawaly-team")). In Terminal, type \(WorkshopCopy.whole("/hooks")).")
        case .addToTool: return text("ضيف الفريق في البرنامج اللي بتشتغل فيه، وبعدها افتح منه محادثة جديدة.", "Add the team to the program you work in, then open a new conversation there.")
        case .signInNeeded: return text("\(name) محتاج تسجيل دخول.", "\(name) needs you to sign in.")
        case .keyNeeded: return text("\(name) محتاج مفتاحك.", "\(name) needs your key.")
        case .keyUnreadable: return text("مفتاح \(name) محفوظ بس الماك مش سامح نقراه. وافق على الطلب اللي هيظهر.", "\(name)'s key is saved, but this Mac will not let the app read it. Approve the request that appears.")
        case .assistantPaused: return text("\(name) متوقف.", "\(name) is paused.")
        case .paidUse: return hasPlan
            ? text("\(name) بيتحاسب بالاستخدام، فمش بياخد شغل. لو عندك اشتراك حوّله عليه، أو اسمح بالدفع من قواعد التفويض.", "\(name) bills per use, so it gets no work. Switch it to your subscription, or allow paid workers in Delegation rules.")
            : text("\(name) بيتحاسب بالاستخدام، فمش بياخد شغل إلا لو سمحت بالدفع من قواعد التفويض.", "\(name) bills per use, so it gets no work unless you allow paid workers in Delegation rules.")
        case .planAvailable: return text("\(name) بيتحاسب عليك بالاستخدام. لو عندك اشتراك فيه، حوّله عليه عشان ما تدفعش مرتين.", "\(name) bills you per use. If you have its subscription, switch to it so you do not pay twice.")
        case .limitReached: return text("\(name) وصل حد الطلبات اليومي اللي إنت حاطه. زوّده أو استنى لبكرة.", "\(name) reached the daily request limit you set. Raise it or wait until tomorrow.")
        case .planLimit: return text("\(name) وصل حد الخدمة دلوقتي، فهو في راحة مؤقتة. دخوله سليم، والشغل بيروح لباقي الفواعلي، وهيرجع لوحده. تقدر تجرّبه دلوقتي.", "\(name) reached a limit of its service, so it is resting for now. Its sign-in is fine, work goes to your other workers, and it comes back by itself. You can also test it now.")
        case .paidTeam: return text("كل الفواعلي في فريقك بيتحاسبوا بالاستخدام، فمش هنوزّع شغل يتخصم من رصيدك من غير موافقتك. حوّل واحد منهم للاشتراك، أو ضيف مساعد باشتراك، أو اسمح بالدفع من قواعد التفويض.", "Every worker on your team bills per use, so no work is handed out at your expense without your approval. Switch one to its subscription, add a worker that has one, or allow paid workers in Delegation rules.")
        case .taskStuck: return text("مهمة عند \(name) عدّت وقتها ولسه شغّالة. وقّفها وراجع اللي اتعمل.", "A task given to \(name) has run past its time. Stop it and review what it did.")
        case .failing: return text("آخر \(TeamJobLog.failuresInARow) مهام عند \(name) فشلوا ورا بعض. السبب في المهام والمراجعات. جرّب الاتصال عشان تتأكد إنه بيرد.", "The last \(TeamJobLog.failuresInARow) tasks given to \(name) failed. The reason is under Tasks & reviews. Test the connection to see whether it answers.")
        case .updateAvailable: return text("فيه نسخة أحدث من التطبيق.", "A newer version of the app is available.")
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
    var placement: @Sendable () -> AppPlacement = { AppPlacement() }
    private var root: URL { link.root }
    private var configuration: EngineConfiguration { EngineConfiguration(root: root) }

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

    func check() async throws -> [TeamIssue] {
        let state = try WorkshopStore(root: root).load()
        // While another copy should run instead, nothing here is for this one to judge or repair.
        let placement = placement()
        switch placement.state {
        case .installed: if ClientLauncher(root: root).isSecondCopy(link.application) { return [TeamIssue(problem: .secondCopy)] }
        case .movable(let older): return [TeamIssue(problem: older == nil ? .misplaced : .olderInstalled)]
        case .superseded: return [TeamIssue(problem: .secondCopy)]
        }
        var issues = placement.leftovers.isEmpty ? [] : [TeamIssue(problem: .oldCopies)]
        guard let team = state.team else { return issues + [TeamIssue(problem: .noTeam)] }
        if team.workers.isEmpty { issues.append(TeamIssue(problem: .noWorkers)) }
        switch await link.access(team.primary) {
        case .missing: issues.append(TeamIssue(problem: .primaryMissing, agent: team.primary))
        case .signedOut where state.usesDesktopPrimary == true: break
        case .signedOut: issues.append(TeamIssue(problem: .primarySignedOut, agent: team.primary))
        case .ready: break
        }
        for agent in toolsNeeded(team) {
            var usable = configuration.executable(agent) != nil
            if usable { usable = await works(agent) }
            if !usable { issues.append(TeamIssue(problem: .toolMissing, agent: agent)) }
        }
        if team.primary.isLeadOnly ? !issues.contains(where: { $0.problem == .primaryMissing }) : configuration.executable(team.primary) != nil {
            switch await link.state(team.primary) {
            case .missing: issues.append(TeamIssue(problem: team.primary == .otherTool ? .addToTool : .notConnected, agent: team.primary))
            case .connectedElsewhere: issues.append(TeamIssue(problem: .connectedElsewhere, agent: team.primary))
            case .unreadable: issues.append(TeamIssue(problem: .settingsUnreadable, agent: team.primary))
            case .connected:
                if !FileManager.default.isExecutableFile(atPath: ClientLauncher(root: root).url.path) { issues.append(TeamIssue(problem: .launcherMissing)) }
                if team.primary.takesDelegationRules, state.allowDirectEdits != true {
                    if !link.enforces(team.primary) { issues.append(TeamIssue(problem: .delegationNotEnforced, agent: team.primary)) }
                    else if await link.awaitsApproval(team.primary, link) { issues.append(TeamIssue(problem: .hooksNeedApproval, agent: team.primary)) }
                }
            }
        }
        issues += team.supporters.compactMap { agent in configuration.problem(agent).map { TeamIssue(problem: $0, agent: agent) } }
        // The advisor is not held back by its billing, and neither is a worker the user allowed.
        issues += team.supporters.filter { agent in
            APIAssistant.plan(agent) != nil && configuration.isReady(agent) && configuration.billingLabel(agent) == "provider_account"
                && !configuration.waitsForPaidApproval(agent, state)
        }.map { TeamIssue(problem: .planAvailable, agent: $0) }
        let bridge = EngineBridge(configuration: configuration, client: team.primary)
        var notes: [TeamIssue] = [], ready = false
        for agent in team.taskTakers {
            switch try bridge.standing(agent, state) {
            case .payPerUse: if !configuration.isSetAside(agent, state) { notes.append(TeamIssue(problem: .paidUse, agent: agent)) }
            case .limitReached: notes.append(TeamIssue(problem: .limitReached, agent: agent))
            case .resting: notes.append(TeamIssue(problem: .planLimit, agent: agent))
            case .ready: ready = ready || team.workers.contains(agent)
            case .notConnected: break
            }
        }
        if !team.workers.isEmpty, team.workers.allSatisfy({ configuration.waitsForPaidApproval($0, state) }) {
            issues.append(TeamIssue(problem: .paidTeam))
        } else if !ready, !team.workers.isEmpty, !issues.contains(where: { !$0.advisory && [.tools, .assistants].contains($0.step) }) {
            issues.append(TeamIssue(problem: .noReadyWorker))
        }
        issues += notes
        // The practice folder is no project of the user's.
        let practice = FirstTask().folder.resolvingSymlinksInPath().path
        if try configuration.approvedWorkspaces().allSatisfy({ $0 == practice }) { issues.append(TeamIssue(problem: .noProject)) }
        let jobs = try TeamJobLog(root: root).recent(limit: TeamActivitySnapshot.mostJobs), stuck = Set(jobs.filter { $0.isStuck() }.map(\.worker))
        let consults = (try? ConsultLog(root: root).recent()) ?? []
        issues += team.supporters.filter { agent in
            !issues.contains { $0.agent == agent } && configuration.lastCooldown(agent)?.refused != true && TeamJobLog.keepsFailing(agent, jobs, answered: [state.testedAssistants?[agent.rawValue], ConsultLog.lastAnswer(agent, consults)].compactMap { $0 }.max())
        }.map { TeamIssue(problem: .failing, agent: $0) }
        issues += EngineAgent.allCases.filter(stuck.contains).map { TeamIssue(problem: .taskStuck, agent: $0) }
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
        case (.delegationNotEnforced, let agent?): try link.installRules(agent)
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

extension EngineConfiguration {
    /// What keeps an assistant from starting any task. A missing tool is reported apart.
    func problem(_ agent: EngineAgent) -> TeamIssue.Problem? {
        if agent.isNative { return executable(agent) == nil || isReady(agent) ? nil : .signInNeeded }
        guard let assistant = try? APIAssistantStore(root: root).load(agent) else { return .keyNeeded }
        if !assistant.enabled { return .assistantPaused }
        if assistant.local { return nil }
        guard APIAssistantKeychain.contains(assistant) else { return .keyNeeded }
        return APIAssistantKeychain.readableQuietly(assistant) ? nil : .keyUnreadable
    }
}
