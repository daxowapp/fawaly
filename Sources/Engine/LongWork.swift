import Foundation
import SQLite3

/// Work that does not end with the conversation that asked for it. It is saved part by
/// part, so closing the client, the app or the Mac costs at most the parts under way.
struct LongWork: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case running, paused, stopped, finished }

    var id = UUID()
    let title: String
    let primary: EngineAgent
    let workspace: String?
    /// Goes before every part, so thousands of parts need not repeat it.
    var instructions = ""
    var timeout: Int
    var inOrder = false
    var created = Date()
    /// These three are columns of their own, because the user changes them while it runs.
    var state = State.running
    var finished: Date?
    /// Why nothing is being done right now, if that is so.
    var waiting: LongWait?
}

/// What long work is waiting for while no part of it is under way.
struct LongWait: Codable, Equatable, Sendable {
    enum Reason: String, Codable, Sendable {
        /// Every worker that could go on has reached a limit.
        case limits
        case busy
        /// The parts that are left were tried by everyone and get another try later.
        case retry
        case offline
        /// Another task, or older long work, has the project.
        case project
        /// The user no longer lets workers change the project.
        case access
        /// No worker is connected and allowed, which only the user can change.
        case workers
    }
    var reason: Reason
    var until: Date?
    var needsUser: Bool { reason == .access || reason == .workers }

    func text(arabic: Bool) -> String {
        let time = until.map { Calendar.current.isDateInToday($0) ? WorkshopCopy.clock($0, arabic: arabic) : WorkshopCopy.time($0, arabic: arabic, year: false) }
        switch reason {
        case .limits: return arabic ? "كل اللي يقدر يكمّل وصل لحده. الشغل هيكمّل لوحده" + (time.map { " حوالي \($0)" } ?? "") + "." : "Everyone who could go on has reached a limit. Work goes on by itself" + (time.map { " around \($0)" } ?? "") + "."
        case .busy: return arabic ? "الفواعليه مشغولين في مهام تانية." : "The workers are busy with other tasks."
        case .retry: return arabic ? "الباقي ما خلصش من أول مرة وهيتجرّب تاني" + (time.map { " \($0)" } ?? "") + "." : "What is left did not work out and is tried again" + (time.map { " at \($0)" } ?? " later") + "."
        case .offline: return arabic ? "مفيش إنترنت. الشغل هيكمّل أول ما يرجع." : "There is no internet. Work goes on when it is back."
        case .project: return arabic ? "فيه شغل تاني ماسك المشروع دلوقتي." : "Other work has the project right now."
        case .access: return arabic ? "محتاجك: اسمح للفواعليه يعدّلوا في فولدر المشروع." : "Needs you: allow the workers to change the project folder."
        case .workers: return arabic ? "محتاجك: مفيش حد من الفريق متوصل ومسموح له يكمّل." : "Needs you: no worker is connected and allowed to go on."
        }
    }
}

struct LongPart: Codable, Equatable, Sendable {
    enum Status: String, Codable, CaseIterable, Sendable {
        case waiting, running, done
        /// Every worker had it several times and none finished it.
        case failed
        /// The user stopped its worker.
        case skipped
    }
    let number: Int
    let title: String
    let brief: String
    var kind: String?
    var files: [String]?
    var status = Status.waiting
    /// It was under way when everything was closed.
    var interrupted: Bool?
    /// How many times the whole team had it without finishing it.
    var rounds = 0
    var retryAt: Date?
    var tried: [EngineAgent] = []
    var handovers: [Handover] = []
    var touched: [String] = []
    var worker: EngineAgent?
    var job: UUID?
    var result: String?
    var changedFiles: [String]?
    /// When a worker first had it, which tells what was written before an interruption.
    var started: Date?
    var finished: Date?
}

struct LongWorkProgress: Codable, Equatable, Sendable {
    var total = 0, done = 0, running = 0, waiting = 0, failed = 0, skipped = 0
    /// An estimate from how fast the latest parts were finished. Nil while there is none.
    var secondsLeft: Int?
    var fraction: Double { total == 0 ? 0 : Double(done + skipped) / Double(total) }
}

/// Long work in the same database as the team's jobs. The runner writes the parts, and
/// the app and the primary change only the state.
struct LongWorkStore: Sendable {
    let root: URL
    static let mostParts = 10_000

    func create(_ work: LongWork, parts: [LongPart]) throws {
        try transaction { handle in
            try Self.run(handle, "INSERT INTO long_work(id, created, state, payload) VALUES (?, ?, ?, ?)",
                         [.text(work.id.uuidString), .real(work.created.timeIntervalSince1970), .text(work.state.rawValue), .blob(JSONEncoder().encode(work))])
            for part in parts { try Self.write(part, of: work.id, handle) }
        }
    }

    /// Adds parts to work that exists, and sets it going again if it was finished.
    func append(_ parts: [LongPart], to id: UUID) throws {
        try transaction { handle in
            for part in parts { try Self.write(part, of: id, handle) }
            try Self.run(handle, "UPDATE long_work SET state = 'running', finished = NULL WHERE id = ? AND state = 'finished'", [.text(id.uuidString)])
        }
    }

    func work(_ id: UUID) throws -> LongWork? { try works("WHERE id = ?", [.text(id.uuidString)]).first }
    /// Newest first.
    func recent(limit: Int = 20) throws -> [LongWork] { try works("ORDER BY created DESC LIMIT ?", [.integer(limit)]) }
    /// What the runner has to do, oldest first.
    func open() throws -> [LongWork] { try works("WHERE state = 'running' ORDER BY created", []) }

    /// Changes the state only from one of `states`, so a late click cannot undo what happened meanwhile.
    @discardableResult
    func move(_ id: UUID, from states: [LongWork.State], to state: LongWork.State, now: Date = Date()) throws -> Bool {
        let names = states.map { "'\($0.rawValue)'" }.joined(separator: ", ")
        let over = [.finished, .stopped].contains(state)
        return try transaction { handle in
            try Self.run(handle, "UPDATE long_work SET state = ?, finished = ?, waiting = NULL WHERE id = ? AND state IN (\(names))",
                         [.text(state.rawValue), over ? .real(now.timeIntervalSince1970) : .null, .text(id.uuidString)])
            return sqlite3_changes(handle) > 0
        }
    }

    func note(_ id: UUID, waiting: LongWait?) throws {
        let text = try waiting.map { Value.text(String(decoding: try JSONEncoder().encode($0), as: UTF8.self)) }
        try transaction { try Self.run($0, "UPDATE long_work SET waiting = ? WHERE id = ?", [text ?? .null, .text(id.uuidString)]) }
    }

    func parts(_ id: UUID, _ status: LongPart.Status? = nil, from number: Int = 1, limit: Int = mostParts) throws -> [LongPart] {
        try read { handle in
            try Self.rows(handle, "SELECT payload FROM long_parts WHERE work = ? AND number >= ?" + (status.map { " AND status = '\($0.rawValue)'" } ?? "") + " ORDER BY number LIMIT ?",
                          [.text(id.uuidString), .integer(number), .integer(limit)]) { try JSONDecoder().decode(LongPart.self, from: Self.data($0, 0)) }
        }
    }

    func save(_ part: LongPart, of id: UUID) throws { try transaction { try Self.write(part, of: id, $0) } }

    func progress(_ id: UUID, now: Date = Date()) throws -> LongWorkProgress {
        try read { handle in
            var progress = LongWorkProgress()
            for (status, count) in try Self.rows(handle, "SELECT status, COUNT(*) FROM long_parts WHERE work = ? GROUP BY status", [.text(id.uuidString)],
                                                 { (String(cString: sqlite3_column_text($0, 0)), Int(sqlite3_column_int64($0, 1))) }) {
                progress.total += count
                switch LongPart.Status(rawValue: status) {
                case .done: progress.done = count
                case .running: progress.running = count
                case .failed: progress.failed = count
                case .skipped: progress.skipped = count
                case .waiting, nil: progress.waiting += count
                }
            }
            let latest = try Self.rows(handle, "SELECT finished FROM long_parts WHERE work = ? AND status = 'done' ORDER BY finished DESC LIMIT 20", [.text(id.uuidString)]) { sqlite3_column_double($0, 0) }
            let left = progress.waiting + progress.running
            // A pause or a night's sleep in between would make the estimate absurd.
            if left > 0, latest.count > 2, let first = latest.last, let last = latest.first, last > first, now.timeIntervalSince1970 - last < 3_600 {
                progress.secondsLeft = Int((last - first) / Double(latest.count - 1) * Double(left))
            }
            return progress
        }
    }

    /// Parts that were under way when the last runner ended go back in line. Only the
    /// one runner may call this, because nothing else can tell that they are not running.
    func recover() throws {
        for work in try works("WHERE id IN (SELECT work FROM long_parts WHERE status = 'running')", []) {
            for var part in try parts(work.id, .running) {
                part.status = .waiting
                part.interrupted = true
                try save(part, of: work.id)
            }
        }
        let log = TeamJobLog(root: root), ids = Set(try recent(limit: 200).map(\.id))
        for var job in try log.running() where job.part.map({ ids.contains($0.batch) }) == true {
            job.status = "interrupted"
            job.finished = Date()
            job.result = "The app or the Mac was closed while this part was under way. The part starts again by itself."
            if let changes = Checkpoints(root: root).recover(job.id) {
                job.changedFiles = changes.files
                job.changedFileCount = changes.total
            }
            try log.save(job)
        }
    }

    /// Gives the parts nobody could finish, and the skipped ones, to the team again.
    func retry(_ id: UUID) throws -> Int {
        let again = try parts(id, .failed) + parts(id, .skipped)
        for var part in again {
            part.status = .waiting
            part.rounds = 0
            part.retryAt = nil
            part.tried = []
            part.handovers = []
            try save(part, of: id)
        }
        return again.count
    }

    // MARK: Database

    private enum Value { case text(String), integer(Int), real(Double), blob(Data), null }

    private static func write(_ part: LongPart, of id: UUID, _ handle: OpaquePointer) throws {
        try run(handle, "INSERT INTO long_parts(work, number, status, finished, payload) VALUES (?, ?, ?, ?, ?) ON CONFLICT(work, number) DO UPDATE SET status = excluded.status, finished = excluded.finished, payload = excluded.payload",
                [.text(id.uuidString), .integer(part.number), .text(part.status.rawValue), part.finished.map { .real($0.timeIntervalSince1970) } ?? .null, .blob(JSONEncoder().encode(part))])
    }

    private func works(_ rest: String, _ values: [Value]) throws -> [LongWork] {
        try read { handle in
            try Self.rows(handle, "SELECT payload, state, finished, waiting FROM long_work " + rest, values) { row in
                var work = try JSONDecoder().decode(LongWork.self, from: Self.data(row, 0))
                work.state = LongWork.State(rawValue: String(cString: sqlite3_column_text(row, 1))) ?? .paused
                work.finished = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 2))
                work.waiting = sqlite3_column_text(row, 3).flatMap { try? JSONDecoder().decode(LongWait.self, from: Data(String(cString: $0).utf8)) }
                return work
            }
        }
    }

    private func read<T>(_ action: (OpaquePointer) throws -> T) throws -> T {
        try WorkLog(root: root).database { handle in
            guard sqlite3_exec(handle, """
            CREATE TABLE IF NOT EXISTS long_work(id TEXT PRIMARY KEY, created REAL NOT NULL, state TEXT NOT NULL, finished REAL, waiting TEXT, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS long_parts(work TEXT NOT NULL, number INTEGER NOT NULL, status TEXT NOT NULL, finished REAL, payload BLOB NOT NULL, PRIMARY KEY(work, number));
            CREATE INDEX IF NOT EXISTS long_parts_status ON long_parts(work, status, finished);
            """, nil, nil, nil) == SQLITE_OK else { throw Self.failure }
            return try action(handle)
        }
    }

    private func transaction<T>(_ action: (OpaquePointer) throws -> T) throws -> T {
        try read { handle in
            guard sqlite3_exec(handle, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw Self.failure }
            do {
                let value = try action(handle)
                guard sqlite3_exec(handle, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw Self.failure }
                return value
            } catch {
                sqlite3_exec(handle, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
    }

    private static func run(_ handle: OpaquePointer, _ sql: String, _ values: [Value]) throws { _ = try rows(handle, sql, values) { _ in } }

    private static func rows<T>(_ handle: OpaquePointer, _ sql: String, _ values: [Value], _ read: (OpaquePointer) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let place = Int32(index + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, place, text, -1, transient)
            case .integer(let number): sqlite3_bind_int64(statement, place, Int64(number))
            case .real(let number): sqlite3_bind_double(statement, place, number)
            case .blob(let data): _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, place, $0.baseAddress, Int32($0.count), transient) }
            case .null: sqlite3_bind_null(statement, place)
            }
        }
        var found: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: found.append(try read(statement))
            case SQLITE_DONE: return found
            default: throw failure
            }
        }
    }

    private static func data(_ row: OpaquePointer, _ column: Int32) -> Data {
        sqlite3_column_blob(row, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(row, column))) } ?? Data()
    }

    private static var failure: FawalyError { .invalid("Long work could not be saved or loaded.") }
}

/// Long work as the user sees it.
struct LongWorkStatus: Identifiable, Equatable, Sendable {
    let work: LongWork
    let progress: LongWorkProgress
    var id: UUID { work.id }

    /// What is open, and what ended in the last day.
    static func current(root: URL, now: Date = Date()) throws -> [LongWorkStatus] {
        let store = LongWorkStore(root: root)
        return try store.recent().filter { $0.finished.map { now.timeIntervalSince($0) < 86_400 } ?? true }
            .map { LongWorkStatus(work: $0, progress: try store.progress($0.id, now: now)) }
    }

    func label(arabic: Bool) -> String {
        switch work.state {
        case .running: work.waiting == nil ? (arabic ? "شغّال" : "Running") : work.waiting?.needsUser == true ? (arabic ? "محتاجك" : "Needs you") : (arabic ? "مستني" : "Waiting")
        case .paused: arabic ? "واقف مؤقتًا" : "Paused"
        case .stopped: arabic ? "اتوقف" : "Stopped"
        case .finished: progress.failed > 0 ? (arabic ? "خلص وناقصه حاجات" : "Ended with gaps") : (arabic ? "خلص" : "Finished")
        }
    }

    func summary(arabic: Bool) -> String {
        var parts = [arabic ? "خلص \(progress.done) من \(progress.total)" : "\(progress.done) of \(progress.total) done"]
        if progress.running > 0 { parts.append(arabic ? Self.people(progress.running, "شغّال", "شغالين") + " دلوقتي" : "\(progress.running) under way") }
        if progress.failed > 0 { parts.append(arabic ? Self.people(progress.failed, "ما نفعش", "ما نفعوش") : "\(progress.failed) did not work out") }
        if progress.skipped > 0 { parts.append(arabic ? Self.people(progress.skipped, "اتوقف", "اتوقفوا") : "\(progress.skipped) stopped") }
        if work.state == .running, work.waiting == nil, let seconds = progress.secondsLeft, seconds >= 60 {
            let time = Self.duration(seconds, arabic: arabic)
            parts.append(arabic ? "فاضل حوالي \(time)" : "about \(time) left")
        }
        return parts.joined(separator: " · ")
    }

    private static func people(_ count: Int, _ one: String, _ many: String) -> String {
        switch count { case 1: "واحد " + one; case 2: "اتنين " + many; default: "\(count) " + many }
    }

    private static func duration(_ seconds: Int, arabic: Bool) -> String {
        let minutes = seconds / 60, hours = Int((Double(seconds) / 3_600).rounded()), days = Int((Double(seconds) / 86_400).rounded())
        if minutes < 90 { return arabic ? counted(minutes, "دقيقة", "دقيقتين", "دقايق") : "\(minutes) min" }
        if hours < 48 { return arabic ? counted(hours, "ساعة", "ساعتين", "ساعات") : "\(hours) hours" }
        return arabic ? counted(days, "يوم", "يومين", "أيام") : "\(days) days"
    }

    /// Arabic has a form for one, for two, for three to ten and for more.
    private static func counted(_ count: Int, _ one: String, _ two: String, _ few: String) -> String {
        switch count {
        case 1: one
        case 2: two
        case 3...10: "\(count) \(few)"
        default: "\(count) \(one)"
        }
    }
}
