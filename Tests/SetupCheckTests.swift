import Foundation
import Testing
@testable import FawalyApp

private let home = URL(fileURLWithPath: "/Users/someone")
private func copy(_ path: String, _ version: String, _ build: String = "1") -> AppCopy { AppCopy(url: URL(fileURLWithPath: path), version: version, build: build) }

private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-check-test-" + UUID().uuidString).resolvingSymlinksInPath()
    try Paths.ensurePrivateDirectory(folder)
    return folder
}

private func makeApp(_ url: URL, _ version: String, identifier: String = AppCopy.identifier) throws {
    try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleVersion": "7"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
}

@Test func theNewestCopyOfTheAppIsTheOneThatRuns() {
    let installed = copy("/Applications/Sudo Interns.app", "0.8.0", "31")
    func state(_ running: AppCopy, _ others: [AppCopy]) -> AppPlacement.State { AppPlacement(running: running, others: others, home: home).state }
    let download = copy("/Users/someone/Downloads/Sudo Interns.app", "0.10.0")
    #expect(state(download, []) == .movable(replacing: nil))
    #expect(state(download, [installed]) == .movable(replacing: installed), "0.10 is newer than 0.8")
    #expect(state(copy("/Users/someone/Downloads/a.app", "0.8.0", "31"), [installed]) == .superseded(by: installed), "the same version is not installed again")
    #expect(state(copy("/Users/someone/Downloads/a.app", "0.7.1"), [installed]) == .superseded(by: installed))
    #expect(state(installed, [download]) == .installed)
    let personal = copy("/Users/someone/Applications/Sudo Interns.app", "0.9.0")
    #expect(state(installed, [personal]) == .superseded(by: personal))
}

@Test func theAppKeepsOneCopyByItself() {
    let installed = copy("/Applications/Sudo Interns.app", "0.8.0"), newer = copy("/Users/someone/Downloads/Sudo Interns.app", "0.9.0")
    func step(_ running: AppCopy, _ others: [AppCopy]) -> AppPlacement.Step? { AppPlacement(running: running, others: others, home: home).step }
    #expect(step(newer, [installed]) == .replace(installed))
    #expect(step(newer, []) == nil, "a first install is the user's to start")
    #expect(step(copy("/Users/someone/Downloads/a.app", "0.7.0"), [installed]) == .open(installed))
    #expect(step(installed, []) == nil)
    let updated = copy("/Applications/Sudo Interns.app", "0.9.0")
    #expect(step(updated, [newer]) == .remove([newer]), "the download it was installed from")
    for folder in ["dev/Build/Products/Release", "Library/Developer/Xcode/DerivedData/x", "Builds/x.noindex"] {
        let build = copy("/Users/someone/\(folder)/Sudo Interns.app", "1.0")
        #expect(step(build, [installed]) == nil, "a build being tested never takes over")
        #expect(step(updated, [copy(build.url.path, "0.1")]) == nil)
    }
}

@Test func onlyOldCopiesTheUserCouldOpenAreOfferedForRemoval() {
    let installed = copy("/Applications/Sudo Interns.app", "0.8.1")
    let old = copy("/Users/someone/Downloads/Sudo Interns.app", "0.7.0"), named = copy("/Applications/Fawaly.app", "0.7.0")
    let others = [old, named, copy("/Users/someone/Desktop/new.app", "0.9.0"), copy("/Users/someone/.Trash/a.app", "0.1.0"), copy("/Volumes/Sudo/a.app", "0.7.0"),
                  copy("/Users/someone/dev/Build/Products/Debug/a.app", "0.7.0"), copy("/Users/someone/Library/Caches/a.app", "0.7.0"), installed]
    #expect(AppPlacement(running: installed, others: others, home: home).leftovers == [old, named])
}

@Test func installingReplacesOnlyThisAppAndPutsItBackWhenItFails() throws {
    let folder = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("download/New.app"), target = folder.appendingPathComponent("Sudo Interns.app"), bin = folder.appendingPathComponent("bin.app")
    try makeApp(source, "0.8.1"); try makeApp(target, "0.7.0")
    func trash(_ url: URL) throws -> URL? { try FileManager.default.moveItem(at: url, to: bin); return bin }
    #expect(throws: FawalyError.self) { try AppPlacement.install(source, at: target, check: { _ in throw FawalyError.invalid("damaged") }, trash: trash) }
    #expect(AppCopy(bundle: target)?.version == "0.7.0", "a copy that fails its check replaces nothing")
    try AppPlacement.install(source, at: target, check: { _ in }, trash: trash)
    #expect(AppCopy(bundle: target)?.version == "0.8.1" && AppCopy(bundle: bin)?.version == "0.7.0")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".fawaly-install") })
    let other = folder.appendingPathComponent("Other.app"); try makeApp(other, "3", identifier: "com.example.other")
    #expect(throws: FawalyError.self) { try AppPlacement.install(source, at: other, check: { _ in }, trash: trash) }
}

@Test func theCheckAsksForWhatOnlyTheUserCanDo() async throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = root
    link.ownCopy = { _, _ in .init() }
    var health = TeamHealth(link: link, works: { _ in true }, install: { _ in })
    #expect(try await health.check() == [TeamIssue(problem: .noTeam)], "a first launch is told to choose a team")
    var state = WorkshopState(); state.team = TeamSettings(primary: .claude, advisor: nil, workers: [.zai]); try WorkshopStore(root: root).save(state)
    let first = try await health.check()
    #expect(!first.contains(TeamIssue(problem: .noWorkers)))
    #expect(first.contains(TeamIssue(problem: .primaryMissing, agent: .claude)))
    #expect(first.contains(TeamIssue(problem: .keyNeeded, agent: .zai)))
    let command = root.appendingPathComponent("claude")
    link.ownCopy = { _, _ in .init(command: command) }
    for (output, access) in [(#"{"loggedIn":false}"#, ClientLink.Access.signedOut), (#"{"loggedIn":true}"#, .ready), ("unexpected", .ready)] {
        link.execute = { asked, _, _ in
            #expect(asked.executable == command && asked.environment["CLAUDE_CONFIG_DIR"] == nil, "the user's own sign-in is checked")
            return LoginReply(exitCode: output.contains("false") ? 1 : 0, output: output)
        }
        #expect(await link.access(.claude) == access)
    }
    let running = copy("/Users/someone/Downloads/a.app", "0.8.1"), installed = copy("/Applications/a.app", "0.7.0")
    health.placement = { AppPlacement(running: running, others: [installed], home: home) }
    #expect(try await health.check() == [TeamIssue(problem: .olderInstalled)], "which copy runs is settled before anything else")
    #expect(try await health.repair(unattended: false).issues == [TeamIssue(problem: .olderInstalled)])
}

@Test func everyProblemOffersAWayOut() {
    let dead: Set<TeamIssue.Problem> = [.connectedElsewhere, .settingsUnreadable]
    for problem in TeamIssue.Problem.allCases {
        let issue = TeamIssue(problem: problem, agent: .minimax)
        #expect((issue.action == nil) == dead.contains(problem))
        #expect(issue.automatic == (issue.action == .repair))
        #expect(!issue.text(arabic: true).isEmpty && issue.text(arabic: true) != issue.text(arabic: false))
    }
    #expect(TeamIssue(problem: .paidUse, agent: .minimax).action == .editAssistant)
    #expect(TeamIssue(problem: .paidUse, agent: .deepseek).action == .rules, "there is no subscription to switch to")
}

@Test @MainActor func aFirstSetupStartsWithThePrimaryTheUserHas() async throws {
    func suggested(_ present: Set<EngineAgent>) -> TeamSettings {
        SetupCoordinator(dependencies: .init(executable: { _ in nil }, install: { _ in throw CancellationError() }, signIn: { _, _, _ in }, verify: { _ in false },
                                             signOut: { _ in }, present: { present.contains($0) })).suggestedTeam()
    }
    #expect(suggested([.claude]) == TeamSettings(primary: .claude, advisor: nil))
    #expect(suggested([.codex]) == TeamSettings(primary: .codex, advisor: nil))
    #expect(suggested([]) == TeamSettings() && suggested([.codex, .claude]) == TeamSettings())
    #expect(suggested([.cursor, .zed]) == TeamSettings(primary: .cursor, advisor: nil))
    #expect(suggested([.claude, .gemini, .cursor]).primary == .claude, "never one the user does not have")
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    var state = WorkshopState(); state.team = suggested([.claude]); try WorkshopStore(root: root).save(state)
    var link = ClientLink(root: root, application: root.appendingPathComponent("app")); link.home = root
    link.ownCopy = { _, _ in .init(elsewhere: true) }
    #expect(try await TeamHealth(link: link, works: { _ in true }, install: { _ in }).check().contains(TeamIssue(problem: .noWorkers)), "a team without workers hands nothing over")
}

@Test func theInstalledAppIsFoundThroughTheLauncher() throws {
    let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let launcher = ClientLauncher(root: root)
    #expect(launcher.installedApp == nil)
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fawaly-app-test-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: folder) }
    let program = folder.appendingPathComponent("Sudo Interns.app/Contents/MacOS/Fawaly Rebuilt")
    try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: program)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
    try launcher.prepare(application: program)
    #expect(launcher.installedApp?.path == folder.appendingPathComponent("Sudo Interns.app").path)
}
