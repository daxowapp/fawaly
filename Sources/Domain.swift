import Foundation
import SQLite3

public enum Rater: String, Codable, Sendable, CaseIterable {
    case claude, codex, kimi, gemini, human
    case zai, minimax, deepseek, geminiAPI, openrouter, anthropicAPI, openAIAPI, ollama, lmstudio
    case cursor, copilot, devin, zed, otherTool = "other"
}

public enum AdvisorMode: String, Codable, Sendable, CaseIterable {
    case off, onRequest = "on_request", important
}

public struct AdvisorSeat: Codable, Equatable, Sendable {
    var provider: String
    var model: String
    var enabled = true
}

public struct AdvisorSettings: Codable, Equatable, Sendable {
    static let rounds = 1...5
    static let minutes = 1...10
    var mode: AdvisorMode = .onRequest
    var maxRounds = 3
    var timeoutMinutes = 2
    var seats = [AdvisorSeat(provider: "local-preview", model: "checklist")]
}

enum Billing: Equatable {
    case local, subscription, metered
}

struct Provider {
    let name: String
    let models: [String]
    let billing: Billing
}

enum OfficialClient: String {
    case codex
}

enum FawalyError: LocalizedError {
    case invalid(String)
    /// Someone else is using what this needs. The same request can work a moment later.
    case busy(String)

    var isBusy: Bool { if case .busy = self { true } else { false } }
    var errorDescription: String? {
        switch self {
        case .invalid(let message), .busy(let message): message
        }
    }
}

/// What macOS and the Keychain know this app by. A development build is an app of its
/// own, so it never reaches the settings, keys or connections of the installed one.
enum AppIdentity {
    /// Set in one place, the project's settings.
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    static let released = "com.daxow.fawaly.rebuilt"
    #if DEBUG
    static let bundle = "com.daxow.fawaly.dev"
    static let folder = "Fawaly Dev"
    #else
    static let bundle = released
    static let folder = "Fawaly Rebuilt"
    #endif
}

enum Paths {
    static func officialSignIn(_ client: OfficialClient, root: URL) -> URL {
        root.appendingPathComponent("official", isDirectory: true)
            .appendingPathComponent(client.rawValue, isDirectory: true)
    }

    static func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    }

    static func rebuiltRoot() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppIdentity.folder, isDirectory: true)
    }
}

struct WorkLog {
    let root: URL

    func database<T>(_ action: (OpaquePointer) throws -> T) throws -> T {
        try Paths.ensurePrivateDirectory(root)
        let path = root.appendingPathComponent("worklog.sqlite").path
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard status == SQLITE_OK, let handle else {
            throw FawalyError.invalid("The local work log could not be opened.")
        }
        // Dozens of workers may write at once, on a Mac that slows everything down while nobody
        // looks. The window itself never waits that long.
        sqlite3_busy_timeout(handle, Thread.isMainThread ? 3_000 : 30_000)
        do { return try action(handle) } catch {
            // The messages say what was lost, and only the code says why.
            let code = sqlite3_extended_errcode(handle)
            if ![SQLITE_OK, SQLITE_ROW, SQLITE_DONE].contains(code) { NSLog("Work log: SQLite error %d, system error %d", code, sqlite3_system_errno(handle)) }
            throw error
        }
    }

    /// Identity, size and modification time of the database file. Every commit
    /// rewrites part of the file, so an equal value before and after a read
    /// means nothing was committed in between.
    var signature: WorkLogSignature? {
        var info = stat()
        guard stat(root.appendingPathComponent("worklog.sqlite").path, &info) == 0 else { return nil }
        return WorkLogSignature(file: UInt64(info.st_ino), size: Int64(info.st_size),
                                seconds: Int(info.st_mtimespec.tv_sec), nanoseconds: Int(info.st_mtimespec.tv_nsec))
    }
}

struct WorkLogSignature: Equatable, Sendable {
    let file: UInt64
    let size: Int64
    let seconds: Int
    let nanoseconds: Int
}

struct WorkItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let details: String
    let created: Date
    var completed: Date?
    var result: String?

    init(title: String, details: String, created: Date = Date()) {
        id = UUID()
        self.title = title
        self.details = details
        self.created = created
    }
}

struct WorkshopState: Codable, Equatable {
    /// Of the file's format. Nil in files from before it was saved.
    var version: Int? = WorkshopStore.version
    var arabic = false
    var advisors = AdvisorSettings()
    var work: [WorkItem] = []
    var provider: EndpointSettings?
    var onboardingVersion: Int?
    var team: TeamSettings?
    var projectDirectory: URL?
    var kimiRegion: KimiRegion?
    var preferences: WorkshopPreferences?
    var workerModels: [String: String]?
    var delegationPolicy: DelegationPolicy?
    /// Lets Claude Code edit approved projects without delegating first. Nil means no.
    var allowDirectEdits: Bool?
    /// Whether workers billed per use may take tasks. Nil until the user decides,
    /// and until then they take none.
    var allowPaidWorkers: Bool?
    /// Advice from the setup check the user chose to leave for later.
    var postponedAdvice: [String]?
    /// The user works in the primary's desktop app, which has a sign-in of its own.
    var usesDesktopPrimary: Bool?
    /// When each assistant last answered a connection test.
    var testedAssistants: [String: Date]?
    /// What the user has dealt with, so that it is not asked about again.
    var settled: [String]?
}

/// The user's settings. The file before each day's first change is kept, so a damaged file
/// or a bad update costs at most the latest changes.
struct WorkshopStore {
    let root: URL
    static let version = 1
    private static let copies = 10
    private var file: URL { root.appendingPathComponent("workshop.json") }
    private var backups: URL { root.appendingPathComponent("settings-backups") }

    /// Reads the settings, and the newest good copy when the file itself is damaged. It
    /// changes nothing, because the team's own processes read them at any time.
    func load() throws -> WorkshopState {
        do { return try read(file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return WorkshopState() }
        catch let error as DecodingError {
            if let version = (try? JSONDecoder().decode(Version.self, from: Data(contentsOf: file)))?.version, version > Self.version {
                throw FawalyError.invalid("Your settings were saved by a newer version of the app. Update the app to open them.")
            }
            guard let copy = newestGoodCopy() else { throw error }
            return copy.state
        }
    }

    func save(_ state: WorkshopState) throws {
        try Paths.ensurePrivateDirectory(root)
        // Settings are worth more than their copy, so a full or odd backup folder stops nothing.
        try? keepCopy()
        var state = state
        state.version = Self.version
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: file, options: .atomic)
    }

    /// Puts the newest good copy in place of a damaged file, which is kept beside it.
    /// Returns when the copy was made, or nil if nothing had to be repaired.
    func repair(now: Date = Date()) throws -> Date? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do { _ = try read(file); return nil }
        catch is DecodingError {
            _ = try load()
            guard let copy = newestGoodCopy() else { return nil }
            let damaged = backups.appendingPathComponent("damaged-" + Self.stamp(now) + ".json")
            try? FileManager.default.removeItem(at: damaged)
            try FileManager.default.moveItem(at: file, to: damaged)
            try FileManager.default.copyItem(at: copy.file, to: file)
            return copy.made
        }
    }

    private struct Version: Decodable { let version: Int? }

    private func read(_ file: URL) throws -> WorkshopState { try JSONDecoder().decode(WorkshopState.self, from: Data(contentsOf: file)) }

    private func copyFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("workshop-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func newestGoodCopy() -> (file: URL, state: WorkshopState, made: Date)? {
        copyFiles().lazy.compactMap { file in
            (try? read(file)).map { (file, $0, Self.date(file) ?? .distantPast) }
        }.first
    }

    /// Two kinds of copies: the file as it was before the latest change, and one for each
    /// of the last days on which something changed.
    private func keepCopy(now: Date = Date()) throws {
        guard let bytes = try? Data(contentsOf: file), (try? JSONDecoder().decode(WorkshopState.self, from: bytes)) != nil else { return }
        try Paths.ensurePrivateDirectory(backups)
        let files = copyFiles()
        // The first copy of a day stays. The later ones of that day replace each other.
        let today = files.filter { Self.stamp(now).prefix(8) == $0.lastPathComponent.dropFirst("workshop-".count).prefix(8) }
        try bytes.write(to: backups.appendingPathComponent("workshop-" + Self.stamp(now) + ".json"), options: .atomic)
        for old in today.dropLast() + files.dropFirst(Self.copies) where old != today.last { try? FileManager.default.removeItem(at: old) }
    }

    private static let stamps: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return format
    }()
    private static func stamp(_ date: Date) -> String { stamps.string(from: date) }
    private static func date(_ file: URL) -> Date? { stamps.date(from: String(file.deletingPathExtension().lastPathComponent.dropFirst("workshop-".count))) }
}
