import Darwin
import Foundation
import Testing
@testable import FawalyApp

private struct Project {
    /// Under the home folder, because a worker may not touch a project anywhere else.
    let base = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().appendingPathComponent(".fawaly-checkpoint-" + UUID().uuidString)
    var root: URL { base.appendingPathComponent("root") }
    var folder: URL { base.appendingPathComponent("project") }
    var points: Checkpoints { Checkpoints(root: root) }

    init(_ files: [String: String]) throws {
        try Paths.ensurePrivateDirectory(root)
        try Paths.ensurePrivateDirectory(folder)
        for (path, text) in files { try write(path, text) }
    }
    func write(_ path: String, _ text: String) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func delete(_ path: String) throws { try FileManager.default.removeItem(at: folder.appendingPathComponent(path)) }
    /// Every file with its content, and every folder.
    func state() throws -> [String: String] {
        let now = try #require(WorkspaceInventory(folder))
        var state = Dictionary(uniqueKeysWithValues: now.folders.map { ($0 + "/", "") })
        for (path, stamp) in now.files {
            let link = try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path + "/" + path)
            state[path] = try "\(stamp.mode) " + (link ?? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8))
        }
        return state
    }
    /// A worker's task that does `work`.
    @discardableResult
    func task(files: [String]? = nil, _ work: () throws -> Void) throws -> UUID {
        let job = UUID(), before = try #require(WorkspaceInventory(folder)), point = try points.begin(job, folder, before, files: files)
        try work()
        let after = try #require(WorkspaceInventory(folder))
        point.finish(after, changed: after.changed(since: before))
        return job
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

@Test func aTaskIsTakenBackExactlyAndCanComeBack() throws {
    let project = try Project(["app.swift": "one", "old/gone.txt": "keep me", "run.sh": "echo", "same.txt": "same", "Name.txt": "n", "thing": "a file"]); defer { project.remove() }
    try FileManager.default.createSymbolicLink(atPath: project.folder.path + "/link", withDestinationPath: "app.swift")
    for number in 0..<60 { try project.write("many/\(number).txt", "\(number)") }
    let before = try project.state()
    let job = try project.task {
        try project.write("app.swift", "two, and longer")
        try project.delete("old")
        try project.write("new/deep/made.txt", "made")
        try project.delete("link")
        try FileManager.default.createSymbolicLink(atPath: project.folder.path + "/link", withDestinationPath: "same.txt")
        chmod(project.folder.path + "/run.sh", 0o755)
        try FileManager.default.moveItem(atPath: project.folder.path + "/Name.txt", toPath: project.folder.path + "/name.txt")
        try project.delete("thing")
        try project.write("thing/inside.txt", "now a folder")
        for number in 0..<60 { try project.write("many/\(number).txt", "changed \(number)") }
    }
    let after = try project.state()
    #expect(after != before)
    #expect(try project.points.turn(job).undone != nil)
    #expect(try project.state() == before)
    #expect(try project.points.turn(job).undone == nil)
    #expect(try project.state() == after)
    try project.points.turn(job)
    #expect(try project.state() == before)
}

@Test func whatTheUserChangedAfterATaskIsNeverOverwritten() throws {
    let project = try Project(["a.txt": "a", "b.txt": "b"]); defer { project.remove() }
    let job = try project.task { try project.write("a.txt", "worker a"); try project.write("b.txt", "worker b"); try project.write("c.txt", "worker c") }
    try project.write("a.txt", "mine")
    // Saved again without a change.
    try project.write("b.txt", "worker b")
    let record = try #require(project.points.load(job)), plan = try project.points.plan(record)
    #expect(plan.changedSince == ["a.txt"] && plan.ready.map(\.path) == ["b.txt", "c.txt"])
    let now = try project.state()
    #expect(throws: FawalyError.self) { try project.points.turn(job) }
    #expect(try project.state() == now, "nothing happens without the user's word")
    try project.points.turn(job, partly: true)
    let state = try project.state()
    #expect(state["a.txt"]?.hasSuffix(" mine") == true && state["b.txt"]?.hasSuffix(" b") == true && state["c.txt"] == nil)
}

@Test func tasksThatFollowEachOtherAreTakenBackFromTheLast() throws {
    let project = try Project(["a.txt": "0"]); defer { project.remove() }
    let first = try project.task { try project.write("a.txt", "first") }, second = try project.task { try project.write("a.txt", "second!") }
    #expect(throws: FawalyError.self) { try project.points.turn(first) }
    try project.points.turn(second)
    try project.points.turn(first)
    #expect(try project.state()["a.txt"]?.hasSuffix(" 0") == true)
}

@Test func aTaskThatNeverCameBackCanStillBeTakenBack() throws {
    let project = try Project(["mine/a.txt": "a", "other.txt": "o"]); defer { project.remove() }
    let job = UUID()
    do { _ = try project.points.begin(job, project.folder, #require(WorkspaceInventory(project.folder)), files: ["mine"]) }
    try project.write("mine/a.txt", "half")
    try project.write("other.txt", "someone else")
    #expect(project.points.load(job) == nil)
    #expect(project.points.recover(job)?.files == ["mine/a.txt"])
    #expect(project.points.load(job)?.uncertain == true && project.points.recover(job) == nil)
    try project.points.turn(job)
    let state = try project.state()
    #expect(state["mine/a.txt"]?.hasSuffix(" a") == true && state["other.txt"]?.hasSuffix(" someone else") == true)
}

@Test func aFolderThatBecameALinkDoesNotLeadOutOfTheProject() throws {
    let project = try Project(["in/a.txt": "a"]); defer { project.remove() }
    let outside = project.base.appendingPathComponent("outside")
    try Paths.ensurePrivateDirectory(outside)
    let job = try project.task { try project.delete("in") }
    try FileManager.default.createSymbolicLink(at: project.folder.appendingPathComponent("in"), withDestinationURL: outside)
    #expect(throws: FawalyError.self) { try project.points.turn(job, partly: true) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
}

@Test func copiesAreForgottenAfterAMonthAndNeverWhileATaskRuns() throws {
    let project = try Project(["a.txt": "a", "b.txt": "b"]); defer { project.remove() }
    let job = try project.task { try project.write("a.txt", "changed") }
    let copies = project.root.appendingPathComponent("checkpoints/copies").path
    func count() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: copies).count }
    #expect(try count() == 3)
    var point: Checkpoints.Point? = try project.points.begin(UUID(), project.folder, #require(WorkspaceInventory(project.folder)))
    project.points.trim(now: Date().addingTimeInterval(40 * 86_400))
    #expect(try count() == 3 && project.points.load(job) != nil)
    point?.finish(try #require(WorkspaceInventory(project.folder)), changed: [])
    point = nil
    project.points.trim()
    #expect(try count() == 2, "only what the task changed is still needed")
    try project.points.turn(job)
    project.points.trim(now: Date().addingTimeInterval(40 * 86_400))
    #expect(try count() == 0 && project.points.load(job) == nil)
}

@Test func aWorkersTaskCanBeTakenBackAndGetsTheUsersNotes() async throws {
    let project = try Project(["page.txt": "old"]); defer { project.remove() }
    var state = WorkshopState()
    state.team = TeamSettings(primary: .claude, advisor: .gemini, workers: [.kimi, .minimax])
    state.advisors.mode = .important
    try WorkshopStore(root: project.root).save(state)
    for agent in [EngineAgent.kimi, .minimax] where !agent.isNative { try APIAssistantStore(root: project.root).save(APIAssistant.suggested(agent)) }
    let configuration = EngineConfiguration(root: project.root)
    _ = try configuration.allowWorkspace(project.folder.path)
    let seen = Prompts()
    let bridge = EngineBridge(configuration: configuration, client: .claude, worker: { agent, prompt, workspace, _ in
        seen.add(agent, prompt)
        try Data("by \(agent.rawValue)".utf8).write(to: workspace!.appendingPathComponent("page.txt")); return "done"
    }, ready: { _ in true })
    let result = try await bridge.delegate(brief: "x", cwd: project.folder.path, provider: "minimax-official", timeout: 5, title: "Page", byUser: true)
    let id = try #require(result.jobId)
    let job = try #require(try TeamJobLog(root: project.root).get(id))
    #expect(project.points.load(job.id)?.changes.map(\.path) == ["page.txt"])
    let note = TaskNote(path: "page.txt", line: .init(kind: .added, new: 1, text: "by minimax"), text: "Shorter, please")
    let answer = try await bridge.delegate([note], on: job, project: project.folder.path)
    #expect(answer.provider == "minimax-official", "the worker who wrote it gets the notes")
    #expect(seen.last?.contains("page.txt, line 1") == true && seen.last?.contains("Shorter, please") == true)
    try project.points.turn(job.id)
    #expect(try project.state()["page.txt"]?.hasSuffix(" old") == true)
}

private final class Prompts: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ agent: EngineAgent, _ prompt: String) { lock.lock(); all.append(prompt); lock.unlock() }
    var last: String? { lock.lock(); defer { lock.unlock() }; return all.last }
}
