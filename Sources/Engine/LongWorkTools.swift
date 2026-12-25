import Foundation

/// What the primary is told about long work.
struct LongWorkReport: Encodable, Sendable {
    struct Part: Encodable, Sendable {
        let number: Int
        let title: String
        let status: LongPart.Status
        var provider: String?
        var jobId: UUID?
        var result: String?
        var changedFiles: [String]?
    }
    let workId: UUID
    let title: String
    let state: LongWork.State
    let progress: LongWorkProgress
    /// Why nothing is being done right now.
    var waitingFor: String?
    var needsUser: Bool?
    /// A page of finished parts, and the part to ask for next to see more.
    var parts: [Part]?
    var nextFrom: Int?
    var nextStep: String?
}

struct LongWorkList: Encodable, Sendable { let work: [LongWorkReport] }

/// Long work as the primary asks for it: saved in one call, done without it, and looked
/// at whenever it comes back.
extension EngineBridge {
    enum LongAction: String, CaseIterable, Sendable { case status, pause, resume, stop, retry }
    private static let page = 20, shortest = 2_000
    static let onlyInteractive = "Kimi's plan is for interactive use only, so long work needs another worker. Ask the user to add one in Fawaly, or split the work into smaller requests while they are here."
    private var works: LongWorkStore { LongWorkStore(root: configuration.root) }

    func startLongWork(title: String?, instructions: String?, parts: [BatchPart], cwd: String?, timeout: Int?, inOrder: Bool, adding id: UUID?) throws -> LongWorkReport {
        let state = try WorkshopStore(root: configuration.root).load()
        guard let client, let team = state.team, team.primary == client else { throw FawalyError.invalid("Open this team from its configured primary agent.") }
        try team.validate()
        guard !parts.isEmpty else { throw FawalyError.invalid("Pass at least one task.") }
        let existing = try id.map { id in
            guard let work = try works.work(id) else { throw FawalyError.invalid("This long work is no longer saved.") }
            guard cwd == nil, instructions == nil, timeout == nil, !inOrder else { throw FawalyError.invalid("With workId pass only tasks. The rest stays as it was saved.") }
            guard work.state != .stopped else { throw FawalyError.invalid("The user stopped this long work. Resume it first, if that is what they want.") }
            return work
        }
        let workspace = try (existing?.workspace ?? cwd).map(configuration.approvedWorkspace)
        try requireConsultation(state, editsProject: workspace != nil)
        guard (instructions ?? "").utf8.count <= 32 * 1_024 else { throw FawalyError.invalid("Keep the shared instructions under 32 KB.") }
        let work = try existing ?? LongWork(title: Self.title(title, parts[0].brief), primary: client, workspace: workspace?.path,
                                            instructions: instructions ?? "", timeout: seconds(timeout, state), inOrder: inOrder)
        // One that is too long for a worker would only be found out hours later, by every worker in turn.
        guard parts.allSatisfy({ $0.brief.utf8.count + work.instructions.utf8.count <= 100 * 1_024 }) else {
            throw FawalyError.invalid("Keep each task with the shared instructions under 100 KB. Put longer texts in project files.")
        }
        let before = try existing.map { try works.parts($0.id) } ?? []
        guard before.count + parts.count <= LongWorkStore.mostParts else { throw FawalyError.invalid("Long work has at most \(LongWorkStore.mostParts) parts.") }
        let all = before.map { BatchPart(brief: "", files: $0.files) } + parts
        // One after the other, parts may build on the same file.
        let scopes = try Self.scopes(all, workspace, shared: work.inOrder)
        let new = try parts.enumerated().map { index, part in
            LongPart(number: before.count + index + 1, title: try Self.title(part.title, part.brief), brief: part.brief, kind: Self.kind(part.kind), files: workspace == nil ? nil : scopes[before.count + index])
        }
        // Something only the user can change is said now, while they are here.
        for kind in Set(new.map(\.kind)) {
            let order = WorkOrder(brief: "", title: "", kind: kind, timeout: work.timeout)
            if case .wait(let wait) = chooseForLongWork(order, state, taken: []), wait.needsUser {
                let worker = try select(nil, kind: kind)
                throw worker.planAllowsLongWork ? FawalyError.invalid(wait.text(arabic: false)) : .invalid(Self.onlyInteractive)
            }
        }
        if existing == nil { try works.create(work, parts: new) } else { try works.append(new, to: work.id) }
        let started = LongWorkHost(configuration: configuration).ensureRunning()
        var report = try self.report(work.id)
        report.nextStep = (started ? "The work is under way" : "The work is saved and starts as soon as the Fawaly app is open")
            + " and goes on without this conversation, also after a limit, a restart or a lost connection. Do not wait for it or poll it. Tell the user it is running, that they may close this chat, and that Fawaly shows its progress. More parts can be added with workId. When the user comes back, call long_work with this workId."
        return report
    }

    func longWork(_ id: UUID?, _ action: LongAction, from number: Int) throws -> LongWorkList {
        guard let client, try WorkshopStore(root: configuration.root).load().team?.primary == client else { throw FawalyError.invalid("Open this team from its configured primary agent.") }
        guard let id else {
            guard action == .status else { throw FawalyError.invalid("Pass the workId this is about.") }
            LongWorkHost(configuration: configuration).keepRunning()
            return LongWorkList(work: try works.recent(limit: 10).map { try report($0.id) })
        }
        guard try works.work(id) != nil else { throw FawalyError.invalid("This long work is no longer saved.") }
        try change(id, action)
        let alive = LongWorkHost(configuration: configuration).keepRunning()
        return LongWorkList(work: [try report(id, page: number, alive: alive)])
    }

    /// What a button in the app and the primary's tool both do.
    func change(_ id: UUID, _ action: LongAction) throws {
        let moved = switch action {
        case .status: true
        case .pause: try works.move(id, from: [.running], to: .paused)
        case .resume: try works.move(id, from: [.paused, .stopped], to: .running)
        case .stop: try works.move(id, from: [.running, .paused], to: .stopped)
        case .retry: try works.retry(id) > 0
        }
        guard moved else { throw FawalyError.invalid("Nothing to \(action.rawValue): this long work is \(try works.work(id)?.state.rawValue ?? "gone").") }
        if action == .retry { try works.move(id, from: [.finished, .stopped], to: .running) }
        if [.resume, .retry].contains(action) { LongWorkHost(configuration: configuration).ensureRunning() }
    }

    /// Records one review for every finished part that has none of its own.
    func reviewLongWork(_ id: UUID, decision: TeamReview.Decision, summary: String, verification: String, score: Int?) throws -> [String: Int] {
        guard try works.work(id) != nil else { throw FawalyError.invalid("This long work is no longer saved.") }
        let log = TeamJobLog(root: configuration.root)
        var reviewed = 0
        for job in try works.parts(id, .done).compactMap(\.job) where try log.get(job).map({ $0.latestReview == nil }) == true {
            _ = try review(id: job, decision: decision, summary: summary, verification: verification, score: score)
            reviewed += 1
        }
        return ["reviewedParts": reviewed]
    }

    /// Long work a new conversation should know about: what is open, and what ended lately.
    func currentLongWork(now: Date = Date()) throws -> [LongWorkReport] {
        try works.recent().filter { $0.finished.map { now.timeIntervalSince($0) < 3 * 86_400 } ?? true }.prefix(5).map { try report($0.id) }
    }

    private func report(_ id: UUID, page number: Int? = nil, alive: Bool = true) throws -> LongWorkReport {
        guard let work = try works.work(id) else { throw FawalyError.invalid("This long work is no longer saved.") }
        var report = LongWorkReport(workId: id, title: work.title, state: work.state, progress: try works.progress(id),
                                    waitingFor: work.waiting?.text(arabic: false), needsUser: work.waiting?.needsUser == true ? true : nil)
        guard let number else { return report }
        let over = try (works.parts(id, .done, from: number, limit: Self.page + 1) + works.parts(id, .failed, from: number, limit: Self.page + 1)).sorted { $0.number < $1.number }
        report.parts = over.prefix(Self.page).map { part in
            let text = part.result ?? ""
            return .init(number: part.number, title: part.title, status: part.status, provider: part.worker?.providerID, jobId: part.job,
                         result: text.count > Self.shortest ? String(text.prefix(Self.shortest)) + "…" : text, changedFiles: part.changedFiles?.isEmpty == false ? part.changedFiles : nil)
        }
        report.nextFrom = over.count > Self.page ? over[Self.page].number : nil
        let progress = report.progress
        report.nextStep = switch work.state {
        case .running: work.waiting?.needsUser == true ? "Tell the user what it waits for."
            : !alive ? "Nothing is being done right now. It was interrupted and starts again within about a minute if this chat or the Fawaly app stays open. If it does not, tell the user to open the Fawaly app." : "It goes on by itself. Tell the user how far it is, and do not poll it."
        case .paused, .stopped: "The user or you \(work.state.rawValue) it. Resume it only if the user wants that."
        case .finished: (progress.failed > 0 ? "\(progress.failed) parts were not finished; their result says why. Fix the cause and call long_work with retry, or tell the user. " : "")
            + "Inspect the finished parts yourself, a sample with the riskiest ones when there are many, then call review with workId, or with a jobId for a single part. Send corrections as new tasks with workId."
        }
        return report
    }
}
