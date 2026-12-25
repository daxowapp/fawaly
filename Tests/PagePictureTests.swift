import AppKit
import SwiftUI
import Testing
@testable import FawalyApp

/// Draws every page with a made-up team, in both languages, so that a change can be looked
/// at before anyone uses it. Nothing is sent and nothing of the user's is read;
/// the news page reads its public feeds.
///
///     TEST_RUNNER_FAWALY_PICTURES=/tmp/pages xcodebuild test -only-testing:…/PagePictures …
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FAWALY_PICTURES"] != nil))
struct PagePictures {
    private static let team = TeamSettings(primary: .claude, advisor: .codex, workers: [.zai, .minimax, .kimi, .ollama], designer: .gemini)

    private func model(arabic: Bool, trouble: Bool = false, cloud: Date? = nil) throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-pictures-" + UUID().uuidString)
        var state = WorkshopState()
        state.onboardingVersion = 2
        state.arabic = arabic
        state.team = Self.team
        state.advisors.mode = .important
        state.delegationPolicy = DelegationPolicy()
        state.delegationPolicy?.orders = ["code": [.minimax, .zai, .kimi, .ollama]]
        try WorkshopStore(root: root).save(state)
        for agent in [EngineAgent.zai, .minimax, .ollama] {
            var assistant = APIAssistant.suggested(agent)
            if assistant.model.isEmpty { assistant.model = "llama3.2" }
            try APIAssistantStore(root: root).save(assistant)
        }
        var asked = ConsultRecord(caller: .claude, reason: .plan, provider: EngineAgent.codex.providerID, model: "gpt", modeAtStart: .important,
                                  question: arabic ? "نقسّم صفحة الدفع لخطوتين ولا نسيبها صفحة واحدة؟" : "Split the checkout in two steps, or keep one page?", context: nil,
                                  rounds: [ConsultRound(index: 1, prompt: "", advice: arabic ? "صفحة واحدة، مع ملخص ثابت." : "One page, with a summary that stays in view.", status: "completed", startedAt: Date(), finishedAt: Date())], created: Date())
        asked.status = .closed
        asked.decision = .adopted
        try ConsultLog(root: root).insert(asked)

        let model = AppModel(root: root, setupDependencies: .init(
            executable: { _ in URL(fileURLWithPath: "/usr/bin/true") }, install: { _ in URL(fileURLWithPath: "/usr/bin/true") },
            signIn: { _, _, _ in }, verify: { $0 != .kimi }, signOut: { _ in }))
        func job(_ worker: EngineAgent, _ status: String, _ ar: String, _ en: String, ago: TimeInterval, change: (inout TeamJob) -> Void = { _ in }) -> TeamJob {
            var job = TeamJob(primary: .claude, worker: worker, title: arabic ? ar : en)
            job.status = status
            job.started = Date().addingTimeInterval(-ago - 90)
            job.finished = status == "running" ? nil : Date().addingTimeInterval(-ago)
            job.result = status == "running" ? nil : (arabic ? "خلصت الشغل واختبرته." : "Done and tested.")
            change(&job)
            return job
        }
        let accepted: (inout TeamJob) -> Void = {
            $0.changedFiles = ["Sources/Checkout.swift", "Tests/CheckoutTests.swift"]; $0.changedFileCount = 2
            $0.reviews = [TeamReview(decision: .accepted, primary: .claude, summary: arabic ? "الشغل مظبوط." : "Works as asked.", verification: "swift test", score: 5)]
        }
        model.pose(agents: [.codex, .claude, .gemini, .zai, .minimax, .ollama],
                   health: trouble ? [TeamIssue(problem: .signInNeeded, agent: .kimi), TeamIssue(problem: .limitReached, agent: .ollama)] : [],
                   jobs: [job(.zai, "running", "صفحة الدفع: كتابة الكود", "Checkout page: write the code", ago: 0),
                          job(.minimax, "reviewed", "اختبارات صفحة الدفع", "Tests for the checkout page", ago: 900, change: accepted),
                          job(.zai, "needs_handoff", "ترجمة الرسائل للعربي والإنجليزي في كل شاشات التطبيق", "Translate every message in the app to Arabic and English", ago: 4_000) { $0.changedFileCount = 3; $0.changedFiles = ["a.strings"] },
                          job(.gemini, "reviewed", "تصميم صفحة الدفع", "Design the checkout page", ago: 9_000, change: accepted),
                          job(.minimax, "handed_over", "مراجعة الأمان", "Security review", ago: 20_000) { $0.handedTo = .zai; $0.failed = true }],
                   cooldowns: [.minimax: Cooldown(reason: .plan, until: Date().addingTimeInterval(5_400))],
                   limits: [.codex: PlanLimits(windows: [.init(minutes: 300, used: 35, resets: Date().addingTimeInterval(7_000)), .init(minutes: 10_080, used: 61, resets: Date().addingTimeInterval(300_000))]),
                            .minimax: PlanLimits(windows: [.init(minutes: 300, used: 100, resets: Date().addingTimeInterval(5_400))])],
                   cloud: cloud)
        return model
    }

    private func draw(_ page: AppPage, _ model: AppModel, dark: Bool = false, height: CGFloat, folds: Bool = false, to name: String) async throws {
        try await draw(WorkshopLayout(page: .constant(page)).environmentObject(model).environment(\.showsFolds, folds), dark: dark, size: NSSize(width: 1060, height: height), to: name)
    }

    private func draw(_ content: some View, dark: Bool, size: NSSize, to name: String) async throws {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(1_200))
        view.layoutSubtreeIfNeeded()
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["FAWALY_PICTURES"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(name + ".png"))
        window.close()
    }

    @Test func everyPage() async throws {
        for arabic in [true, false] {
            let model = try model(arabic: arabic), language = arabic ? "ar" : "en"
            for page in AppPage.allCases {
                try await draw(page, model, dark: !arabic, height: 760, to: "\(language)-\(page.rawValue)")
                try await draw(page, model, height: 2_000, folds: true, to: "\(language)-\(page.rawValue)-whole")
            }
            try await draw(.home, try self.model(arabic: arabic, trouble: true), height: 1_100, to: "\(language)-home-trouble")
            try await draw(.connection, try self.model(arabic: arabic, trouble: true), height: 1_100, to: "\(language)-connection-trouble")
            try await draw(.home, try self.model(arabic: arabic), height: 1_100, to: "\(language)-home-cloud-offer")
            try await draw(.connection, try self.model(arabic: arabic, cloud: Date()), height: 2_000, folds: true, to: "\(language)-connection-cloud-connected")
            for cloud in [nil, Date()] {
                try await draw(CloudGuideView().environmentObject(try self.model(arabic: arabic, cloud: cloud)), dark: !arabic, size: NSSize(width: 620, height: 600), to: "\(language)-cloud-guide" + (cloud == nil ? "" : "-connected"))
            }
        }
    }
}
