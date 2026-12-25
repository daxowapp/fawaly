import Foundation
import Testing
@testable import FawalyApp

private struct ToolFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-tools-" + UUID().uuidString).resolvingSymlinksInPath()
    var tool: URL { root.appendingPathComponent("runtimes/kimi") }
    var folders: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("runtimes").path)) ?? []).filter { $0.hasPrefix(".install") } }

    init() throws {
        try Paths.ensurePrivateDirectory(root.appendingPathComponent("runtimes"))
        try Data("old".utf8).write(to: tool)
    }
    func updater(_ release: String, starts: Bool = true) -> RuntimeUpdater {
        let root = root
        var updater = RuntimeUpdater(root: root)
        updater.patience = .milliseconds(100)
        updater.offer = { _ in .init(url: URL(string: "https://fixture.invalid")!, checksum: release) }
        updater.fetch = { _, offer in
            let staging = root.appendingPathComponent("runtimes/.install-" + UUID().uuidString), program = staging.appendingPathComponent("kimi")
            try Paths.ensurePrivateDirectory(staging)
            try Data(offer.checksum.utf8).write(to: program)
            return (program, staging, offer.checksum)
        }
        updater.starts = { _, _ in starts }
        return updater
    }
    var content: String { (try? String(contentsOf: tool, encoding: .utf8)) ?? "" }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func theAppsOwnToolsAreUpdatedOnceADay() async throws {
    let fixture = try ToolFixture(); defer { fixture.remove() }
    #expect(fixture.updater("new").due() == [.kimi], "only a tool this app installed")
    #expect(try await fixture.updater("new").update(.kimi) == .updated)
    #expect(fixture.content == "new" && fixture.folders.isEmpty)
    #expect(fixture.updater("new").due().isEmpty && fixture.updater("new").due(now: Date().addingTimeInterval(90_000)) == [.kimi])
    var again = fixture.updater("new")
    again.fetch = { _, _ in throw FawalyError.invalid("downloaded without need") }
    #expect(try await again.update(.kimi) == .current)
}

@Test func aReleaseThatDoesNotStartNeverReplacesTheOldOne() async throws {
    let fixture = try ToolFixture(); defer { fixture.remove() }
    #expect(try await fixture.updater("broken", starts: false).update(.kimi) == .refused)
    #expect(fixture.content == "old" && fixture.folders.isEmpty)
    #expect(try await fixture.updater("broken").update(.kimi) == .current, "it is not downloaded again")
    #expect(try await fixture.updater("fixed").update(.kimi) == .updated)
    #expect(fixture.content == "fixed" && fixture.updater("fixed").record(.kimi).refused == nil)
}

@Test func aToolIsNotReplacedInTheMiddleOfItsTask() async throws {
    let fixture = try ToolFixture(); defer { fixture.remove() }
    let locks = try EngineConfiguration(root: fixture.root).lockAssistant(.kimi)
    #expect(try await fixture.updater("new").update(.kimi) == .busy)
    #expect(fixture.content == "old" && fixture.updater("new").due().isEmpty && fixture.folders.isEmpty)
    locks.forEach { release(lock: $0) }
    #expect(try await fixture.updater("new").update(.kimi) == .updated)
}

@Test func aFailedDownloadWaitsADayAndAnOldLeftoverIsRemoved() async throws {
    let fixture = try ToolFixture(); defer { fixture.remove() }
    let old = fixture.root.appendingPathComponent("runtimes/.install-old"), recent = fixture.root.appendingPathComponent("runtimes/.install-recent")
    for folder in [old, recent] { try Paths.ensurePrivateDirectory(folder) }
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-100_000)], ofItemAtPath: old.path)
    var updater = fixture.updater("new")
    updater.fetch = { _, _ in throw FawalyError.invalid("wrong checksum") }
    await #expect(throws: FawalyError.self) { try await updater.update(.kimi) }
    #expect(fixture.content == "old" && updater.due().isEmpty && fixture.folders == [".install-recent"])
    var offline = fixture.updater("new")
    offline.offer = { _ in throw FawalyError.invalid("offline") }
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("runtimes/kimi.release.json"))
    await #expect(throws: FawalyError.self) { try await offline.update(.kimi) }
    #expect(offline.due() == [.kimi], "without a connection nothing was downloaded, so it is asked again soon")
}

@Test func aToolIsFoundWhenAnotherProductIsThePublishersLatestRelease() throws {
    func release(_ tag: String, _ asset: String, host: String = "github.com", prerelease: Bool = false, digest: String? = "sha256:abc") -> [String: Any] {
        ["tag_name": tag, "draft": false, "prerelease": prerelease,
         "assets": [["name": asset, "size": 9, "digest": digest ?? NSNull(), "browser_download_url": "https://\(host)/owner/tool/releases/download/\(tag)/\(asset)"] as [String: Any]]]
    }
    func find(_ answer: Any) throws -> URL? {
        try RuntimeInstaller.release(JSONSerialization.data(withJSONObject: answer), archive: "tool.tar.gz", entry: "tool", repository: "owner/tool")?.url
    }
    let desktop = release("desktop-1.8", "Tool.dmg")
    #expect(try find(desktop) == nil && find([Any]()) == nil)
    #expect(try find([desktop, release("tool-3", "tool.tar.gz", prerelease: true), release("tool-2", "tool.tar.gz"), release("tool-1", "tool.tar.gz")])?.path.contains("tool-2") == true)
    for bad in [release("tool-2", "tool.tar.gz", host: "example.com"), release("tool-2", "tool.tar.gz", digest: nil)] {
        #expect(throws: FawalyError.self) { try find([bad, release("tool-1", "tool.tar.gz")]) }
    }
}
