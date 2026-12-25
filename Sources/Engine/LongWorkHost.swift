import Darwin
import Foundation

/// Starts the process that does long work, when there is some and nobody does it. The
/// primary's connection asks for it when it opens and when it saves work, and the open app
/// every few seconds, which also covers a crash and a restarted Mac.
struct LongWorkHost: Sendable {
    let configuration: EngineConfiguration
    /// A runner that cannot start must not be started again and again.
    private static let patience: TimeInterval = 60
    private var lastStart: URL { configuration.root.appendingPathComponent("long-work.started") }

    /// Whether the saved work has, or now gets, someone who does it.
    @discardableResult
    func ensureRunning(now: Date = Date()) -> Bool {
        guard let open = try? LongWorkStore(root: configuration.root).open(), !open.isEmpty else { return false }
        guard let lock = try? configuration.lockLongWork() else { return true }
        release(lock: lock)
        if let last = try? lastStart.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           (0..<Self.patience).contains(now.timeIntervalSince(last)) { return false }
        let launcher = ClientLauncher(root: configuration.root).url
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else { return false }
        try? Data().write(to: lastStart, options: .atomic)
        return Self.start(launcher.path, ["work"])
    }

    /// Asks once more when a runner that just broke down has to wait its turn, for callers
    /// that nobody calls again.
    @discardableResult
    func keepRunning() -> Bool {
        if ensureRunning() { return true }
        guard let open = try? LongWorkStore(root: configuration.root).open(), !open.isEmpty else { return false }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(Self.patience + 1))
            ensureRunning()
        }
        return false
    }

    /// The runner ended as it should, so the next one may start at once.
    func forgetStart() { try? FileManager.default.removeItem(at: lastStart) }

    /// In a session of its own, so that it outlives whoever started it, and with none of
    /// their open files.
    private static func start(_ program: String, _ arguments: [String]) -> Bool {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return false }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return false }
        defer { posix_spawnattr_destroy(&attributes) }
        for (target, mode) in [(STDIN_FILENO, O_RDONLY), (STDOUT_FILENO, O_WRONLY), (STDERR_FILENO, O_WRONLY)] {
            guard posix_spawn_file_actions_addopen(&actions, target, "/dev/null", mode, 0) == 0 else { return false }
        }
        guard posix_spawn_file_actions_addchdir_np(&actions, "/") == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { return false }
        // The client's own variables, such as its keys, are none of the runner's business.
        let own = ProcessInfo.processInfo.environment
        let environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                           "USER": own["USER"], "LOGNAME": own["LOGNAME"], "TMPDIR": own["TMPDIR"]].compactMapValues { $0 }
        var argv = ([program] + arguments).map { strdup($0) } + [nil], envp = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, program, &actions, &attributes, &argv, &envp) == 0 else { return false }
        let child = pid
        Thread.detachNewThread { var status: Int32 = 0; while waitpid(child, &status, 0) == -1 && errno == EINTR {} }
        return true
    }
}
