import Foundation
import SwiftUI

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

struct WorkerModelsPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var refreshes = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.text("اختار موديل كل مساعد في شغل الفواعلي. موديل الأساسي بتختاره من برنامجه المعتاد.", "Choose each assistant’s model for Fawaly work. Choose your primary’s model in its usual app.")).font(.callout)
            Button(model.text("حدّث القوائم", "Refresh model lists")) { model.refreshEngine(); refreshes += 1 }
            ForEach(EngineAgent.allCases, id: \.self) { agent in
                WorkshopCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(agent.label).font(.headline)
                        AssistantModelPicker(agent: agent).id(refreshes)
                        Text(source(agent)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func source(_ agent: EngineAgent) -> String {
        guard model.nativeAgents.contains(agent) else { return model.text("اربط الحساب من صفحة المساعدين.", "Connect this account from Assistants & plans.") }
        if APIAssistant.plan(agent) != nil, model.billing(agent) == "subscription" {
            return model.text("موديلات اشتراكك، من صفحة الخدمة الرسمية. التغيير للطلبات الجديدة.", "The models in your plan, from the service’s own page. Applies to new requests.")
        }
        switch agent {
        case .claude: return model.text("أسماء CLI المختصرة؛ الخدمة تختار نسختها الحالية. التغيير للطلبات الجديدة.", "CLI aliases resolve to the provider’s current version. Applies to new requests.")
        case .gemini: return model.text("القائمة من أداة جوجل، حسب حسابك وباقتك. التغيير للطلبات الجديدة.", "The list comes from Google's tool, for your account and plan. Applies to new requests.")
        default: return model.text("قائمة محفوظة محليًا من أداة الخدمة، وقد تكون قديمة. الموديلات الجديدة لا تُختار تلقائيًا.", "A locally saved provider list, which may be stale. New models are never selected automatically.")
        }
    }
}
