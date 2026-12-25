import Foundation

struct ClientLauncher {
    let root: URL
    var url: URL { root.appendingPathComponent("launchers/fawaly-team") }
    private static let marker = "#!/bin/sh\n# Fawaly managed MCP launcher v1\n"

    /// The program the launcher starts now.
    private var target: String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.hasPrefix(Self.marker + "exec '"), text.hasSuffix("' \"$@\"\n") else { return nil }
        return String(text.dropFirst(Self.marker.count + 6).dropLast(7)).replacingOccurrences(of: "'\"'\"'", with: "'")
    }

    /// The app that program belongs to.
    var installedApp: URL? {
        guard let target, FileManager.default.isExecutableFile(atPath: target) else { return nil }
        let bundle = URL(fileURLWithPath: target).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" ? bundle : nil
    }

    /// Whether `application` is a second copy, such as a build being tested, while the
    /// installed one still works. It must not take over the team or its saved keys: a key
    /// saved by one copy cannot be read by the other.
    func isSecondCopy(_ application: URL) -> Bool {
        let installed = ["/Applications/", FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/"]
        let path = application.standardizedFileURL.path
        guard let target, target != path, FileManager.default.isExecutableFile(atPath: target) else { return false }
        return !installed.contains(where: path.hasPrefix)
    }

    func refuseSecondCopy(_ application: URL?) throws {
        guard let application, isSecondCopy(application) else { return }
        throw FawalyError.invalid("This is a second copy of the app. Quit it and open the installed one.")
    }

    /// Follows the app when it moves.
    func follow(_ application: URL) throws {
        if !isSecondCopy(application) { try prepare(application: application) }
    }

    func prepare(application: URL) throws {
        let path = application.standardizedFileURL.path
        guard !path.contains("/AppTranslocation/"), !path.hasPrefix("/Volumes/"),
              !path.hasPrefix("/private/var/folders/"), !path.hasPrefix("/tmp/"),
              !path.contains("\n"), !path.contains("\r"),
              FileManager.default.isExecutableFile(atPath: path) else {
            throw FawalyError.invalid("Move Fawaly to Applications and open it there before connecting your team.")
        }
        try Paths.ensurePrivateDirectory(url.deletingLastPathComponent())
        if FileManager.default.fileExists(atPath: url.path) {
            let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            guard info.isSymbolicLink != true, info.isRegularFile == true,
                  try String(contentsOf: url, encoding: .utf8).hasPrefix(Self.marker) else {
                throw FawalyError.invalid("The team launcher was changed outside Fawaly. Review it before reconnecting.")
            }
        }
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        try (Self.marker + "exec " + quoted + " \"$@\"\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}
