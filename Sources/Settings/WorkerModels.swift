import Foundation

struct WorkerModelPreference: Sendable { let agent: EngineAgent; let model: String? }

enum NativeModelCatalog {
    static func models(_ agent: EngineAgent, root: URL) async throws -> [String] {
        switch agent {
        case .codex: return OfficialModels.codex(root: root)
        case .claude: return ["fable", "opus", "sonnet"] // Official aliases reported by the installed Claude CLI.
        case .kimi:
            let command = try NativeSignIn(configuration: .init(root: root)).command(.kimi, login: false)
            let result = try await LoginProcess.run(command, timeout: 20)
            guard result.exitCode == 0 else { throw FawalyError.invalid("Kimi’s saved model list could not be read.") }
            return kimiModels(Data(result.output.utf8))
        case .gemini:
            let base = try NativeSignIn(configuration: .init(root: root)).command(.gemini, login: false)
            let result = try await LoginProcess.run(LoginCommand(executable: base.executable, arguments: ["models"], environment: base.environment, directory: base.directory), timeout: 20)
            guard result.exitCode == 0 else { throw FawalyError.invalid("Gemini's model list could not be read.") }
            return GeminiWorker.models(result.output)
        default:
            if let assistant = try APIAssistantStore(root: root).load(agent), assistant.usesPlan, let plan = APIAssistant.plan(agent) {
                return Set(plan.models + [assistant.model]).sorted()
            }
            return try await APIWorker(root: root).models(agent)
        }
    }
    static func kimiModels(_ data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let models = object["models"] as? [String: Any] else { return [] }
        return models.keys.filter(OfficialModels.valid).sorted()
    }
}
