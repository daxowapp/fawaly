import Foundation
import SQLite3

struct TeamReview: Codable, Equatable, Sendable {
    enum Decision: String, Codable, CaseIterable, Sendable {
        case accepted, changesRequested = "changes_requested", rejected
    }
    let decision: Decision
    let primary: EngineAgent
    let summary: String
    let verification: String
    let score: Int?
    var created = Date()
}

struct TeamJob: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let primary: EngineAgent?
    let worker: EngineAgent
    let title: String
    var status = "running"
    var started = Date()
    var finished: Date?
    var result: String?
    var reviewRequired = false
    var reviews: [TeamReview]?
    /// Project files that changed while the worker ran. Nil when it is not known.
    var changedFiles: [String]?
    /// How many changed in all, because the list is cut.
    var changedFileCount: Int?
    /// The seconds the worker was given. Nil in records from before it was saved.
    var timeout: Int?
    /// The worker itself ended with an error. A project task then still waits for a review,
    /// so its status alone does not say so. Nil in records from before it was saved.
    var failed: Bool?
    /// The kind of work the primary asked for. Nil in records from before it was saved.
    var kind: String?
    /// Interface files among the changed ones. Nil when there are none.
    var interfaceFiles: [String]?
    /// Its place in a request that was split between workers.
    struct Part: Codable, Equatable, Sendable { let batch: UUID, number: Int, of: Int }
    var part: Part?
    /// Who had this task before, and who took it over when this worker could not finish it.
    var takenFrom: EngineAgent?
    var handedTo: EngineAgent?
    /// The user sent it from the app, not through the primary. Nil when the primary did.
    var byUser: Bool?
    var isDesign: Bool { kind == DelegationPolicy.Kind.design.rawValue }

    /// Its worker should have been stopped by now, with time left to list its changes.
    func isStuck(now: Date = Date()) -> Bool {
        status == "running" && now > started.addingTimeInterval(TimeInterval(timeout ?? 3600) + 300)
    }

    var latestReview: TeamReview? { reviews?.last }

    func statusLabel(arabic: Bool) -> String {
        switch status {
        case "running": arabic ? "شغّال" : "Running"
        case "completed": arabic ? "خلصت" : "Completed"
        case "needs_handoff": arabic ? "محتاج مراجعة الأساسي" : "Needs primary review"
        case "cancelled": arabic ? "اتلغت" : "Cancelled"
        case "reviewed": arabic ? "اتراجعت واتقبلت" : "Reviewed and accepted"
        case "changes_requested": arabic ? "محتاجة تعديل" : "Changes requested"
        case "rejected": arabic ? "مرفوضة بعد المراجعة" : "Rejected after review"
        case "handed_over": arabic ? "اتنقلت لـ\(handedTo?.label ?? "واحد تاني")" : "Handed to \(handedTo?.label ?? "another worker")"
        case "interrupted": arabic ? "اتقطعت قبل ما تخلص" : "Interrupted"
        default: arabic ? "ما اكتملتش" : "Failed"
        }
    }
}

struct TeamJobLog: Sendable {
    let root: URL

    func save(_ job: TeamJob) throws {
        let data = try JSONEncoder().encode(job)
        try database { handle in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "INSERT INTO team_jobs(id, started, payload) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw failure }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, job.id.uuidString, -1, transient)
            sqlite3_bind_double(statement, 2, job.started.timeIntervalSince1970)
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32($0.count), transient) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure }
        }
    }

    func recent(limit: Int? = 50) throws -> [TeamJob] { try load(limit: limit).jobs }

    /// The same words in the index and in the query, or SQLite reads every row.
    static let isRunning = "instr(CAST(payload AS TEXT), '\"status\":\"running\"') > 0"

    /// The unfinished jobs, without reading a history that may be long. The app asks every few seconds.
    func running() throws -> [TeamJob] {
        try load(limit: nil, "WHERE " + Self.isRunning).jobs.filter { $0.status == "running" }
    }

    func get(_ id: UUID) throws -> TeamJob? { try load(limit: 1, "WHERE id = '\(id.uuidString)'").jobs.first }

    /// A row this version cannot decode (damaged, or written by a newer
    /// version) is skipped and counted, so it cannot hide the rest of the
    /// history. The limit counts readable jobs, newest first. Nobody can write while rows are
    /// read, so they are only copied then, and decoded once the log is free again.
    func load(limit: Int? = 50, _ filter: String = "") throws -> (jobs: [TeamJob], unreadable: Int) {
        let wanted = limit.map { max(1, $0) }, decoder = JSONDecoder()
        var records: [TeamJob] = [], unreadable = 0, read = 0
        while true {
            let left = wanted.map { $0 - records.count }
            let rows = try payloads(filter, limit: left, after: read)
            read += rows.count
            for row in rows {
                if let job = try? decoder.decode(TeamJob.self, from: row) { records.append(job) } else { unreadable += 1 }
            }
            // Unreadable rows leave room for older ones.
            guard let left, rows.count == left, wanted! > records.count else { return (records, unreadable) }
        }
    }

    private func payloads(_ filter: String, limit: Int?, after offset: Int) throws -> [Data] {
        try database { handle in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT payload FROM team_jobs \(filter) ORDER BY started DESC LIMIT \(limit ?? -1) OFFSET \(offset)", -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw failure }
            defer { sqlite3_finalize(statement) }
            var rows: [Data] = []
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                rows.append(sqlite3_column_blob(statement, 0).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, 0))) } ?? Data())
                result = sqlite3_step(statement)
            }
            guard result == SQLITE_DONE else { throw failure }
            return rows
        }
    }

    func count() throws -> Int {
        try database { handle in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM team_jobs", -1, &statement, nil) == SQLITE_OK else { throw failure }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw failure }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }

    static let failuresInARow = 3

    /// Whether an assistant's latest tasks all failed today, with no answer from it since.
    /// The jobs come newest first.
    static func keepsFailing(_ agent: EngineAgent, _ jobs: [TeamJob], answered: Date?, now: Date = Date()) -> Bool {
        let latest = jobs.lazy.filter { $0.worker == agent && $0.status != "running" }.prefix(failuresInARow)
        guard latest.count == failuresInARow, let last = latest.first?.started, last > now.addingTimeInterval(-86_400) else { return false }
        return latest.allSatisfy { $0.failed ?? ($0.status == "failed") } && (answered ?? .distantPast) < last
    }

    /// Closes jobs whose process ended without saying so, such as after a restart. A
    /// running worker holds its assistant's lock, so a free lock means it is gone. The lock
    /// has room for one job, so of several only the newest can still be under way.
    func recoverInterrupted(_ configuration: EngineConfiguration, now: Date = Date()) {
        // A job is logged moments before its worker takes the lock.
        let settled = now.addingTimeInterval(-60)
        func open() -> [TeamJob] { ((try? running()) ?? []).filter { $0.started < settled } }
        for (_, jobs) in Dictionary(grouping: open(), by: \.worker) {
            guard let newest = jobs.max(by: { $0.started < $1.started }) else { continue }
            for job in jobs where job.id != newest.id && (try? get(job.id))?.status == "running" { interrupt(job) }
        }
        for agent in Set(open().map(\.worker)) {
            guard let locks = try? configuration.lockAssistant(agent) else { continue }
            defer { locks.forEach { release(lock: $0) } }
            // Read again, because it may have finished just before the lock was taken.
            for job in open() where job.worker == agent { interrupt(job) }
        }
        func interrupt(_ job: TeamJob) {
            var job = job
            job.status = "interrupted"
            job.finished = now
            job.result = "The worker ended before it reported back. Review any partial workspace changes."
            job.reviewRequired = true
            if let changes = Checkpoints(root: root).recover(job.id) {
                job.changedFiles = changes.files
                job.changedFileCount = changes.total
            }
            try? save(job)
        }
    }

    func recordReview(id: UUID, review: TeamReview) throws -> TeamJob {
        guard !review.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              review.summary.utf8.count <= 2_048,
              !review.verification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              review.verification.utf8.count <= 12_288,
              review.score.map({ (1...5).contains($0) }) ?? true else {
            throw FawalyError.invalid("Record a review summary, verification evidence, and an optional score from 1 to 5.")
        }
        return try database { handle in
            guard sqlite3_exec(handle, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw failure }
            defer { sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT payload FROM team_jobs WHERE id = ?", -1, &statement, nil) == SQLITE_OK,
                  let statement else { throw failure }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, id.uuidString, -1, transient)
            guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else {
                throw FawalyError.invalid("This worker result is no longer available.")
            }
            var job = try JSONDecoder().decode(TeamJob.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
            guard job.primary == review.primary, job.finished != nil, job.status != "running" else {
                throw FawalyError.invalid("Only the job’s primary can review a finished worker result.")
            }
            if job.latestReview.map({ $0.decision == review.decision && $0.summary == review.summary && $0.verification == review.verification && $0.score == review.score }) != true {
                job.reviews = (job.reviews ?? []) + [review]
            }
            job.status = review.decision == .accepted ? "reviewed" : review.decision.rawValue
            job.reviewRequired = review.decision == .changesRequested
            let payload = try JSONEncoder().encode(job)
            var update: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "UPDATE team_jobs SET payload = ? WHERE id = ?", -1, &update, nil) == SQLITE_OK,
                  let update else { throw failure }
            defer { sqlite3_finalize(update) }
            _ = payload.withUnsafeBytes { sqlite3_bind_blob(update, 1, $0.baseAddress, Int32($0.count), transient) }
            sqlite3_bind_text(update, 2, id.uuidString, -1, transient)
            guard sqlite3_step(update) == SQLITE_DONE, sqlite3_exec(handle, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw failure }
            return job
        }
    }

    private func database<T>(_ action: (OpaquePointer) throws -> T) throws -> T {
        try WorkLog(root: root).database { handle in
            guard sqlite3_exec(handle, "CREATE TABLE IF NOT EXISTS team_jobs(id TEXT PRIMARY KEY, started REAL NOT NULL, payload BLOB NOT NULL); CREATE INDEX IF NOT EXISTS team_jobs_started ON team_jobs(started); CREATE INDEX IF NOT EXISTS team_jobs_running ON team_jobs(started) WHERE \(Self.isRunning)", nil, nil, nil) == SQLITE_OK else { throw failure }
            return try action(handle)
        }
    }

    private var failure: FawalyError { .invalid("Team activity could not be saved or loaded.") }
}

/// What the workshop window shows about team work. It is read away from the
/// main thread, because the history can be long and the window asks for it
/// every few seconds.
struct TeamActivitySnapshot: Sendable {
    /// Long work alone can save thousands of jobs. The window shows the newest.
    static let mostJobs = 1_000
    struct Logs: Sendable {
        let jobs: [TeamJob]
        /// How many are kept, with the ones too old for `jobs`.
        let saved: Int
        let consults: [ConsultRecord]
        let unreadable: Int
        let longWork: [LongWorkStatus]
        /// Set only when the work log did not change while it was being read.
        let signature: WorkLogSignature?
    }
    /// Nil when the work log is unchanged since `known`, or could not be read.
    var logs: Logs?
    var activeComparisons = 0
    var failure: String?

    static func read(root: URL, known: WorkLogSignature?) -> TeamActivitySnapshot {
        var snapshot = TeamActivitySnapshot()
        snapshot.activeComparisons = (try? ComparisonStore(root: root).recent().filter {
            $0.runs.contains { ["running", "waiting"].contains($0.status) }
        }.count) ?? 0
        let before = WorkLog(root: root).signature
        if let known, before == known { return snapshot }
        do {
            let log = TeamJobLog(root: root), jobs = try log.load(limit: mostJobs), saved = try log.count()
            let consults = try ConsultLog(root: root).load(), long = try LongWorkStatus.current(root: root)
            // The two reads use separate connections. A commit between them, or
            // between the first check and the reads, changes the file, so the
            // signature is kept only when it is the same before and after.
            let after = WorkLog(root: root).signature
            snapshot.logs = Logs(jobs: jobs.jobs, saved: saved, consults: consults.records, unreadable: jobs.unreadable + consults.unreadable, longWork: long,
                                 signature: before == after ? after : nil)
        } catch { snapshot.failure = error.localizedDescription }
        return snapshot
    }
}
