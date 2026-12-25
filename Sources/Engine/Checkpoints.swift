import CryptoKit
import Darwin
import Foundation

/// What a project looked like before and after each worker, so that one task can be taken
/// back. It needs no Git and leaves Git alone. On a Mac's own disk a copy shares its
/// blocks with the original, so it takes almost no space and time.
struct Checkpoints: Sendable {
    /// One file as it was. `saved` is false when there was no room for a copy of it.
    struct Kept: Codable, Equatable, Sendable {
        let stamp: WorkspaceInventory.Stamp
        var saved: Bool
    }
    struct Change: Codable, Equatable, Sendable {
        let path: String
        /// Nil when there was no such file.
        var before: Kept?, after: Kept?
    }
    struct Record: Codable, Equatable, Sendable {
        let job: UUID
        let project: String
        var finished = Date()
        var changes: [Change]
        var newFolders: [String], removedFolders: [String]
        /// When the user took the task back. Nil again after they changed their mind.
        var undone: Date?
        /// The task ended without saying so. What changed until that was found out is in
        /// here too, whoever did it.
        var uncertain: Bool?
    }
    /// What taking a task back, or bringing it back, would do now.
    struct Plan: Equatable, Sendable {
        var ready: [Change] = []
        /// Someone changed these since. They are never overwritten.
        var changedSince: [String] = []
        /// There is no copy of these to go back to.
        var notSaved: [String] = []
        var complete: Bool { changedSince.isEmpty && notSaved.isEmpty }
    }
    /// The project as it was when a worker began, for one that never came back to say so.
    private struct Opened: Codable {
        let project: String
        let owned: [String]?
        let files: [String: WorkspaceInventory.Stamp]
        let folders: Set<String>
        let unsaved: Set<String>
    }

    static let days = 30
    /// Only on a disk that cannot share blocks, where each copy takes real space.
    var largestCopy: Int64 = 50_000_000, mostCopied: Int64 = 1_000_000_000
    let root: URL
    private var folder: URL { root.appendingPathComponent("checkpoints", isDirectory: true) }
    private var copies: URL { folder.appendingPathComponent("copies", isDirectory: true) }
    private func opened(_ job: UUID) -> URL { folder.appendingPathComponent("open/" + job.uuidString) }
    private func record(_ job: UUID) -> URL { folder.appendingPathComponent("tasks/" + job.uuidString) }

    init(root: URL) { self.root = root }

    // MARK: Around a task

    /// A task under way. It keeps what it may need from being tidied away.
    final class Point: Sendable {
        fileprivate let store: Checkpoints, job: UUID, project: URL, before: WorkspaceInventory, unsaved: Set<String>, lock: Int32
        fileprivate init(_ store: Checkpoints, _ job: UUID, _ project: URL, _ before: WorkspaceInventory, _ unsaved: Set<String>, _ lock: Int32) {
            self.store = store; self.job = job; self.project = project; self.before = before; self.unsaved = unsaved; self.lock = lock
        }
        deinit { release(lock: lock) }

        /// A task whose changes could not be kept is still a finished task.
        func finish(_ after: WorkspaceInventory, changed: [String]) {
            try? store.finish(job, project, files: before.files, folders: before.folders, unsaved: unsaved, after, changed)
        }
    }

    /// Saves the project before a worker may touch it. Files that are the same as the last
    /// time are not copied again.
    func begin(_ job: UUID, _ project: URL, _ now: WorkspaceInventory, files owned: [String]? = nil) throws -> Point {
        for name in ["copies", "open", "tasks"] { try Paths.ensurePrivateDirectory(folder.appendingPathComponent(name)) }
        let lock = try hold(LOCK_SH, wait: true)
        let unsaved = keep(now.files, of: project)
        let open = Opened(project: project.path, owned: owned, files: now.files, folders: now.folders, unsaved: unsaved)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do { try encoder.encode(open).write(to: opened(job), options: .atomic) } catch { release(lock: lock); throw error }
        return Point(self, job, project, now, unsaved, lock)
    }

    private func finish(_ job: UUID, _ project: URL, files: [String: WorkspaceInventory.Stamp], folders: Set<String>, unsaved: Set<String>,
                        _ after: WorkspaceInventory, _ changed: [String], uncertain: Bool = false) throws {
        let names = Set(changed), lost = keep(after.files.filter { names.contains($0.key) }, of: project)
        let changes = changed.map { path in
            Change(path: path, before: files[path].map { Kept(stamp: $0, saved: !unsaved.contains(path)) },
                   after: after.files[path].map { Kept(stamp: $0, saved: !lost.contains(path)) })
        }
        // A folder belongs to this task when one of its files does.
        var above: Set<String> = []
        for path in changed {
            var folder = (path as NSString).deletingLastPathComponent
            while !folder.isEmpty, above.insert(folder).inserted { folder = (folder as NSString).deletingLastPathComponent }
        }
        func own(_ folders: Set<String>) -> [String] { folders.intersection(above).sorted() }
        if !changes.isEmpty {
            try write(Record(job: job, project: project.path, changes: changes, newFolders: own(after.folders.subtracting(folders)),
                             removedFolders: own(folders.subtracting(after.folders)), uncertain: uncertain ? true : nil))
        }
        try? FileManager.default.removeItem(at: opened(job))
    }

    /// Finishes the record of a task whose process ended in the middle. Nil when there is none.
    func recover(_ job: UUID) -> WorkspaceInventory.Changes? {
        guard let data = try? Data(contentsOf: opened(job)), let open = try? PropertyListDecoder().decode(Opened.self, from: data),
              let lock = try? hold(LOCK_SH) else { return nil }
        defer { release(lock: lock) }
        let project = URL(fileURLWithPath: open.project)
        guard let after = WorkspaceInventory(project) else { return nil }
        let changed = after.changed(since: open.files).filter { path in open.owned.map { $0.contains { path == $0 || path.hasPrefix($0 + "/") } } ?? true }
        try? finish(job, project, files: open.files, folders: open.folders, unsaved: open.unsaved, after, changed, uncertain: true)
        return .init(changed)
    }

    // MARK: Going back

    func load(_ job: UUID) -> Record? { (try? Data(contentsOf: record(job))).flatMap { try? JSONDecoder().decode(Record.self, from: $0) } }

    private func write(_ value: Record) throws { try JSONEncoder().encode(value).write(to: record(value.job), options: .atomic) }

    /// A copy of a file as it was, to show it. Nil when there is none.
    func copy(_ path: String, _ kept: Kept?, of project: String) -> URL? {
        guard let kept, kept.saved else { return nil }
        let file = copies.appendingPathComponent(Self.key(project, path, kept.stamp))
        var info = stat()
        return lstat(file.path, &info) == 0 ? file : nil
    }

    /// Takes the task back, or brings it back when it was taken back. Changes nothing.
    func plan(_ record: Record) throws -> Plan {
        guard let now = WorkspaceInventory(URL(fileURLWithPath: record.project)) else { throw FawalyError.invalid("The project folder could not be read.") }
        return plan(record, now)
    }

    private func plan(_ record: Record, _ now: WorkspaceInventory) -> Plan {
        var plan = Plan()
        for change in record.changes {
            let from = record.undone == nil ? change.after : change.before, to = record.undone == nil ? change.before : change.after
            let current = now.files[change.path]
            if same(change.path, current, to, record.project) { continue }
            if !same(change.path, current, from, record.project) { plan.changedSince.append(change.path); continue }
            // Without a copy of both, a failure in the middle could not be put right.
            guard [from, to].allSatisfy({ $0 == nil || copy(change.path, $0, of: record.project) != nil }) else { plan.notSaved.append(change.path); continue }
            plan.ready.append(change)
        }
        return plan
    }

    /// A file that was saved again without a change, or put back by this app, has a new time.
    private func same(_ path: String, _ current: WorkspaceInventory.Stamp?, _ kept: Kept?, _ project: String) -> Bool {
        guard let current, let kept else { return current == nil && kept == nil }
        if current == kept.stamp { return true }
        guard current.size == kept.stamp.size, current.mode == kept.stamp.mode, let copy = copy(path, kept, of: project) else { return false }
        return Self.sameContent(project + "/" + path, copy.path, link: current.mode & UInt16(S_IFMT) == UInt16(S_IFLNK))
    }

    /// Takes the task back, or brings it back. Files that changed since stay as they are,
    /// and unless the user agreed to that with `partly`, nothing happens at all.
    @discardableResult
    func turn(_ job: UUID, partly: Bool = false) throws -> Record {
        guard var record = load(job) else { throw FawalyError.invalid("This task can no longer be taken back.") }
        let project = URL(fileURLWithPath: record.project)
        let holder = try EngineConfiguration(root: root).lockProject(project)
        defer { release(lock: holder) }
        let lock = try hold(LOCK_SH)
        defer { release(lock: lock) }
        guard let now = WorkspaceInventory(project) else { throw FawalyError.invalid("The project folder could not be read.") }
        let plan = plan(record, now), back = record.undone == nil
        guard partly || plan.complete else { throw FawalyError.invalid("Some of these files changed after this task.") }
        do { try place(plan.ready, before: back, emptied: back ? record.newFolders : record.removedFolders, in: record.project) }
        catch {
            try? place(plan.ready, before: !back, emptied: back ? record.removedFolders : record.newFolders, in: record.project)
            throw error
        }
        record.undone = back ? Date() : nil
        try write(record)
        return record
    }

    /// What goes comes first, then the folders that are empty now. So a file can take the
    /// place of a folder, or of itself under a name with other capital letters.
    private func place(_ changes: [Change], before: Bool, emptied: [String], in project: String) throws {
        let wanted = changes.map { (path: $0.path, kept: before ? $0.before : $0.after) }
        for item in wanted where item.kept == nil { try place(item.path, nil, in: project) }
        for folder in emptied.sorted(by: >) { rmdir(project + "/" + folder) }
        for item in wanted where item.kept != nil { try place(item.path, item.kept, in: project) }
    }

    /// Puts one file in place in a single step, or removes it.
    private func place(_ path: String, _ kept: Kept?, in project: String) throws {
        let failed = FawalyError.invalid("A project file could not be put back. Everything is as it was.")
        let target = project + "/" + path, parent = (path as NSString).deletingLastPathComponent
        // A folder that became a link could lead out of the project.
        var reached = project
        for name in parent.split(separator: "/") {
            reached += "/" + name
            var info = stat()
            if lstat(reached, &info) != 0 {
                if kept == nil { return }
                guard mkdir(reached, 0o755) == 0 else { throw failed }
            } else if info.st_mode & S_IFMT != S_IFDIR { throw failed }
        }
        guard let kept else {
            guard unlink(target) == 0 || errno == ENOENT else { throw failed }
            return
        }
        guard let copy = copy(path, kept, of: project) else { throw failed }
        let temporary = reached + "/.fawaly-" + UUID().uuidString
        guard Self.duplicate(copy.path, temporary, limit: .max) else { unlink(temporary); throw failed }
        // Build tools compare times, so a file that changed must look changed.
        if kept.stamp.mode & UInt16(S_IFMT) != UInt16(S_IFLNK) { utimes(temporary, nil) }
        guard rename(temporary, target) == 0 else { unlink(temporary); throw failed }
    }

    // MARK: Copies

    private static func key(_ project: String, _ path: String, _ stamp: WorkspaceInventory.Stamp) -> String {
        SHA256.hash(data: Data("\(project)\0\(path)\0\(stamp.size)\0\(stamp.seconds)\0\(stamp.nanoseconds)\0\(stamp.mode)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Copies what is not there yet. Gives back the files that could not be copied.
    private func keep(_ files: [String: WorkspaceInventory.Stamp], of project: URL) -> Set<String> {
        let there = Set((try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? [])
        var lost: Set<String> = [], room = mostCopied
        for (path, stamp) in files {
            let key = Self.key(project.path, path, stamp)
            if there.contains(key) { continue }
            let kind = stamp.mode & UInt16(S_IFMT), temporary = copies.path + "/." + UUID().uuidString
            var info = stat(), shared = false
            guard kind == UInt16(S_IFREG) || kind == UInt16(S_IFLNK),
                  Self.duplicate(project.path + "/" + path, temporary, limit: min(largestCopy, room), shared: &shared),
                  // It may have been written to in the meantime, and is then not that version.
                  lstat(temporary, &info) == 0, WorkspaceInventory.Stamp(info) == stamp, rename(temporary, copies.path + "/" + key) == 0 else {
                unlink(temporary)
                lost.insert(path)
                continue
            }
            if !shared { room -= stamp.size }
        }
        return lost
    }

    private static func duplicate(_ from: String, _ to: String, limit: Int64) -> Bool { var shared = false; return duplicate(from, to, limit: limit, shared: &shared) }

    private static func duplicate(_ from: String, _ to: String, limit: Int64, shared: inout Bool) -> Bool {
        shared = clonefile(from, to, UInt32(CLONE_NOFOLLOW)) == 0
        if !shared {
            var info = stat()
            guard lstat(from, &info) == 0, Int64(info.st_size) <= limit,
                  copyfile(from, to, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_NOFOLLOW | COPYFILE_EXCL)) == 0 else { return false }
        }
        // A locked file would give a copy that can never be removed.
        lchflags(to, 0)
        return true
    }

    private static func sameContent(_ one: String, _ other: String, link: Bool) -> Bool {
        if link { return (try? FileManager.default.destinationOfSymbolicLink(atPath: one)) == (try? FileManager.default.destinationOfSymbolicLink(atPath: other)) }
        guard let one = FileHandle(forReadingAtPath: one), let other = FileHandle(forReadingAtPath: other) else { return false }
        defer { try? one.close(); try? other.close() }
        do {
            while true {
                let first = try one.read(upToCount: 1_048_576) ?? Data(), second = try other.read(upToCount: 1_048_576) ?? Data()
                if first != second { return false }
                if first.isEmpty { return true }
            }
        } catch { return false }
    }

    // MARK: Tidying

    private func hold(_ kind: Int32, wait: Bool = false) throws -> Int32 {
        let fd = open(folder.appendingPathComponent("lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw FawalyError.invalid("The saved project versions could not be opened.") }
        guard flock(fd, wait ? kind : kind | LOCK_NB) == 0 else { close(fd); throw FawalyError.busy("The saved project versions are being tidied. Retry in a moment.") }
        return fd
    }

    /// Forgets tasks older than a month and every copy no task needs. Not while one runs.
    func trim(now: Date = Date()) {
        guard FileManager.default.fileExists(atPath: folder.path), let lock = try? hold(LOCK_EX) else { return }
        defer { release(lock: lock) }
        let files = FileManager.default, oldest = now.addingTimeInterval(-Double(Self.days) * 86_400)
        var needed: Set<String> = []
        for name in (try? files.contentsOfDirectory(atPath: folder.appendingPathComponent("tasks").path)) ?? [] {
            guard let job = UUID(uuidString: name) else { continue }
            guard let record = load(job), max(record.finished, record.undone ?? .distantPast) > oldest else { try? files.removeItem(at: record(job)); continue }
            for change in record.changes { for kept in [change.before, change.after] { if let kept { needed.insert(Self.key(record.project, change.path, kept.stamp)) } } }
        }
        // Whoever opened these is gone, because the lock is free. `recover` may still need them.
        for name in (try? files.contentsOfDirectory(atPath: folder.appendingPathComponent("open").path)) ?? [] {
            let file = folder.appendingPathComponent("open/" + name)
            guard let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed > now.addingTimeInterval(-86_400),
                  let open = (try? Data(contentsOf: file)).flatMap({ try? PropertyListDecoder().decode(Opened.self, from: $0) }) else { try? files.removeItem(at: file); continue }
            for (path, stamp) in open.files { needed.insert(Self.key(open.project, path, stamp)) }
        }
        for name in (try? files.contentsOfDirectory(atPath: copies.path)) ?? [] where !needed.contains(name) { unlink(copies.path + "/" + name) }
    }
}
