import CoreFoundation
import Darwin
import Foundation
import Security

enum EngineCLI {
    private static let outputLock = NSLock()
    static func run(_ arguments: [String]) async -> Int32 {
        var root = Paths.rebuiltRoot()
        #if DEBUG
        if let testRoot = ProcessInfo.processInfo.environment["FAWALY_ENGINE_TEST_ROOT"], testRoot.hasPrefix("/") {
            root = URL(fileURLWithPath: testRoot, isDirectory: true)
        }
        #endif
        let configuration = EngineConfiguration(root: root)
        do {
            switch arguments.first {
            case "mcp":
                var previousInteraction: DarwinBoolean = true
                try preventKeychainPrompts(&previousInteraction)
                defer { SecKeychainSetUserInteractionAllowed(previousInteraction.boolValue) }
                let client: EngineAgent?
                if arguments.count == 1 { client = nil }
                else if arguments.count == 3, arguments[1] == "--client", let value = EngineAgent(rawValue: arguments[2]), EngineAgent.primaryAgents.contains(value) { client = value }
                else { throw FawalyError.invalid("Use: fawaly mcp --client codex|claude|gemini|cursor|copilot|devin|zed|other") }
                let server = EngineMCP(bridge: EngineBridge(configuration: configuration, client: client))
                // After a crash or a restart, opening the primary is enough for saved work to go on.
                Task.detached(priority: .utility) { LongWorkHost(configuration: configuration).keepRunning() }
                try await untilTerminated { try await server.serve() }
            case "work":
                // Started by the app or the primary's connection to do the saved long work.
                var previousInteraction: DarwinBoolean = true
                try preventKeychainPrompts(&previousInteraction)
                defer { SecKeychainSetUserInteractionAllowed(previousInteraction.boolValue) }
                let host = LongWorkHost(configuration: configuration), awake = SleepGuard()
                var runner = LongWorkRunner(configuration: configuration, bridge: { EngineBridge(configuration: configuration, client: $0) })
                runner.online = SystemState.online
                runner.keepAwake = { awake.keepAwake($0 && (try? WorkshopStore(root: configuration.root).load())?.preferences?.keepAwake != false) }
                runner.replaced = SystemState.replacementCheck(Bundle.main.executableURL)
                defer { host.forgetStart() }
                try await untilTerminated { [runner] in _ = try await runner.run() }
                // Whatever is left goes to the version of the app that replaced this one.
                host.forgetStart()
                host.ensureRunning()
                return 0
            case "hook":
                // Started by the primary around its own work. It must never get in the way of
                // the user's session, so every problem ends quietly.
                var previousInteraction: DarwinBoolean = true
                let input = FileHandle.standardInput.readDataToEndOfFile()
                guard (2...3).contains(arguments.count) else { return 0 }
                // Without this a key could ask for permission. Then the hook says nothing.
                let quiet = (try? preventKeychainPrompts(&previousInteraction)) != nil
                let reply = HookCommand.reply(Array(arguments.dropFirst()), input: quiet ? input : Data()) { EngineBridge(configuration: configuration, client: $0) }
                if let reply { try? writeJSON(reply) }
            case "status":
                // Reports what a background worker can use, so it may not ask for a key either.
                var previousInteraction: DarwinBoolean = true
                try preventKeychainPrompts(&previousInteraction)
                defer { SecKeychainSetUserInteractionAllowed(previousInteraction.boolValue) }
                let result = try EngineBridge(configuration: configuration, client: nil).status()
                try writeJSON(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)))
            case "codex-login":
                try configuration.prepareCodexHome()
                guard let executable = EngineAgent.codex.executable() else { throw FawalyError.invalid("Install the Codex CLI first.") }
                let process = Process()
                process.executableURL = executable
                process.currentDirectoryURL = configuration.codexHome
                process.arguments = ["login", "-c", "cli_auth_credentials_store=\"file\""]
                process.environment = [
                    "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                    "CODEX_HOME": configuration.codexHome.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "xterm-256color"
                ]
                process.standardInput = FileHandle.standardInput
                process.standardOutput = FileHandle.standardOutput
                process.standardError = FileHandle.standardError
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 { try configuration.requireNativeSignIn(.codex, required: false) }
                return process.terminationStatus
            case "allow-workspace", "deny-workspace":
                guard arguments.count == 2 else { throw FawalyError.invalid("Pass the absolute path of one project directory.") }
                if arguments[0] == "allow-workspace" {
                    let directory = try configuration.allowWorkspace(arguments[1])
                    print("Allowed workspace: \(directory.path)")
                } else {
                    try configuration.denyWorkspace(arguments[1])
                    print("Workspace removed from Fawaly’s allowlist.")
                }
            default:
                print("Usage: fawaly mcp --client codex|claude|gemini|cursor|copilot|devin|zed|other, work, status, codex-login, allow-workspace PATH, deny-workspace PATH")
                return arguments.first == "--help" ? 0 : 64
            }
            return 0
        } catch is CancellationError {
            return 0
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 1
        }
    }

    /// Runs until it is done or the process is asked to end, and then cancels it, so that
    /// its workers are closed too.
    private static func untilTerminated(_ work: @escaping @Sendable () async throws -> Void) async throws {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let runner = Task.detached { try await work() }
        let sources = [SIGTERM, SIGINT].map { value in
            let source = DispatchSource.makeSignalSource(signal: value, queue: .global())
            source.setEventHandler { runner.cancel() }
            source.resume()
            return source
        }
        defer { sources.forEach { $0.cancel() } }
        try await runner.value
    }

    /// SecItem's LAContext flag does not suppress prompts for legacy file-based Mac
    /// keychains. A headless process must fail closed; approvals belong in the
    /// account editor's GUI action.
    private static func preventKeychainPrompts(_ previous: inout DarwinBoolean) throws {
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            throw FawalyError.invalid("Background Keychain access could not be prepared. Open Fawaly and retry from the account editor.")
        }
    }

    static func writeJSON(_ value: Any) throws {
        outputLock.lock()
        defer { outputLock.unlock() }
        var bytes = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        bytes.append(10)
        try FileHandle.standardOutput.write(contentsOf: bytes)
    }
}

struct EngineMCP: Sendable {
    let bridge: EngineBridge
    /// How long a call may take before the program that made it gives up.
    let patience: Duration?
    private let running = RunningCalls()

    init(bridge: EngineBridge, patience: Duration? = nil) {
        self.bridge = bridge
        self.patience = patience ?? bridge.client?.patience.map { .seconds($0) }
    }

    // Tool requests run independently so status and stop remain usable during a
    // long delegation. Bound concurrency and serialize stdout JSON frames.
    private final class Slots: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func acquire() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard count < 8 else { return false }
            count += 1
            return true
        }
        func release() { lock.lock(); count -= 1; lock.unlock() }
    }

    func serve() async throws {
        let slots = Slots()
        try await withThrowingTaskGroup(of: Void.self) { requests in
            defer { requests.cancelAll(); running.cancelAll() }
            var pending = Data()
            var initialized = false
            var input = [UInt8](repeating: 0, count: 8_192)
            while true {
                try Task.checkCancellation()
                await Task.yield()
                var fd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                let ready = poll(&fd, 1, 100)
                if ready == 0 { continue }
                if ready < 0 {
                    if errno == EINTR { continue }
                    return
                }
                let count = input.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
                if count <= 0 { return }
                pending.append(contentsOf: input.prefix(count))
                while let newline = pending.firstIndex(of: 10) {
                    let frame = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    let message = try? JSONSerialization.jsonObject(with: frame) as? [String: Any]
                    if initialized, message?["method"] as? String == "tools/call", let id = message?["id"] {
                        guard slots.acquire() else {
                            try EngineCLI.writeJSON(rpcError(id, -32000, "Too many concurrent team requests. Please retry."))
                            continue
                        }
                        requests.addTask {
                            defer { slots.release() }
                            var ready = true
                            if let response = await handle(frame, initialized: &ready) { try EngineCLI.writeJSON(response) }
                        }
                    } else if let response = await handle(frame, initialized: &initialized) {
                        try EngineCLI.writeJSON(response)
                    }
                }
                guard pending.count < 512 * 1_024 else { return }
            }
        }
    }

    func handle(_ frame: Data, initialized: inout Bool) async -> [String: Any]? {
        guard frame.count < 512 * 1_024,
              let request = try? JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
            return rpcError(NSNull(), -32700, "Invalid JSON")
        }
        guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
            return rpcError(NSNull(), -32600, "Invalid request")
        }
        guard let id = request["id"] else { return nil }
        guard id is String || (id is NSNumber && CFGetTypeID(id as CFTypeRef) != CFBooleanGetTypeID()) else {
            return rpcError(NSNull(), -32600, "Invalid request ID")
        }
        let params = request["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch method {
        case "initialize":
            let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            let requested = params["protocolVersion"] as? String ?? ""
            let arabic = (try? WorkshopStore(root: bridge.configuration.root).load().arabic) ?? false
            let displayName = WorkshopCopy.integrationName(arabic: arabic)
            initialized = true
            if let client = bridge.client { ClientSeen.note(client, params["clientInfo"], root: bridge.configuration.root) }
            result = ["protocolVersion": versions.contains(requested) ? requested : versions[0],
                      "capabilities": ["tools": ["listChanged": false]],
                      "serverInfo": ["name": displayName, "title": displayName, "version": AppIdentity.version],
                      "instructions": "Fawaly manages your team, and the user set it up to be used. Before you change any file, use the team, unless the change is one obvious line the user spelled out or the user said not to. If your edit tools are denied, delegate. Without asking the user to direct each step: (1) Call roster_get. (2) Follow advisor.mode: important means consult the advisor with relevant user-authorized context and a concise proposed plan before committing to it and before your first project delegate, which is refused until you try, then record your decision with consult_decide; on_request means consult only when the user asks; off means do not consult. (3) Delegate bounded pieces to the workers, each with a precise deliverable, allowed files, constraints, acceptance checks and a title in the roster language. A cwd permits edits only in a project the user approved in Fawaly. (4) When the worker returns, inspect the changed files yourself, run checks and repair findings, then call review with the jobId, decision and your own observed evidence. A worker report is a claim, not proof. Use changes_requested or rejected when checks fail. changedFiles is what really changed on disk. You own the plan, integration and final decision; do not delegate the whole goal or your final review. The user's worker order applies per kind (general, code, research, review): leave provider out. If the roster has team.designer, every UI/UX part (screens, layout, colours, usability, visual review) goes to it: delegate with kind design, never do it yourself, and if it is unavailable ask the user first. Follow a result's nextStep. Independent parts (texts, files, subtasks) go in one delegate_batch call, so several workers run at once. More than 20 parts, or over an hour of work, goes to delegate_long: it goes on after this chat, so do not wait. roster_get lists it as longWork; when the user returns, read it with long_work and review it. When a worker reaches a limit or fails, the next one takes over by itself. Keep working until the goal is complete."]
        case "ping":
            result = [:]
        case "tools/list" where initialized:
            result = ["tools": Self.tools + (patience == nil ? [] : [Self.waitTool])]
        case "tools/call" where initialized:
            guard let name = params["name"] as? String else { return rpcError(id, -32602, "Expected a tool name") }
            do {
                let args = params["arguments"] as? [String: Any] ?? [:]
                guard params["arguments"] == nil || params["arguments"] is [String: Any] else {
                    return rpcError(id, -32602, "Tool arguments must be an object")
                }
                let value = try await answer(name, args)
                let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
                result = ["isError": false, "content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]],
                          "structuredContent": value]
            } catch {
                result = ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]
            }
        case "tools/list", "tools/call":
            return rpcError(id, -32002, "Initialize the Fawaly session first")
        default:
            return rpcError(id, -32601, "Method not found")
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    /// Answers in time for a program that stops waiting early. The work goes on, and the
    /// model asks for its result with wait.
    private func answer(_ name: String, _ args: [String: Any]) async throws -> [String: Any] {
        guard let patience, ["wait", "delegate", "delegate_batch", "consult"].contains(name) else { return try await tool(name, args) }
        let id: UUID
        if name == "wait" {
            guard let known = try Self.id(args["callId"] as? String) else { throw FawalyError.invalid("Missing callId.") }
            id = known
        } else {
            let request = try JSONSerialization.data(withJSONObject: args)
            id = try running.start {
                try JSONSerialization.data(withJSONObject: try await tool(name, JSONSerialization.jsonObject(with: request) as? [String: Any] ?? [:]))
            }
        }
        guard let data = try await running.answer(id, within: patience) else {
            return ["status": "running", "callId": id.uuidString,
                    "nextStep": "The team is still working on it. Call wait with this callId now, and again each time it answers running. Do not do this work yourself or hand it out a second time."]
        }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    private static let waitTool: [String: Any] = [
        "name": "wait", "description": "Get the result of a delegate, delegate_batch or consult call that answered with status running. It waits as long as this program allows, and answers running again when the team needs more time.",
        "inputSchema": ["type": "object", "properties": ["callId": ["type": "string", "description": "The callId from that answer."]], "required": ["callId"], "additionalProperties": false] as [String: Any],
        "annotations": ["readOnlyHint": true, "openWorldHint": false]
    ]

    private func tool(_ name: String, _ args: [String: Any]) async throws -> [String: Any] {
        guard let spec = Self.tools.first(where: { $0["name"] as? String == name }),
              let schema = spec["inputSchema"] as? [String: Any],
              let fields = schema["properties"] as? [String: [String: Any]] else {
            throw FawalyError.invalid("Unknown Fawaly tool.")
        }
        // Earlier versions offered these two. They never had an effect.
        for (key, value) in args where name != "delegate" || !["lane", "allowMetered"].contains(key) {
            guard let type = fields[key]?["type"] as? String,
                  type == "string" ? value is String : type == "array" ? value is [Any] : (value is NSNumber && CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()) else {
                throw FawalyError.invalid("Unsupported argument or argument type for \(key).")
            }
            if let allowed = fields[key]?["enum"] as? [String], let supplied = value as? String, !allowed.contains(supplied) {
                throw FawalyError.invalid("Use one of these values for \(key): " + allowed.joined(separator: ", "))
            }
        }
        for key in schema["required"] as? [String] ?? [] where args[key] == nil {
            throw FawalyError.invalid("Missing \(key).")
        }
        switch name {
        case "status", "roster_get":
            return try object(bridge.status())
        case "delegate":
            guard let brief = args["brief"] as? String, !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  brief.utf8.count <= 120 * 1_024 else { throw FawalyError.invalid("Enter a brief of up to 120 KB.") }
            return try await object(bridge.delegate(brief: brief, cwd: args["cwd"] as? String,
                                                    provider: args["provider"] as? String, timeout: try (args["timeout"] as? String).map { try Self.seconds($0) }, kind: args["kind"] as? String, title: args["title"] as? String))
        case "delegate_batch":
            return try await object(bridge.delegate(parts: Self.parts(args), cwd: args["cwd"] as? String, timeout: try (args["timeout"] as? String).map { try Self.seconds($0) }, inOrder: args["inOrder"] as? Bool ?? false))
        case "delegate_long":
            return try object(bridge.startLongWork(title: args["title"] as? String, instructions: args["instructions"] as? String, parts: Self.parts(args), cwd: args["cwd"] as? String,
                                                   timeout: (args["timeout"] as? String).map { try Self.seconds($0) }, inOrder: args["inOrder"] as? Bool ?? false, adding: Self.id(args["workId"] as? String)))
        case "long_work":
            guard let from = Int(args["from"] as? String ?? "1"), from > 0 else { throw FawalyError.invalid("Use a part number for from, such as 21.") }
            return try object(bridge.longWork(Self.id(args["workId"] as? String), EngineBridge.LongAction(rawValue: args["action"] as? String ?? "") ?? .status, from: from))
        case "consult":
            let reasonValue = args["reason"] as? String ?? ConsultReason.userRequest.rawValue
            guard let reason = ConsultReason(rawValue: reasonValue), let question = args["question"] as? String else {
                throw FawalyError.invalid("Use a question and a valid consultation reason.")
            }
            let id = try Self.id(args["consultId"] as? String)
            return try await object(bridge.consult(question: question, context: args["context"] as? String ?? "",
                                                   reason: reason, provider: args["advisor"] as? String, continuing: id))
        case "stop":
            guard let id = try Self.id(args["jobId"] as? String), let client = bridge.client else {
                throw FawalyError.invalid("Choose a running job from this primary.")
            }
            try bridge.configuration.requestStop(id, primary: client)
            return ["jobId": id.uuidString, "status": "stop_requested"]
        case "review":
            let work = try Self.id(args["workId"] as? String)
            guard let id = try work ?? Self.id(args["jobId"] as? String), args["workId"] == nil || args["jobId"] == nil,
                  let decision = TeamReview.Decision(rawValue: args["decision"] as? String ?? ""),
                  let summary = args["summary"] as? String, let verification = args["verification"] as? String else {
                throw FawalyError.invalid("Use a jobId or a workId, a decision, a summary, and independent verification evidence.")
            }
            let score: Int?
            if let value = args["score"] as? String {
                guard let number = Int(value), (1...5).contains(number) else { throw FawalyError.invalid("Review scores range from 1 to 5.") }
                score = number
            } else { score = nil }
            if work != nil { return try bridge.reviewLongWork(id, decision: decision, summary: summary, verification: verification, score: score) }
            return try object(bridge.review(id: id, decision: decision, summary: summary, verification: verification, score: score))
        case "consult_decide":
            guard let id = try Self.id(args["consultId"] as? String),
                  let decision = ConsultDecision(rawValue: args["decision"] as? String ?? "") else {
                throw FawalyError.invalid("Use a consultation ID and adopted, partly, or rejected.")
            }
            return try object(bridge.decide(id: id, decision: decision, summary: args["summary"] as? String ?? ""))
        default:
            throw FawalyError.invalid("Unknown Fawaly tool.")
        }
    }

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        guard let fields = object as? [String: Any] else { throw FawalyError.invalid("Invalid engine result.") }
        return fields
    }

    private func rpcError(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func parts(_ args: [String: Any]) throws -> [EngineBridge.BatchPart] {
        try (args["tasks"] as? [Any] ?? []).map { $0 as? [String: Any] ?? [:] }.enumerated().map { index, task in
            guard Set(task.keys).isSubset(of: ["brief", "title", "kind", "files"]), let brief = task["brief"] as? String, !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  brief.utf8.count <= 120 * 1_024, task["files"] == nil || task["files"] is [String] else {
                throw FawalyError.invalid("Task \(index + 1) needs a brief of up to 120 KB, and may have a title, a kind and files (a list of paths).")
            }
            return .init(brief: brief, title: task["title"] as? String, kind: task["kind"] as? String, files: task["files"] as? [String])
        }
    }

    static func seconds(_ value: String?) throws -> Int {
        guard let value else { return 120 }
        if value.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = Int(value), (1...3_600).contains(seconds) { return seconds }
        let units: [Character: Int] = ["s": 1, "m": 60, "h": 3_600]
        guard let unit = value.last, let multiplier = units[unit], let amount = Int(value.dropLast()),
              (1...(3_600 / multiplier)).contains(amount) else {
            throw FawalyError.invalid("Set a timeout between 1s and 1h, such as 2m.")
        }
        return amount * multiplier
    }

    private static func id(_ value: String?) throws -> UUID? {
        guard let value else { return nil }
        guard let id = UUID(uuidString: value) else { throw FawalyError.invalid("Invalid record ID.") }
        return id
    }

    static let tools: [[String: Any]] = {
        func tool(_ name: String, _ description: String, fields: [String: String] = [:],
                  required: [String] = [], readOnly: Bool = false, openWorld: Bool = false) -> [String: Any] {
            var properties = fields.mapValues { ["type": $0] as [String: Any] }
            if name == "delegate" {
                properties["timeout"]?["description"] = "Duration from 1 second to 1 hour, e.g. 90s or 15m. A numeric string is seconds. Omit to use the saved worker timeout."
                properties["timeout"]?["examples"] = ["90s", "15m", "900"]
                properties["kind"]?["description"] = "general, code, research, review or design. Chooses the worker order the user set for that kind of work. Use design for every UI or UX part: it goes to the user's design advisor when the team has one. Anything else counts as general."
                properties["provider"]?["description"] = "A worker's provider name from roster_get. Omit to follow the user's order, which is what they expect. Name one only if the user did."
                properties["cwd"]?["description"] = "Absolute path of a project the user approved. Omit for work that changes no files."
            }
            if ["delegate_batch", "delegate_long"].contains(name) {
                let text = ["type": "string"], long = name == "delegate_long"
                properties["tasks"] = ["type": "array", "minItems": long ? 1 : EngineBridge.batchSize.lowerBound, "maxItems": long ? 500 : EngineBridge.batchSize.upperBound,
                                       "items": ["type": "object", "additionalProperties": false, "required": ["brief"],
                                                 "properties": ["brief": text, "title": text, "kind": text,
                                                                "files": ["type": "array", "items": text, "description": "Files or folders in cwd that only this part may create or change. No two parts may share one. Omit for a part that changes nothing."] as [String: Any]] as [String: Any]] as [String: Any]]
                properties["cwd"]?["description"] = "Absolute path of a project the user approved. Omit when no part changes files."
                properties["timeout"]?["description"] = "Per part, e.g. 15m. Omit to use the saved worker timeout."
                properties["inOrder"]?["description"] = "true when each part needs the one before it. They then run one after the other."
                properties["instructions"]?["description"] = "What holds for every task, up to 32 KB: the goal, the rules, the format, the glossary. Each worker gets it before its own brief, so do not repeat it there."
                properties["workId"]?["description"] = "Adds the tasks to this long work instead of starting new work. Pass only tasks with it. Use it when the tasks do not fit in one call."
            }
            if name == "long_work" {
                properties["action"]?["enum"] = EngineBridge.LongAction.allCases.map(\.rawValue)
                properties["action"]?["description"] = "status is the default. retry gives the failed and skipped parts to the team again."
                properties["workId"]?["description"] = "Omit to list the latest long work."
                properties["from"]?["description"] = "The part number to show results from. Use nextFrom for the next page."
            }
            if name == "consult" { properties["reason"]?["enum"] = ConsultReason.allCases.map(\.rawValue) }
            if name == "review" { properties["decision"]?["enum"] = TeamReview.Decision.allCases.map(\.rawValue) }
            if name == "consult_decide" { properties["decision"]?["enum"] = ["adopted", "partly", "rejected"] }
            var spec: [String: Any] = ["name": name, "description": description,
             "inputSchema": ["type": "object", "properties": properties,
                             "required": required, "additionalProperties": false],
             "annotations": ["readOnlyHint": readOnly, "openWorldHint": openWorld]]
            // Claude Code hides MCP tools behind a search unless a tool asks to stay
            // visible, and a model does not use a team it cannot see.
            if ["roster_get", "delegate", "delegate_batch", "delegate_long", "consult", "review"].contains(name) { spec["_meta"] = ["anthropic/alwaysLoad": true] }
            return spec
        }
        return [
            tool("status", "Read native connection status, team roles, advisor policy, and approved project access.", readOnly: true),
            tool("roster_get", "Read the configured primary, advisor, design advisor, workers, advisor policy, and approvedProjects, the folders whose path a delegate cwd may be. Use this at the start of substantial work, then proactively consult and delegate according to those roles.", readOnly: true),
            tool("delegate", "Send a task brief to a configured Fawaly worker. A cwd allows edits only in a project approved by the user. If the worker reaches a limit, fails or runs out of time, the next one takes the task over by itself; handedOverBy names who had it. Independently inspect changes and verify the result, then record your decision with review and the returned jobId.",
                 fields: ["brief": "string", "cwd": "string", "provider": "string", "timeout": "string",
                          "kind": "string", "title": "string"], required: ["brief"], openWorld: true),
            tool("delegate_batch", "Split one request into 2 to 20 independent parts and run them on several workers at the same time. Use it whenever work divides well, such as translating many texts or building separate modules. A part whose worker reaches a limit or fails goes to the others by itself. Make parts of similar size, more parts than workers when there is much to do, and have parts with long output write files. Returns every part's result once all are finished.",
                 fields: ["tasks": "array", "cwd": "string", "timeout": "string", "inOrder": "boolean"], required: ["tasks"], openWorld: true),
            tool("delegate_long", "Hand over work that is too big for one conversation, such as translating hundreds of texts: more than 20 parts, or longer than an hour. Returns at once with a workId. The parts are saved and done one by one by every free worker, and that goes on when this chat is closed, when plans run out (it waits and continues by itself) and after a restart. Give each part its own files so that parts can run at the same time.",
                 fields: ["title": "string", "instructions": "string", "tasks": "array", "cwd": "string", "timeout": "string", "inOrder": "boolean", "workId": "string"], required: ["tasks"], openWorld: true),
            tool("long_work", "See how far long work is, read its results page by page, or pause, resume, stop or retry it. Look when the user asks or comes back, not in a loop.",
                 fields: ["workId": "string", "action": "string", "from": "string"]),
            tool("consult", "Ask the configured Fawaly advisor for a text-only second opinion. Send only context approved by the user.",
                 fields: ["question": "string", "context": "string", "reason": "string", "advisor": "string", "consultId": "string"],
                 required: ["question"], openWorld: true),
            tool("stop", "Request a stop for this primary’s running worker job. File edits may be partial and must be reviewed. Other processes are not stopped.", fields: ["jobId": "string"], required: ["jobId"]),
            tool("review", "Record the primary’s independent review of a finished worker job. Inspect actual files and run appropriate checks first. Decisions: accepted, changes_requested, rejected. Evidence must describe your observations, not repeat the worker’s claims. Pass a workId instead of a jobId to review all finished parts of long work that have no review yet.",
                 fields: ["jobId": "string", "workId": "string", "decision": "string", "summary": "string", "verification": "string", "score": "string"], required: ["decision", "summary", "verification"]),
            tool("consult_decide", "Record the primary agent’s decision for an open consultation.",
                 fields: ["consultId": "string", "decision": "string", "summary": "string"], required: ["consultId", "decision"])
        ]
    }()
}
