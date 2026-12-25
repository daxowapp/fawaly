import Darwin
import Foundation

/// A worker's process, written down while it runs. If the app or the Mac's session ends
/// first, the worker can go on changing files with nobody waiting for it. The record lets
/// the next start close it before the same work is handed out again.
struct ProcessRecord: Codable, Equatable, Sendable {
    let pid: Int32
    /// Tells this process apart from a later one that was given the same number.
    let started: Double
    /// Its private temporary folder, which nobody else would delete.
    var folder: String?

    init(_ pid: pid_t, folder: URL? = nil) throws {
        guard let started = Self.start(pid) else { throw FawalyError.invalid("The worker process is already gone.") }
        self.pid = pid
        self.started = started
        self.folder = folder?.path
    }

    static func start(_ pid: pid_t) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    func save(_ file: URL) throws {
        try Paths.ensurePrivateDirectory(file.deletingLastPathComponent())
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    /// Only a folder this app itself makes for a worker is ever deleted.
    private static func isWorkerFolder(_ folder: URL) -> Bool {
        folder.lastPathComponent.hasPrefix("fawaly-worker-")
            && folder.deletingLastPathComponent().resolvingSymlinksInPath().path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    }

    /// Closes the workers that outlived whoever started them, and forgets the rest.
    static func closeLeftovers(in folder: URL) {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            // Every worker leads a process group of its own.
            if let record = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(Self.self, from: $0) }) {
                if start(record.pid) == record.started { kill(-record.pid, SIGKILL) }
                if let folder = record.folder.map({ URL(fileURLWithPath: $0) }), isWorkerFolder(folder) { try? FileManager.default.removeItem(at: folder) }
            }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
