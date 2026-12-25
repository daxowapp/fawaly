import Foundation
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
