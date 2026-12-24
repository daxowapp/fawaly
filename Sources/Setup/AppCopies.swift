import Foundation

/// One copy of this app on the Mac.
struct AppCopy: Equatable, Sendable {
    static let identifier = AppIdentity.bundle
    let url: URL
    let version: String
    let build: String

    init(url: URL, version: String, build: String) { self.url = url.standardizedFileURL; self.version = version; self.build = build }

    init?(bundle: URL) {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == Self.identifier else { return nil }
        self.init(url: bundle, version: info["CFBundleShortVersionString"] as? String ?? "0", build: info["CFBundleVersion"] as? String ?? "0")
    }

    func isOlder(than other: AppCopy) -> Bool {
        let order = version.compare(other.version, options: .numeric)
        return order == .orderedAscending || (order == .orderedSame && build.compare(other.build, options: .numeric) == .orderedAscending)
    }
}

/// Where this copy of the app runs from, and which other copies are on the Mac.
struct AppPlacement: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case installed
        /// Runs from a download or a disk image. Installing it replaces the older copy, if any.
        case movable(replacing: AppCopy?)
        /// The installed copy is as new as this one, or newer.
        case superseded(by: AppCopy)
    }
    var state = State.installed
    /// Copies that are not newer than this installed one.
    var leftovers: [AppCopy] = []
    private var isBuildProduct = false
    /// A developer's build folders. What is in them is a product of that work, not a copy to tidy up.
    private static let buildFolders = ["/Library/", "/Build/", "/DerivedData/", ".xcarchive/", ".noindex/"]

    /// What keeps one copy on the Mac, done without asking.
    enum Step: Equatable, Sendable { case replace(AppCopy), open(AppCopy), remove([AppCopy]) }
    var step: Step? {
        guard !isBuildProduct else { return nil }
        return switch state {
        // The first install puts an app where there was none, so the user starts that one.
        case .movable(let older): older.map(Step.replace)
        case .superseded(let copy): .open(copy)
        case .installed: leftovers.isEmpty ? nil : .remove(leftovers)
        }
    }

    init() {}

    init(running: AppCopy, others: [AppCopy], home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let folders = ["/Applications/", home.standardizedFileURL.path + "/Applications/"]
        func installed(_ copy: AppCopy) -> Bool { folders.contains(where: copy.url.path.hasPrefix) }
        let others = others.filter { copy in
            copy.url != running.url && !["/.Trash/", "/AppTranslocation/"].contains(where: copy.url.path.contains) && !copy.url.path.hasPrefix("/Volumes/")
        }
        isBuildProduct = Self.buildFolders.contains(where: running.url.path.contains)
        let newest = others.filter(installed).max { $0.isOlder(than: $1) }
        if installed(running) {
            if let newest, running.isOlder(than: newest) { state = .superseded(by: newest) }
            else { leftovers = others.filter { copy in !running.isOlder(than: copy) && !Self.buildFolders.contains(where: copy.url.path.contains) } }
        } else if let newest, !newest.isOlder(than: running) { state = .superseded(by: newest) }
        else { state = .movable(replacing: newest) }
    }

    /// Puts a copy of `source` at `destination`. The app already there goes to the Trash
    /// only once the new one is complete, and comes back if it cannot take its place.
    static func install(_ source: URL, at destination: URL, check: (URL) throws -> Void, trash: (URL) throws -> URL?) throws {
        let files = FileManager.default
        if files.fileExists(atPath: destination.path), AppCopy(bundle: destination) == nil {
            throw FawalyError.invalid("Another app uses this name in Applications. Move it first.")
        }
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".fawaly-install-" + UUID().uuidString)
        defer { try? files.removeItem(at: staged) }
        try files.copyItem(at: source, to: staged)
        try check(staged)
        let old = files.fileExists(atPath: destination.path) ? try trash(destination) : nil
        do { try files.moveItem(at: staged, to: destination) }
        catch {
            if let old { try? files.moveItem(at: old, to: destination) }
            throw error
        }
    }
}
