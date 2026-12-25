import Foundation

/// A small real task that ends the setup: a worker makes a page in a practice folder and
/// the user opens it. Nothing else shows that the whole way through the team works.
struct FirstTask: Sendable {
    struct Made: Equatable, Sendable { let job: TeamJob, page: URL }
    enum State: Equatable, Sendable { case running(since: Date), made(Made), failed(String) }

    var home = FileManager.default.homeDirectoryForCurrentUser
    static let seconds = 300
    /// Approved like any project of the user's, but it does not count as one.
    var folder: URL { home.appendingPathComponent(WorkshopCopy.englishName).appendingPathComponent("First task") }

    static func brief(arabic: Bool) -> String {
        """
        Make one file named index.html in this folder. If it is there already, replace it. It is a small, finished page that welcomes the user and says that their team of AI assistants works. Write it in \(arabic ? "simple Egyptian Arabic, right to left" : "English"). Keep all styles inside the file, use no scripts and nothing from the internet, and stay under 120 lines. Change nothing else. Answer with one sentence that says what you made.
        """
    }

    func run(_ bridge: EngineBridge, arabic: Bool) async throws -> Made {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try bridge.configuration.allowWorkspace(folder.path)
        let result = try await bridge.delegate(brief: Self.brief(arabic: arabic), cwd: project.path, provider: nil, timeout: Self.seconds,
                                               title: arabic ? "أول مهمة: صفحة ترحيب" : "First task: a welcome page", byUser: true)
        let page = project.appendingPathComponent("index.html")
        guard result.status == "completed", let job = try TeamJobLog(root: bridge.configuration.root).get(result.jobId) else { throw FawalyError.invalid(result.finalMessage) }
        // A worker can say it is done without having made anything.
        // And the app opens it, so it has to be the page itself, not a link to something else.
        guard job.changedFiles?.contains("index.html") == true, (try? page.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw FawalyError.invalid("The worker answered but did not make the page. Try again.")
        }
        return Made(job: job, page: page)
    }
}
