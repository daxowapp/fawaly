import Foundation
import Testing
@testable import FawalyApp

@Test func aProblemReportNamesNothingOfTheUsersWork() {
    var state = WorkshopState()
    state.arabic = false
    state.team = TeamSettings(primary: .claude, advisor: .gemini, workers: [.kimi, .minimax])
    func job(_ result: String?, failed: Bool = true) -> TeamJob {
        TeamJob(primary: .claude, worker: .kimi, title: "SECRET-TITLE", status: "failed", result: result, changedFiles: ["SECRET/file.swift"], failed: failed)
    }
    let jobs = [job("The project folder is unavailable."), job("The worker stopped. It said: SECRET words"), job("SECRET service answer"),
                job("The worker exceeded its time limit. Review the workspace for partial edits."), job("SECRET result", failed: false)]
    let report = ProblemReport(state: state, issues: [TeamIssue(problem: .toolMissing, agent: .kimi)], jobs: jobs, tools: [.claude: false, .kimi: true])
    let text = report.text("It stopped.")
    #expect(text.hasPrefix("It stopped.\n") && !text.contains("SECRET"))
    #expect(text.contains("toolMissing (Kimi)") && text.contains("Kimi: 5, 4 with an error"))
    #expect(text.contains("Kimi tool: installed by the app") && text.contains("Claude Code tool: installed by the user") && text.contains("Gemini tool: not found"))
    #expect(text.contains("The worker exceeded its time limit.") && !text.contains("Review the workspace"))
    #expect(!text.contains(NSUserName()) || NSUserName().count < 5)
}

@Test func aReportThatIsTooLongForAnAddressIsPastedInstead() {
    let report = ProblemReport(state: WorkshopState())
    #expect(report.address("قصير").whole && report.address("قصير").url.host() == "github.com")
    let long = report.address(String(repeating: "كلام كتير ", count: 400))
    #expect(!long.whole && long.url.absoluteString.utf8.count < 1_000)
}
