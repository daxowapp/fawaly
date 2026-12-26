import Darwin
import Foundation
import os

struct EngineBridge: Sendable {
    let configuration: EngineConfiguration
    let client: EngineAgent?
    let worker: @Sendable (EngineAgent, String, URL?, Int) async throws -> String
    let ready: @Sendable (EngineAgent) -> Bool
    let limits: @Sendable (EngineAgent) async -> PlanLimits?
    /// Whether this engine session has tried to consult the advisor. Every copy of
    /// the bridge shares it.
    private let consulted = OSAllocatedUnfairLock(initialState: false)

    init(configuration: EngineConfiguration, client: EngineAgent?,
         worker: (@Sendable (EngineAgent, String, URL?, Int) async throws -> String)? = nil,
         ready: (@Sendable (EngineAgent) -> Bool)? = nil,
         limits: (@Sendable (EngineAgent) async -> PlanLimits?)? = nil) {
        self.configuration = configuration
        self.client = client
        self.worker = worker ?? { agent, prompt, directory, timeout in
            try await AgentWorker(configuration: configuration).run(agent, prompt: prompt, workspace: directory, timeout: timeout)
        }
        self.ready = ready ?? { configuration.isReady($0) }
        self.limits = limits ?? { await PlanLimitsReader(configuration: configuration).read($0) }
    }

    func isReady(_ agent: EngineAgent) -> Bool { ready(agent) }

    enum Standing { case ready, notConnected, limitReached, resting, payPerUse }

    /// Whether an assigned worker may take a task, busy or not, and what stops it.
    func standing(_ agent: EngineAgent, _ state: WorkshopState) throws -> Standing {
        guard ready(agent) else { return .notConnected }
        if configuration.waitsForPaidApproval(agent, state) { return .payPerUse }
        guard try hasCapacity(agent) else { return .limitReached }
        return configuration.cooldown(agent)?.refused == true ? .resting : .ready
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

    /// What the user can do about a design advisor that cannot take work. A rest ends by itself.
    func designerAdvice(arabic: Bool) -> String {
        guard (try? designerStanding())?.standing != .resting else { return arabic ? "هيرجع لوحده، ومفيش حاجة محتاجة تتصلّح." : "It comes back by itself, and there is nothing to fix." }
        return arabic ? "افتح الفواعلي واضغط «أصلح الآن»." : "Open Sudo Interns and press Fix now."
    }

    /// Why the design advisor cannot take work, for the user and the primary to read.
    func designerProblem(arabic: Bool) -> String? {
        guard let designer = try? designerStanding(), designer.standing != .ready else { return nil }
        let name = designer.agent.label
        switch (designer.standing, configuration.problem(designer.agent)) {
        case (.limitReached, _): return arabic ? "\(name) وصل حد الطلبات اليومي" : "\(name) reached its daily request limit"
        case (.resting, _): return configuration.cooldown(designer.agent)?.reason == .rate ? (arabic ? "\(name) وصل حد الطلبات مؤقتًا" : "\(name) has had too many requests for now") : (arabic ? "حد اشتراك \(name) خلص دلوقتي" : "\(name)'s plan has no use left for now")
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
        /// Workers that had the task first and could not finish it.
        var handedOverBy: [Handover]?
    }

    struct Status: Encodable {
        struct Availability: Encodable {
            let provider: String
            let status: String
            let workerModel: String?
            var billing = "subscription"
            /// Until when it gets no new work, because it reached a limit or just failed.
            var restingUntil: String?
        }
        let providers: [String: Availability]
        let advisor: AdvisorSettings
        let team: TeamSettings?
        let delegation: DelegationPolicy
        let projectDirectory: String?
        /// Every folder the user lets workers change.
        let approvedProjects: [String]
        let active: [String]
        /// Work that goes on without a conversation, open or ended in the last days.
        let longWork: [LongWorkReport]
        let language: String
        let schema = "delegate-relay.availability.v1"
        let version = "rebuilt-" + AppIdentity.version
    }

    func status() throws -> Status {
        let state = try WorkshopStore(root: configuration.root).load()
        let providers = try Dictionary(uniqueKeysWithValues: EngineAgent.allCases.map { agent in
            let configured = agent.isNative ? nil : try APIAssistantStore(root: configuration.root).load(agent)
            let available = ready(agent)
            let status = available && configuration.waitsForPaidApproval(agent, state) ? "paid_use_not_allowed" : available ? (try hasCapacity(agent) ? (configuration.isWorking(agent) ? "busy" : configuration.cooldown(agent)?.refused == true ? "resting" : "available") : "local_limit_reached") : configured?.enabled == false ? "paused" : "authentication_required"
            return (agent.providerID, Status.Availability(provider: agent.providerID, status: status, workerModel: state.workerModels?[agent.rawValue] ?? configured?.model, billing: configuration.billingLabel(agent),
                                                                  restingUntil: configuration.cooldown(agent).map { $0.until.ISO8601Format() }))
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
        return Status(providers: providers, advisor: advisor, team: state.team, delegation: state.delegationPolicy ?? DelegationPolicy(), projectDirectory: state.projectDirectory?.path, approvedProjects: try configuration.approvedWorkspaces(),
                      active: try TeamJobLog(root: configuration.root).recent().filter { $0.status == "running" }.map { $0.id.uuidString }, longWork: try currentLongWork(), language: state.arabic ? "ar" : "en")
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
            try await configuration.notingCooldown(agent) { try await worker(agent, prompt, nil, settings.timeoutMinutes * 60) }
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
    func requireConsultation(_ state: WorkshopState, editsProject: Bool) throws {
        let required = editsProject && state.advisors.mode == .important && state.team?.advisor != nil
        if required && !consulted.withLock({ $0 }) {
            throw FawalyError.invalid("The user's advisor policy requires a consultation before project work. Call consult with your proposed plan, record your decision with consult_decide, then delegate again.")
        }
    }

    /// `tried` could not finish this task. `taken` already have a part of the same request.
    func select(_ pinned: String?, consultation: Bool = false, kind: String? = nil, tried: Set<EngineAgent> = [], taken: Set<EngineAgent> = []) throws -> EngineAgent {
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
            allowed.removeAll(where: tried.contains)
            if allowed.isEmpty, !tried.isEmpty { throw FawalyError.invalid("No other worker is left for this task.") }
            let working: (EngineAgent) -> Bool = { taken.contains($0) || configuration.isWorking($0) }
            let candidate: EngineAgent?
            if let pinned { candidate = EngineAgent(provider: pinned) }
            else {
                let free = try allowed.filter { try ready($0) && !unpaid($0) && !working($0) && hasCapacity($0) && (consultation || configuration.cooldown($0)?.refused != true) }
                // The user's order, except that one that just failed goes after the others.
                candidate = free.first { consultation || configuration.cooldown($0) == nil } ?? free.first
            }
            if pinned == nil, candidate == nil, allowed.contains(where: ready) {
                if !allowed.contains(where: { ready($0) && !unpaid($0) }), let paid = allowed.first(where: ready) { throw Self.paidUse(paid) }
                if try allowed.contains(where: { try ready($0) && !unpaid($0) && !hasCapacity($0) }) { throw FawalyError.invalid("Assigned workers reached their local daily request cap. Adjust it in Fawaly or wait for the next UTC day.") }
                let resting = allowed.filter { ready($0) && !unpaid($0) && configuration.cooldown($0)?.refused == true }
                if !resting.isEmpty, !allowed.contains(where: { ready($0) && working($0) }) { throw FawalyError.invalid("Every worker that could take this has reached its limit for now. " + restNotes(resting) + " Their sign-ins are fine, and nothing extra was bought. Tell the user when work can go on.") }
                throw FawalyError.busy(consultation ? "Your advisor is busy. Retry when its current task finishes." : "Your assigned workers are busy. Retry after a current task finishes.")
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

    /// Who would get a task of this kind now, then who takes over from each of them, and why
    /// it goes no further. It asks nobody anything.
    func relay(_ kind: DelegationPolicy.Kind) -> (workers: [EngineAgent], end: String) {
        var workers: [EngineAgent] = []
        while workers.count < EngineAgent.allCases.count {
            do {
                let next = try select(nil, kind: kind.rawValue, tried: Set(workers))
                // Nobody takes over from the design advisor.
                if workers.contains(next) { break }
                workers.append(next)
            } catch { return (workers, workers.isEmpty ? error.localizedDescription : "") }
        }
        return (workers, "")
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

    /// When each of them is tried again, for the primary to pass on.
    func restNotes(_ agents: [EngineAgent]) -> String {
        agents.compactMap { agent in
            configuration.cooldown(agent).map { rest in
                let time = rest.until.formatted(date: Calendar.current.isDateInToday(rest.until) ? .omitted : .abbreviated, time: .shortened)
                return rest.stated == true ? "\(agent.label)'s plan starts over at \(time)." : "\(agent.label) is tried again at \(time)."
            }
        }.joined(separator: " ")
    }

    private static func paidUse(_ agent: EngineAgent) -> FawalyError {
        .invalid("\(agent.label) bills per use, and the user has not allowed that. No request was sent. Use another worker. Only the user can change this: in Sudo Interns, switch \(agent.label) to a subscription on the Accounts page, or allow paid workers on the Rules page.")
    }

    private func hasCapacity(_ agent: EngineAgent) throws -> Bool {
        // The local cap counts requests the app sends itself.
        guard configuration.runner(agent) == nil, let profile = try APIAssistantStore(root: configuration.root).load(agent) else { return true }
        return try APIUsage(root: configuration.root).totals(agent).requests < profile.dailyRequestLimit
    }
}
