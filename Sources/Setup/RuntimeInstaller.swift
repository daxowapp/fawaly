import CryptoKit
import Foundation

struct RuntimeInstaller: Sendable {
    let root: URL

    #if arch(arm64)
    static let codexPlatform = "aarch64-apple-darwin"
    static let claudePlatform = "darwin-arm64"
    static let geminiPlatform = "darwin_arm64"
    #else
    static let codexPlatform = "x86_64-apple-darwin"
    static let claudePlatform = "darwin-x64"
    static let geminiPlatform = "darwin_amd64"
    #endif

    private struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
        let size: Int
    }
    private struct Release: Decodable {
        let assets: [Asset]
        var draft: Bool?
        var prerelease: Bool?
    }
    private struct ClaudeManifest: Decodable {
        struct Platform: Decodable {
            let checksum: String
            let size: Int
        }
        let platforms: [String: Platform]
    }

    /// What Google's own install script reads.
    struct GeminiManifest: Decodable {
        let url: URL
        let sha512: String
        static let host = "antigravity-cli-auto-updater-974169037036.us-central1.run.app"
        var official: Bool {
            url.scheme == "https" && url.host == "storage.googleapis.com" && url.path.hasPrefix("/antigravity-public/antigravity-cli/")
                && url.path.hasSuffix(".tar.gz") && url.query == nil && sha512.range(of: "^[a-f0-9]{128}$", options: .regularExpression) != nil
        }
    }

    private final class DownloadGuard: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > 400_000_000 { downloadTask.cancel() }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, url.scheme == "https",
                  ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com",
                   "downloads.claude.ai", "storage.googleapis.com", GeminiManifest.host].contains(url.host?.lowercased() ?? "") else { return nil }
            return request
        }
    }

    func install(_ agent: EngineAgent) async throws -> URL {
        let runtimes = root.appendingPathComponent("runtimes", isDirectory: true)
        try Paths.ensurePrivateDirectory(runtimes)
        guard runtimes.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appendingPathComponent("runtimes").path else {
            throw FawalyError.invalid("The service folder could not be prepared.")
        }
        let target = runtimes.appendingPathComponent(agent.rawValue)
        if FileManager.default.fileExists(atPath: target.path) {
            try await verifyExecutable(target, agent: agent, directory: runtimes)
            return target
        }
        let (candidate, staging, checksum) = try await fetch(agent, session: Self.session())
        defer { try? FileManager.default.removeItem(at: staging) }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: target.path) {
            try await verifyExecutable(target, agent: agent, directory: runtimes)
            return target
        }
        try FileManager.default.moveItem(at: candidate, to: target)
        RuntimeUpdater(root: root).note(agent) { $0.installed = checksum; $0.checked = Date() }
        return target
    }

    /// The release a publisher offers for this Mac now.
    struct Offer: Sendable, Equatable {
        let url: URL
        var size: Int?
        let checksum: String
        /// The program's name inside an archive. Nil when the download is the program.
        var entry: String?
    }

    /// Careful with someone's phone connection when nobody asked for the download.
    static func session(unattended: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = unattended ? 1_800 : 300
        config.allowsConstrainedNetworkAccess = !unattended
        config.allowsExpensiveNetworkAccess = !unattended
        return URLSession(configuration: config, delegate: DownloadGuard(), delegateQueue: nil)
    }

    /// The newest finished release in GitHub's answer that has the tool. One that has it in
    /// a form that cannot be verified is refused, not skipped for an older one.
    static func release(_ data: Data, archive: String, entry: String, repository: String) throws -> Offer? {
        let releases = try (try? JSONDecoder().decode([Release].self, from: data)) ?? [JSONDecoder().decode(Release.self, from: data)]
        guard let asset = releases.lazy.filter({ $0.draft != true && $0.prerelease != true }).compactMap({ $0.assets.first { $0.name == archive } }).first else { return nil }
        guard asset.browser_download_url.scheme == "https", asset.browser_download_url.host == "github.com",
              asset.browser_download_url.path.hasPrefix("/" + repository + "/releases/download/"),
              let digest = asset.digest, digest.hasPrefix("sha256:"), asset.size <= 400_000_000 else {
            throw FawalyError.invalid("The official service download could not be verified.")
        }
        return Offer(url: asset.browser_download_url, size: asset.size, checksum: String(digest.dropFirst(7)), entry: entry)
    }

    func offer(_ agent: EngineAgent, session: URLSession) async throws -> Offer {
        if agent == .codex || agent == .kimi {
            let repository = agent == .codex ? "openai/codex" : "MoonshotAI/kimi-code"
            let name = agent == .codex ? "codex-" + Self.codexPlatform : "kimi"
            let archive = agent == .codex ? name + ".tar.gz" : "kimi-code-" + Self.claudePlatform + ".tar.gz"
            // The latest release can be another product of the same publisher, so the ones before it are read too.
            for place in ["/latest"] + (1...5).map({ "?per_page=10&page=\($0)" }) {
                let data = try await Self.metadata(URL(string: "https://api.github.com/repos/" + repository + "/releases" + place)!, session: session, limit: 2 * 1024 * 1024)
                if let found = try Self.release(data, archive: archive, entry: name, repository: repository) { return found }
            }
            throw FawalyError.invalid("The official service download could not be verified.")
        }
        if agent == .gemini {
            let data = try await Self.metadata(URL(string: "https://" + GeminiManifest.host + "/manifests/" + Self.geminiPlatform + ".json")!, session: session, limit: 64 * 1024)
            let manifest = try JSONDecoder().decode(GeminiManifest.self, from: data)
            guard manifest.official else { throw FawalyError.invalid("The official service download could not be verified.") }
            return Offer(url: manifest.url, checksum: manifest.sha512, entry: "antigravity")
        }
        let base = "https://downloads.claude.ai/claude-code-releases"
        let versionData = try await Self.metadata(URL(string: base + "/stable")!, session: session, limit: 128)
        let version = String(decoding: versionData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else {
            throw FawalyError.invalid("The official Claude Code version could not be read.")
        }
        let data = try await Self.metadata(URL(string: base + "/" + version + "/manifest.json")!, session: session, limit: 512 * 1024)
        let manifest = try JSONDecoder().decode(ClaudeManifest.self, from: data)
        guard let platform = manifest.platforms[Self.claudePlatform], platform.size <= 400_000_000 else {
            throw FawalyError.invalid("Claude Code is unavailable for this Mac.")
        }
        return Offer(url: URL(string: base + "/" + version + "/" + Self.claudePlatform + "/claude")!, size: platform.size, checksum: platform.checksum)
    }

    /// Downloads and verifies the publisher's current release in a folder of its own, which
    /// the caller deletes. Nothing of it was run yet.
    func fetch(_ agent: EngineAgent, _ known: Offer? = nil, session: URLSession) async throws -> (program: URL, staging: URL, checksum: String) {
        defer { session.invalidateAndCancel() }
        let staging = root.appendingPathComponent("runtimes/.install-" + UUID().uuidString, isDirectory: true)
        try Paths.ensurePrivateDirectory(staging)
        do {
            let offer = if let known { known } else { try await offer(agent, session: session) }
            var candidate = try await download(offer.url, session: session, size: offer.size, checksum: offer.checksum,
                                               destination: staging.appendingPathComponent(offer.entry == nil ? "claude" : "runtime.tar.gz"))
            if let entry = offer.entry { candidate = try await extract(entry, from: candidate, in: staging) }
            guard (try candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).isRegularFile == true,
                  candidate.resolvingSymlinksInPath().path == candidate.path else {
                throw FawalyError.invalid("The downloaded service is not a regular executable.")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: candidate.path)
            try await verifyExecutable(candidate, agent: agent, directory: staging)
            return (candidate, staging, offer.checksum)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private func extract(_ name: String, from archive: URL, in staging: URL) async throws -> URL {
        let listing = try await run("/usr/bin/tar", ["-tzf", archive.path], at: staging)
        guard let entry = Self.executableEntry(name, listing: listing.output) else {
            throw FawalyError.invalid("The service archive has an unexpected layout.")
        }
        let verbose = try await run("/usr/bin/tar", ["-tvzf", archive.path, entry], at: staging)
        guard verbose.output.hasPrefix("-") else { throw FawalyError.invalid("The service archive contains an unsupported entry.") }
        _ = try await run("/usr/bin/tar", ["-xzf", archive.path, "-C", staging.path, entry], at: staging)
        return staging.appendingPathComponent(entry).standardizedFileURL
    }

    /// Whether this app's own copy is intact. A copy the user installed is theirs.
    func works(_ agent: EngineAgent) async -> Bool {
        let runtimes = root.appendingPathComponent("runtimes", isDirectory: true)
        let managed = runtimes.appendingPathComponent(agent.rawValue)
        guard FileManager.default.fileExists(atPath: managed.path) else { return agent.executable(root: root) != nil }
        return (try? await verifyExecutable(managed, agent: agent, directory: runtimes)) != nil
    }

    /// Installs, replacing this app's own copy if it no longer passes verification.
    /// The old copy is never run, and comes back only if no new one could be fetched.
    func repair(_ agent: EngineAgent) async throws -> URL {
        let managed = root.appendingPathComponent("runtimes/" + agent.rawValue)
        guard FileManager.default.fileExists(atPath: managed.path), await !works(agent) else { return try await install(agent) }
        let aside = root.appendingPathComponent("runtimes/.replaced-" + UUID().uuidString)
        try FileManager.default.moveItem(at: managed, to: aside)
        do {
            let fresh = try await install(agent)
            try? FileManager.default.removeItem(at: aside)
            return fresh
        } catch {
            try? FileManager.default.moveItem(at: aside, to: managed)
            throw error
        }
    }

    func verifyExecutable(_ file: URL, agent: EngineAgent, directory: URL) async throws {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              file.resolvingSymlinksInPath().path == file.path else {
            throw FawalyError.invalid("The service executable must be a regular file.")
        }
        guard let requirement = VendorList.current(root: root).requirement(agent) else {
            throw FawalyError.invalid("This service does not install a native CLI.")
        }
        _ = try await run("/usr/bin/codesign", ["--verify", "--strict", "-R=" + requirement, file.path], at: directory)
    }

    private func download(_ url: URL, session: URLSession, size: Int?, checksum: String, destination: URL) async throws -> URL {
        guard size.map({ $0 > 0 }) ?? true, checksum.range(of: #"^([a-f0-9]{64}|[a-f0-9]{128})$"#, options: .regularExpression) != nil else {
            throw FawalyError.invalid("The official service manifest is incomplete.")
        }
        let (file, response) = try await session.download(from: url)
        try Self.requireSuccess(response)
        let received = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == nil || received == size,
              try checksum.count == 128 ? Self.digest(file, SHA512.self) == checksum : Self.sha256(file) == checksum else {
            throw FawalyError.invalid("The download did not pass its integrity check. Please retry.")
        }
        try FileManager.default.moveItem(at: file, to: destination)
        return destination
    }

    /// The one file to take out of a release archive. Publishers may add a folder or a
    /// license next to it. Nothing else is extracted, and the signature is checked after.
    static func executableEntry(_ name: String, listing: String) -> String? {
        let entries: [String] = listing.split(whereSeparator: \.isNewline).map(String.init)
        let matches = entries.filter { (entry: String) -> Bool in
            !entry.hasSuffix("/") && (entry as NSString).lastPathComponent == name
        }
        guard matches.count == 1, let entry = matches.first, !entry.hasPrefix("/"), !entry.hasPrefix("-"), !entry.split(separator: "/").contains("..") else { return nil }
        return entry
    }

    static func sha256(_ file: URL) throws -> String { try digest(file, SHA256.self) }

    static func digest<H: HashFunction>(_ file: URL, _ function: H.Type) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = H()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { digest.update(data: chunk) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Bound metadata while receiving it, before JSON/string decoding or archive download.
    static func metadata(_ url: URL, session: URLSession, limit: Int) async throws -> Data {
        guard (1...2 * 1024 * 1024).contains(limit) else { throw FawalyError.invalid("Invalid service metadata limit.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/json, text/plain", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        try requireSuccess(response)
        guard response.expectedContentLength <= Int64(limit) else { throw FawalyError.invalid("Official service metadata exceeded its size limit.") }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw FawalyError.invalid("Official service metadata exceeded its size limit.") }
            data.append(byte)
        }
        return data
    }

    private static func requireSuccess(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw FawalyError.invalid("The official download service is unavailable. Please retry.")
        }
    }

    private func run(_ program: String, _ arguments: [String], at directory: URL) async throws -> LoginReply {
        let result = try await LoginProcess.run(
            LoginCommand(executable: URL(fileURLWithPath: program), arguments: arguments,
                         environment: ["PATH": "/usr/bin:/bin"], directory: directory), timeout: 30)
        guard result.exitCode == 0 else { throw FawalyError.invalid("The downloaded service could not be verified or prepared.") }
        return result
    }
}
