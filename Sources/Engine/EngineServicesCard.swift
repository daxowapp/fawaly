import SwiftUI

struct EngineServicesCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var profiles: [APIAssistant] = []
    @State private var editing: AssistantEdit?
    @State private var feedback: String?

    var body: some View {
        VStack(spacing: 16) {
            EngineConnections(setup: model.setup, profiles: profiles, feedback: feedback) { editing = AssistantEdit(agent: $0) }
            WorkshopFold(title: model.text("ضيف خدمة تانية", "Add another service"), detail: model.text("بمفتاح من الخدمة، أو موديل شغّال على الماك.", "With a key from the service, or a model running on this Mac."), icon: "plus", holdsCards: true) {
                APIServicesView(configured: Set(profiles.map(\.agent))) { editing = AssistantEdit(agent: $0) }
            }
        }
        .onAppear(perform: reload)
        .assistantEditor($editing) { agent, saved in
            reload()
            feedback = saved
                ? model.text("اتحفظ \(agent.label). تقدر تضيفه لفريقك من صفحة الفريق.", "\(agent.label) is saved. Add it to your team on the Team page.")
                : model.text("اتشال ربط \(agent.label).", "\(agent.label) connection removed.")
        }
    }
    private func reload() { do { profiles = try APIAssistantStore(root: model.dataDirectory).all() } catch { model.report(error) } }
}

/// Which assistant's settings are open, and whether to move it to its subscription.
struct AssistantEdit: Identifiable {
    let agent: EngineAgent
    var toPlan = false
    var id: EngineAgent { agent }
}

private struct AssistantEditor: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var editing: AssistantEdit?
    let changed: (EngineAgent, Bool) -> Void
    private func usesPlan(_ agent: EngineAgent) -> Bool? { (try? APIAssistantStore(root: model.dataDirectory).load(agent))?.usesPlan }

    func body(content: Content) -> some View {
        content.sheet(item: $editing) { edit in
            let agent = edit.agent
            let before = usesPlan(agent)
            APIServiceEditor(agent: agent, root: model.dataDirectory, arabic: model.arabic, toPlan: edit.toPlan) { saved in
                model.assistantChanged(agent, billingChanged: before != nil && usesPlan(agent) != before)
                changed(agent, saved)
            }
        }
    }
}

extension View {
    /// Opens the key and plan settings of one assistant over this view.
    func assistantEditor(_ editing: Binding<AssistantEdit?>, changed: @escaping (EngineAgent, Bool) -> Void = { _, _ in }) -> some View {
        modifier(AssistantEditor(editing: editing, changed: changed))
    }
}

extension EngineAgent: Identifiable { var id: String { rawValue } }

private struct EngineConnections: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var setup: SetupCoordinator
    let profiles: [APIAssistant]
    let feedback: String?
    let edit: (EngineAgent) -> Void
    @State private var refreshes = 0

    var body: some View {
        let signedIn = EngineAgent.nativeAgents.filter { setup.phases[$0] == .connected || beingChecked($0) }
        let others = EngineAgent.nativeAgents.filter { !signedIn.contains($0) }
        let services = profiles.sorted { $0.agent.rawValue < $1.agent.rawValue }
        VStack(alignment: .leading, spacing: 16) {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Text(model.text("حساباتك", "Your accounts")).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if setup.busy {
                            WorkshopSpinner(name: model.text("بنتحقق من الربط", "Checking connections"))
                            Button(model.text("إلغاء", "Cancel")) { setup.cancel() }
                        } else {
                            Button(model.text("تحقق من الربط", "Check connections")) { setup.verifyConnections(); model.refreshEngine(); refreshes += 1 }.disabled(model.busy)
                        }
                    }
                    if let feedback { Label(feedback, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true) }
                    if signedIn.isEmpty, services.isEmpty { Text(model.text("لسه مفيش حساب متوصل. ابدأ بواحد من اللي تحت.", "No account is connected yet. Start with one below.")).font(.callout).foregroundStyle(Workshop.quiet) }
                    ForEach(signedIn, id: \.self) { agent in
                        Divider()
                        row(agent, status: beingChecked(agent) ? (model.text("بنتأكد…", "Checking…"), Workshop.quiet) : (model.text("متوصل", "Connected"), Workshop.success), usable: true) {
                            Button(model.text("تسجيل خروج", "Sign out"), role: .destructive) { setup.disconnect(agent) }
                            if agent == .gemini { Text(model.text("الخروج من هنا بيخرّجك من أداة جوجل كمان.", "This signs you out of Google’s own tool too.")) }
                        }
                    }
                    ForEach(services, id: \.agent) { profile in
                        Divider()
                        row(profile.agent, status: status(profile), usable: ready(profile), missing: profile.enabled ? profile.agent : nil) {
                            Button(model.text("إدارة الربط…", "Manage connection…")) { edit(profile.agent) }
                        }
                    }
                    if !signedIn.isEmpty || !services.isEmpty {
                        Divider()
                        Text(model.text("الموديل هنا لشغل الفواعلي. موديل الأساسي بتختاره من برنامجه.", "The model here is for work done by the team. Choose your primary’s model in its own app.")).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !others.isEmpty {
                WorkshopCard {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.text("وصّل اشتراك عندك", "Connect a subscription you have")).font(.headline).accessibilityAddTraits(.isHeader)
                            Text(model.text("تسجيل الدخول بيتم في صفحة الخدمة الرسمية.", "You sign in on the service’s official page.")).font(.caption).foregroundStyle(Workshop.quiet)
                        }
                        ConnectionList(setup: setup, agents: others)
                    }
                }
            }
        }
        .task { setup.scan(); setup.verifyConnections() }
        .onChange(of: setup.connected) { before, after in
            model.refreshEngine()
            Task { await model.checkTeamHealth() }
            if after.count > before.count { NSApp.activate() }
        }
    }

    /// Its sign-in is saved, and the check has not come back yet. It keeps its place until then.
    private func beingChecked(_ agent: EngineAgent) -> Bool {
        guard setup.busy, model.nativeAgents.contains(agent) else { return false }
        return switch setup.phases[agent] { case .verifying, .available, nil: true; default: false }
    }

    private func row(_ agent: EngineAgent, status: (text: String, color: Color), usable: Bool, missing: EngineAgent? = nil, @ViewBuilder menu: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(agent.label).font(.callout.weight(.semibold))
                StatusPill(status.text, status.color)
                Spacer(minLength: 8)
                if !usable, let missing { Button(model.text("ضيف المفتاح…", "Add the key…")) { edit(missing) }.disabled(model.busy || setup.busy) }
                Menu {
                    menu()
                    Divider()
                    ServiceAccessLinks(agent: agent, arabic: model.arabic, region: setup.kimiRegion, endpoint: profiles.first { $0.agent == agent }?.endpoint, inMenu: true)
                } label: { MoreIcon() }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize().disabled(model.busy || setup.busy)
                    .help(model.text("خيارات \(agent.label)", "Options for \(agent.label)")).accessibilityLabel(model.text("خيارات \(agent.label)", "Options for \(agent.label)"))
            }
            if usable { HStack(spacing: 12) { PaymentLabel(agent: agent); AssistantModelPicker(agent: agent).id(refreshes) } }
        }.accessibilityElement(children: .contain)
    }

    private func status(_ profile: APIAssistant) -> (text: String, color: Color) {
        if !profile.enabled { return (model.text("متوقف مؤقتًا", "Paused"), Workshop.quiet) }
        return ready(profile) ? (model.text("متوصل", "Connected"), Workshop.success) : (model.text("محتاج مفتاح", "Needs a key"), Workshop.warning)
    }

    private func ready(_ profile: APIAssistant) -> Bool { profile.enabled && (profile.local || APIAssistantKeychain.contains(profile)) }
}
