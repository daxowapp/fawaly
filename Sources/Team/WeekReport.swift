import Foundation

/// What the team did in the past week, in numbers the work log can prove.
struct WeekReport: Equatable, Sendable {
    struct Share: Equatable, Sendable { let worker: EngineAgent, tasks: Int }
    var finished = 0
    /// Nobody could finish these.
    var unfinished = 0
    /// Work that moved to another worker, so that it did not stop.
    var takenOver = 0
    /// The primary reviewed these and wanted something different.
    var sentBack = 0
    var reviewed = 0
    /// Who finished how many, the most first.
    var shares: [Share] = []

    static let days = 7.0

    init(_ jobs: [TeamJob] = [], now: Date = Date()) {
        let since = now.addingTimeInterval(-Self.days * 86_400)
        var counts: [EngineAgent: Int] = [:]
        for job in jobs {
            guard let ended = job.finished, ended > since, job.status != "cancelled" else { continue }
            if job.handedTo != nil { takenOver += 1; continue }
            if job.failed == true || ["failed", "interrupted"].contains(job.status) { unfinished += 1; continue }
            finished += 1
            counts[job.worker, default: 0] += 1
            guard let reviews = job.reviews, !reviews.isEmpty else { continue }
            reviewed += 1
            if reviews.contains(where: { $0.decision != .accepted }) { sentBack += 1 }
        }
        shares = counts.map { Share(worker: $0.key, tasks: $0.value) }.sorted { ($0.tasks, $1.worker.rawValue) > ($1.tasks, $0.worker.rawValue) }
    }

    /// Every task of the week, however many long work made. A task runs an hour at most.
    static func read(root: URL, now: Date = Date()) -> WeekReport? {
        let since = now.addingTimeInterval(-(days * 86_400 + 7_200)).timeIntervalSince1970
        return (try? TeamJobLog(root: root).load(limit: nil, "WHERE started > \(since)")).map { WeekReport($0.jobs, now: now) }
    }
}
