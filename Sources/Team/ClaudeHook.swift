import Foundation

/// Hooks in the user's Claude Code settings that make the team part of the work.
/// MCP instructions are only advice, and a model can skip them. These hooks give
/// Claude Code its orders when a session starts and with every request, hold its
/// direct edits in an approved project until it has delegated or the user has
/// agreed, and tell the user after each reply who did the work.
/// Every failure in here lets the work go on.
struct ClaudeHook: Sendable {
    let root: URL
    var home = FileManager.default.homeDirectoryForCurrentUser

    private static let editTools = "Edit|Write|MultiEdit|NotebookEdit"
    /// Claude Code event, the argument the engine receives, and the tools it covers.
    private static let events: [(name: String, argument: String, matcher: String?)] = [
        ("SessionStart", "session-start", nil), ("UserPromptSubmit", "prompt", nil),
        ("PreToolUse", "pre-tool-use", editTools), ("PostToolUse", "post-tool-use", editTools), ("Stop", "stop", nil)
    ]

    // MARK: The user's settings file

    private var file: UserSettingsFile {
        UserSettingsFile(home.appendingPathComponent(".claude/settings.json"),
                         unreadable: "Claude Code's settings file could not be read, so it was left as it is. Fix ~/.claude/settings.json and retry.")
    }
    private var launcher: String { ClientLauncher(root: root).url.path }
    private var quotedLauncher: String { "'" + launcher.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func readSettings() throws -> [String: Any] { try file.read() }
    private func writeSettings(_ settings: [String: Any]) throws { try file.write(settings) }

    private func command(_ argument: String) -> String {
        // An app deleted by hand must not leave an error on every edit.
        "[ -x \(quotedLauncher) ] && \(quotedLauncher) hook \(argument) 2>/dev/null || true"
    }

    private func isOurs(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.contains(quotedLauncher + " hook ") == true
    }

    /// Drops only this app's handlers, and a group or event only when that empties it.
    private func stripped(_ settings: [String: Any]) -> (settings: [String: Any], found: Bool) {
        guard var hooks = settings["hooks"] as? [String: Any] else { return (settings, false) }
        var found = false
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept = groups.compactMap { group -> [String: Any]? in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return group }
                let others = handlers.filter { !isOurs($0) }
                guard others.count != handlers.count else { return group }
                found = true
                var group = group
                group["hooks"] = others
                return others.isEmpty ? nil : group
            }
            hooks[event] = kept.isEmpty && !groups.isEmpty ? nil : kept
        }
        guard found else { return (settings, false) }
        var settings = settings
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return (settings, true)
    }

    func install() throws {
        guard try !isInstalled(readSettings()) else { return }
        var settings = stripped(try readSettings()).settings
        guard var hooks = (settings["hooks"] ?? [String: Any]()) as? [String: Any] else { throw file.unreadable }
        for event in Self.events {
            var group: [String: Any] = ["hooks": [["type": "command", "command": command(event.argument), "timeout": 10] as [String: Any]]]
            group["matcher"] = event.matcher
            guard let groups = (hooks[event.name] ?? [Any]()) as? [Any] else { throw file.unreadable }
            hooks[event.name] = groups + [group]
        }
        settings["hooks"] = hooks
        try writeSettings(settings)
    }

    var installed: Bool {
        guard let settings = try? readSettings(), settings["disableAllHooks"] as? Bool != true else { return false }
        return isInstalled(settings)
    }

    private func isInstalled(_ settings: [String: Any]) -> Bool {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return Self.events.allSatisfy { event in
            let groups = hooks[event.name] as? [[String: Any]] ?? []
            return groups.contains { group in
                group["matcher"] as? String == event.matcher
                    && (group["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command(event.argument) }
            }
        }
    }

    func remove() throws {
        let result = stripped(try readSettings())
        if result.found { try writeSettings(result.settings) }
    }
}

/// Answers the hook events of one conversation with the primary.
struct ClaudeHookResponder {
    /// Edits this small are quicker to make than to explain to a worker.
    static let smallEditLines = 5
    static let smallEditsPerRequest = 3
    let bridge: EngineBridge
    private var configuration: EngineConfiguration { bridge.configuration }
    private var primary: EngineAgent { bridge.client ?? .claude }
    /// What the user calls it.
    private var lead: String { primary == .claude ? "Claude" : primary.label }

    /// What to print for a hook event, if anything. Nil lets Claude Code carry on.
    func respond(_ event: String, input: Data) -> [String: Any]? {
        guard let state = try? WorkshopStore(root: configuration.root).load(), let team = state.team, team.primary == primary,
              let input = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else { return nil }
        switch event {
        case "session-start": return sessionStarted(state, team, input)
        case "prompt": return promptSubmitted(state, team, input)
        case "pre-tool-use": return beforeEdit(state, team, input)
        case "post-tool-use": afterEdit(team, input); return nil
        case "stop": return stopped(state, team, input)
        default: return nil
        }
    }

    private func names(_ agents: [EngineAgent]) -> String { agents.map(\.label).joined(separator: ", ") }

    private func file(_ input: [String: Any]) -> URL? {
        (input["session_id"] as? String).flatMap { ClaudeSession.file($0, root: configuration.root) }
    }

    private func sessionStarted(_ state: WorkshopState, _ team: TeamSettings, _ input: [String: Any]) -> [String: Any]? {
        ClaudeSession.forgetOld(root: configuration.root)
        // A resumed or compacted conversation keeps what it already did.
        if let file = file(input), ClaudeSession.load(file) == nil { ClaudeSession().save(file) }
        let ready = team.supporters.filter(bridge.isReady), waiting = team.supporters.filter { !ready.contains($0) }
        let workers = (try? bridge.projectWorkers()) ?? []
        let limited = team.workers.filter { (try? bridge.standing($0, state)) == .limitReached }
        let spent = team.workers.filter { (try? bridge.standing($0, state)) == .resting }
        let paid = team.workers.filter { (try? bridge.standing($0, state)) == .payPerUse }
        var text = "The user set up a Fawaly team in Sudo Interns and wants you to use it. You are its primary agent, and it is reached through the fawaly_team MCP tools."
        if workers.isEmpty { text += " No worker is connected right now, so do the work yourself." }
        else {
            text += " Workers ready now: \(names(workers)). For any request that changes files or needs real investigation, call roster_get and delegate the work before editing anything yourself. Then inspect the changed files, run checks and record a review."
            if state.allowDirectEdits != true { text += " In projects the user approved, your direct edits are held until you have delegated." }
        }
        if let advisor = team.advisor, ready.contains(advisor), state.advisors.mode == .important {
            text += " Consult \(advisor.label) on your plan before the first project delegation."
        }
        if let designer = team.designer { text += " " + designOrder(designer) }
        let folder = folder(input)
        if !workers.isEmpty || team.designer != nil { text += folder.order }
        if !waiting.isEmpty { text += " Not connected: \(names(waiting)). If the user expects them, tell the user to open Sudo Interns and press Fix everything." }

        var notice: String
        switch (workers.isEmpty, state.arabic) {
        case (false, true): notice = "الفواعلي شغّال. \(lead) هيوزّع الشغل على: \(names(workers))."
        case (false, false): notice = "Sudo Interns is on. \(lead) will hand work to: \(names(workers))."
        case (true, true): notice = "الفواعلي متوصل، بس مفيش عامل جاهز، فالشغل مش هيتوزّع. افتح التطبيق واضغط «صلّح كل حاجة»."
        case (true, false): notice = "Sudo Interns is connected, but no worker is ready, so no work will be handed over. Open the app and press Fix everything."
        }
        if let designer = team.designer {
            if let problem = bridge.designerProblem(arabic: state.arabic) {
                notice += state.arabic ? " ⚠️ مستشار التصميم مش متاح: \(problem). افتح التطبيق واضغط «أصلح الآن»." : " ⚠️ Your design advisor is not available: \(problem). Open the app and press Fix now."
            } else { notice += state.arabic ? " وشغل التصميم (UI/UX) هيروح لـ\(designer.label)." : " UI/UX work goes to \(designer.label)." }
        }
        if !limited.isEmpty { notice += state.arabic ? " وصل حد الطلبات اليومي: \(names(limited))." : " Reached its daily request limit: \(names(limited))." }
        if !spent.isEmpty { notice += state.arabic ? " وصل لحده وواخد راحة مؤقتة: \(names(spent))." : " Resting because it reached a limit: \(names(spent))." }
        if !paid.isEmpty { notice += state.arabic ? " مش بياخد شغل لأنه بالدفع حسب الاستخدام: \(names(paid))." : " Gets no work because it bills per use: \(names(paid))." }
        if !workers.isEmpty {
            if !waiting.isEmpty { notice += state.arabic ? " مش متوصل: \(names(waiting))." : " Not connected: \(names(waiting))." }
            if folder.approved == false {
                notice += state.arabic ? " الفولدر ده لسه مش مسموح للفواعليه يعدّلوا فيه، فهيرجّعوا شغلهم نص بس. اسمح بيه من التطبيق: «فولدر المشروع»." : " Workers may not edit this folder yet, so they only send text back. Allow it in the app under Project folder."
            } else if (try? configuration.approvedWorkspaces().isEmpty) == true {
                notice += state.arabic ? " لسه مفيش فولدر مشروع مسموح للعمال يعدّلوا فيه." : " No project folder is approved for workers to edit yet."
            }
        }
        return ["systemMessage": notice, "hookSpecificOutput": ["hookEventName": "SessionStart", "additionalContext": text]]
    }

    /// The rule for interface work, or what to do while the design advisor cannot take it.
    private func designOrder(_ designer: EngineAgent) -> String {
        if let problem = bridge.designerProblem(arabic: false) {
            return "The user's design advisor for UI/UX is \(designer.label), and it cannot take work now: \(problem). If this request has a UI or UX part, tell the user so before anything else, and ask whether to wait for it or go on without it. Never do the design silently yourself."
        }
        return "The user's design advisor is \(designer.label), the reference for UI and UX: screens, components, colours, layout, responsive behaviour, design systems, usability and reviews of how something looks. Split every such part out and hand it over with the fawaly_team delegate tool and kind \"design\", before or while the rest is built. Do not design it yourself or give it to another worker."
    }

    /// Every request restates the order, because a long conversation forgets its start.
    private func promptSubmitted(_ state: WorkshopState, _ team: TeamSettings, _ input: [String: Any]) -> [String: Any]? {
        guard let file = file(input) else { return nil }
        var session = ClaudeSession.load(file) ?? ClaudeSession()
        session.beginRequest()
        session.save(file)
        let workers = (try? bridge.projectWorkers()) ?? []
        let design = team.designer.map { designOrder($0) + folder(input).order }
        guard !workers.isEmpty else { return design.map { ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": "Fawaly is on for this request. " + $0]] } }
        var text = "Fawaly is on for this request. If it needs file changes or investigation, split it into bounded pieces and hand them to the team with the fawaly_team delegate tool (\(names(workers))) before doing any of it yourself, then review the results." + (workers.count > 1 && state.delegationPolicy?.oneAtATime != true ? " When the pieces do not depend on each other, send them together with delegate_batch, so that several workers run at once." : "") + " Answer questions and make one-line changes directly."
        text += design.map { " " + $0 } ?? folder(input).order
        return ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": text]]
    }

    /// Whether workers may change files where this conversation runs, and what that means
    /// for the primary. Nothing is said when the folder is not known.
    private func folder(_ input: [String: Any]) -> (approved: Bool?, order: String) {
        guard let path = input["cwd"] as? String, path.hasPrefix("/") else { return (nil, "") }
        guard let project = project(at: path) else { return (false, " The user has not approved this folder for workers, so leave cwd out: they return text and you write the files.") }
        return (true, " The user approved this project for workers. When a piece creates or changes files, pass cwd \"\(project)\" so that the worker writes them itself.")
    }

    /// The approved project an edit belongs to.
    private func project(_ input: [String: Any]) -> String? {
        let tool = input["tool_input"] as? [String: Any]
        guard let path = tool?["file_path"] as? String ?? tool?["notebook_path"] as? String, path.hasPrefix("/") else { return nil }
        return project(at: path)
    }

    private func project(at path: String) -> String? {
        guard let projects = try? configuration.approvedWorkspaces() else { return nil }
        let target = Self.located(path)
        return projects.first { target == $0 || target.hasPrefix($0 + "/") }
    }

    /// The real location of a file that may not exist yet.
    static func located(_ path: String) -> String {
        var current = URL(fileURLWithPath: path).standardizedFileURL, missing: [String] = []
        while current.path != "/", !FileManager.default.fileExists(atPath: current.path) {
            missing.append(current.lastPathComponent)
            current.deleteLastPathComponent()
        }
        return missing.reversed().reduce(current.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.path
    }

    static func isSmall(_ input: [String: Any]) -> Bool {
        guard let tool = input["tool_input"] as? [String: Any], tool["replace_all"] as? Bool != true,
              let old = tool["old_string"] as? String, let new = tool["new_string"] as? String else { return false }
        return [old, new].allSatisfy { $0.split(separator: "\n", omittingEmptySubsequences: false).count <= smallEditLines }
    }

    private static func isInterface(_ input: [String: Any]) -> Bool {
        guard let tool = input["tool_input"] as? [String: Any], let path = tool["file_path"] as? String else { return false }
        let parts = [tool] + (tool["edits"] as? [[String: Any]] ?? [])
        return DesignWork.isInterface(path, content: parts.flatMap { part in ["content", "old_string", "new_string"].compactMap { part[$0] as? String } }.joined(separator: "\n"))
    }

    private func designed(_ session: ClaudeSession) -> Bool {
        (try? session.delegated(root: configuration.root))?.contains(where: \.isDesign) == true
    }

    /// Interface files wait for the design advisor. When it cannot take work, the user
    /// decides, so nobody finds out later that the design was made without it.
    private func holdDesign(_ state: WorkshopState, _ designer: EngineAgent, _ project: String, _ session: inout ClaudeSession, _ file: URL) -> [String: Any]? {
        let problem = bridge.designerProblem(arabic: state.arabic)
        let first = session.designHeld == nil && problem == nil
        session.designHeld = first ? .refused : .asked
        guard session.save(file) else { return nil }
        if first {
            return decision("deny", "This is an interface file, and the user's design advisor, \(designer.label), is the reference for UI/UX. Call the fawaly_team delegate tool with kind \"design\", cwd \"\(project)\" and a precise brief: the screen, its purpose, its states and the constraints. After it has answered you can edit here to build on or fix the result. If this is one small change the user spelled out, make the edit again and the user will be asked.")
        }
        if let problem {
            return decision("ask", state.arabic
                ? "⚠️ الفواعلي: مستشار التصميم مش متاح (\(problem))، و\(lead) عايز يعمل جزء التصميم بنفسه. توافق؟ أو ارفض، وافتح الفواعلي واضغط «أصلح الآن»."
                : "⚠️ Sudo Interns: your design advisor is not available (\(problem)), and \(lead) wants to do the design part itself. Allow it? Or decline, open Sudo Interns and press Fix now.")
        }
        return decision("ask", state.arabic
            ? "الفواعلي: \(lead) عايز يعدّل واجهة بنفسه من غير ما يرجع لمستشار التصميم (\(designer.label)). توافق؟"
            : "Sudo Interns: \(lead) wants to change an interface itself without your design advisor (\(designer.label)). Allow it?")
    }

    private func beforeEdit(_ state: WorkshopState, _ team: TeamSettings, _ input: [String: Any]) -> [String: Any]? {
        guard state.allowDirectEdits != true, let project = project(input), let file = file(input) else { return nil }
        var session = ClaudeSession.load(file) ?? ClaudeSession()
        let small = Self.isSmall(input) && session.direct < Self.smallEditsPerRequest
        if !small, let designer = team.designer, Self.isInterface(input) {
            if session.designHeld == .allowed { return nil }
            if !designed(session) { return holdDesign(state, designer, project, &session, file) }
        }
        guard !small, session.held != .allowed, (try? session.delegated(root: configuration.root).isEmpty) == true,
              let workers = try? bridge.projectWorkers(), !workers.isEmpty else { return nil }
        let repeated = session.held != .notYet
        session.held = repeated ? .asked : .refused
        // An edit is never held on a record that could not be kept, or it could be held forever.
        guard session.save(file) else { return nil }
        if repeated {
            return decision("ask", state.arabic
                ? "الفواعلي: \(lead) عايز يعدّل بنفسه من غير ما يوزّع الشغل على الفريق (\(names(workers))). توافق؟"
                : "Sudo Interns: \(lead) wants to edit this itself instead of delegating to your team (\(names(workers))). Allow it?")
        }
        return decision("deny", "The user's Fawaly team does the editing in this project. Call the fawaly_team delegate tool with cwd \"\(project)\" and a precise brief (ready: \(names(workers))), then inspect and review the result. After you have delegated, you can edit here to fix or finish the work. If this is one small change the user spelled out, make the edit again and the user will be asked.")
    }

    private func decision(_ kind: String, _ reason: String) -> [String: Any] {
        ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": kind, "permissionDecisionReason": reason]]
    }

    /// Counts an edit Claude Code made itself. One that went through after the user was
    /// asked means they agreed, so they are not asked again for the same request.
    private func afterEdit(_ team: TeamSettings, _ input: [String: Any]) {
        guard project(input) != nil, let file = file(input), var session = ClaudeSession.load(file) else { return }
        if team.designer != nil, !Self.isSmall(input), Self.isInterface(input) {
            session.interfaceEdits = (session.interfaceEdits ?? 0) + 1
            if session.designHeld == .asked { session.designHeld = .allowed }
        }
        if session.held == .asked { session.held = .allowed }
        session.direct += 1
        session.directTotal += 1
        session.seen = Date()
        session.save(file)
    }

    /// Tells the user who did the work. A reply that changed nothing says nothing.
    private func stopped(_ state: WorkshopState, _ team: TeamSettings, _ input: [String: Any]) -> [String: Any]? {
        guard let file = file(input), var session = ClaudeSession.load(file), let jobs = try? session.delegated(root: configuration.root) else { return nil }
        let direct = session.direct
        var missedDesign = ""
        if let designer = team.designer, !jobs.contains(where: \.isDesign),
           (session.interfaceEdits ?? 0) > 0 || jobs.contains(where: { $0.interfaceFiles != nil }) {
            let problem = bridge.designerProblem(arabic: state.arabic)
            if problem == nil, state.allowDirectEdits != true, session.designHeld != .allowed, session.designReminded != true, input["stop_hook_active"] as? Bool != true {
                session.designReminded = true
                // Without a record of it, this could hold the conversation again and again.
                if session.save(file) {
                    return ["decision": "block", "reason": "Interface files changed in this request, and the user's design advisor, \(designer.label), has not seen them. Call the fawaly_team delegate tool with kind \"design\" to review and improve that part, act on what it finds, then finish."]
                }
            }
            missedDesign = state.arabic
                ? " ⚠️ جزء التصميم ما راحش لمستشار التصميم (\(designer.label))" + (problem.map { "، لأن \($0)" } ?? "") + "."
                : " ⚠️ The design part did not go to your design advisor (\(designer.label))" + (problem.map { ", because \($0)" } ?? "") + "."
        }
        guard !jobs.isEmpty || direct > 0 else { return nil }
        let workers = EngineAgent.allCases.compactMap { agent -> String? in
            let own = jobs.filter { $0.worker == agent }, design = own.filter(\.isDesign).count
            guard !own.isEmpty else { return nil }
            return "\(agent.label) × \(own.count)" + (design == 0 ? "" : state.arabic ? " (تصميم \(design))" : " (design \(design))")
        }.joined(separator: ", ")
        let notice: String
        if jobs.isEmpty {
            notice = state.arabic ? "الفواعلي: الطلب ده ما اتوزّعش. \(lead) عمل \(direct) تعديل بنفسه." : "Sudo Interns: nothing was handed over for this request. \(lead) made \(direct) edits itself."
        } else if direct == 0 {
            notice = state.arabic ? "الفواعلي: الشغل اتوزّع على \(workers)." : "Sudo Interns: work was handed to \(workers)."
        } else {
            notice = state.arabic ? "الفواعلي: الشغل اتوزّع على \(workers). و\(lead) عمل \(direct) تعديل بنفسه." : "Sudo Interns: work was handed to \(workers). \(lead) also made \(direct) edits itself."
        }
        return ["systemMessage": notice + missedDesign]
    }
}

/// What one Claude Code conversation has done. Holds no text from it.
struct ClaudeSession: Codable {
    enum Held: String, Codable { case notYet, refused, asked, allowed }
    static let keptDays = 7
    var started = Date()
    /// When the user's latest request came in. Each request is its own piece of work.
    var request = Date()
    var seen = Date()
    var held = Held.notYet
    /// Files changed without a worker, for the latest request and in total.
    var direct = 0
    var directTotal = 0
    /// The same for interface files, which wait for the design advisor. Nil in older records.
    var designHeld: Held?
    var interfaceEdits: Int?
    /// Claude Code was already sent back once to ask the design advisor.
    var designReminded: Bool?

    static func folder(root: URL) -> URL { root.appendingPathComponent("claude-sessions", isDirectory: true) }

    static func file(_ id: String, root: URL) -> URL? {
        guard id.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else { return nil }
        return folder(root: root).appendingPathComponent(id + ".json")
    }

    static func load(_ file: URL) -> ClaudeSession? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ClaudeSession.self, from: $0) }
    }

    @discardableResult
    func save(_ file: URL) -> Bool {
        do {
            try Paths.ensurePrivateDirectory(file.deletingLastPathComponent())
            try JSONEncoder().encode(self).write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    static func files(root: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder(root: root), includingPropertiesForKeys: nil)) ?? []
    }

    static func forgetOld(root: URL) {
        let oldest = Date().addingTimeInterval(-Double(keptDays) * 86_400)
        for file in files(root: root) where (load(file)?.seen ?? .distantPast) < oldest { try? FileManager.default.removeItem(at: file) }
    }

    mutating func beginRequest() {
        request = Date()
        seen = request
        held = .notYet
        direct = 0
        designHeld = nil
        interfaceEdits = nil
        designReminded = nil
    }

    /// Work handed over for the latest request. Work from an earlier one still
    /// counts while it runs or waits for this primary's review.
    func delegated(root: URL) throws -> [TeamJob] {
        try TeamJobLog(root: root).recent(limit: 50).filter { job in
            job.primary?.takesDelegationRules == true && job.byUser != true && job.started >= started
                && (job.started >= request || job.status == "running" || job.reviewRequired || job.finished.map { $0 >= request } == true)
        }
    }
}

/// Shown in the app, so the user can tell whether the team is really being used.
struct TeamPulse: Equatable, Sendable {
    /// Nil until Claude Code has opened a conversation with the team connected.
    var lastSeen: Date?
    /// Over the past week.
    var delegated = 0
    var directEdits = 0

    static func read(root: URL, jobs: [TeamJob], now: Date = Date()) -> TeamPulse {
        let sessions = ClaudeSession.files(root: root).compactMap(ClaudeSession.load)
        let since = now.addingTimeInterval(-Double(ClaudeSession.keptDays) * 86_400)
        return TeamPulse(lastSeen: sessions.map(\.seen).max(),
                         delegated: jobs.filter { $0.primary?.takesDelegationRules == true && $0.byUser != true && $0.started >= since }.count,
                         directEdits: sessions.reduce(0) { $0 + $1.directTotal })
    }
}
