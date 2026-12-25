import Darwin
import Foundation

/// What really changed in a project while a worker ran. A worker's own report is
/// only a claim, and one that says "done" may have changed nothing.
struct WorkspaceInventory: Sendable {
    struct Changes: Equatable, Sendable {
        var files: [String] = []
        var total = 0

        init(_ all: [String] = []) { files = Array(all.prefix(WorkspaceInventory.listed)); total = all.count }
    }
    struct Stamp: Codable, Hashable, Sendable {
        let size: Int64, seconds: Int, nanoseconds: Int, mode: UInt16

        init(_ info: stat) {
            size = Int64(info.st_size)
            seconds = Int(info.st_mtimespec.tv_sec)
            nanoseconds = Int(info.st_mtimespec.tv_nsec)
            mode = UInt16(truncatingIfNeeded: info.st_mode)
        }
    }

    /// How many names a result and the saved job carry.
    static let listed = 200
    /// Git's own files are protected separately. Installed packages are not project work.
    private static let skipped: Set<String> = [".git", "node_modules"]
    private(set) var files: [String: Stamp] = [:]
    private(set) var folders: Set<String> = []

    /// Beyond `limit` files, or with an unreadable folder, the result is unknown instead of a guess.
    init?(_ root: URL, limit: Int = 50_000) {
        var folders = [""]
        while let folder = folders.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path + "/" + folder) else { return nil }
            for name in names {
                let path = folder + name
                var info = stat()
                // lstat never follows a link, so nothing outside the project is read.
                guard lstat(root.path + "/" + path, &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if !Self.skipped.contains(name) { folders.append(path + "/"); self.folders.insert(path) }
                } else {
                    files[path] = Stamp(info)
                    if files.count > limit { return nil }
                }
            }
        }
    }

    func changes(since before: Self) -> Changes { Changes(changed(since: before)) }

    func changed(since before: Self) -> [String] { changed(since: before.files) }

    func changed(since before: [String: Stamp]) -> [String] {
        let written = files.filter { before[$0.key] != $0.value }.keys
        let removed = before.keys.filter { files[$0] == nil }
        return (written + removed).sorted()
    }
}
