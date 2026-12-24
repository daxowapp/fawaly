import SwiftUI

/// Changes an assistant's model right where its role is shown.
struct AssistantModelPicker: View {
    @EnvironmentObject private var model: AppModel
    let agent: EngineAgent
    @State private var known: [String] = []

    private var saved: String { model.state.workerModels?[agent.rawValue] ?? "" }
    private var values: [String] { Set(known + (saved.isEmpty ? [] : [saved])).sorted() }

    var body: some View {
        Picker(selection: Binding(get: { saved }, set: { value in
            do { try model.saveWorkerModel(agent, model: value.isEmpty ? nil : value) } catch { model.report(error) }
        })) {
            Text(model.text("الموديل الافتراضي", "Default model")).tag("")
            ForEach(values, id: \.self) { Text($0).tag($0) }
        } label: { Text(model.text("موديل \(agent.label)", "\(agent.label) model")) }
            .labelsHidden().controlSize(.small).fixedSize()
            .disabled(!model.nativeAgents.contains(agent) || model.busy)
            .accessibilityLabel(model.text("موديل \(agent.label)", "\(agent.label) model"))
            .task(id: agent) {
                known = []
                guard model.nativeAgents.contains(agent) else { return }
                known = (try? await NativeModelCatalog.models(agent, root: model.dataDirectory)) ?? []
            }
    }
}
