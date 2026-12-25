import Foundation
import Testing
@testable import FawalyApp

private func settings() throws -> (store: WorkshopStore, file: URL, backups: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-settings-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(root)
    return (WorkshopStore(root: root), root.appendingPathComponent("workshop.json"), root.appendingPathComponent("settings-backups"))
}
private func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

@Test func damagedSettingsComeBackFromTheirLatestCopy() throws {
    let (store, file, backups) = try settings(); defer { try? FileManager.default.removeItem(at: store.root) }
    #expect(try store.repair() == nil, "a new user has nothing to repair")
    var state = WorkshopState()
    state.arabic = true
    state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.kimi])
    try store.save(state)
    #expect(try store.load() == state && store.repair() == nil)
    #expect(names(backups).isEmpty)
    state.onboardingVersion = 2
    try store.save(state)
    #expect(names(backups).count == 1)
    for damage in ["", "{ \"arabic\": tr", "[]"] {
        try Data(damage.utf8).write(to: file)
        // The team's own processes go on, and the app puts the file right.
        #expect(try store.load().team == state.team)
        #expect(try Data(contentsOf: file) == Data(damage.utf8), "reading changes nothing")
        #expect(try store.repair() != nil)
        #expect(try store.load().team == state.team && store.repair() == nil)
    }
    #expect(names(backups).contains { $0.hasPrefix("damaged-") })
}

@Test func settingsWithoutACopyAreNeverReplacedByEmptyOnes() throws {
    let (store, file, _) = try settings(); defer { try? FileManager.default.removeItem(at: store.root) }
    try Data("broken".utf8).write(to: file)
    #expect(throws: (any Error).self) { try store.load() }
    #expect(throws: (any Error).self) { try store.repair() }
    #expect(try String(contentsOf: file, encoding: .utf8) == "broken")
}

@Test func settingsOfANewerVersionAreLeftAlone() throws {
    let (store, file, _) = try settings(); defer { try? FileManager.default.removeItem(at: store.root) }
    try store.save(WorkshopState()); try store.save(WorkshopState())
    let newer = Data(#"{"version":99,"arabic":{"new":"shape"}}"#.utf8)
    try newer.write(to: file)
    #expect { try store.load() } throws: { $0.localizedDescription.contains("newer version") }
    #expect(throws: FawalyError.self) { try store.repair() }
    #expect(try Data(contentsOf: file) == newer)
}

@Test func onlySomeCopiesAreKept() throws {
    let (store, _, backups) = try settings(); defer { try? FileManager.default.removeItem(at: store.root) }
    try store.save(WorkshopState())
    let bytes = try Data(contentsOf: store.root.appendingPathComponent("workshop.json"))
    try Paths.ensurePrivateDirectory(backups)
    for day in 10...28 { try bytes.write(to: backups.appendingPathComponent("workshop-202001\(day)-120000.json")) }
    try store.save(WorkshopState())
    let left = names(backups)
    #expect(left.count <= 11 && left.first == "workshop-20200119-120000.json", "\(left)")
}
