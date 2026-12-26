import Darwin
import Foundation

extension EngineConfiguration {
    /// Held by the one process that does long work. Nil while another one has it.
    func lockLongWork() throws -> Int32? {
        do { return try lockWork("long-work", busy: .busy("Long work is already running.")) }
        catch let error as FawalyError where error.isBusy { return nil }
    }
    var longProcesses: URL { root.appendingPathComponent("long-processes") }
}

extension EngineAgent {
    /// Kimi Code's rules keep its plans for interactive use and name scripted batches as
    /// what they are not for. The user's account is not this app's to risk.
    var planAllowsLongWork: Bool { self != .kimi }
}

extension EngineBridge {
    enum LongChoice: Equatable, Sendable {
        case worker(EngineAgent), wait(LongWait)
        /// Everyone who could do it already failed at it.
        case exhausted
    }

    /// Who does this part now. Unlike a task the primary waits for, long work outlasts a
    /// used-up plan, so a worker that rests is waited for however long that takes.
    func chooseForLongWork(_ order: WorkOrder, _ state: WorkshopState, taken: Set<EngineAgent>) -> LongChoice {
        guard let team = state.team else { return .wait(LongWait(reason: .workers)) }
        let pool = (state.delegationPolicy ?? DelegationPolicy()).workers(kind: order.kind, team: team).filter(\.planAllowsLongWork)
        let left = pool.filter { !order.tried.contains($0) }
        if left.isEmpty, !pool.isEmpty { return .exhausted }
        let standings = left.map { ($0, (try? standing($0, state)) ?? .notConnected) }
        let free = standings.filter { $0.1 == .ready && !taken.contains($0.0) && !configuration.isWorking($0.0) }.map(\.0)
        // The user's order, except that one that just failed goes after the others.
        if let agent = free.first(where: { configuration.cooldown($0) == nil }) ?? free.first { return .worker(agent) }
        if standings.contains(where: { $0.1 == .ready }) { return .wait(LongWait(reason: .busy)) }
        let back = standings.compactMap { agent, standing -> Date? in
            switch standing {
            case .resting: configuration.cooldown(agent)?.until ?? Date()
            // The app's own daily limit starts again with the next UTC day.
            case .limitReached: Date(timeIntervalSince1970: (floor(Date().timeIntervalSince1970 / 86_400) + 1) * 86_400)
            default: nil
            }
        }
        if let first = back.min() { return .wait(LongWait(reason: .limits, until: first)) }
        return order.tried.isEmpty ? .wait(LongWait(reason: .workers)) : .exhausted
    }
}

/// Does the saved long work, in one process of its own for the whole Mac. It needs no
/// conversation and no window, and it ends when nothing is left to do.
struct LongWorkRunner: Sendable {
    let configuration: EngineConfiguration
    let bridge: @Sendable (EngineAgent) -> EngineBridge
    var online: @Sendable () -> Bool = { true }
    var keepAwake: @Sendable (Bool) -> Void = { _ in }
    /// The app was updated under this process, so the new version should take over.
    var replaced: @Sendable () -> Bool = { false }
    var tick: Duration = .seconds(2)
    /// How long a part rests after the whole team failed at it, once, then twice as long.
    var rest: TimeInterval = 600
    static let rounds = 3

    private struct Key: Hashable, Sendable { let work: UUID, number: Int }
    private struct Active { let work: LongWork; var part: LongPart; let agent: EngineAgent }
    private enum Event: Sendable {
        case ended(Key, WorkOrder, EngineBridge.Outcome, slept: Bool), broke(Key, String), tick
    }

    private var store: LongWorkStore { LongWorkStore(root: configuration.root) }

    /// False when another process already does it.
    @discardableResult
    func run() async throws -> Bool {
        var mine = false
        repeat {
            guard let lock = try configuration.lockLongWork() else { return mine }
            defer { release(lock: lock) }
            mine = true
            ProcessRecord.closeLeftovers(in: configuration.longProcesses)
            try store.recover()
            if try await serve() { return true }
        // Work saved while the lock was still held here would otherwise start with nobody.
        } while try !store.open().isEmpty
        return mine
    }

    /// True when it ended early to make room for a newer version of the app.
    private func serve() async throws -> Bool {
        var active: [Key: Active] = [:], projects: [String: Int32] = [:], ticking = false, offline = false, leaving = false
        defer { projects.values.forEach { release(lock: $0) }; keepAwake(false) }
        return try await withThrowingTaskGroup(of: Event.self) { group in
            defer { group.cancelAll() }
            while true {
                let open = try store.open()
                leaving = leaving || replaced()
                if active.isEmpty, open.isEmpty || leaving { return leaving }
                // A Mac that waits for its user may sleep. One that waits for a plan may not,
                // because nobody would be there to wake it.
                keepAwake(!active.isEmpty || open.contains { $0.waiting?.needsUser != true })
                try stopWhatTheUserStopped(active, open)
                if offline { offline = !online() }
                // A plan that is over its limit takes minutes to say so in a part, and a moment here.
                if !leaving, !offline, let primary = open.first?.primary { await configuration.settleRests(read: bridge(primary).limits) }
                var taken = Set<String>()
                for work in leaving ? [] : open {
                    // Two pieces of long work in one project could change the same files.
                    if let workspace = work.workspace, !taken.insert(workspace).inserted { try note(work, LongWait(reason: .project)); continue }
                    if offline { try note(work, LongWait(reason: .offline)); continue }
                    for (key, order) in try next(work, &active, &projects) {
                        let agent = active[key]!.agent, bridge = bridge(active[key]!.work.primary)
                        let record = configuration.longProcesses.appendingPathComponent("\(key.work.uuidString)-\(key.number).json")
                        group.addTask {
                            let begun = Date(), clock = SuspendingClock(), start = clock.now
                            do {
                                let (tried, outcome) = try await WorkerContext.$projectHeld.withValue(order.workspace != nil) {
                                    try await WorkerContext.$processRecord.withValue(record) { try await bridge.attempt(order, by: agent) }
                                }
                                let awake = start.duration(to: clock.now)
                                return .ended(key, tried, outcome, slept: Date().timeIntervalSince(begun) - Double(awake.components.seconds) > 20)
                            } catch is CancellationError { throw CancellationError() }
                            catch { return .broke(key, error.localizedDescription) }
                        }
                    }
                }
                if !ticking {
                    ticking = true
                    // While everyone waits, looking less often is soon enough.
                    let pause = active.isEmpty ? tick * 5 : tick
                    group.addTask { try await Task.sleep(for: pause); return .tick }
                }
                guard let event = try await group.next() else { return leaving }
                switch event {
                case .tick: ticking = false; continue
                case .ended(let key, let order, let outcome, let slept):
                    guard let done = active.removeValue(forKey: key) else { continue }
                    try settle(done, order, outcome, slept: slept, offline: &offline)
                case .broke(let key, let reason):
                    // The app could not even keep its own record of the job.
                    guard var done = active.removeValue(forKey: key) else { continue }
                    rest(&done.part, because: reason)
                    try store.save(done.part, of: key.work)
                }
                for path in projects.keys where !active.values.contains(where: { $0.work.workspace == path }) {
                    projects.removeValue(forKey: path).map { release(lock: $0) }
                }
            }
        }
    }

    // MARK: Handing out

    /// The parts of this work that start now. Finishes the work when none is left.
    private func next(_ work: LongWork, _ active: inout [Key: Active], _ projects: inout [String: Int32]) throws -> [(Key, WorkOrder)] {
        let state = try WorkshopStore(root: configuration.root).load(), progress = try store.progress(work.id)
        let stuck = work.inOrder && progress.running == 0 && progress.failed + progress.skipped > 0
        guard progress.waiting > 0, !stuck else {
            if progress.running == 0 { try store.move(work.id, from: [.running], to: .finished) }
            return []
        }
        if let path = work.workspace, (try? configuration.approvedWorkspace(path)) == nil {
            try note(work, LongWait(reason: .access), unless: progress.running > 0)
            return []
        }
        var work = work, started: [(Key, WorkOrder)] = [], wait: LongWait?
        // Whoever is the primary now looks after the work of the one before.
        if let primary = state.team?.primary, primary != work.primary { work = work.led(by: primary) }
        let bridge = bridge(work.primary), alone = work.inOrder || state.delegationPolicy?.oneAtATime == true
        // Parts alike in what they need wait alike, so each kind is looked up once.
        var waits: [String: LongWait] = [:]
        parts: for var part in try store.parts(work.id, .waiting, limit: work.inOrder ? 1 : 200) {
            if alone, active.values.contains(where: { !work.inOrder || $0.work.id == work.id }) { break }
            if let retry = part.retryAt, retry > Date() { wait = wait ?? LongWait(reason: .retry, until: retry); continue }
            let alike = ([part.kind ?? ""] + part.tried.map(\.rawValue)).joined(separator: " ")
            if let known = waits[alike] { wait = known; continue }
            var order = work.order(part, of: progress.total)
            switch bridge.chooseForLongWork(order, state, taken: Set(active.values.map(\.agent))) {
            case .wait(let reason):
                waits[alike] = reason
                wait = reason
            case .exhausted:
                rest(&part, because: nil)
                try store.save(part, of: work.id)
            case .worker(let agent):
                if let path = work.workspace, projects[path] == nil {
                    guard let lock = try? configuration.lockProject(URL(fileURLWithPath: path)) else { wait = LongWait(reason: .project); break parts }
                    projects[path] = lock
                }
                part.status = .running
                part.worker = agent
                part.started = part.started ?? Date()
                try store.save(part, of: work.id)
                order.interrupted = part.interrupted == true
                let key = Key(work: work.id, number: part.number)
                active[key] = Active(work: work, part: part, agent: agent)
                started.append((key, order))
            }
        }
        try note(work, wait, unless: active.values.contains { $0.work.id == work.id })
        return started
    }

    private func note(_ work: LongWork, _ wait: LongWait?, unless busy: Bool = false) throws {
        let wait = busy ? nil : wait
        if work.waiting != wait { try store.note(work.id, waiting: wait) }
    }

    private func stopWhatTheUserStopped(_ active: [Key: Active], _ open: [LongWork]) throws {
        let ids = Set(open.map(\.id)), closed = Set(active.keys.map(\.work)).subtracting(ids)
        guard !closed.isEmpty else { return }
        let stopped = try Set(closed.filter { try store.work($0)?.state == .stopped })
        guard !stopped.isEmpty else { return }
        for job in try TeamJobLog(root: configuration.root).running() where job.part.map({ stopped.contains($0.batch) }) == true {
            try? configuration.requestStop(job.id)
        }
    }

    // MARK: What came of a part

    private func settle(_ done: Active, _ order: WorkOrder, _ outcome: EngineBridge.Outcome, slept: Bool, offline: inout Bool) throws {
        var part = done.part
        part.status = .waiting
        part.touched = Array(order.touched.prefix(WorkspaceInventory.listed))
        switch outcome {
        case .done(let result):
            part.take(result)
            // The last worker's own list leaves out what those before it had finished, also
            // the one whose record was lost with the process that kept it.
            let all = Set(part.touched + (part.changedFiles ?? []) + (part.interrupted == true ? written(part, done.work) : []))
            if done.work.workspace != nil { part.changedFiles = Array(all.sorted().prefix(WorkspaceInventory.listed)) }
            part.status = .done
            part.finished = Date()
            part.interrupted = nil
        case .stopped(let result):
            part.take(result)
            // Stopped with all of the work, it waits. Stopped alone, it is not wanted.
            if try store.work(done.work.id)?.state == .running { part.status = .skipped } else { part.interrupted = true }
        case .unfinished(let result, let error):
            if (error as? FawalyError)?.isBusy == true { break }
            part.take(result)
            part.handovers = Array(order.handovers.suffix(10))
            part.tried = order.tried.sorted { $0.rawValue < $1.rawValue }
            // A used-up plan, a sleeping Mac or a lost connection says nothing about whether
            // this worker can do the part.
            let refused = configuration.cooldown(done.agent)?.refused == true
            if !refused, !slept { offline = !online() }
            if refused || slept || offline { part.tried.removeAll { $0 == done.agent } }
        }
        try store.save(part, of: done.work.id)
    }

    /// The part's own files that were written since it was first handed out.
    private func written(_ part: LongPart, _ work: LongWork) -> [String] {
        guard let workspace = work.workspace, let started = part.started else { return [] }
        let root = URL(fileURLWithPath: workspace)
        return (part.files ?? []).filter { path in
            let values = try? root.appendingPathComponent(path).resourceValues(forKeys: [.contentModificationDateKey])
            return values?.contentModificationDate.map { $0 >= started } == true
        }
    }

    /// The whole team had it. It gets another turn later, and in the end the user is told.
    private func rest(_ part: inout LongPart, because reason: String?) {
        part.rounds += 1
        let why = part.handovers.map { (EngineAgent(provider: $0.provider)?.label ?? $0.provider) + ": " + $0.reason }.joined(separator: " ")
        part.result = reason ?? (why.isEmpty ? part.result : why)
        part.interrupted = part.interrupted == true || !part.touched.isEmpty
        part.tried = []
        part.handovers = []
        if part.rounds >= Self.rounds {
            part.status = .failed
            part.finished = Date()
        } else {
            part.status = .waiting
            part.retryAt = Date().addingTimeInterval(rest * Double(part.rounds))
        }
    }
}

private extension LongPart {
    mutating func take(_ result: EngineBridge.Result) {
        self.result = result.finalMessage
        changedFiles = result.changedFiles
        job = result.jobId
    }
}

extension LongWork {
    func led(by primary: EngineAgent) -> LongWork {
        var work = LongWork(id: id, title: title, primary: primary, workspace: workspace, instructions: instructions, timeout: timeout, inOrder: inOrder, created: created)
        work.state = state
        work.waiting = waiting
        return work
    }

    fileprivate func order(_ part: LongPart, of total: Int) -> WorkOrder {
        var order = WorkOrder(brief: instructions.isEmpty ? part.brief : instructions + "\n\n" + part.brief, title: part.title, kind: part.kind,
                              workspace: workspace.map { URL(fileURLWithPath: $0) }, timeout: timeout,
                              part: .init(batch: id, number: part.number, of: total),
                              files: workspace == nil || inOrder ? nil : part.files ?? [])
        order.handovers = part.handovers
        order.tried = Set(part.tried)
        order.touched = part.touched
        return order
    }
}
