import Foundation
import SQLite3

/// Long work saves a record for each part, so the work log would grow for ever. What is
/// recent stays, and so do the newest records however old they are. SQLite uses the freed
/// space again, which is what stops the file from growing.
struct WorkHistory: Sendable {
    let root: URL
    static let days = 90
    var mostJobs = 5_000, mostConsults = 1_000, mostLongWork = 20

    /// The number of records removed. Nothing is written when there is nothing to remove.
    @discardableResult
    func trim(now: Date = Date()) throws -> Int {
        let before = now.addingTimeInterval(-Double(Self.days) * 86_400).timeIntervalSince1970
        // Loading creates the tables a new root does not have yet.
        _ = try (TeamJobLog(root: root).recent(limit: 1), ConsultLog(root: root).recent(limit: 1), LongWorkStore(root: root).recent(limit: 1))
        return try WorkLog(root: root).database { handle in
            let first = sqlite3_total_changes(handle)
            let old = "finished < \(before) AND state IN ('finished', 'stopped') AND id NOT IN (SELECT id FROM long_work ORDER BY created DESC LIMIT \(mostLongWork))"
            guard sqlite3_exec(handle, """
            BEGIN IMMEDIATE;
            DELETE FROM team_jobs WHERE started < \(before) AND id NOT IN (SELECT id FROM team_jobs ORDER BY started DESC LIMIT \(mostJobs));
            DELETE FROM consults WHERE created < \(before) AND status != 'open' AND id NOT IN (SELECT id FROM consults ORDER BY created DESC LIMIT \(mostConsults));
            DELETE FROM long_parts WHERE work IN (SELECT id FROM long_work WHERE \(old));
            DELETE FROM long_work WHERE \(old);
            COMMIT;
            """, nil, nil, nil) == SQLITE_OK else {
                sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
                throw FawalyError.invalid("The work log could not be tidied.")
            }
            return Int(sqlite3_total_changes(handle) - first)
        }
    }
}
