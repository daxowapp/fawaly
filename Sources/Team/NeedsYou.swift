import Foundation

/// One thing that waits for the user, wherever in the app it comes from.
enum NeedsYou: Identifiable, Equatable, Sendable {
    /// A worker, a key or a setting only the user can settle.
    case issue(TeamIssue)
    /// Long work that cannot go on, or that ended without some of its parts.
    case longWork(LongWorkStatus)
    /// A task nobody finished, which left changed files behind.
    case halfDone(TeamJob)

    var id: String {
        switch self {
        case .issue(let issue): issue.key
        // The same work can need the user again for something else.
        case .longWork(let status): "long:\(status.id):\(status.work.state.rawValue)"
        case .halfDone(let job): Self.id(ofTask: job.id)
        }
    }

    static func id(ofTask job: UUID) -> String { "task:\(job)" }

    static let days = 3.0

    /// What waits, the team's own problems first. `settled` is what the user has dealt with.
    static func list(issues: [TeamIssue], longWork: [LongWorkStatus], jobs: [TeamJob], settled: [String] = [], now: Date = Date()) -> [NeedsYou] {
        let long = longWork.filter { status in
            switch status.work.state {
            case .running: status.work.waiting?.needsUser == true
            case .finished: status.progress.failed + status.progress.skipped > 0
            case .paused, .stopped: false
            }
        }
        // The parts of long work are tried again by themselves, and are told of together.
        let parts = Set(longWork.map(\.id)), since = now.addingTimeInterval(-days * 86_400)
        let broken = jobs.filter { job in
            guard let finished = job.finished, finished > since, job.failed == true || ["failed", "interrupted"].contains(job.status) else { return false }
            return job.changedFileCount ?? 0 > 0 && job.handedTo == nil && (job.reviews ?? []).isEmpty && !(job.part.map { parts.contains($0.batch) } ?? false)
        }
        return issues.filter(\.needsUser).map(NeedsYou.issue)
            + (long.map(NeedsYou.longWork) + broken.map(NeedsYou.halfDone)).filter { !settled.contains($0.id) }
    }
}

extension TeamIssue {
    /// Something waits until the user settles it. The rest is only worth knowing.
    var needsUser: Bool { problem == .taskStuck || (problem != .assistantPaused && (!advisory || stopsItsAgent)) }
}
