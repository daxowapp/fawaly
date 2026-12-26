import Foundation

/// Answers the hook events of one conversation with the primary, in the shape Claude Code
/// and Codex use. Every failure in here lets the work go on.
struct ClaudeHookResponder {
    /// Edits this small are quicker to make than to explain to a worker.
    static let smallEditLines = 5
    static let smallEditsPerRequest = 3
    let bridge: EngineBridge
    private var configuration: EngineConfiguration { bridge.configuration }
    private var primary: EngineAgent { bridge.client ?? .claude }
    /// What the user calls it.
    private var lead: String { primary == .claude ? "Claude" : primary.label }

    /// What to print for a hook event, if anything. Nil lets the primary carry on.
    func respond(_ event: String, input: Data) -> [String: Any]? {
        guard let input = try? JSONSerialization.jsonObject(with: input) as? [String: Any] else { return nil }
        return respond(event, input)
    }

    func respond(_ event: String, _ input: [String: Any]) -> [String: Any]? {
        guard let state = try? WorkshopStore(root: configuration.root).load(), let team = state.team, team.primary == primary else { return nil }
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
        case (true, true): notice = "الفواعلي متوصل، بس مفيش حد من الفريق جاهز، فالشغل مش هيتوزّع. افتح التطبيق واضغط «صلّح كل حاجة»."
        case (true, false): notice = "Sudo Interns is connected, but no worker is ready, so no work will be handed over. Open the app and press Fix everything."
        }
        if let designer = team.designer {
            if let problem = bridge.designerProblem(arabic: state.arabic) {
                notice += state.arabic ? " ⚠️ مستشار التصميم مش متاح: \(problem). " + bridge.designerAdvice(arabic: true) : " ⚠️ Your design advisor is not available: \(problem). " + bridge.designerAdvice(arabic: false)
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
                notice += state.arabic ? " لسه مفيش فولدر مشروع مسموح للفواعليه يعدّلوا فيه." : " No project folder is approved for workers to edit yet."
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
        // Where no hook can ask the user, the model asked in the chat, and this is the answer.
        let answered = !primary.asksAboutEdits && (session.held == .asked || session.designHeld == .asked)
        let held = session.held, designHeld = session.designHeld
        session.beginRequest()
        if answered {
            if held == .asked { session.held = .allowed }
            if designHeld == .asked { session.designHeld = .allowed }
        }
        session.save(file)
        let consent = answered ? " You asked the user whether you may edit files yourself, and your edits are open now. If their message agrees, go on. If it does not, leave the files alone and delegate." : ""
        let workers = (try? bridge.projectWorkers()) ?? []
        let design = team.designer.map { designOrder($0) + folder(input).order }
        guard !workers.isEmpty else {
            let text = design.map { "Fawaly is on for this request. " + $0 + consent } ?? consent.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": text]]
        }
        var text = "Fawaly is on for this request. If it needs file changes or investigation, split it into bounded pieces and hand them to the team with the fawaly_team delegate tool (\(names(workers))) before doing any of it yourself, then review the results." + (workers.count > 1 && state.delegationPolicy?.oneAtATime != true ? " When the pieces do not depend on each other, send them together with delegate_batch, so that several workers run at once." : "") + " Answer questions and make one-line changes directly."
        text += (design.map { " " + $0 } ?? folder(input).order) + consent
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
        HookEdit.read(input).lazy.compactMap { $0.path.hasPrefix("/") ? project(at: $0.path) : nil }.first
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
        let edits = HookEdit.read(input)
        return edits.count == 1 && edits[0].lines.map { $0 <= smallEditLines } == true
    }

    private static func isInterface(_ input: [String: Any]) -> Bool {
        HookEdit.read(input).contains { DesignWork.isInterface($0.path, content: $0.content) }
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
            return decision("deny", "This is an interface file, and the user's design advisor, \(designer.label), is the reference for UI/UX. Call the fawaly_team delegate tool with kind \"design\", cwd \"\(project)\" and a precise brief: the screen, its purpose, its states and the constraints. After it has answered you can edit here to build on or fix the result. \(insist)")
        }
        if let problem {
            return decision("ask", state.arabic
                ? "⚠️ الفواعلي: مستشار التصميم مش متاح (\(problem))، و\(lead) عايز يعمل جزء التصميم بنفسه. توافق؟ أو ارفض. " + bridge.designerAdvice(arabic: true)
                : "⚠️ Sudo Interns: your design advisor is not available (\(problem)), and \(lead) wants to do the design part itself. Allow it? Or decline. " + bridge.designerAdvice(arabic: false))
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
        return decision("deny", "The user's Fawaly team does the editing in this project. Call the fawaly_team delegate tool with cwd \"\(project)\" and a precise brief (ready: \(names(workers))), then inspect and review the result. After you have delegated, you can edit here to fix or finish the work. \(insist)")
    }

    private var insist: String {
        "If this is one small change the user spelled out, make the edit again" + (primary.asksAboutEdits ? " and the user will be asked." : ", and you will be told how to ask the user.") + " Do not write the file through a shell command instead."
    }

    /// Where a hook cannot put a question to the user, the model does it in the chat. The
    /// user's next message opens the edits.
    private func decision(_ kind: String, _ reason: String) -> [String: Any] {
        let asks = kind == "ask" && !primary.asksAboutEdits
        return ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": asks ? "deny" : kind,
                                       "permissionDecisionReason": asks ? "Only the user can allow this. Do not try again and do not use a shell command instead. End your turn by putting this question to the user in the chat, in their language, and wait for the answer: " + reason : reason]]
    }

    /// Counts an edit the primary made itself. One that went through after the user was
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

/// One file an edit would change, whatever its tool calls the fields.
struct HookEdit {
    var path: String
    var content: String
    /// The longer side of a replacement. Nil for a whole file.
    var lines: Int?

    /// Empty when the tool names no file.
    static func read(_ input: [String: Any]) -> [HookEdit] {
        guard let tool = input["tool_input"] as? [String: Any] else { return [] }
        let folder = input["cwd"] as? String ?? ""
        func located(_ path: String) -> String { path.hasPrefix("/") || folder.isEmpty ? path : folder + "/" + path }
        func text(_ part: [String: Any], _ keys: [String]) -> String? { keys.lazy.compactMap { part[$0] as? String }.first }
        if let patch = text(tool, ["command", "patch", "input", "patchText"]), patch.contains("*** Begin Patch") {
            return patched(patch).map { HookEdit(path: located($0.path), content: $0.content, lines: $0.lines) }
        }
        guard let path = text(tool, ["file_path", "notebook_path", "path", "filePath", "target_file"]) else { return [] }
        let old = ["old_string", "old_str"], new = ["new_string", "new_str"], whole = ["content", "contents", "file_text", "code_edit"]
        let parts = [tool] + (tool["edits"] as? [[String: Any]] ?? [])
        var lines: Int?
        if let old = text(tool, old), let new = text(tool, new), tool["replace_all"] as? Bool != true {
            lines = [old, new].map { $0.split(separator: "\n", omittingEmptySubsequences: false).count }.max()
        }
        return [HookEdit(path: located(path), content: parts.flatMap { part in [whole, old, new].compactMap { text(part, $0) } }.joined(separator: "\n"), lines: lines)]
    }

    private static func patched(_ patch: String) -> [HookEdit] {
        var edits: [HookEdit] = [], removed = 0, added = 0
        for line in patch.components(separatedBy: "\n") {
            if let kind = ["*** Update File: ", "*** Add File: ", "*** Delete File: "].first(where: line.hasPrefix) {
                edits.append(HookEdit(path: String(line.dropFirst(kind.count)).trimmingCharacters(in: .whitespaces), content: "", lines: kind.contains("Update") ? 0 : nil))
                (removed, added) = (0, 0)
            } else if let last = edits.indices.last, let sign = line.first, sign == "+" || sign == "-" {
                edits[last].content += line.dropFirst() + "\n"
                if sign == "+" { added += 1 } else { removed += 1 }
                if edits[last].lines != nil { edits[last].lines = max(added, removed) }
            }
        }
        return edits
    }
}

/// What one conversation with the primary has done. Holds no text from it.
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
    /// The primary was already sent back once to ask the design advisor.
    var designReminded: Bool?

    static func folder(root: URL) -> URL { root.appendingPathComponent("claude-sessions", isDirectory: true) }

    static func file(_ id: String, root: URL) -> URL? {
        guard id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else { return nil }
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
    /// Nil until the primary has opened a conversation with the team connected.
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
