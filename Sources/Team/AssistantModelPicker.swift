import SwiftUI

/// Changes an assistant's model right where its role is shown.
struct AssistantModelPicker: View {
    @EnvironmentObject private var model: AppModel
    let agent: EngineAgent
    @State private var known: [String] = []
    @State private var typing = false
    @State private var typed = ""

    /// Not a valid identifier, so no model can have it.
    private static let other = "…"
    private var saved: String { model.state.workerModels?[agent.rawValue] ?? "" }
    /// The model from the assistant's own settings, which is used when none is chosen here.
    private var usual: String? { agent.isNative ? nil : (try? APIAssistantStore(root: model.dataDirectory).load(agent))?.model }
    private var values: [String] { Set(known + (saved.isEmpty ? [] : [saved])).subtracting(usual.map { $0 == saved ? [] : [$0] } ?? []).sorted() }

    @ViewBuilder var body: some View {
        // Until it is connected there is nothing to choose, and a dimmed menu is hard to read.
        if model.nativeAgents.contains(agent) { picker } else {
            Text(saved.isEmpty ? usual ?? model.text("الموديل الافتراضي", "Default model") : saved).font(.caption).foregroundStyle(Workshop.quiet).lineLimit(1)
        }
    }

    private var picker: some View {
        Picker(selection: Binding(get: { saved }, set: { value in
            if value == Self.other { typed = saved; typing = true } else { save(value) }
        })) {
            Text(usual ?? model.text("الموديل الافتراضي", "Default model")).tag("")
            ForEach(values, id: \.self) { Text($0).tag($0) }
            Divider()
            Text(model.text("اكتب اسم موديل…", "Enter a model name…")).tag(Self.other)
        } label: { Text(model.text("موديل \(agent.label)", "\(agent.label) model")) }
            .labelsHidden().controlSize(.small).fixedSize()
            .disabled(model.busy)
            .task(id: agent.rawValue + model.billing(agent)) {
                known = []
                known = (try? await NativeModelCatalog.models(agent, root: model.dataDirectory)) ?? []
            }
            .alert(model.text("موديل \(agent.label)", "\(agent.label) model"), isPresented: $typing) {
                TextField(model.text("اسم الموديل", "Model name"), text: $typed)
                Button(model.text("احفظ", "Save")) { save(typed.trimmingCharacters(in: .whitespacesAndNewlines)) }
                Button(model.text("إلغاء", "Cancel"), role: .cancel) {}
            } message: {
                Text(model.text("اكتب الاسم زي ما الخدمة كاتباه. لو باقتك مش فيها الموديل ده، المهمة هترجع برسالة من الخدمة.", "Enter the name as the service writes it. If your plan does not include this model, a task comes back with the service's message."))
            }
    }

    private func save(_ value: String) {
        do { try model.saveWorkerModel(agent, model: value.isEmpty ? nil : value) } catch { model.report(error) }
    }
}
