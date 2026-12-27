import Foundation
import SwiftUI

struct RosterView {
    let advisors: AdvisorSettings
    let providers: [String: Provider]
}

@MainActor
final class AppModel: ObservableObject {
    nonisolated static let preview = "local-preview"
    nonisolated static let connected = "connected-text"

    @Published private(set) var state = WorkshopState()
    /// The newest jobs. The log can hold more, and `savedJobs` counts them all.
    @Published private(set) var teamJobs: [TeamJob] = []
    @Published private(set) var savedJobs = 0
    @Published private(set) var consults: [ConsultRecord] = []
    @Published private(set) var longWork: [LongWorkStatus] = []
    @Published private(set) var nativeAgents: [EngineAgent] = []
    @Published private(set) var loaded = false
    @Published private(set) var busy = false
    @Published var requestedPage: AppPage?
    @Published var confirmQuit = false
    @Published private(set) var activeComparisons = 0
    /// Nil until the first check, or when it could not run.
    @Published private(set) var health: [TeamIssue]?
    @Published private(set) var repairFailures: [TeamRepair.Failure] = []
    @Published private(set) var repairingTeam = false
    @Published private(set) var repairStep: TeamIssue?
    @Published private(set) var pulse = TeamPulse()
    @Published private(set) var week = WeekReport()
    @Published private(set) var firstTask: FirstTask.State?
    @Published private(set) var cloudSeen: Date?
    private var lastWeek = Date.distantPast
    @Published private(set) var cooldowns: [EngineAgent: Cooldown] = [:]
    @Published private(set) var limits: [EngineAgent: PlanLimits] = [:]
    @Published private(set) var readingLimits = false
    private var lastLimits = Date.distantPast
    @Published private(set) var placement = AppPlacement()
    /// The setup check, shown when something needs the user.
    @Published var showSetupCheck = false
    @Published private(set) var movingApp = false
    /// Something the app did by itself that the user should know about.
    @Published var notice: String?
    /// A newer version the user has not answered about.
    @Published var offeredUpdate: String?
    private var lastOffer: (version: String, date: Date)?
    private var lastCopyCheck = Date.distantPast
    private var unsettledCopies: (place: AppPlacement, whileOpen: Bool)?
    /// A problem that appeared while the app was running, until it is settled or dismissed.
    @Published var alert: TeamIssue?
    enum AssistantTest: Equatable { case running, failed(String) }
    @Published private(set) var assistantTests: [EngineAgent: AssistantTest] = [:]
    private var knownIssues: Set<String>?
    private var lastWatch = Date.distantPast
    private var lastAccountCheck = Date.distantPast
    private var repair: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private let monitoringStarted = Date()
    private var notified = Set<UUID>()
    private var launcherChecked = false
    private var refreshingActivity = false
    private var activitySignature: WorkLogSignature?
    private var lastActivityFailure: String?
    private var reportedUnreadable = false
    private var consultsRevision = 0
    /// Everything under way belongs to long work, so closing the app interrupts nothing.
    var onlyLongWorkRuns: Bool {
        let running = teamJobs.filter { $0.status == "running" }
        return !running.isEmpty && running.count == activeWorkCount && running.allSatisfy { job in longWork.contains { $0.id == job.part?.batch } }
    }
    var activeWorkCount: Int { teamJobs.filter { $0.status == "running" }.count + activeComparisons + (skillActivity.active == nil ? 0 : 1) }

    @Published var problem: String?
    @Published var showProviderSheet = false
    @Published var showOnboarding = false
    let skillActivity = SkillActivity()
    let daily = DailyViewModel()
    let setup: SetupCoordinator
    let updates: WorkshopUpdates
    let preferencesSync: PreferencesSyncController

    @Published private(set) var checkingAccounts = false
    @Published private var accountCheckCounts: (connected: Int, checked: Int)?
    var accountCheckSummary: String? {
        accountCheckCounts.map { text("اتراجع تسجيل الدخول المحلي: \($0.connected) من \($0.checked) حسابات متاحة.", "Local sign-in checked: \($0.connected) of \($0.checked) accounts available.") }
    }
    private var apiKey = ""
    private var upkeepTask: Task<Void, Never>?
    private var lastUpkeep: Date?
    private let store: WorkshopStore
    private let consultLog: ConsultLog
    private let engine: EngineConfiguration

    init(root: URL = Paths.rebuiltRoot(), setupDependencies: SetupCoordinator.Dependencies? = nil) {
        updates = WorkshopUpdates(root: root)
        preferencesSync = PreferencesSyncController(root: root)
        setup = SetupCoordinator(dependencies: setupDependencies ?? .live(root: root))
        store = WorkshopStore(root: root)
        consultLog = ConsultLog(root: root)
        engine = EngineConfiguration(root: root)
        load()
        updates.found = { [weak self] in self?.offerUpdate($0) }
        updates.canBegin = { [weak self] in
            guard let self else { return false }
            return self.loaded && !self.busy && !self.setup.busy && !self.showOnboarding && self.activeWorkCount == 0
        }
    }

    var arabic: Bool { state.arabic }
    var paidWorkersAllowed: Bool { engine.paidWorkersAllowed(state) }
    func billing(_ agent: EngineAgent) -> String { engine.billingLabel(agent) }
    var dataDirectory: URL { store.root }
    var roster: RosterView {
        var providers = [Self.preview: Provider(name: text("معاينة محلية", "Local preview"), models: ["checklist"], billing: .local)]
        if let endpoint = state.provider {
            providers[Self.connected] = Provider(name: endpoint.url.host ?? "HTTPS", models: [endpoint.model], billing: .metered)
        }
        for agent in nativeAgents {
            providers[agent.providerID] = Provider(name: agent.label, models: [agent.modelLabel], billing: engine.billingLabel(agent) == "subscription" ? .subscription : .metered)
        }
        return RosterView(advisors: state.advisors, providers: providers)
    }

    func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
    func name(_ id: String) -> String { roster.providers[id]?.name ?? id }
    func models(_ id: String) -> [String] { roster.providers[id]?.models ?? [] }

    func load() {
        refreshEngine()
        do {
            if let made = try store.repair() {
                notice = text("ملف الإعدادات كان تالف، فرجّعنا آخر نسخة سليمة منه (\(made.formatted(date: .abbreviated, time: .shortened))). راجع فريقك وإعداداتك.",
                              "The settings file was damaged, so its latest good copy was restored (\(made.formatted(date: .abbreviated, time: .shortened))). Check your team and settings.")
            }
            state = try store.load()
            loaded = true
            showOnboarding = state.onboardingVersion != 2
            setup.team = state.team ?? setup.suggestedTeam()
            setup.advisorMode = state.team == nil ? .important : state.advisors.mode
            setup.kimiRegion = state.kimiRegion ?? .global
            problem = nil
        } catch {
            loaded = false
            report(error)
            return
        }
        // History is display data. A damaged or busy work log is reported, but
        // must not leave the workshop unable to save its settings.
        do {
            try consultLog.expireOpen(now: Date())
            let records = try consultLog.load()
            let log = TeamJobLog(root: engine.root), jobs = try log.load(limit: TeamActivitySnapshot.mostJobs)
            consults = records.records
            consultsRevision += 1
            teamJobs = jobs.jobs
            savedJobs = try log.count()
            noteUnreadable(jobs.unreadable + records.unreadable)
        } catch { report(error) }
    }

    /// Reads the history away from the main thread and applies what changed.
    /// The regular check skips the read while the work log file is unchanged;
    /// `force` always reads.
    func refreshTeamActivity(force: Bool = false) async {
        guard loaded, !refreshingActivity else { return }
        refreshingActivity = true
        defer { refreshingActivity = false }
        let root = engine.root, known = force ? nil : activitySignature, revision = consultsRevision
        let snapshot = await Task.detached(priority: .utility) { TeamActivitySnapshot.read(root: root, known: known) }.value
        if snapshot.activeComparisons != activeComparisons { activeComparisons = snapshot.activeComparisons }
        // Only the last failure is remembered: the same one is shown once, and
        // a successful read lets it be shown again if it comes back.
        if snapshot.failure != lastActivityFailure {
            lastActivityFailure = snapshot.failure
            if let failure = snapshot.failure { problem = WorkshopCopy.report(failure, arabic: arabic) }
        }
        await refreshCooldowns()
        await refreshPulse()
        guard let logs = snapshot.logs else { return }
        // Long work ends a part every few seconds, so only the others are news at once.
        let ended = { (jobs: [TeamJob]) in Set(jobs.filter { $0.finished != nil && $0.part == nil }.map(\.id)) }
        await refreshWeek(now: Date(), atOnce: ended(logs.jobs) != ended(teamJobs))
        for job in logs.jobs where job.finished != nil && job.handedTo == nil && !logs.longWork.contains(where: { $0.id == job.part?.batch }) {
            guard notified.insert(job.id).inserted, let finished = job.finished,
                  finished >= monitoringStarted, state.preferences?.notifications == true else { continue }
            let language = arabic
            Task { await WorkshopNotifications.completed(agent: job.worker, needsReview: job.reviewRequired,
                failed: ["failed", "cancelled"].contains(job.status), arabic: language) }
        }
        if logs.jobs != teamJobs { teamJobs = logs.jobs }
        if logs.saved != savedJobs { savedJobs = logs.saved }
        if logs.longWork != longWork { announce(logs.longWork); longWork = logs.longWork }
        // A consultation saved here while the read was running is newer than
        // the snapshot; keep it and read again on the next check.
        if revision == consultsRevision {
            if logs.consults != consults { consults = logs.consults }
            activitySignature = logs.signature
        } else { activitySignature = nil }
        noteUnreadable(logs.unreadable)
    }

    /// The whole log, also what is too old for `teamJobs`.
    func everyJob() async -> [TeamJob] {
        let root = engine.root
        return await Task.detached(priority: .userInitiated) { try? TeamJobLog(root: root).load(limit: nil).jobs }.value ?? []
    }

    /// It reads the whole week, so not at every change.
    private func refreshWeek(now: Date, atOnce: Bool) async {
        guard atOnce || now.timeIntervalSince(lastWeek) > 60 else { return }
        lastWeek = now
        let root = engine.root
        if let latest = await Task.detached(priority: .utility, operation: { WeekReport.read(root: root, now: now) }).value, latest != week { week = latest }
    }

    /// Everything that waits for the user, from the whole app.
    var needs: [NeedsYou] { NeedsYou.list(issues: health ?? [], longWork: longWork, jobs: teamJobs, settled: state.settled ?? []) }

    /// The user has dealt with it, or decided to leave it as it is.
    func settle(_ id: String) {
        do { try change { $0.settled = Array((($0.settled ?? []).filter { $0 != id } + [id]).suffix(200)) } } catch { report(error) }
    }

    /// Offered until a worker has finished something, so an old team is never asked to practise.
    var offersFirstTask: Bool {
        guard state.team != nil, health != nil else { return false }
        return firstTask != nil || !teamJobs.contains { $0.finished != nil && $0.failed != true && ["completed", "needs_handoff", "reviewed", "changes_requested"].contains($0.status) }
    }

    /// Offered once the team works on Claude, until it is connected or declined.
    var offersCloud: Bool {
        state.team?.primary == .claude && health != nil && !offersFirstTask && cloudSeen == nil
            && !needs.contains { if case .issue = $0 { true } else { false } }
            && !(state.settled ?? []).contains(CloudLink.offer) && CloudLink(root: engine.root).hasClaudeApp()
    }

    func checkCloud() {
        #if DEBUG
        if posing { return }
        #endif
        cloudSeen = CloudLink(root: engine.root).seen
    }

    func startFirstTask() {
        if case .running = firstTask { return }
        firstTask = .running(since: Date())
        let bridge = EngineBridge(configuration: engine, client: state.team?.primary), arabic = arabic
        Task { [weak self] in
            do { let made = try await FirstTask().run(bridge, arabic: arabic); self?.firstTask = .made(made) }
            catch { self?.firstTask = .failed(WorkshopCopy.problem(error, arabic: arabic)) }
            await self?.refreshTeamActivity(force: true)
        }
    }
    func closeFirstTask() { firstTask = nil }

    /// Who gets a task of this kind now, who gets it when that one stops, and so on. The
    /// same choice a real task gets, but nothing is sent.
    func relay(_ kind: DelegationPolicy.Kind) async -> [EngineAgent] {
        let bridge = EngineBridge(configuration: engine, client: state.team?.primary)
        return await Task.detached(priority: .userInitiated) { bridge.relay(kind).workers }.value
    }

    /// Hundreds of parts are one piece of news: that all of it ended, or that it needs the user.
    private func announce(_ now: [LongWorkStatus]) {
        guard state.preferences?.notifications == true else { return }
        for status in now {
            let before = longWork.first { $0.id == status.id }
            let ended = status.work.state == .finished && before != nil && before?.work.state != .finished
            let stuck = status.work.state == .running && status.work.waiting?.needsUser == true && before?.work.waiting?.needsUser != true
            guard ended || stuck else { continue }
            let language = arabic
            Task { await WorkshopNotifications.longWork(status, arabic: language) }
        }
    }

    func changeLongWork(_ id: UUID, _ action: EngineBridge.LongAction) {
        do { try EngineBridge(configuration: engine, client: state.team?.primary).change(id, action) } catch { report(error) }
        Task { await refreshTeamActivity(force: true) }
    }

    /// The user lets the workers back into the project their long work is waiting for.
    func allowLongWork(_ work: LongWork) {
        guard let path = work.workspace else { return }
        do { _ = try engine.allowWorkspace(path) } catch { report(error) }
        Task { await checkTeamHealth() }
    }

    /// Everyone on the team and what each is doing now.
    var crew: [CrewMember] {
        state.team.map { CrewMember.crew($0, policy: state.delegationPolicy, jobs: teamJobs, cooldowns: cooldowns, issues: health ?? [], aside: Set($0.workers.filter { engine.isSetAside($0, state) })).map { $0.seen(connected: nativeAgents) } } ?? []
    }

    func member(_ agent: EngineAgent) -> CrewMember {
        crew.first { $0.agent == agent } ?? .member(agent, place: nil, jobs: teamJobs, cooldowns: cooldowns, issues: health ?? []).seen(connected: nativeAgents)
    }

    /// Who rests now, read at every check because a rest starts and ends by itself.
    private func refreshCooldowns() async {
        let configuration = engine
        let latest = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: EngineAgent.allCases.compactMap { agent in configuration.cooldown(agent).map { (agent, $0) } })
        }.value
        guard latest != cooldowns else { return }
        let resting = { (rests: [EngineAgent: Cooldown]) in Set(rests.filter { $0.value.refused }.keys) }
        // The team's notes say who is resting, so they are read again with it.
        if resting(latest) != resting(cooldowns) { lastWatch = .distantPast }
        cooldowns = latest
    }

    /// The team's subscriptions, the primary's first.
    var plans: [EngineAgent] { state.team.map { [$0.primary] + $0.supporters }?.filter { engine.billingLabel($0) == "subscription" } ?? [] }

    func billsPerUse(_ agent: EngineAgent) -> Bool { engine.billingLabel(agent) == "provider_account" }

    /// Asks the providers that have an official way, every ten minutes at most.
    func refreshLimits(now: Date = Date()) async {
        let agents = plans.filter(PlanLimits.readable.contains)
        guard loaded, !readingLimits, !agents.isEmpty, now.timeIntervalSince(lastLimits) >= 600 || agents.contains(where: { limits[$0] == nil }) && now.timeIntervalSince(lastLimits) >= 60 else { return }
        lastLimits = now
        readingLimits = true
        defer { readingLimits = false }
        let reader = PlanLimitsReader(configuration: engine)
        for agent in agents {
            guard let found = await reader.read(agent) else { continue }
            limits[agent] = found
            // The team rests a used-up plan before a task has to find out.
            engine.noteLimits(agent, found)
        }
        await refreshCooldowns()
    }

    private func refreshPulse() async {
        guard state.team?.primary.takesDelegationRules == true else { return }
        let root = engine.root, jobs = teamJobs
        let latest = await Task.detached(priority: .utility) { TeamPulse.read(root: root, jobs: jobs) }.value
        if latest != pulse { pulse = latest }
    }

    #if DEBUG
    /// Shows a made-up team, for pictures of the pages. Nothing is checked or repaired then.
    private var posing = false
    func pose(agents: [EngineAgent], health: [TeamIssue], jobs: [TeamJob], cooldowns: [EngineAgent: Cooldown], limits: [EngineAgent: PlanLimits], cloud: Date? = nil) {
        posing = true
        nativeAgents = agents; self.health = health; teamJobs = jobs; savedJobs = jobs.count
        self.cooldowns = cooldowns; self.limits = limits; week = WeekReport(jobs); cloudSeen = cloud
    }
    #endif

    private var teamHealth: TeamHealth? {
        #if DEBUG
        if posing { return nil }
        #endif
        return Bundle.main.executableURL.map {
            var health = TeamHealth(link: ClientLink(root: engine.root, application: $0))
            health.placement = { AppInstaller.placement() }
            return health
        }
    }

    func checkTeamHealth() async {
        guard loaded, !repairingTeam, let checker = teamHealth else { return }
        let (latest, place) = await Task.detached(priority: .utility) { (try? await checker.check(), checker.placement()) }.value
        guard !repairingTeam else { return }
        placement = place
        note(latest)
        checkCloud()
    }

    private func note(_ latest: [TeamIssue]?) {
        guard let latest else { health = nil; return }
        let found = latest + (updates.available == nil ? [] : [TeamIssue(problem: .updateAvailable)])
        let known = knownIssues
        health = found
        knownIssues = Set(found.map(\.key))
        if let alert, !found.contains(alert) { self.alert = nil }
        // The setup check already shows everything it finds.
        guard let known, !showSetupCheck, !showOnboarding, let fresh = TeamIssue.fresh(in: found, known: known) else { return }
        alert = fresh
        guard state.preferences?.notifications == true else { return }
        let message = describe(fresh), language = arabic
        Task { await WorkshopNotifications.warn(message, arabic: language) }
    }

    /// Checks the team again while the app runs, repairs what it may repair alone, and
    /// warns about the rest. `after` is the least time since the last check.
    func watchTeam(after seconds: TimeInterval = 300) async {
        let now = Date()
        guard now.timeIntervalSince(lastWatch) >= seconds, loaded, !busy, !setup.busy, !showOnboarding, !repairingTeam, !movingApp,
              state.team != nil, let checker = teamHealth else { return }
        lastWatch = now
        Task { await refreshLimits() }
        let idle = !teamJobs.contains { $0.status == "running" }
        if idle, now.timeIntervalSince(lastAccountCheck) >= 1800 { await checkAccountsNow() }
        await recheckSignedOut()
        guard let latest = await Task.detached(priority: .utility, operation: { try? await checker.check() }).value, !repairingTeam, !busy else { return }
        // One that is already known was tried before.
        if idle, latest.contains(where: { $0.unattended && knownIssues?.contains($0.key) != true }) { repairTeam(unattended: true) } else { note(latest) }
    }

    /// The problem, and what it stops when it is the design advisor's.
    func describe(_ issue: TeamIssue) -> String {
        let said = issue.text(arabic: arabic)
        guard let agent = issue.agent, agent == state.team?.designer, issue.stopsItsAgent || [.planLimit, .failing].contains(issue.problem) else { return said }
        return said + text(" ده مستشار التصميم بتاعك، فشغل الواجهة (UI/UX) مستنيه.", " It is your design advisor, so interface work (UI/UX) waits for it.")
    }

    /// Settles an alert: at once when the app can, and in the setup check otherwise.
    func settleAlert() {
        guard let issue = alert else { return }
        alert = nil
        if issue.automatic { repairTeam() } else { showSetupCheck = true }
    }

    /// When this assistant last answered a connection test or finished a task or a consultation.
    func lastAnswer(_ agent: EngineAgent) -> Date? {
        let task = teamJobs.first { $0.worker == agent && ["completed", "reviewed"].contains($0.status) }?.finished
        return [state.testedAssistants?[agent.rawValue], task, ConsultLog.lastAnswer(agent, consults)].compactMap { $0 }.max()
    }

    /// Sends one short request, which is the only proof that an assistant answers.
    func testAssistant(_ agent: EngineAgent) {
        guard loaded, assistantTests[agent] != .running else { return }
        assistantTests[agent] = .running
        Task { [engine] in
            var answered: Date?
            do {
                try await engine.notingCooldown(agent) { try await AgentWorker(configuration: engine).test(agent) }
                answered = Date()
                assistantTests[agent] = nil
            } catch {
                assistantTests[agent] = .failed(WorkshopCopy.problem(error, arabic: arabic))
                // A task that holds this assistant says nothing against it.
                if engine.isWorking(agent) { return }
            }
            noteAnswer(agent, answered)
            if answered == nil || health?.contains(where: { $0.agent == agent && [.failing, .planLimit].contains($0.problem) }) == true { refreshEngine(); await checkTeamHealth() }
        }
    }

    private func noteAnswer(_ agent: EngineAgent, _ date: Date?) {
        guard loaded, state.testedAssistants?[agent.rawValue] != date else { return }
        do {
            try change {
                var tested = $0.testedAssistants ?? [:]
                tested[agent.rawValue] = date
                $0.testedAssistants = tested.isEmpty ? nil : tested
            }
        } catch { report(error) }
    }

    func useDesktopPrimary() {
        do { try change { $0.usesDesktopPrimary = true } } catch { report(error) }
        Task { await checkTeamHealth() }
    }

    func stopStuckTasks(_ agent: EngineAgent) {
        do { for job in teamJobs where job.worker == agent && job.isStuck() { try stopJob(job.id) } } catch { report(error) }
    }

    /// Opens the setup check when it has something to say. Advice the user postponed
    /// does not open it again.
    func offerSetupCheck() async {
        await checkTeamHealth()
        guard !showOnboarding, let health else { return }
        let postponed = Set(state.postponedAdvice ?? [])
        if health.contains(where: { !$0.advisory || !postponed.contains($0.key) }) { showSetupCheck = true }
    }

    /// Opens the check whenever the user asks for it.
    func openSetupCheck() {
        guard !showOnboarding else { return }
        guard state.team != nil else { restartOnboarding(); return }
        showSetupCheck = true
        Task { await checkTeamHealth() }
    }

    func postponeAdvice() {
        let advice = (health ?? []).filter(\.advisory).map(\.key).sorted()
        if loaded, advice != state.postponedAdvice ?? [] { do { try change { $0.postponedAdvice = advice.isEmpty ? nil : advice } } catch { report(error) } }
    }

    /// Installs this copy in Applications in place of any older one, and opens it.
    func installThisCopy() {
        guard case .movable(let older) = placement.state else { return }
        moveApp { [root = engine.root] in try await AppInstaller.open(AppInstaller.installRunningCopy(replacing: older, root: root)) }
    }
    func openInstalledCopy() {
        // A build being tested can be newer than the installed copy its team runs on.
        let installed: URL? = if case .superseded(let copy) = placement.state { copy.url } else { ClientLauncher(root: engine.root).installedApp }
        guard let installed else { return }
        moveApp { try await AppInstaller.open(installed) }
    }
    func removeOldCopies() {
        let copies = placement.leftovers
        moveApp { try await AppInstaller.remove(copies) }
    }
    /// Takes the app off this Mac. If something stands in the way, `failed` gets the reason
    /// and the app stays, so that the user can settle it and try again.
    func removeApp(withData: Bool, failed: @escaping @MainActor (String) -> Void) {
        guard let application = Bundle.main.executableURL else { return }
        moveApp { [root = engine.root, arabic] in
            let removal = AppRemoval(link: ClientLink(root: root, application: application))
            let paused = (try? LongWorkStore(root: root).open().isEmpty) == false
                ? (arabic ? " الشغل الطويل واقف مؤقتًا، وتقدر تكمّله من الرئيسية." : " Long work is paused. You can resume it on Home.") : ""
            do {
                try await removal.settle()
                let left = await removal.disconnect()
                guard left.isEmpty else {
                    let names = WorkshopCopy.names(left.map(\.label), arabic: arabic)
                    let rest = left.count == EngineAgent.primaryAgents.count ? "" : arabic ? " والباقي اتفصل." : " The others were disconnected."
                    return failed(arabic ? "ما قدرناش نفصل: \(names). التطبيق لسه مكانه.\(rest) راجع إعداداتهم وجرّب تاني، أو اربط الفريق من «فحص جاهزية النظام»." + paused : "Could not disconnect: \(names). The app is still here.\(rest) Check their settings and try again, or connect the team again from Check the system." + paused)
                }
                if withData { await removal.signOut { try await NativeSignIn(configuration: EngineConfiguration(root: root)).signOut($0) } }
                if WorkshopLoginItem.enabled { try? WorkshopLoginItem.setEnabled(false) }
                try AppInstaller.removeRunningCopy(data: withData ? root : nil)
            } catch { failed(WorkshopCopy.problem(error, arabic: arabic) + paused) }
        }
    }

    private func moveApp(_ action: @escaping @MainActor () async throws -> Void) {
        guard !movingApp, !busy, !setup.busy else { return }
        movingApp = true
        Task {
            do { try await action() } catch { report(error) }
            movingApp = false
            await checkTeamHealth()
        }
    }

    /// Nobody should have two copies of the app. A newer one closes and replaces the
    /// installed one, an older one gives way to it, and what is left over goes to the
    /// Trash. It waits while any task runs. It tries the same thing once, and again when a
    /// copy that would not quit has been closed.
    func keepOneCopy() async {
        #if !DEBUG
        let now = Date()
        guard now.timeIntervalSince(lastCopyCheck) >= 60, !movingApp, !busy, !setup.busy, !repairingTeam else { return }
        lastCopyCheck = now
        let place = await Task.detached(priority: .utility) { AppInstaller.placement() }.value
        guard let step = place.step, !movingApp, !busy, !setup.busy,
              (try? WorkActivityLease(root: engine.root)) != nil else { return }
        if let unsettledCopies, unsettledCopies.place == place, !unsettledCopies.whileOpen || AppInstaller.othersOpen { return }
        placement = place
        movingApp = true
        defer { movingApp = false }
        do {
            switch step {
            case .replace(let older): try await AppInstaller.open(AppInstaller.installRunningCopy(replacing: older, root: engine.root))
            case .open(let copy): try await AppInstaller.open(copy.url)
            case .remove(let copies):
                try await AppInstaller.remove(copies)
                notice = text("نقلنا النسخ القديمة من التطبيق للـTrash (\(copies.count))، وفضلت النسخة دي بس. إعداداتك ومفاتيحك زي ما هي.",
                              "Old copies of the app went to the Trash (\(copies.count)). Only this one is left, and your settings and keys are unchanged.")
            }
        } catch {
            unsettledCopies = (place, AppInstaller.othersOpen)
            report(error)
        }
        #endif
    }

    /// Asks about a newer version once a day, in the window and as a notification.
    func offerUpdate(_ version: String) {
        guard loaded, !showOnboarding, !showSetupCheck, !movingApp, offeredUpdate == nil,
              lastOffer.map({ $0.version != version || Date().timeIntervalSince($0.date) >= 86_400 }) ?? true else { return }
        lastOffer = (version, Date())
        offeredUpdate = version
        guard state.preferences?.notifications == true else { return }
        let message = TeamIssue(problem: .updateAvailable).text(arabic: arabic), language = arabic
        Task { await WorkshopNotifications.warn(message, arabic: language) }
    }

    func startUpdate() {
        offeredUpdate = nil
        requestedPage = .settings
        updates.check(arabic: arabic, agreed: true)
    }

    /// `unattended` is the repair at launch. It installs what the team runs on and
    /// keeps an existing connection working, and never shows a prompt.
    func repairTeam(unattended: Bool = false) {
        guard loaded, !busy, !setup.busy, !showOnboarding, !repairingTeam, state.team != nil, let checker = teamHealth else { return }
        busy = !unattended
        repairingTeam = true
        repairFailures = []
        repair = Task { [weak self] in
            var result: TeamRepair?
            do {
                result = try await checker.repair(unattended: unattended) { [weak self] issue in await self?.noteRepair(issue) }
            } catch is CancellationError {} catch { self?.report(error) }
            guard let self else { return }
            repairFailures = result?.failures ?? []
            repairStep = nil
            repairingTeam = false
            repair = nil
            if !unattended { busy = false }
            refreshEngine()
            setup.scan()
            if let result { note(result.issues) } else { await checkTeamHealth() }
        }
    }

    func cancelRepair() { repair?.cancel() }
    private func noteRepair(_ issue: TeamIssue) { repairStep = issue }

    private func noteUnreadable(_ count: Int) {
        guard count > 0, !reportedUnreadable else { return }
        reportedUnreadable = true
        problem = text("فيه \(count) سجل محفوظ مش مقروء واتخطّى. باقي السجل سليم.",
                       "\(count) saved history entries could not be read and were skipped. The rest of the history is intact.")
    }

    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            // Which copy runs comes before anything it would check or repair.
            await self?.keepOneCopy()
            // A sign-in that ended since the last time is found now, not in the middle of work.
            await self?.checkAccountsNow()
            await self?.checkTeamHealth()
            if self?.health?.contains(where: \.unattended) == true { self?.repairTeam(unattended: true) }
            await self?.repair?.value
            await self?.offerSetupCheck()
            self?.lastWatch = Date()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self else { return }
                if self.teamJobs.contains(where: { $0.status == "running" }) {
                    let configuration = self.engine
                    await Task.detached(priority: .utility) { TeamJobLog(root: configuration.root).recoverInterrupted(configuration) }.value
                }
                await self.refreshTeamActivity()
                self.refreshClientLauncher()
                if self.longWork.contains(where: { $0.work.state == .running }) {
                    let host = LongWorkHost(configuration: self.engine)
                    await Task.detached(priority: .utility) { _ = host.ensureRunning() }.value
                }
                await self.checkAccountsIfDue()
                await self.keepOneCopy()
                await self.watchTeam()
                self.upkeep()
                self.updates.look()
                if let version = self.updates.available { self.offerUpdate(version) }
                await self.preferencesSync.poll(state: self.state, idle: !self.busy && !self.setup.busy && !self.showOnboarding && !self.checkingAccounts && self.activeWorkCount == 0)
            }
        }
    }

    /// Away from everything else. A tool that could not be updated still works, and a log
    /// that could not be tidied is tidied the next time.
    private func upkeep(now: Date = Date()) {
        guard upkeepTask == nil, !movingApp, !busy, !setup.busy, !showOnboarding, lastUpkeep.map({ now.timeIntervalSince($0) > 3_600 }) ?? true else { return }
        let updater = RuntimeUpdater(root: engine.root)
        lastUpkeep = now
        upkeepTask = Task { [weak self] in
            await Task.detached(priority: .utility) { 
                _ = try? WorkHistory(root: updater.root).trim(now: now)
                Checkpoints(root: updater.root).trim(now: now)
            }.value
            let due = updater.due(now: now)
            if !due.isEmpty { await VendorList.refresh(root: updater.root) }
            for agent in due { _ = try? await updater.update(agent) }
            self?.upkeepTask = nil
        }
    }

    /// Takes a task back or brings it back, and gives back what it is now.
    func turn(_ job: UUID, partly: Bool) async throws -> Checkpoints.Record {
        let points = Checkpoints(root: engine.root)
        let record = try await Task.detached(priority: .userInitiated) { try points.turn(job, partly: partly) }.value
        settle(NeedsYou.id(ofTask: job))
        return record
    }

    /// The worker starts at once, and shows up among the running tasks.
    func send(_ notes: [TaskNote], on job: TeamJob, project: String) {
        let bridge = EngineBridge(configuration: engine, client: state.team?.primary)
        Task { [weak self] in
            do { _ = try await bridge.delegate(notes, on: job, project: project) } catch { self?.report(error) }
            await self?.refreshTeamActivity(force: true)
        }
    }

    var checkpoints: Checkpoints { Checkpoints(root: engine.root) }

    func problemReport() -> ProblemReport {
        let managed = engine.root.appendingPathComponent("runtimes").path
        let tools = EngineAgent.nativeAgents.reduce(into: [EngineAgent: Bool]()) { found, agent in
            if let tool = agent.executable(root: engine.root) { found[agent] = tool.path.hasPrefix(managed) }
        }
        return ProblemReport(state: state, issues: health ?? [], jobs: teamJobs, longWork: longWork, tools: tools)
    }

    func refreshClientLauncher() {
        guard !launcherChecked, !busy, !setup.busy, let application = Bundle.main.executableURL else { return }
        let launcher = ClientLauncher(root: dataDirectory)
        guard FileManager.default.fileExists(atPath: launcher.url.path), let lease = try? WorkActivityLease(root: dataDirectory) else { return }
        defer { withExtendedLifetime(lease) {} }
        do { try launcher.follow(application); launcherChecked = true }
        catch { launcherChecked = true; report(error) }
    }

    func saveWorkerModel(_ agent: EngineAgent, model: String?) throws {
        guard model.map(OfficialModels.valid) ?? true else { throw FawalyError.invalid("Invalid worker model identifier.") }
        try change {
            var choices = $0.workerModels ?? [:]
            choices[agent.rawValue] = model
            $0.workerModels = choices.isEmpty ? nil : choices
        }
    }

    func stopJob(_ id: UUID) throws { try engine.requestStop(id) }

    func savePreferences(_ preferences: WorkshopPreferences) throws {
        guard preferences.appearance.map({ ["light", "dark"].contains($0) }) ?? true else { throw FawalyError.invalid("Choose a valid workshop appearance.") }
        guard (0...23).contains(preferences.morningHour) else { throw FawalyError.invalid("Choose a valid check hour.") }
        try change { $0.preferences = preferences }
    }

    func importPreferences(_ backup: PreferencesBackup) throws {
        guard backup.appearance.map({ ["light", "dark"].contains($0) }) ?? true else { throw FawalyError.invalid("Invalid appearance in preferences backup.") }
        guard backup.workerModels?.allSatisfy({ EngineAgent(rawValue: $0.key) != nil && OfficialModels.valid($0.value) }) ?? true else { throw FawalyError.invalid("Invalid assistant model preferences.") }
        guard backup.schema == "fawaly.preferences.v1", AdvisorSettings.rounds.contains(backup.advisorRounds), AdvisorSettings.minutes.contains(backup.advisorMinutes), (0...23).contains(backup.morningHour) else { throw FawalyError.invalid("Invalid preferences backup.") }
        let policy = backup.policy.following(state.team ?? TeamSettings())
        try policy.validate(team: state.team)
        try change {
            $0.arabic = backup.arabic
            $0.advisors.mode = $0.team.map { $0.advisor == nil ? AdvisorMode.off : backup.advisorMode } ?? backup.advisorMode
            $0.advisors.maxRounds = backup.advisorRounds
            $0.advisors.timeoutMinutes = backup.advisorMinutes
            $0.delegationPolicy = policy
            $0.workerModels = backup.workerModels
            var preferences = $0.preferences ?? WorkshopPreferences()
            preferences.morningCheck = backup.morningCheck
            preferences.morningHour = backup.morningHour
            preferences.appearance = backup.appearance
            $0.preferences = preferences
        }
    }

    func checkAccountsIfDue(now: Date = Date()) async {
        let stamp = dataDirectory.appendingPathComponent("last-account-check.json")
        let last = (try? Data(contentsOf: stamp)).flatMap { try? JSONDecoder().decode(Date.self, from: $0) }
        guard (state.preferences ?? WorkshopPreferences()).checkIsDue(now: now, last: last),
              !showOnboarding, !busy, !checkingAccounts, !teamJobs.contains(where: { $0.status == "running" }) else { return }
        try? JSONEncoder().encode(now).write(to: stamp, options: .atomic)
        Task { await checkAccountsNow() }
    }

    func checkAccountsNow() async {
        guard !checkingAccounts, !showOnboarding, !teamJobs.contains(where: { $0.status == "running" }) else { return }
        checkingAccounts = true
        lastAccountCheck = Date()
        defer { checkingAccounts = false }
        let service = NativeSignIn(configuration: engine)
        var checked = 0, connected = 0
        for agent in EngineAgent.nativeAgents where engine.isReady(agent) {
            do { if try await service.verify(agent) { connected += 1 } else { setup.noteSignedOut(agent) }; checked += 1 }
            catch is CancellationError { return }
            catch { checked += 1 }
        }
        refreshEngine()
        accountCheckCounts = (connected, checked)
    }


    /// Asks again about team members that count as signed out. None of them has work
    /// running, so this may happen while the others work.
    private func recheckSignedOut() async {
        guard !setup.busy, !checkingAccounts else { return }
        let members = engine.signedOutMembers(state)
        guard !members.isEmpty else { return }
        checkingAccounts = true
        defer { checkingAccounts = false }
        let service = NativeSignIn(configuration: engine)
        for agent in members { _ = try? await service.verify(agent) }
        refreshEngine()
    }

    /// What the user's own "Check again" does.
    func checkAgain() async {
        await recheckSignedOut()
        await checkTeamHealth()
    }

    func refreshEngine() {
        #if DEBUG
        if posing { return }
        #endif
        nativeAgents = EngineAgent.allCases.filter(engine.isReady)
    }
    
    func finishOnboarding(previewOnly: Bool) {
        guard !setup.busy, previewOnly || (setup.teamReady && setup.integrationReady) else { return }
        do {
            try change {
                $0.onboardingVersion = 2
                $0.kimiRegion = setup.kimiRegion
                if !previewOnly {
                    $0.team = setup.team
                    $0.delegationPolicy = $0.delegationPolicy?.following(setup.team)
                    $0.advisors.mode = setup.team.advisor == nil ? .off : setup.advisorMode
                }
            }
            refreshEngine()
            showOnboarding = false
            Task { await checkTeamHealth() }
        } catch { report(error) }
    }

    func allowProject(_ directory: URL) throws {
        let approved = try engine.allowWorkspace(directory.path)
        try change { $0.projectDirectory = approved }
        Task { await checkTeamHealth() }
    }

    func removeProject() throws {
        guard let directory = state.projectDirectory else { return }
        try engine.denyWorkspace(directory.path)
        try change { $0.projectDirectory = nil }
        Task { await checkTeamHealth() }
    }

    func restartOnboarding() {
        guard !busy, !setup.busy else { return }
        setup.editingTeam = false
        setup.resetIntegration()
        setup.step = .welcome
        setup.scan()
        showOnboarding = true
    }

    /// A saved assistant changed: refresh what depends on it.
    func assistantChanged(_ agent: EngineAgent, billingChanged: Bool) {
        refreshEngine(); setup.scan()
        assistantTests[agent] = nil
        noteAnswer(agent, nil)
        // A model chosen for one way of paying is not offered by the other.
        if billingChanged { do { try saveWorkerModel(agent, model: nil) } catch { report(error) } }
        Task { await checkTeamHealth() }
    }

    func editTeam() {
        guard !busy, !setup.busy else { return }
        setup.team = state.team ?? setup.suggestedTeam()
        setup.advisorMode = state.advisors.mode
        setup.resetIntegration()
        setup.editingTeam = true
        setup.step = .team
        setup.scan()
        setup.verifyConnections()
        showOnboarding = true
    }

    /// Everyone who can be given a role: the official tools, the plans and the services already set up.
    var selectableAssistants: [EngineAgent] {
        let configured = (try? APIAssistantStore(root: dataDirectory).all().map(\.agent)) ?? []
        let assigned = state.team?.supporters ?? []
        return EngineAgent.nativeAgents + EngineAgent.allCases.filter { !$0.isNative && (configured.contains($0) || assigned.contains($0) || APIAssistant.plan($0) != nil) }
    }

    /// Changes a role from the team screen. The primary keeps its connection, so setup is not needed.
    func assign(_ agent: EngineAgent, to role: TeamSettings.Role) {
        changeTeam { $0.assign(agent, to: role) }
        // It may be signed in already, as Google's own tool often is.
        if agent.isNative, !nativeAgents.contains(agent) { setup.verifyConnections(only: agent) }
    }
    func remove(_ agent: EngineAgent, from role: TeamSettings.Role) { changeTeam { $0.remove(agent, from: role) } }
    func moveWorker(_ worker: EngineAgent, by offset: Int) {
        guard !busy, !setup.busy, let team = state.team else { return }
        let moved = (state.delegationPolicy ?? DelegationPolicy()).moving(worker, by: offset, in: team)
        do {
            try change {
                $0.team = moved.team
                if $0.delegationPolicy != nil { $0.delegationPolicy = moved.policy }
            }
            setup.team = moved.team
        } catch { report(error) }
    }

    private func changeTeam(_ edit: (inout TeamSettings) -> Void) {
        guard !busy, !setup.busy, var team = state.team else { return }
        edit(&team)
        guard team != state.team else { return }
        do {
            try team.validate()
            try change {
                if team.advisor == nil { $0.advisors.mode = .off } else if $0.team?.advisor == nil, $0.advisors.mode == .off { $0.advisors.mode = .important }
                $0.team = team
                $0.delegationPolicy = $0.delegationPolicy?.following(team)
            }
            setup.team = team
            Task { await checkTeamHealth() }
        } catch { report(error) }
    }

    func cancelTeamEdit() {
        guard setup.editingTeam, !setup.busy else { return }
        setup.team = state.team ?? setup.suggestedTeam()
        setup.advisorMode = state.advisors.mode
        showOnboarding = false
    }

    func providerDestination(_ provider: String, url: URL?) -> String {
        EngineAgent(provider: provider)?.label ?? url?.absoluteString ?? ""
    }
    
    func report(_ error: Error) { problem = WorkshopCopy.problem(error, arabic: arabic) }

    private func change(_ update: (inout WorkshopState) -> Void) throws {
        guard loaded else { throw FawalyError.invalid(text("افتح سجل الورشة الأول.", "Load the workshop before saving.")) }
        var next = state
        update(&next)
        try store.save(next)
        state = next
    }

    var cachedOfficialModels: [String] { OfficialModels.codex(root: engine.root) }

    func saveDelegationPolicy(_ policy: DelegationPolicy, advisors: AdvisorSettings, allowDirectEdits: Bool? = nil, allowPaidWorkers: Bool? = nil) throws {
        try policy.validate(team: state.team)
        guard AdvisorSettings.rounds.contains(advisors.maxRounds), AdvisorSettings.minutes.contains(advisors.timeoutMinutes) else {
            throw FawalyError.invalid("Choose valid advisor rounds and timeout.")
        }
        try change {
            $0.delegationPolicy = policy
            $0.advisors.mode = advisors.mode
            $0.advisors.maxRounds = advisors.maxRounds
            $0.advisors.timeoutMinutes = advisors.timeoutMinutes
            if let allowDirectEdits { $0.allowDirectEdits = allowDirectEdits ? true : nil }
            if let allowPaidWorkers { $0.allowPaidWorkers = allowPaidWorkers }
        }
        Task { await checkTeamHealth() }
    }

    func setArabic(_ value: Bool) {
        do { try change { $0.arabic = value } } catch { report(error) }
    }

    func updateAdvisors(_ edit: (inout AdvisorSettings) -> Void) async throws {
        try change { edit(&$0.advisors) }
    }

    func configure(_ endpoint: EndpointSettings, key: String) throws {
        guard !busy, !key.contains(where: \.isNewline) else { throw FawalyError.invalid("An access key must be on one line.") }
        try change {
            $0.provider = endpoint
            $0.advisors.seats.removeAll { $0.provider == Self.connected && $0.model != endpoint.model }
        }
        apiKey = key
    }

    func disconnect() throws {
        guard !busy else { return }
        try change {
            $0.provider = nil
            $0.advisors.seats.removeAll { $0.provider == Self.connected }
        }
        apiKey = ""
    }

    /// Left from the queue that older versions had.
    func removeTask(_ id: UUID) throws {
        guard !busy else { return }
        try change { $0.work.removeAll { $0.id == id && $0.completed == nil } }
    }

    func consult(
        provider: String, by: Rater, reason: ConsultReason, question: String, context: String,
        continuing id: UUID? = nil, destination: URL? = nil
    ) async throws {
        guard loaded, !busy, state.advisors.mode != .off,
              state.advisors.mode == .important || reason == .userRequest else {
            throw FawalyError.invalid(text("وضع المستشار الحالي مش سامح بالطلب ده.", "The current advisor mode does not allow this request."))
        }
        try TextAdvisor.validate(question: question, context: context)
        guard let seat = state.advisors.seats.first(where: {
            $0.provider == provider && $0.enabled && models(provider).contains($0.model)
        }) else {
            throw FawalyError.invalid(text("اختار مستشار شغّال من القائمة.", "Choose an enabled advisor from the roster."))
        }
        try consultLog.expireOpen(now: Date())
        let started = Date()
        let original: ConsultRecord?
        var record: ConsultRecord
        if let id {
            guard let existing = try consultLog.get(id), existing.status == .open,
                  existing.provider == provider, existing.model == seat.model,
                  existing.rounds.count < state.advisors.maxRounds else {
                throw FawalyError.invalid(text("الاستشارة دي مش متاحة لجولة تانية.", "This consultation is unavailable for another round."))
            }
            original = existing
            record = existing
        } else {
            original = nil
            record = ConsultRecord(caller: by, reason: reason, provider: provider, model: seat.model,
                                   modeAtStart: state.advisors.mode, question: question, context: context, rounds: [], created: started)
        }
        busy = true
        defer { busy = false }
        let result = try await respond(provider: provider, question: question, context: context, previous: record.rounds, destination: destination)
        let finished = Date()
        record.rounds.append(ConsultRound(index: record.rounds.count + 1, prompt: question, advice: result,
                                         status: "completed", startedAt: started, finishedAt: finished))
        record.updated = finished
        if let original { try consultLog.update(record, replacing: original) } else { try consultLog.insert(record) }
        try refreshConsults()
    }

    func decide(_ id: UUID, decision: ConsultDecision, summary: String) throws {
        guard !busy, summary.utf8.count <= 2_048 else {
            throw FawalyError.invalid(text("الملخص لازم يبقى أقل من 2 كيلوبايت.", "The summary must be at most 2 KB."))
        }
        try consultLog.expireOpen(now: Date())
        guard let original = try consultLog.get(id), original.status == .open else { try refreshConsults(); return }
        var record = original
        record.status = .closed
        record.decision = decision
        record.summary = summary
        record.updated = Date()
        try consultLog.update(record, replacing: original)
        try refreshConsults()
    }

    private func refreshConsults() throws {
        try consultLog.expireOpen(now: Date())
        consults = try consultLog.recent()
        consultsRevision += 1
    }

    private func respond(
        provider: String, question: String, context: String, previous: [ConsultRound], destination: URL?
    ) async throws -> String {
        if provider == Self.preview { return TextAdvisor.demo(question: question, context: context, arabic: arabic) }
        if let agent = EngineAgent(provider: provider) {
            let prompt = EngineBridge.consultationPrompt(question: question, context: context, previous: previous)
            return try await AgentWorker(configuration: engine).run(agent, prompt: prompt, timeout: state.advisors.timeoutMinutes * 60)
        }
        guard provider == Self.connected, let endpoint = state.provider, endpoint.url == destination else {
            throw FawalyError.invalid(text("عنوان الخدمة اتغيّر. راجعه قبل الإرسال.", "The service destination changed. Review it before sending."))
        }
        return try await TextAdvisor.send(endpoint: endpoint, key: apiKey, question: question, context: context,
                                          previous: previous, timeout: Double(state.advisors.timeoutMinutes * 60))
    }
}
