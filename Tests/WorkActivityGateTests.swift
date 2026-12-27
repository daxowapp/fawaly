import Foundation
import Testing
import Darwin
@testable import FawalyApp

@Test func updateLeaseExcludesExternalWorkersAndReleasesOnDismiss() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let engine = EngineConfiguration(root: root)
    let worker = try engine.lockWorkerAccess()
    #expect(throws: FawalyError.self) { _ = try WorkActivityLease(root: root) }
    release(lock: worker)
    var update: WorkActivityLease? = try WorkActivityLease(root: root)
    #expect(update != nil)
    #expect(throws: FawalyError.self) { _ = try engine.lockWorkerAccess() }
    update = nil
    let retry = try engine.lockWorkerAccess()
    release(lock: retry)
}

@Test func updateLeaseProtectsComparisonBetweenWorkerRuns() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = ComparisonSession(id: UUID(), project: "/fixture", commit: "fixture", brief: "fixture", runs: [.init(agent: .kimi)])
    let store = ComparisonStore(root: root)
    try store.save(session)
    let owner = open(root.appendingPathComponent("comparisons/" + session.id.uuidString + "/owner.lock").path, O_CREAT | O_RDWR, 0o600)
    #expect(owner >= 0)
    #expect(flock(owner, LOCK_EX | LOCK_NB) == 0)
    #expect(throws: FawalyError.self) { _ = try WorkActivityLease(root: root) }
    release(lock: owner)
    let update = try WorkActivityLease(root: root)
    #expect(try store.recent().first?.runs.first?.status == "cancelled")
    withExtendedLifetime(update) {}
}

@Test func oneAssistantsSettingsDoNotWaitForAnotherAssistantsTask() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let project = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-approval-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { [root, project].forEach { try? FileManager.default.removeItem(at: $0) } }
    let engine = EngineConfiguration(root: root)
    let task = try [engine.lockWorkerAccess()] + engine.lockWorker(.zai, workspace: nil)
    try engine.lockAssistant(.deepseek).forEach { release(lock: $0) }
    #expect(try engine.allowWorkspace(project.path).path == project.resolvingSymlinksInPath().path)
    do { _ = try engine.lockAssistant(.zai); Issue.record("Its own task must finish first") }
    catch { #expect(WorkshopCopy.problem(error, arabic: true).contains("المساعد ده شغّال")) }
    try engine.denyWorkspace(project.path)
    #expect(throws: FawalyError.self) { try engine.approvedWorkspace(project.path) }
    task.forEach { release(lock: $0) }
    let update = try engine.lockJob()
    #expect(throws: FawalyError.self) { try engine.lockAssistant(.zai) }
    release(lock: update)
    try engine.lockAssistant(.zai).forEach { release(lock: $0) }
}

/// A program that starts while a lock is given back holds a copy of its file for a moment,
/// as `dup` does here.
@Test func aLockGivenBackIsFreeEvenWhileAStartingProgramStillHoldsItsFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let engine = EngineConfiguration(root: root)
    let settings = try engine.lockJob(), copy = dup(settings)
    defer { close(copy) }
    release(lock: settings)
    release(lock: try engine.lockWorkerAccess())
    let assistant = try engine.lockWorker(.zai, workspace: nil), copies = assistant.map { dup($0) }
    defer { copies.forEach { close($0) } }
    #expect(engine.isWorking(.zai))
    assistant.forEach { release(lock: $0) }
    #expect(!engine.isWorking(.zai))
}

/// The setup shows this as the only reason why the team was not connected, so it has to
/// name the running task and the page as the sidebar calls it.
@Test @MainActor func connectingWhileATaskRunsSaysSoAndNamesTheWorkPage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let task = try EngineConfiguration(root: root).lockWorkerAccess()
    defer { release(lock: task) }
    var dependencies = SetupCoordinator.Dependencies.live(root: root)
    dependencies.executable = { _ in root }
    dependencies.integrate = { _ in _ = try WorkActivityLease(root: root) }
    let setup = SetupCoordinator(dependencies: dependencies)
    setup.integrateTeam()
    let deadline = Date().addingTimeInterval(5)
    while setup.busy, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    let issue = try #require(setup.integrationIssue)
    #expect(!setup.integrationReady)
    let arabic = WorkshopCopy.report(issue, arabic: true)
    #expect(arabic.contains("فيه مهمة شغّالة") && arabic.contains("صفحة " + AppSection.work.title(true)))
    #expect(issue.contains("A task is running") && issue.contains(AppSection.work.title(false) + " page"))
}
