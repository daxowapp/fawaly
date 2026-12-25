import Foundation

/// What a user can send when something does not work. The app sends nothing itself: it
/// shows the text, and the user copies it or posts it. It names no project, file, task,
/// account or key, and quotes only messages the app wrote itself.
struct ProblemReport: Sendable {
    var state: WorkshopState
    var issues: [TeamIssue] = []
    var jobs: [TeamJob] = []
    var longWork: [LongWorkStatus] = []
    /// Where each official tool is: the app's own copy, the user's, or not on this Mac.
    var tools: [EngineAgent: Bool] = [:]
    var system = ProcessInfo.processInfo.operatingSystemVersionString

    static let page = URL(string: "https://github.com/daxowapp/fawaly/issues/new")!
    /// GitHub refuses much longer addresses.
    private static let longestAddress = 7_000

    func text(_ words: String = "") -> String {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = words.isEmpty ? [] : [words, ""]
        lines += ["App \(AppIdentity.version) (\(AppIdentity.build)), macOS \(system), \(Self.processor), \(state.arabic ? "Arabic" : "English")", "", "Team"]
        if let team = state.team {
            lines.append("- Primary: \(team.primary.label)")
            if let advisor = team.advisor { lines.append("- Advisor: \(advisor.label)") }
            if let designer = team.designer { lines.append("- Design advisor: \(designer.label)") }
            lines.append("- Workers: " + (team.workers.isEmpty ? "none" : team.workers.map(\.label).joined(separator: ", ")))
        } else { lines.append("- Not set up yet") }
        for agent in EngineAgent.nativeAgents where state.team.map({ $0.primary == agent || $0.supporters.contains(agent) }) == true {
            lines.append("- \(agent.label) tool: " + (tools[agent].map { $0 ? "installed by the app" : "installed by the user" } ?? "not found"))
        }
        lines += ["", "Check of the system"]
        lines += issues.isEmpty ? ["- Nothing to settle"] : issues.map { "- " + $0.problem.rawValue + ($0.agent.map { " (\($0.label))" } ?? "") }
        let recent = jobs.prefix(50)
        lines += ["", "Latest \(recent.count) tasks"]
        for agent in EngineAgent.allCases {
            let own = recent.filter { $0.worker == agent }
            guard !own.isEmpty else { continue }
            let failed = own.filter { $0.failed ?? ($0.status == "failed") }.count
            lines.append("- \(agent.label): \(own.count), \(failed) with an error")
        }
        let errors = recent.filter { $0.failed ?? ($0.status == "failed") }.prefix(8)
        for job in errors {
            lines.append("- \(job.started.ISO8601Format()) \(job.worker.label): " + (job.result.flatMap(WorkshopCopy.own) ?? "an error in the service's own words, left out here"))
        }
        if !longWork.isEmpty { lines += ["", "Long work"] }
        for item in longWork.prefix(5) {
            lines.append("- \(item.work.state.rawValue): \(item.progress.done) of \(item.progress.total) parts, \(item.progress.failed) failed" + (item.work.waiting.map { ", waiting (\($0.reason.rawValue))" } ?? ""))
        }
        return lines.joined(separator: "\n")
    }

    /// A new, unsent issue with the report in it. `whole` is false when it was too long, and
    /// the user has to paste it.
    func address(_ words: String = "") -> (url: URL, whole: Bool) {
        func url(_ body: String) -> URL { Self.page.appending(queryItems: [URLQueryItem(name: "body", value: body)]) }
        let full = url("```\n" + text(words) + "\n```")
        return full.absoluteString.utf8.count <= Self.longestAddress ? (full, true) : (url("Paste the report here. The app copied it for you."), false)
    }

    private static var processor: String {
        #if arch(arm64)
        "Apple silicon"
        #else
        "Intel"
        #endif
    }
}
