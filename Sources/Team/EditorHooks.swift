import Foundation

/// The engine's answer to `hook` and its arguments, from any program that leads a team.
enum HookCommand {
    /// Programs whose hooks must print an object, even when there is nothing to say.
    private static let needsObject: [EngineAgent] = [.gemini, .cursor, .copilot]

    static func reply(_ arguments: [String], input: Data, environment: [String: String] = ProcessInfo.processInfo.environment,
                      bridge: (EngineAgent) -> EngineBridge) -> [String: Any]? {
        // Claude Code's hooks came first and do not name it.
        guard let event = arguments.last, let client = arguments.count == 1 ? .claude : EngineAgent(rawValue: arguments[0]) else { return nil }
        let nothing: [String: Any]? = needsObject.contains(client) ? [:] : nil
        // A worker is not the primary, whatever program it runs on.
        guard environment["DELEGATE_WORKER_DEPTH"]?.isEmpty != false else { return nothing }
        switch client {
        case .gemini: return GeminiHookResponder(bridge: bridge(client)).respond(event, input: input)
        case .cursor, .copilot, .devin: return EditorHookResponder(bridge: bridge(client), environment: environment).respond(event, input: input) ?? nothing
        case .claude:
            // Cursor and Devin also run the hooks they find in Claude Code's settings.
            let input = (try? JSONSerialization.jsonObject(with: input) as? [String: Any]) ?? [:]
            guard input["cursor_version"] == nil, environment["DEVIN_PROJECT_DIR"] == nil else { return nil }
            return ClaudeHookResponder(bridge: bridge(client)).respond(event, input)
        default: return ClaudeHookResponder(bridge: bridge(client)).respond(event, input: input)
        }
    }
}

/// Says the same things to the editors as to Claude Code, in the shape their hooks use.
struct EditorHookResponder {
    let bridge: EngineBridge
    var environment: [String: String] = [:]

    func respond(_ event: String, input: Data) -> [String: Any]? {
        guard let client = bridge.client, let input = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let translated = translate(client, event, input),
              let reply = ClaudeHookResponder(bridge: bridge).respond(event, translated) else { return nil }
        let output = reply["hookSpecificOutput"] as? [String: Any]
        switch event {
        case "session-start", "prompt":
            guard let context = output?["additionalContext"] as? String else { return nil }
            switch client {
            case .cursor: return ["additional_context": context]
            case .copilot: return ["additionalContext": context]
            default: return ["hookSpecificOutput": ["hookEventName": output?["hookEventName"] as? String ?? "", "additionalContext": context]]
            }
        case "pre-tool-use":
            guard let decision = output?["permissionDecision"] as? String, let reason = output?["permissionDecisionReason"] as? String else { return nil }
            switch client {
            case .cursor: return ["permission": decision, "agent_message": reason]
            case .copilot: return ["permissionDecision": decision, "permissionDecisionReason": reason]
            default: return ["decision": "block", "reason": reason]
            }
        case "stop":
            guard reply["decision"] as? String == "block", let reason = reply["reason"] as? String else { return nil }
            return client == .cursor ? ["followup_message": reason] : ["decision": "block", "reason": reason]
        default: return nil
        }
    }

    /// Nil when there is nothing to answer.
    private func translate(_ client: EngineAgent, _ event: String, _ input: [String: Any]) -> [String: Any]? {
        var translated: [String: Any] = ["session_id": ["conversation_id", "session_id", "sessionId"].lazy.compactMap { input[$0] as? String }.first ?? ""]
        let folder = (input["cwd"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (input["workspace_roots"] as? [String])?.first ?? environment["DEVIN_PROJECT_DIR"]
        translated["cwd"] = folder
        switch event {
        case "stop":
            // Cursor also says when the user interrupted it.
            guard input["status"] as? String ?? "completed" == "completed" else { return nil }
            translated["stop_hook_active"] = input["stop_hook_active"] as? Bool ?? ((input["loop_count"] as? Int ?? 0) > 0)
        case "pre-tool-use", "post-tool-use":
            let value = input["tool_input"] ?? input["toolArgs"]
            // Some versions send the arguments as text.
            let text = value as? String
            var tool = value as? [String: Any] ?? text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            if tool.isEmpty, let text { tool["patch"] = text }
            translated["tool_input"] = tool
            // An edit whose file cannot be told still belongs to the open folder.
            if HookEdit.read(translated).isEmpty, let folder { translated["tool_input"] = ["path": folder] }
        default: break
        }
        return translated
    }
}
