import Foundation
import Testing
@testable import FawalyApp

private let now = Date(timeIntervalSince1970: 1_796_730_000)

private let codexOutput = """
{"id":0,"result":{"userAgent":"x","platformOs":"macos"}}
{"method":"configWarning","params":{"summary":"\\"id\\": 1"}}
{"id":1,"result":{"rateLimits":{"limitId":"other","primary":{"usedPercent":99}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1796733600},"secondary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":1797000000}}}}}

"""

private func minimax(_ status: Int = 1, code: Int = 0) -> Data {
    Data("""
    {"model_remains":[{"model_name":"general","current_interval_used_percent":"8%","current_interval_total_percent":"100%","current_interval_status":\(status),"end_time":1796731215319,"remains_time":1553506,
    "current_weekly_used_percent":"19%","current_weekly_total_percent":"100%","current_weekly_status":1,"weekly_end_time":1797274353000,"weekly_remains_time":544690664}],"base_resp":{"status_code":\(code),"status_msg":"success"}}
    """.utf8)
}

@Test func codexLimitsComeFromItsOwnAnswerAmongTheOtherLines() throws {
    let limits = try #require(PlanLimits.codex(codexOutput, now: now))
    #expect(limits.windows == [.init(minutes: 300, used: 25, resets: Date(timeIntervalSince1970: 1_796_733_600)), .init(minutes: 10_080, used: 7, resets: Date(timeIntervalSince1970: 1_797_000_000))])
    #expect(limits.line(arabic: false, now: now) == "5-hour limit: 25% used · Weekly limit: 7% used")
    #expect(PlanLimits.codex(#"{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":1}"#) == nil)
    let half = String(codexOutput.dropLast(30))
    #expect(PlanLimits.codexReply(half) == nil, "half an answer is not an answer")
    let old = try #require(PlanLimits.codex(#"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":120,"windowDurationMins":null,"resetsAt":null},"secondary":null}}}"#, now: now))
    #expect(old.windows == [.init(minutes: nil, used: 100, resets: nil)])
}

@Test func minimaxLimitsAreReadAsDocumented() throws {
    let limits = try #require(PlanLimits.minimax(minimax(), now: now))
    #expect(limits.windows.map(\.used) == [8, 19] && limits.windows.map(\.minutes) == [300, 10_080])
    #expect(limits.windows.first?.resets == Date(timeIntervalSince1970: 1_796_731_215.319))
    #expect(PlanLimits.minimax(minimax(2), now: now)?.windows.first?.used == 100)
    #expect(PlanLimits.minimax(minimax(3), now: now)?.windows.map(\.minutes) == [10_080], "a window without a limit is not shown")
    #expect(PlanLimits.minimax(minimax(code: 1016)) == nil)
    #expect(PlanLimits.minimax(Data("<html>".utf8)) == nil)
}

@Test func aLimitThatStartedOverIsNoLongerShown() throws {
    let limits = try #require(PlanLimits.minimax(minimax(), now: now))
    #expect(limits.current(now.addingTimeInterval(1_300)).map(\.minutes) == [10_080])
    #expect(limits.line(arabic: true, now: now.addingTimeInterval(700_000)) == nil)
}

@Test func aConnectionTestedAtAUsedUpPlanSaysWhatEndedAndWhenItStartsOver() throws {
    #expect(PlanLimit.names(WorkerProcess.stoppedPrefix + "API Error: Request rejected (429) · Token Plan usage limit reached: Upgrade your Token Plan or purchase Credits for more usage. (2056)"))
    let running = try #require(PlanLimits.minimax(minimax(), now: now)), full = try #require(PlanLimits.minimax(minimax(2), now: now))
    #expect(running.usedUp(now) == nil && full.usedUp(now)?.minutes == 300)
    #expect(full.usedUp(now.addingTimeInterval(1_300)) == nil, "it started over since")
    let both = PlanLimits(windows: [.init(minutes: 300, used: 100, resets: now + 60), .init(minutes: 10_080, used: 100, resets: now + 900)], read: now)
    #expect(both.usedUp(now)?.minutes == 10_080, "the work waits for the later one")
    let note = PlanLimits.savedNote(full, arabic: false, now: now)
    #expect(note.hasPrefix("The key works and your settings are saved. The 5-hour limit is used up and starts over at "))
    #expect(PlanLimits.savedNote(full, arabic: true, now: now).contains("حد 5 ساعات خلص وبيبدأ من جديد"))
    for unknown in [nil, running] { #expect(PlanLimits.savedNote(unknown, arabic: false, now: now).contains("did not say when")) }
}

@Test func onlyAPlanKeyAsksForMinimaxLimits() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-limits-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(root)
    defer { try? FileManager.default.removeItem(at: root) }
    var reader = PlanLimitsReader(configuration: EngineConfiguration(root: root))
    reader.credential = { _ in "plan-key" }
    reader.transport = { request in
        #expect(request.url == PlanLimits.minimaxAddress && request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == "Bearer plan-key")
        return (minimax(), 200)
    }
    #expect(await reader.read(.minimax) == nil, "nothing is connected yet")
    let store = APIAssistantStore(root: root)
    try store.save(.preset(.minimax))
    #expect(await reader.read(.minimax) == nil, "a pay-per-use key has no plan")
    try store.save(.suggested(.minimax))
    #expect(await reader.read(.minimax)?.windows.count == 2)
    #expect(await reader.read(.minimax, key: "plan-key")?.windows.count == 2, "a key that is not saved yet")
    #expect(await reader.read(.zai, key: "plan-key") == nil)
    #expect(await reader.read(.zai) == nil && !PlanLimits.readable.contains(.claude))
}

@Test func aProgramThatWaitsForMoreInputIsStoppedOnceItsAnswerIsThere() async throws {
    let directory = FileManager.default.temporaryDirectory
    var command = LoginCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "read line; echo \"got $line\"; cat > /dev/null; echo late"], environment: [:], directory: directory, input: "hello\n")
    command.finished = { $0.contains("got hello\n") }
    let started = Date(), reply = try await LoginProcess.run(command, timeout: 10)
    #expect(reply.exitCode == 0 && reply.output == "got hello\n" && Date().timeIntervalSince(started) < 5)
}

@Test func aPlanWithALittleLeftIsNotUsedUp() throws {
    let nearly = try #require(PlanLimits.codex(#"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":99.2,"windowDurationMins":300,"resetsAt":1796733600}}}}"#, now: now))
    #expect(nearly.windows.first?.used == 99 && nearly.usedUp(now) == nil)
}
