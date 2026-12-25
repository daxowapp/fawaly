import Darwin
import Foundation

/// Keeps the tools this app installed itself up to date. A tool the user installed is
/// theirs, and updates in its own way.
struct RuntimeUpdater: Sendable {
    struct Record: Codable, Equatable {
        /// The checksum of the release that is installed. Nil for one installed before it was saved.
        var installed: String?
        /// A release that did not start on this Mac. The old one stays until there is a newer one.
        var refused: String?
        var checked: Date?
    }
    enum Outcome: Equatable, Sendable { case current, updated, refused, busy }
    typealias Fetched = (program: URL, staging: URL, checksum: String)

    let root: URL
    static let agents: [EngineAgent] = [.codex, .claude, .kimi, .gemini]
    private static let interval: TimeInterval = 86_400
    var offer: @Sendable (EngineAgent) async throws -> RuntimeInstaller.Offer
    var fetch: @Sendable (EngineAgent, RuntimeInstaller.Offer) async throws -> Fetched
    var starts: @Sendable (URL, URL) async -> Bool
    /// How long to wait for the tool's current task before leaving it for the next day.
    var patience: Duration = .seconds(900)

    init(root: URL) {
        self.root = root
        offer = { agent in
            let session = RuntimeInstaller.session(unattended: true)
            defer { session.invalidateAndCancel() }
            return try await RuntimeInstaller(root: root).offer(agent, session: session)
        }
        fetch = { try await RuntimeInstaller(root: root).fetch($0, $1, session: RuntimeInstaller.session(unattended: true)) }
        starts = { program, folder in
            // Its own empty home, so that a first start changes nothing of the user's.
            let command = LoginCommand(executable: program, arguments: ["--version"], environment: ["HOME": folder.path, "TMPDIR": folder.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
                .merging(GeminiWorker.environment) { own, _ in own }, directory: folder)
            return (try? await LoginProcess.run(command, timeout: 60))?.exitCode == 0
        }
    }

    private func installed(_ agent: EngineAgent) -> URL { root.appendingPathComponent("runtimes/" + agent.rawValue) }
    private func recordFile(_ agent: EngineAgent) -> URL { root.appendingPathComponent("runtimes/" + agent.rawValue + ".release.json") }
    func record(_ agent: EngineAgent) -> Record { (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: recordFile(agent)))) ?? Record() }
    /// Without this record a release is only downloaded once more than needed.
    func note(_ agent: EngineAgent, _ change: (inout Record) -> Void) {
        var record = record(agent)
        change(&record)
        try? JSONEncoder().encode(record).write(to: recordFile(agent), options: .atomic)
    }

    /// The app's own tools that nobody asked about for a day.
    func due(now: Date = Date()) -> [EngineAgent] {
        Self.agents.filter { agent in
            FileManager.default.fileExists(atPath: installed(agent).path)
                && record(agent).checked.map { !(0..<Self.interval).contains(now.timeIntervalSince($0)) } ?? true
        }
    }

    /// Downloads that a quit or a crash cut off.
    private func removeLeftovers(now: Date = Date()) {
        let runtimes = root.appendingPathComponent("runtimes", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: runtimes, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(".install-") {
            guard let changed = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(changed) > Self.interval else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Replaces the tool between two of its tasks, and only with a release that is signed
    /// by its publisher and starts on this Mac.
    func update(_ agent: EngineAgent) async throws -> Outcome {
        removeLeftovers()
        let target = installed(agent), offer = try await offer(agent), known = record(agent)
        // Saved before the download, so that whatever stops it costs one download a day at most.
        note(agent) { $0.checked = Date() }
        if [known.installed, known.refused].contains(offer.checksum) { return .current }
        let (program, staging, checksum) = try await fetch(agent, offer)
        defer { try? FileManager.default.removeItem(at: staging) }
        guard await starts(program, staging) else {
            note(agent) { $0.refused = checksum }
            return .refused
        }
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: patience)
        while true {
            do {
                let locks = try EngineConfiguration(root: root).lockAssistant(agent)
                defer { locks.forEach { release(lock: $0) } }
                // One step, so there is never a moment without the tool.
                guard rename(program.path, target.path) == 0 else { throw FawalyError.invalid("The service folder could not be prepared.") }
                note(agent) { $0 = Record(installed: checksum, checked: Date()) }
                return .updated
            } catch let error as FawalyError where error.isBusy {
                guard clock.now < deadline else { return .busy }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}
