import Darwin
import Foundation

/// A worker that had a task and could not finish it, and why.
struct Handover: Codable, Equatable, Sendable {
    let provider: String
    let reason: String
}

/// One bounded task, whoever ends up doing it.
struct WorkOrder: Sendable {
    let brief: String
    let title: String
    var kind: String?
    var workspace: URL?
    var timeout: Int
    var part: TeamJob.Part?
    /// What this task alone may change, while other workers use the same project. Nil
    /// when it has the project to itself.
    var files: [String]?

    /// The workers that had it before, the last one's record, and what they left half done.
    var handovers: [Handover] = []
    var tried: Set<EngineAgent> = []
    var attempts: [EngineAgent: Int] = [:]
    var touched: [String] = []
    var job: TeamJob?
    /// It was under way when the app, the Mac or its worker was closed.
    var interrupted = false
    /// The user sent it from the app, so there is no primary to review it.
    var byUser = false

    func owns(_ path: String) -> Bool { files.map { $0.contains { path == $0 || path.hasPrefix($0 + "/") } } ?? true }

    func prompt(design: Bool) -> String {
        var text = (design ? DesignWork.brief : "") + brief
        if let files {
            text += "\n\nOther workers are changing other files of this project at the same time. " + (files.isEmpty
                ? "Change no project file. Your answer is the whole result."
                : "Change only these paths, relative to the project: \(files.joined(separator: ", ")). Expect the rest to change while you work.")
        }
        if !handovers.isEmpty {
            text += "\n\nAnother worker started this task and stopped before finishing it."
                + (touched.isEmpty ? " It left no changed files." : " These files may be half done: \(touched.prefix(50).joined(separator: ", ")). Check them first and keep what is right.")
                + " Complete the whole task."
        } else if interrupted {
            text += "\n\nThis task was started before and interrupted. Some of its files may be half done or already finished. Check them first, keep what is right and complete the rest."
        }
        return text
    }
}

/// What came of a request that was split between workers.
struct BatchResult: Encodable, Sendable {
    struct Part: Encodable, Sendable {
        let number: Int
        let title: String
        /// completed, needs_handoff (its worker is done, review the files), cancelled or unfinished.
        var status = "unfinished"
        var provider: String?
        var model: String?
        var finalMessage = "Not started."
        var changedFiles: [String]?
        var jobId: UUID?
        var handedOverBy: [Handover]?
        var isFinished: Bool { ["completed", "needs_handoff"].contains(status) }
    }
    let batchId: UUID
    /// complete only when a worker finished every part.
    let status: String
    let finished: Int
    let parts: [Part]
    /// Changes in the project that belong to no part.
    let unexpectedChanges: [String]
    let nextStep: String
    let schema = "delegate-relay.batch.v1"
}

/// Gives work to the user's team. A worker that reaches a limit, fails or runs out of
/// time rests, and its task goes to the next one in the user's order without asking.
extension EngineBridge {
    struct BatchPart: Sendable {
        let brief: String
        var title: String?
        var kind: String?
        var files: [String]?
    }
    enum Outcome: Sendable { case done(Result), stopped(Result), unfinished(Result, any Error) }
    private enum Choice { case worker(EngineAgent), wait, nobody(String) }

    static let batchSize = 2...20
    /// The clients stop waiting for a tool after an hour.
    private static let longestRequest: TimeInterval = 3_600
    /// A worker that is back this soon is worth waiting for when nobody else is left.
    private static let shortWait: TimeInterval = 360

    // MARK: One task

    func delegate(brief: String, cwd: String?, provider: String?, timeout: Int?, kind: String? = nil, title: String? = nil, byUser: Bool = false) async throws -> Result {
        let state = try WorkshopStore(root: configuration.root).load()
        if !byUser { try requireConsultation(state, editsProject: cwd != nil) }
        let limit = try seconds(timeout, state), deadline = Date().addingTimeInterval(Self.longestRequest)
        await configuration.settleRests(read: limits)
        var agent = try select(provider, kind: kind)
        var order = WorkOrder(brief: brief, title: try Self.title(title, brief), kind: Self.kind(kind),
                              workspace: try cwd.map(configuration.approvedWorkspace), timeout: limit)
        order.byUser = byUser
        while true {
            order.timeout = min(limit, max(1, Int(deadline.timeIntervalSinceNow)))
            let (tried, outcome) = try await attempt(order, by: agent)
            order = tried
            guard case .unfinished(let result, let error) = outcome else {
                switch outcome { case .done(let result), .stopped(let result), .unfinished(let result, _): return result }
            }
            let next = try await successor(order, state, until: deadline)
            if let worker = next.worker { agent = worker; continue }
            let message = explain(order, error, next.reason, state)
            guard order.workspace != nil else {
                throw message == error.localizedDescription ? error : FawalyError.invalid(message)
            }
            return result.saying(message + " Review the workspace for partial edits.")
        }
    }

    // MARK: Several at once

    /// Runs the parts of one request on as many workers as are free. A part whose worker
    /// reaches a limit or fails goes to the others, and they keep working meanwhile.
    func delegate(parts: [BatchPart], cwd: String?, timeout: Int?, inOrder: Bool = false) async throws -> BatchResult {
        guard Self.batchSize.contains(parts.count) else { throw FawalyError.invalid("Split the work into 2 to 20 parts, or use delegate for one task.") }
        let state = try WorkshopStore(root: configuration.root).load()
        try requireConsultation(state, editsProject: cwd != nil)
        let limit = try seconds(timeout, state), deadline = Date().addingTimeInterval(Self.longestRequest)
        let workspace = try cwd.map(configuration.approvedWorkspace), batch = UUID()
        let scopes = try Self.scopes(parts, workspace)
        var orders = try parts.enumerated().map { index, part in
            WorkOrder(brief: part.brief, title: try Self.title(part.title, part.brief), kind: Self.kind(part.kind), workspace: workspace, timeout: limit,
                      part: .init(batch: batch, number: index + 1, of: parts.count), files: workspace == nil ? nil : scopes[index])
        }
        await configuration.settleRests(read: limits)
        // The primary and the team are checked before anything starts.
        if case .nobody = choose(orders[0], state) { _ = try select(nil, kind: orders[0].kind) }
        let project = try workspace.map(configuration.lockProject)
        defer { project.map { release(lock: $0) } }
        let before = workspace.flatMap { WorkspaceInventory($0) }
        let together = inOrder || state.delegationPolicy?.oneAtATime == true ? 1 : parts.count
        var report = orders.enumerated().map { BatchResult.Part(number: $0 + 1, title: $1.title) }

        enum Event: Sendable { case ended(Int, WorkOrder, Outcome), tick }
        try await WorkerContext.$projectHeld.withValue(workspace != nil) {
            try await withThrowingTaskGroup(of: Event.self) { group in
                defer { group.cancelAll() }
                var waiting = Array(orders.indices), running: [Int: EngineAgent] = [:], ticking = false
                while !waiting.isEmpty || !running.isEmpty {
                    // In order, nothing can follow a part that will not be finished.
                    if inOrder, running.isEmpty, report.enumerated().contains(where: { !$1.isFinished && !waiting.contains($0) }) { break }
                    for index in waiting where running.count < together {
                        // In order, a part may need what the one before it made.
                        if inOrder, index != waiting.first { break }
                        guard deadline.timeIntervalSinceNow > 60 else { waiting.removeAll { $0 == index }; report[index].finalMessage = "The hour for this request ran out."; continue }
                        switch choose(orders[index], state, taken: Set(running.values)) {
                        case .wait: continue
                        case .nobody(let why):
                            waiting.removeAll { $0 == index }
                            report[index].finalMessage = why
                        case .worker(let agent):
                            waiting.removeAll { $0 == index }
                            running[index] = agent
                            var order = orders[index]
                            order.timeout = min(limit, max(1, Int(deadline.timeIntervalSinceNow)))
                            group.addTask { [order] in
                                let (tried, outcome) = try await attempt(order, by: agent)
                                return .ended(index, tried, outcome)
                            }
                        }
                    }
                    if waiting.isEmpty, running.isEmpty { break }
                    // Someone may come back from a rest, or from another conversation's task.
                    if !waiting.isEmpty, !ticking { ticking = true; group.addTask { try await Task.sleep(for: .seconds(2)); return .tick } }
                    guard let event = try await group.next() else { break }
                    guard case .ended(let index, let order, let outcome) = event else { ticking = false; continue }
                    running[index] = nil
                    orders[index] = order
                    switch outcome {
                    case .done(let result): report[index].take(result)
                    case .stopped(let result):
                        report[index].take(result)
                        report[index].status = "cancelled"
                    case .unfinished(let result, let error):
                        report[index].take(result)
                        report[index].status = "unfinished"
                        if case .nobody(let why) = choose(order, state, taken: Set(running.values)) { report[index].finalMessage = explain(order, error, why, state) }
                        else { waiting = (waiting + [index]).sorted() }
                    }
                }
            }
        }
        var unexpected: [String] = []
        if let workspace, let before, let after = WorkspaceInventory(workspace) {
            unexpected = after.changed(since: before).filter { path in !orders.contains { $0.owns(path) } }
        }
        let open = report.filter { !$0.isFinished }
        var next = "Inspect each finished part, check that the parts fit together, and call review for every jobId."
        if !open.isEmpty { next = "Not finished: part \(open.map { "\($0.number) (\($0.title))" }.joined(separator: ", ")). Delegate only those again, or tell the user what they are waiting for. " + next }
        if !unexpected.isEmpty { next += " Files outside every part changed too. Find out why before you accept the result." }
        if let advice = designReview(orders.flatMap { $0.job?.interfaceFiles ?? [] }, state, asked: orders.contains { $0.kind == DelegationPolicy.Kind.design.rawValue }) { next += " " + advice }
        return BatchResult(batchId: batch, status: open.isEmpty ? "complete" : "incomplete", finished: report.count - open.count, parts: report,
                           unexpectedChanges: Array(unexpected.prefix(WorkspaceInventory.listed)), nextStep: next)
    }

    /// The paths each part may change, relative to the project. No path belongs to two parts.
    /// Parts that run one after the other may share one.
    static func scopes(_ parts: [BatchPart], _ workspace: URL?, shared: Bool = false) throws -> [[String]] {
        guard let workspace else {
            guard parts.allSatisfy({ $0.files?.isEmpty != false }) else { throw FawalyError.invalid("Pass cwd when a part may change files.") }
            return parts.map { _ in [] }
        }
        let root = workspace.path + "/"
        let scopes = try parts.map { part in
            try (part.files ?? []).map { file in
                var path = file.hasPrefix(root) ? String(file.dropFirst(root.count)) : file
                while path.hasPrefix("./") { path.removeFirst(2) }
                while path.hasSuffix("/") { path.removeLast() }
                let steps = path.split(separator: "/", omittingEmptySubsequences: false)
                guard !path.isEmpty, !steps.contains(where: { ["", ".", "..", ".git"].contains($0) }), !path.contains("*"), !path.contains(where: \.isNewline) else {
                    throw FawalyError.invalid("Use file or folder paths inside the project for files, without wildcards: \(file)")
                }
                return path
            }
        }
        if shared { return scopes }
        func clash(_ a: Int, _ b: Int, _ path: String) -> FawalyError {
            .invalid("Parts \(min(a, b) + 1) and \(max(a, b) + 1) would both change \(path). Give each file to one part.")
        }
        // The Mac's own file system does not tell upper and lower case apart.
        var owners: [String: Int] = [:]
        for (index, scope) in scopes.enumerated() {
            for path in scope {
                if let other = owners[path.lowercased()], other != index { throw clash(index, other, path) }
                owners[path.lowercased()] = index
            }
        }
        for (index, scope) in scopes.enumerated() {
            for path in scope {
                var folder = path.lowercased()
                while let slash = folder.lastIndex(of: "/") {
                    folder = String(folder[..<slash])
                    if let other = owners[folder], other != index { throw clash(index, other, path) }
                }
            }
        }
        return scopes
    }

    // MARK: Shared parts

    static func kind(_ kind: String?) -> String? { kind.flatMap(DelegationPolicy.Kind.init)?.rawValue }

    static func title(_ title: String?, _ brief: String) throws -> String {
        let short = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard short.utf8.count <= 240, !short.contains(where: \.isNewline) else { throw FawalyError.invalid("Use a short, single-line task title.") }
        return short.isEmpty ? String(brief.prefix(180)) : short
    }

    func seconds(_ timeout: Int?, _ state: WorkshopState) throws -> Int {
        let seconds = timeout ?? (state.delegationPolicy ?? DelegationPolicy()).timeoutSeconds
        guard (1...3600).contains(seconds) else { throw FawalyError.invalid("Invalid worker timeout.") }
        return seconds
    }

    private func isForDesigner(_ order: WorkOrder, _ state: WorkshopState) -> EngineAgent? {
        order.kind == DelegationPolicy.Kind.design.rawValue ? state.team?.designer : nil
    }

    /// Who does this task now.
    private func choose(_ order: WorkOrder, _ state: WorkshopState, taken: Set<EngineAgent> = []) -> Choice {
        // Without a team there is one worker to choose from.
        if state.team == nil, !order.handovers.isEmpty { return .nobody("") }
        if let designer = isForDesigner(order, state) {
            // Nobody takes over from the design advisor.
            if !order.handovers.isEmpty { return .nobody("") }
            if taken.contains(designer) || configuration.isWorking(designer) { return .wait }
        }
        do { return .worker(try select(nil, kind: order.kind, tried: order.tried, taken: taken)) }
        catch {
            if (error as? FawalyError)?.isBusy == true { return .wait }
            let back = (state.team?.workers ?? []).filter { !order.tried.contains($0) && (try? standing($0, state)) == .resting }
                .compactMap { configuration.cooldown($0)?.until }.min()
            if let back, back.timeIntervalSinceNow <= Self.shortWait, isForDesigner(order, state) == nil { return .wait }
            return .nobody(error.localizedDescription)
        }
    }

    /// The next worker for a task that was not finished, waiting for one that is busy or
    /// about to be back. Without one, why there is none.
    private func successor(_ order: WorkOrder, _ state: WorkshopState, until deadline: Date) async throws -> (worker: EngineAgent?, reason: String) {
        while deadline.timeIntervalSinceNow > 60 {
            await configuration.settleRests(read: limits)
            switch choose(order, state) {
            case .worker(let next): return (next, "")
            case .nobody(let why): return (nil, why)
            // Nothing was started, so the primary can plan around it.
            case .wait where order.handovers.isEmpty: return (nil, "")
            case .wait: try await Task.sleep(for: .seconds(2))
            }
        }
        return (nil, "The hour for this request ran out.")
    }

    /// Why a task is not finished, once nobody is left for it.
    private func explain(_ order: WorkOrder, _ error: any Error, _ reason: String, _ state: WorkshopState) -> String {
        let said = error.localizedDescription
        if let designer = isForDesigner(order, state) {
            let rest = configuration.cooldown(designer)?.refused == true ? " Its sign-in is fine, and nothing extra was bought. " + restNotes([designer]) : ""
            return said + rest + " This is the user's design advisor. Tell the user now that the design part is waiting for it. Do not design it yourself or give it to another worker unless the user agrees."
        }
        guard order.handovers.count > 1 else { return order.tried.isEmpty && !reason.isEmpty && reason != said ? said + " " + reason : said }
        return "No worker could finish this task. " + order.handovers.map { (EngineAgent(provider: $0.provider)?.label ?? $0.provider) + ": " + $0.reason }.joined(separator: " ") + " " + reason
    }

    /// Interface work done by someone else still goes past the design advisor.
    private func designReview(_ files: [String], _ state: WorkshopState, asked: Bool) -> String? {
        guard !asked, let designer = state.team?.designer, !files.isEmpty else { return nil }
        return "This task changed interface files (\(files.prefix(8).joined(separator: ", "))). The user's design advisor, \(designer.label), is the reference for UI/UX: delegate a design review of them with kind design before you finish, and act on what it finds."
    }

    /// Lets one worker try a task, and keeps the record of it.
    func attempt(_ order: WorkOrder, by agent: EngineAgent) async throws -> (WorkOrder, Outcome) {
        var order = order
        let state = try WorkshopStore(root: configuration.root).load(), log = TeamJobLog(root: configuration.root)
        let workspace = order.workspace, design = isForDesigner(order, state) == agent, reviewed = workspace != nil && !order.byUser
        let model = try state.workerModels?[agent.rawValue] ?? (agent.isNative ? nil : APIAssistantStore(root: configuration.root).load(agent)?.model)
        var job = TeamJob(primary: client, worker: agent, title: order.title)
        job.timeout = order.timeout
        job.kind = order.kind
        job.part = order.part
        job.byUser = order.byUser ? true : nil
        job.takenFrom = order.job?.worker
        try log.save(job)
        if var previous = order.job {
            previous.status = "handed_over"
            previous.handedTo = agent
            previous.reviewRequired = false
            try log.save(previous)
        }
        let stopFile = configuration.stopFile(job.id)
        defer { try? FileManager.default.removeItem(at: stopFile) }
        let before = workspace.flatMap { WorkspaceInventory($0) }
        // Work goes on without it, such as on a full disk. The task then cannot be taken back.
        let point = workspace.flatMap { workspace in before.flatMap { try? Checkpoints(root: configuration.root).begin(job.id, workspace, $0, files: order.files) } }
        func result(_ status: String, _ message: String, reviewRequired: Bool) -> Result {
            Result(status: status, provider: agent.providerID, model: model ?? agent.modelLabel, finalMessage: message, reviewRequired: reviewRequired,
                   changedFiles: workspace == nil ? [] : job.changedFiles, changedFileCount: job.changedFileCount, jobId: job.id, billing: configuration.billingLabel(agent),
                   nextStep: designReview(job.interfaceFiles ?? [], state, asked: design), handedOverBy: order.handovers.isEmpty ? nil : order.handovers)
        }
        func finish(_ status: String, _ message: String, reviewRequired: Bool, failed: Bool? = nil) {
            if let workspace, let before, let after = WorkspaceInventory(workspace) {
                let all = after.changed(since: before).filter(order.owns), changes = WorkspaceInventory.Changes(all)
                job.changedFiles = changes.files
                job.changedFileCount = changes.total
                point?.finish(after, changed: all)
                order.touched = Array(Set(order.touched + changes.files)).sorted()
                let interface = DesignWork.interfaceFiles(changes.files, in: workspace)
                job.interfaceFiles = interface.isEmpty ? nil : interface
            }
            job.status = status
            job.failed = failed
            job.finished = Date()
            job.result = message
            job.reviewRequired = reviewRequired
            // The work is done and paid for. Without its record it is still handed over, never done again.
            if (try? log.save(job)) == nil { try? log.save(job) }
        }
        do {
            let prompt = order.prompt(design: design), timeout = order.timeout
            let answer = try await WorkerContext.$modelPreference.withValue(WorkerModelPreference(agent: agent, model: model)) {
                try await WorkerContext.$stopFile.withValue(stopFile) {
                    try await configuration.notingCooldown(agent) { try await worker(agent, prompt, workspace, timeout) }
                }
            }
            let status = reviewed ? "needs_handoff" : "completed"
            finish(status, answer, reviewRequired: reviewed)
            order.job = job
            return (order, .done(result(status, answer, reviewRequired: reviewed)))
        } catch is WorkerStopped {
            let status = reviewed ? "needs_handoff" : "cancelled", message = "Stopped by the user. Review any partial changes before continuing."
            finish(status, message, reviewRequired: reviewed)
            order.job = job
            return (order, .stopped(result(status, message, reviewRequired: reviewed)))
        } catch is CancellationError {
            finish(reviewed ? "needs_handoff" : "cancelled", "Request stopped. Review any partial workspace changes.", reviewRequired: reviewed)
            throw CancellationError()
        } catch let error as FawalyError where error.isBusy {
            // It never started. Whoever holds the assistant will be done sooner or later.
            finish("cancelled", error.localizedDescription, reviewRequired: false)
            try await Task.sleep(for: .seconds(1))
            return (order, .unfinished(result("failed", error.localizedDescription, reviewRequired: false), error))
        } catch {
            let status = reviewed ? "needs_handoff" : "failed"
            finish(status, error.localizedDescription, reviewRequired: reviewed, failed: true)
            order.job = job
            order.handovers.append(Handover(provider: agent.providerID, reason: error.localizedDescription))
            // The refusal seldom says for how long, and the provider's numbers do.
            await configuration.settleRests(read: limits)
            order.attempts[agent, default: 0] += 1
            // One that reached a limit may have this task again after its rest, once.
            if configuration.cooldown(agent)?.refused != true || order.attempts[agent]! > 1 { order.tried.insert(agent) }
            // Nobody else can work in a project that is taken.
            if error.localizedDescription == EngineConfiguration.projectInUse { order.tried.formUnion(EngineAgent.allCases) }
            return (order, .unfinished(result(status, error.localizedDescription, reviewRequired: reviewed), error))
        }
    }
}

private extension EngineBridge.Result {
    func saying(_ message: String) -> Self {
        Self(status: status, provider: provider, model: model, finalMessage: message, reviewRequired: reviewRequired, changedFiles: changedFiles,
             changedFileCount: changedFileCount, jobId: jobId, billing: billing, nextStep: nextStep, handedOverBy: handedOverBy)
    }
}

private extension BatchResult.Part {
    mutating func take(_ result: EngineBridge.Result) {
        status = result.status
        provider = result.provider
        model = result.model
        finalMessage = result.finalMessage
        changedFiles = result.changedFiles
        jobId = result.jobId
        handedOverBy = result.handedOverBy
    }
}
