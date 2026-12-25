import Foundation
import SQLite3
import Testing
@testable import FawalyApp

@Test func theWorkLogForgetsOnlyWhatIsBothOldAndNotAmongTheNewest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-history-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let jobs = TeamJobLog(root: root), works = LongWorkStore(root: root), now = Date()
    func days(_ count: Double) -> Date { now.addingTimeInterval(-count * 86_400) }
    for age in [1.0, 100, 101, 102] {
        try jobs.save(TeamJob(primary: .claude, worker: .kimi, title: "\(Int(age))", status: "completed", started: days(age), finished: days(age)))
        let work = LongWork(title: "\(Int(age))", primary: .claude, workspace: nil, timeout: 60, created: days(age))
        try works.create(work, parts: [LongPart(number: 1, title: "Part", brief: "Brief")])
        if age != 101 { try works.move(work.id, from: [.running], to: .finished, now: days(age)) }
    }
    var history = WorkHistory(root: root)
    #expect(try history.trim(now: now) == 0, "few records stay however old they are")
    history.mostJobs = 2
    history.mostLongWork = 1
    let removed = try history.trim(now: now)
    #expect(try jobs.recent().map(\.title) == ["1", "100"])
    #expect(try works.recent().map(\.title) == ["1", "101"], "unfinished long work is never forgotten")
    #expect(removed == 2 + 2 + 2, "two jobs, two long works and their parts")
    let signature = WorkLog(root: root).signature
    #expect(try history.trim(now: now) == 0 && WorkLog(root: root).signature == signature, "nothing is written without a reason")
}

@Test func aLongLogSaysHowMuchItHoldsAndSearchReachesTheOldest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-long-log-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let log = TeamJobLog(root: root), extra = 5, total = TeamActivitySnapshot.mostJobs + extra
    #expect(try log.count() == 0)
    try log.save(TeamJob(primary: .claude, worker: .kimi, title: "0", status: "completed", started: Date(timeIntervalSince1970: 0)))
    // One write for the rest, because a thousand separate ones take seconds.
    try WorkLog(root: root).database { handle in
        let copies = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(total - 1)), old AS (SELECT id, CAST(payload AS TEXT) AS text FROM team_jobs) "
            + "INSERT INTO team_jobs SELECT printf('00000000-0000-4000-8000-%012d', i), i, CAST(replace(replace(text, id, printf('00000000-0000-4000-8000-%012d', i)), '\"title\":\"0\"', '\"title\":\"' || i || '\"') AS BLOB) FROM n, old"
        #expect(sqlite3_exec(handle, copies, nil, nil, nil) == SQLITE_OK)
    }
    let logs = try #require(TeamActivitySnapshot.read(root: root, known: nil).logs)
    #expect(logs.jobs.count == TeamActivitySnapshot.mostJobs && logs.saved == total)
    #expect(!logs.jobs.contains { $0.title == "0" })
    var newest = logs.jobs
    newest[0].result = "Changed since"
    let all = TasksLedgerQuery.joined(newest, try log.load(limit: nil).jobs)
    #expect(all.count == total && all.contains { $0.title == "0" })
    #expect(all.first { $0.id == newest[0].id }?.result == "Changed since", "the copy the window already had is the newer one")
}

/// The app asks for the running jobs every few seconds, also while long work saves thousands of them.
@Test func findingTheRunningJobsDoesNotReadTheWholeHistory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-running-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let log = TeamJobLog(root: root)
    var job = TeamJob(primary: .claude, worker: .kimi, title: "Quoted \"status\":\"running\" in a finished one")
    job.status = "completed"
    job.result = #"{"status":"running"}"#
    try log.save(job)
    let active = TeamJob(primary: .claude, worker: .minimax, title: "Active")
    try log.save(active)
    #expect(try log.running().map(\.id) == [active.id])
    var ended = active
    ended.status = "completed"
    try log.save(ended)
    #expect(try log.running().isEmpty)
    try WorkLog(root: root).database { handle in
        var statement: OpaquePointer?
        let query = "EXPLAIN QUERY PLAN SELECT payload FROM team_jobs WHERE \(TeamJobLog.isRunning) ORDER BY started DESC"
        #expect(sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW && String(cString: sqlite3_column_text(statement, 3)).contains("team_jobs_running"))
    }
}
