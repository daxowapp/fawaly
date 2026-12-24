import Darwin
import Foundation
import os

struct EngineBridge: Sendable {
    let configuration: EngineConfiguration
    let client: EngineAgent?
    private let worker: @Sendable (EngineAgent, String, URL?, Int) async throws -> String
    private let ready: @Sendable (EngineAgent) -> Bool
    /// Whether this engine session has tried to consult the advisor. Every copy of
    /// the bridge shares it.
    private let consulted = OSAllocatedUnfairLock(initialState: false)

    init(configuration: EngineConfiguration, client: EngineAgent?,
         worker: (@Sendable (EngineAgent, String, URL?, Int) async throws -> String)? = nil,
         ready: (@Sendable (EngineAgent) -> Bool)? = nil) {
        self.configuration = configuration
        self.client = client
        self.worker = worker ?? { agent, prompt, directory, timeout in
            try await AgentWorker(configuration: configuration).run(agent, prompt: prompt, workspace: directory, timeout: timeout)
        }
        self.ready = ready ?? { configuration.isReady($0) }
    }

    func isReady(_ agent: EngineAgent) -> Bool { ready(agent) }

    enum Standing { case ready, notConnected, limitReached, planLimit, payPerUse }

    /// Whether an assigned worker may take a task, busy or not, and what stops it.
    func standing(_ agent: EngineAgent, _ state: WorkshopState) throws -> Standing {
        guard ready(agent) else { return .notConnected }
        if configuration.waitsForPaidApproval(agent, state) { return .payPerUse }
        guard try hasCapacity(agent) else { return .limitReached }
        return configuration.planLimit(agent) == nil ? .ready : .planLimit
    }

    func projectWorkers() throws -> [EngineAgent] {
        let state = try WorkshopStore(root: configuration.root).load()
        return try (state.team?.workers ?? []).filter { try standing($0, state) == .ready }
    }

    /// Nil when the team has no design advisor.
    func designerStanding() throws -> (agent: EngineAgent, standing: Standing)? {
        let state = try WorkshopStore(root: configuration.root).load()
        return try state.team?.designer.map { ($0, try standing($0, state)) }
    }

    /// Why the design advisor cannot take work, for the user and the primary to read.
    func designerProblem(arabic: Bool) -> String? {
        guard let designer = try? designerStanding(), designer.standing != .ready else { return nil }
        let name = designer.agent.label
        switch (designer.standing, configuration.problem(designer.agent)) {
        case (.limitReached, _): return arabic ? "\(name) وصل حد الطلبات اليومي" : "\(name) reached its daily request limit"
        case (.planLimit, _): return arabic ? "حد اشتراك \(name) خلص دلوقتي" : "\(name)'s plan has no use left for now"
        case (.payPerUse, _): return arabic ? "\(name) بيتحاسب بالاستخدام وإنت مختار الاشتراكات بس" : "\(name) bills per use, and you chose subscriptions only"
        case (_, .keyNeeded), (_, .keyUnreadable): return arabic ? "مفتاح \(name) ناقص أو مش مقروء" : "\(name)'s key is missing or cannot be read"
        case (_, .assistantPaused): return arabic ? "\(name) متوقف" : "\(name) is paused"
        default: return arabic ? "\(name) مش متوصل أو دخوله انتهى" : "\(name) is not connected, or its sign-in ended"
        }
    }

    struct Result: Encodable {
        let status: String
        let provider: String
        let model: String
        let finalMessage: String
        let reviewRequired: Bool
        /// What changed on disk while the worker ran. Nil when it is not known.
        let changedFiles: [String]?
        var changedFileCount: Int?
        let schema = "delegate-relay.result.v1"
        var jobId = UUID()
        var billing = "subscription"
        /// What the primary still has to do for the user's team rules, if anything.
        var nextStep: String?
    }

    struct Status: Encodable {
        struct Availability: Encodable {
            let provider: String
            let status: String
            let workerModel: String?
            var billing = "subscription"
        }
        let providers: [String: Availability]
        let advisor: AdvisorSettings
        let team: TeamSettings?
        let delegation: DelegationPolicy
        let projectDirectory: String?
        let active: [String]
        let language: String
        let schema = "delegate-relay.availability.v1"
        let version = "rebuilt-0.8.1"
    }

    func status() throws -> Status {
        let state = try WorkshopStore(root: configuration.root).load()
        let providers = try Dictionary(uniqueKeysWithValues: EngineAgent.allCases.map { agent in
            let configured = agent.isNative ? nil : try APIAssistantStore(root: configuration.root).load(agent)
            let available = ready(agent)
            let status = available && configuration.waitsForPaidApproval(agent, state) ? "paid_use_not_allowed" : available ? (try hasCapacity(agent) ? (configuration.isWorking(agent) ? "busy" : configuration.planLimit(agent) == nil ? "available" : "plan_limit_reached") : "local_limit_reached") : configured?.enabled == false ? "paused" : "authentication_required"
            return (agent.providerID, Status.Availability(provider: agent.providerID, status: status, workerModel: state.workerModels?[agent.rawValue] ?? configured?.model, billing: configuration.billingLabel(agent)))
        })
        var advisor = state.advisors
        if let team = state.team {
            // Manual preview seats are separate from the advisor a native
            // primary actually calls. Project that effective assignment only.
            advisor.seats = team.advisor.map { agent in
                [AdvisorSeat(provider: agent.providerID,
                             model: providers[agent.providerID]?.workerModel ?? agent.modelLabel,
                             enabled: ready(agent))]
            } ?? []
        }
        return Status(providers: providers, advisor: advisor, team: state.team, delegation: state.delegationPolicy ?? DelegationPolicy(), projectDirectory: state.projectDirectory?.path,
                      active: try TeamJobLog(root: configuration.root).recent().filter { $0.status == "running" }.map { $0.id.uuidString }, language: state.arabic ? "ar" : "en")
    }

    func delegate(brief: String, cwd: String?, provider: String?, timeout: Int?, kind: String? = nil, title: String? = nil) async throws -> Result {
        let state = try WorkshopStore(root: configuration.root).load()
        try requireConsultation(state, editsProject: cwd != nil)
        let policy = state.delegationPolicy ?? DelegationPolicy()
        let effectiveTimeout = timeout ?? policy.timeoutSeconds
        guard (1...3600).contains(effectiveTimeout) else { throw FawalyError.invalid("Invalid worker timeout.") }
        let agent = try select(provider, kind: kind)
        let design = state.team?.designer == agent && kind == DelegationPolicy.Kind.design.rawValue
        let workspace = try cwd.map(configuration.approvedWorkspace)
        let log = TeamJobLog(root: configuration.root)
        let shortTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard shortTitle.map({ $0.utf8.count <= 240 && !$0.contains(where: \.isNewline) }) ?? true else { throw FawalyError.invalid("Use a short, single-line task title.") }
        var job = TeamJob(primary: client, worker: agent, title: shortTitle.flatMap { $0.isEmpty ? nil : $0 } ?? String(brief.prefix(180)))
        job.timeout = effectiveTimeout
        job.kind = kind.flatMap(DelegationPolicy.Kind.init)?.rawValue
        let selectedModel = try state.workerModels?[agent.rawValue] ?? (agent.isNative ? nil : APIAssistantStore(root: configuration.root).load(agent)?.model)
        try log.save(job)
        let stopFile = configuration.stopFile(job.id)
        defer { try? FileManager.default.removeItem(at: stopFile) }
        let before = workspace.flatMap { WorkspaceInventory($0) }
        func noteChanges() {
            guard let workspace, let before, let after = WorkspaceInventory(workspace) else { return }
            let changes = after.changes(since: before)
            job.changedFiles = changes.files
            job.changedFileCount = changes.total
            let interface = DesignWork.interfaceFiles(changes.files, in: workspace)
            job.interfaceFiles = interface.isEmpty ? nil : interface
        }
        /// Interface work done by someone else still goes past the design advisor.
        func nextStep() -> String? {
            guard !design, let designer = state.team?.designer, let files = job.interfaceFiles else { return nil }
            return "This task changed interface files (\(files.prefix(8).joined(separator: ", "))). The user's design advisor, \(designer.label), is the reference for UI/UX: delegate a design review of them with kind design before you finish, and act on what it finds."
        }
        let result: Result
        do {
            let answer = try await WorkerContext.$modelPreference.withValue(WorkerModelPreference(agent: agent, model: selectedModel)) {
                try await WorkerContext.$stopFile.withValue(stopFile) {
                    try await configuration.notingPlanLimit(agent) { try await worker(agent, design ? DesignWork.brief + brief : brief, workspace, effectiveTimeout) }
                }
            }
            noteChanges()
            result = Result(status: workspace == nil ? "completed" : "needs_handoff",
                            provider: agent.providerID, model: selectedModel ?? agent.modelLabel, finalMessage: answer,
                            reviewRequired: workspace != nil, changedFiles: workspace == nil ? [] : job.changedFiles, changedFileCount: job.changedFileCount, jobId: job.id, billing: configuration.billingLabel(agent), nextStep: nextStep())
        } catch is WorkerStopped {
            noteChanges()
            job.status = workspace == nil ? "cancelled" : "needs_handoff"
            job.finished = Date()
            job.result = "Stopped by the user. Review any partial changes before continuing."
            job.reviewRequired = workspace != nil
            try log.save(job)
            return Result(status: job.status, provider: agent.providerID, model: selectedModel ?? agent.modelLabel,
                          finalMessage: job.result!, reviewRequired: job.reviewRequired, changedFiles: job.changedFiles, changedFileCount: job.changedFileCount, jobId: job.id, billing: configuration.billingLabel(agent))
        } catch is CancellationError {
            noteChanges()
            job.status = workspace == nil ? "cancelled" : "needs_handoff"
            job.reviewRequired = workspace != nil
            job.result = "Request stopped. Review any partial workspace changes."
            job.finished = Date()
            try log.save(job)
            throw CancellationError()
        } catch {
            noteChanges()
            job.status = workspace == nil ? "failed" : "needs_handoff"
            job.failed = true
            job.finished = Date()
            job.result = error.localizedDescription
            job.reviewRequired = workspace != nil
            try log.save(job)
            let spent = PlanLimit.names(error.localizedDescription) && configuration.planLimit(agent) != nil
            // Nothing was done yet, so a worker with room on its plan can take the whole task.
            if spent, !design, provider == nil, workspace == nil || job.changedFiles?.isEmpty == true {
                return try await delegate(brief: brief, cwd: cwd, provider: nil, timeout: timeout, kind: kind, title: title)
            }
            let limited = spent ? " " + Self.planLimitAdvice(agent, design: design) : ""
            guard workspace != nil else { throw limited.isEmpty ? error : FawalyError.invalid(error.localizedDescription + limited) }
            return Result(status: "needs_handoff", provider: agent.providerID, model: selectedModel ?? agent.modelLabel,
                          finalMessage: error.localizedDescription + " Review the workspace for partial edits." + limited,
                          reviewRequired: true, changedFiles: job.changedFiles, changedFileCount: job.changedFileCount, jobId: job.id, billing: configuration.billingLabel(agent), nextStep: nextStep())
        }
        job.status = result.status
        job.finished = Date()
        job.result = result.finalMessage
        job.reviewRequired = result.reviewRequired
        try log.save(job)
        return result
    }

    func consult(question: String, context: String, reason: ConsultReason, provider: String?, continuing id: UUID? = nil) async throws -> ConsultRecord {
        try TextAdvisor.validate(question: question, context: context)
        guard let client else { throw FawalyError.invalid("Set the MCP client with --client codex or --client claude.") }
        let state = try WorkshopStore(root: configuration.root).load()
        let settings = state.advisors
        let log = ConsultLog(root: configuration.root)
        let started = Date()
        try log.expireOpen(now: started)
        let previous: ConsultRecord?
        if let id {
            guard let record = try log.get(id), record.caller == client.caller, record.status == .open,
                  record.rounds.count < settings.maxRounds,
                  provider.map({ EngineAgent(provider: $0)?.providerID == record.provider }) ?? true else {
                throw FawalyError.invalid("This consultation is unavailable for another round.")
            }
            previous = record
        } else {
            previous = nil
        }
        let effectiveReason = previous?.reason ?? reason
        guard settings.mode != .off, settings.mode == .important || effectiveReason == .userRequest else {
            throw FawalyError.invalid("The current advisor mode does not allow this request.")
        }
        consulted.withLock { $0 = true }
        let agent = try select(previous?.provider ?? provider, consultation: true)
        let prompt = Self.consultationPrompt(question: question, context: context, previous: previous?.rounds ?? [])
        let configuredModel = try state.workerModels?[agent.rawValue] ?? (agent.isNative ? nil : APIAssistantStore(root: configuration.root).load(agent)?.model)
        let selectedModel = previous?.modelPinned == true ? previous?.requestedModel : configuredModel
        let answer = try await WorkerContext.$modelPreference.withValue(WorkerModelPreference(agent: agent, model: selectedModel)) {
            try await configuration.notingPlanLimit(agent) { try await worker(agent, prompt, nil, settings.timeoutMinutes * 60) }
        }
        let finished = Date()
        var record = previous ?? ConsultRecord(caller: client.caller, reason: reason, provider: agent.providerID,
            model: selectedModel ?? agent.modelLabel, modeAtStart: settings.mode, question: question, context: context, rounds: [], created: started)
        record.model = selectedModel ?? agent.modelLabel
        record.requestedModel = selectedModel
        record.modelPinned = true
        record.rounds.append(ConsultRound(index: record.rounds.count + 1, prompt: question, advice: answer,
                                         status: "completed", startedAt: started, finishedAt: finished))
        record.updated = finished
        if let previous { try log.update(record, replacing: previous) } else { try log.insert(record) }
        return record
    }
    
    func decide(id: UUID, decision: ConsultDecision, summary: String) throws -> ConsultRecord {
        let log = ConsultLog(root: configuration.root)
        try log.expireOpen(now: Date())
        guard let client, let previous = try log.get(id), previous.caller == client.caller,
              previous.status == .open, summary.utf8.count <= 2_048 else {
            throw FawalyError.invalid("Choose an open consultation and a summary of at most 2 KB.")
        }
        var record = previous
        record.status = .closed
        record.decision = decision
        record.summary = summary
        record.updated = Date()
        try log.update(record, replacing: previous)
        return record
    }

    func review(id: UUID, decision: TeamReview.Decision, summary: String, verification: String, score: Int?) throws -> TeamJob {
        guard let client, try WorkshopStore(root: configuration.root).load().team?.primary == client else {
            throw FawalyError.invalid("Only the configured primary can record a worker review.")
        }
        return try TeamJobLog(root: configuration.root).recordReview(id: id,
            review: TeamReview(decision: decision, primary: client, summary: summary, verification: verification, score: score))
    }
    
    static func consultationPrompt(question: String, context: String, previous: [ConsultRound]) -> String {
        var parts = ["Give an independent, text-only second opinion. Identify risks and a concrete verification step. Use only the supplied text."]
        parts += previous.map { "Prior question:\n\($0.prompt)\nPrior advice:\n\($0.advice)" }
        parts.append("Question:\n" + question)
        if !context.isEmpty { parts.append("Context supplied by the caller:\n" + context) }
        var text = parts.joined(separator: "\n\n")
        if text.utf8.count > 120 * 1_024 {
            // Keep the current question and context. Previous rounds remain in the consultation log.
            text = ([parts[0], "Question:\n" + question] + (context.isEmpty ? [] : ["Context supplied by the caller:\n" + context]))
                .joined(separator: "\n\n")
        }
        return text
    }

    /// A model can skip a step of its instructions, so the user's advisor policy is
    /// enforced here. One attempt per session is enough, because an advisor that is
    /// busy or failing must not block the work.
    private func requireConsultation(_ state: WorkshopState, editsProject: Bool) throws {
        let required = editsProject && state.advisors.mode == .important && state.team?.advisor != nil
        if required && !consulted.withLock({ $0 }) {
            throw FawalyError.invalid("The user's advisor policy requires a consultation before project work. Call consult with your proposed plan, record your decision with consult_decide, then delegate again.")
        }
    }

    private func select(_ pinned: String?, consultation: Bool = false, kind: String? = nil) throws -> EngineAgent {
        let state = try WorkshopStore(root: configuration.root).load()
        if let team = state.team {
            try team.validate()
            guard client == team.primary else { throw FawalyError.invalid("Open this team from its configured primary agent.") }
            let policy = state.delegationPolicy ?? DelegationPolicy()
            // The user picked their one advisor by name, so its billing needs no second yes.
            let unpaid: (EngineAgent) -> Bool = { !consultation && configuration.waitsForPaidApproval($0, state) }
            let designed = !consultation && kind == DelegationPolicy.Kind.design.rawValue && team.designer != nil
            var allowed = consultation ? team.advisor.map { [$0] } ?? [] : policy.workers(kind: kind, team: team)
            if designed, let designer = team.designer {
                if let pinned, EngineAgent(provider: pinned) != designer {
                    throw FawalyError.invalid("Design work goes to the user's design advisor, \(designer.label). Delegate it again without a provider.")
                }
                do { return try available(designer, unpaid: unpaid) } catch {
                    throw FawalyError.invalid(error.localizedDescription + " This is the user's design advisor. Tell the user now that the design part is waiting for it. Do not design it yourself or give it to another worker unless the user agrees.")
                }
            }
            // Asked for by name, the design advisor may take other work too.
            if !consultation, let pinned, let designer = team.designer, EngineAgent(provider: pinned) == designer, !allowed.contains(designer) { allowed.append(designer) }
            let candidate: EngineAgent?
            if let pinned { candidate = EngineAgent(provider: pinned) }
            else {
                candidate = try allowed.first { try ready($0) && !unpaid($0) && !configuration.isWorking($0) && hasCapacity($0) && (consultation || configuration.planLimit($0) == nil) }
            }
            if pinned == nil, candidate == nil, allowed.contains(where: ready) {
                if !allowed.contains(where: { ready($0) && !unpaid($0) }), let paid = allowed.first(where: ready) { throw Self.paidUse(paid) }
                if try allowed.contains(where: { try ready($0) && !unpaid($0) && !hasCapacity($0) }) { throw FawalyError.invalid("Assigned workers reached their local daily request cap. Adjust it in Fawaly or wait for the next UTC day.") }
                if let limited = allowed.first(where: { ready($0) && !unpaid($0) && configuration.planLimit($0) != nil }), !allowed.contains(where: { ready($0) && configuration.isWorking($0) }) {
                    throw FawalyError.invalid("Every assigned worker that could take this has used up its plan for now. " + Self.planLimitAdvice(limited, design: false))
                }
                throw FawalyError.invalid(consultation ? "Your advisor is busy. Retry when its current task finishes." : "Your assigned workers are busy. Retry after a current task finishes.")
            }
            if pinned == nil, candidate == nil, !allowed.isEmpty { throw unavailable(allowed) }
            guard let candidate, allowed.contains(candidate) else {
                throw FawalyError.invalid(consultation ? "Choose a connected advisor in Fawaly team setup." : "Choose a worker in Fawaly team setup before delegating.")
            }
            return try available(candidate, unpaid: unpaid)
        }
        if let pinned {
            guard let agent = EngineAgent(provider: pinned) else {
                throw FawalyError.invalid("Choose a connected provider from the Fawaly team roster.")
            }
            guard agent != client else { throw FawalyError.invalid("Choose the other CLI as the worker to avoid recursion.") }
            guard ready(agent) else { throw unavailable([agent]) }
            return agent
        }
        guard let agent = EngineAgent.nativeAgents.first(where: { $0 != client && ready($0) }) else {
            throw FawalyError.invalid("Connect the other CLI in Fawaly Services before delegating.")
        }
        return agent
    }

    private func available(_ agent: EngineAgent, unpaid: (EngineAgent) -> Bool) throws -> EngineAgent {
        guard ready(agent) else { throw unavailable([agent]) }
        if unpaid(agent) { throw Self.paidUse(agent) }
        guard try hasCapacity(agent) else { throw FawalyError.invalid("This assistant reached its local daily request cap. No provider request was sent.") }
        return agent
    }

    /// Tells the primary what is wrong, so that it can tell the user instead of giving up.
    private func unavailable(_ agents: [EngineAgent]) -> FawalyError {
        let reasons = agents.map { agent in
            let reason = switch configuration.problem(agent) {
            case .signInNeeded: " needs the user to sign in again."
            case .keyNeeded: " has no saved key."
            case .keyUnreadable: " has a saved key, but this Mac does not let the app read it."
            case .assistantPaused: " is paused by the user."
            default: " is not ready, or its tool is not installed."
            }
            return agent.label + reason
        }
        return .invalid(reasons.joined(separator: " ") + " No request was sent. Tell the user to open Sudo Interns and choose Check the system, which has a button to fix this.")
    }

    /// The sign-in is fine, so the primary must not send the user to repair it.
    private static func planLimitAdvice(_ agent: EngineAgent, design: Bool) -> String {
        "\(agent.label)'s subscription has no use left for now. Its sign-in is fine, and nothing extra was bought. "
            + (design ? "Tell the user that the design part is waiting for it."
                : "Delegate again without a provider to use another worker, or tell the user if there is none.")
    }

    private static func paidUse(_ agent: EngineAgent) -> FawalyError {
        .invalid("\(agent.label) bills per use, and the user keeps this team on subscriptions. No request was sent. Use another worker. Only the user can change this: in Sudo Interns, switch \(agent.label) to a subscription under Assistants & plans, or allow paid workers in Delegation rules.")
    }

    private func hasCapacity(_ agent: EngineAgent) throws -> Bool {
        // The local cap counts requests the app sends itself.
        guard configuration.runner(agent) == nil, let profile = try APIAssistantStore(root: configuration.root).load(agent) else { return true }
        return try APIUsage(root: configuration.root).totals(agent).requests < profile.dailyRequestLimit
    }
}
