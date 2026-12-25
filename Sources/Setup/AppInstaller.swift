import AppKit
import Security

/// The parts of finding, installing and removing copies of the app that need macOS.
enum AppInstaller {
    static func placement() -> AppPlacement {
        guard let running = AppCopy(bundle: Bundle.main.bundleURL) else { return AppPlacement() }
        let found = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: AppCopy.identifier)
        return AppPlacement(running: running, others: found.compactMap { AppCopy(bundle: $0) })
    }

    /// Installs the running copy in Applications. Settings, history and keys live
    /// outside the app, so they stay.
    @MainActor
    static func installRunningCopy(replacing old: AppCopy?, root: URL) async throws -> URL {
        let files = FileManager.default
        var folder = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if !files.isWritableFile(atPath: folder.path) {
            folder = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let destination = old?.url ?? folder.appendingPathComponent("Sudo Interns.app")
        // No task may be running in the copy that is replaced. That copy needs the same
        // lock to agree to quit, so it is only checked here and held once the copy is closed.
        do { withExtendedLifetime(try WorkActivityLease(root: root)) {} }
        if let old { try await quit(old) }
        let lease = try WorkActivityLease(root: root)
        defer { withExtendedLifetime(lease) {} }
        let source = Bundle.main.bundleURL
        try await Task.detached(priority: .userInitiated) {
            try AppPlacement.install(source, at: destination, check: accept, trash: trash)
        }.value
        // macOS may still know the app that was here, and then stops the new one from opening.
        LSRegisterURL(destination as CFURL, true)
        return destination
    }

    /// Moves leftover copies to the Trash, where the user can still get them back.
    @MainActor
    static func remove(_ copies: [AppCopy]) async throws {
        for copy in copies {
            // It may have been replaced since it was found.
            guard AppCopy(bundle: copy.url) == copy else { continue }
            try await quit(copy)
            _ = try trash(copy.url)
        }
    }

    /// Moves the running app to the Trash, with its data if the user wants that, and quits.
    /// Nothing here waits, so the app cannot write its data again in between.
    @MainActor
    static func removeRunningCopy(data: URL?) throws {
        if let data {
            try EngineKeychain.forgetEverything()
            if FileManager.default.fileExists(atPath: data.path) { _ = try trash(data) }
            UserDefaults.standard.removePersistentDomain(forName: AppIdentity.bundle)
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            for folder in ["Caches", "HTTPStorages"] { try? FileManager.default.removeItem(at: library.appendingPathComponent(folder + "/" + AppIdentity.bundle)) }
        }
        _ = try trash(Bundle.main.bundleURL)
        WorkshopLifecycle.allowQuitOnce = true
        NSApp.terminate(nil)
    }

    /// Opens another copy and closes this one.
    @MainActor
    static func open(_ application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        // Both have the same identifier, so macOS would only bring this one forward.
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
        WorkshopLifecycle.allowQuitOnce = true
        NSApp.terminate(nil)
    }

    /// Whether any other copy of the app is open.
    static var othersOpen: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: AppCopy.identifier).contains { $0.processIdentifier != getpid() && !$0.isTerminated }
    }

    @MainActor
    private static func quit(_ copy: AppCopy) async throws {
        func running() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: AppCopy.identifier).filter {
                $0.processIdentifier != getpid() && !$0.isTerminated && $0.bundleURL?.standardizedFileURL == copy.url
            }
        }
        running().forEach { $0.terminate() }
        for _ in 0..<20 where !running().isEmpty { try await Task.sleep(for: .milliseconds(250)) }
        guard running().isEmpty else { throw FawalyError.invalid("The other copy of the app is still open. Close any window it is showing, then quit it.") }
    }

    private static func trash(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    /// The copy must carry the same valid signature as the app the user already chose to
    /// open. Only then is the download mark removed, because macOS otherwise keeps
    /// running the installed app from a temporary place.
    private static func accept(_ bundle: URL) throws {
        var own: SecCode?, ownStatic: SecStaticCode?, requirement: SecRequirement?, copy: SecStaticCode?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
              SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess, let ownStatic,
              SecCodeCopyDesignatedRequirement(ownStatic, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(bundle as CFURL, [], &copy) == errSecSuccess, let copy,
              SecStaticCodeCheckValidity(copy, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw FawalyError.invalid("The app could not be verified. Download it again.")
        }
        let mark = "com.apple.quarantine"
        unmark(bundle, mark)
        let items = FileManager.default.enumerator(at: bundle, includingPropertiesForKeys: nil)
        while let item = items?.nextObject() as? URL { unmark(item, mark) }
    }

    /// macOS refuses to change the marks of a read-only file, even for its owner.
    private static func unmark(_ item: URL, _ mark: String) {
        guard getxattr(item.path, mark, nil, 0, 0, XATTR_NOFOLLOW) >= 0,
              removexattr(item.path, mark, XATTR_NOFOLLOW) != 0, errno == EACCES || errno == EPERM else { return }
        var info = stat()
        guard lstat(item.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, lchmod(item.path, info.st_mode & 0o7777 | S_IWUSR) == 0 else { return }
        removexattr(item.path, mark, XATTR_NOFOLLOW)
        lchmod(item.path, info.st_mode & 0o7777)
    }
}
