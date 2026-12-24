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
    close(worker)
    var update: WorkActivityLease? = try WorkActivityLease(root: root)
    #expect(update != nil)
    #expect(throws: FawalyError.self) { _ = try engine.lockWorkerAccess() }
    update = nil
    let retry = try engine.lockWorkerAccess()
    close(retry)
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
    close(owner)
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
    try engine.lockAssistant(.deepseek).forEach { close($0) }
    #expect(try engine.allowWorkspace(project.path).path == project.resolvingSymlinksInPath().path)
    do { _ = try engine.lockAssistant(.zai); Issue.record("Its own task must finish first") }
    catch { #expect(WorkshopCopy.problem(error, arabic: true).contains("المساعد ده شغّال")) }
    try engine.denyWorkspace(project.path)
    #expect(throws: FawalyError.self) { try engine.approvedWorkspace(project.path) }
    task.forEach { close($0) }
    let update = try engine.lockJob()
    #expect(throws: FawalyError.self) { try engine.lockAssistant(.zai) }
    close(update)
    try engine.lockAssistant(.zai).forEach { close($0) }
}
