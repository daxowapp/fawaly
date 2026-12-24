import SwiftUI

struct TeamRoleEditor: View {
    @EnvironmentObject private var model: AppModel
    @Binding var team: TeamSettings
    @Binding var advisorMode: AdvisorMode
    private var selectable: [EngineAgent] {
        let configured = (try? APIAssistantStore(root: model.dataDirectory).all().map(\.agent)) ?? []
        let assigned = model.state.team?.supporters ?? []
        return EngineAgent.nativeAgents + EngineAgent.allCases.filter { !$0.isNative && (configured.contains($0) || assigned.contains($0) || APIAssistant.plan($0) != nil) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.text("اختار فريقك", "Choose your team")).font(.title2.weight(.semibold))
            Text(model.text("هتكمّل شغلك في تطبيق أجنتك المعتاد. الأساسي يقود الشغل، والمستشار يديله رأي مستقل، والفواعلي ينفّذوا الأجزاء اللي يفوّضها لهم، ومستشار التصميم يستلم كل شغل الواجهة (UI/UX).", "Keep working in your usual agent app. Your primary leads the work, an advisor provides an independent opinion, workers handle delegated tasks, and a design advisor takes all interface work (UI/UX).")).font(.callout).foregroundStyle(.secondary)
            Picker(model.text("الأجنت الأساسي", "Primary agent"), selection: Binding(get: { team.primary }, set: { team.choosePrimary($0) })) {
                ForEach(EngineAgent.primaryAgents, id: \.self) { Text($0.label).tag($0) }
            }.pickerStyle(.segmented)
            Picker(model.text("مستشاره", "Its advisor"), selection: Binding(get: { team.advisor }, set: { value in
                team.advisor = value
                if value != nil && advisorMode == .off { advisorMode = .important }
                team.workers.removeAll { $0 == value }
            })) {
                Text(model.text("من غير مستشار حاليًا", "No advisor for now")).tag(Optional<EngineAgent>.none)
                ForEach(selectable.filter { $0 != team.primary }, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            if team.advisor != nil {
                Picker(model.text("المستشار يتدخل", "Advisor involvement"), selection: $advisorMode) {
                    Text(model.text("قبل الخطط والقرارات المهمة", "Before plans and important decisions")).tag(AdvisorMode.important)
                    Text(model.text("لما أطلب بس", "Only when I ask")).tag(AdvisorMode.onRequest)
                    Text(model.text("متوقف حاليًا", "Paused for now")).tag(AdvisorMode.off)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker(model.text("مستشار التصميم (UI/UX)", "Design advisor (UI/UX)"), selection: $team.designer) {
                    Text(model.text("من غير مستشار تصميم", "No design advisor")).tag(Optional<EngineAgent>.none)
                    ForEach(selectable.filter { $0 != team.primary }, id: \.self) { Text($0.label).tag(Optional($0)) }
                }
                Text(team.designer.map { designer in
                    model.text("أي شاشة أو مكوّن أو ألوان أو تحسين تجربة استخدام هيروح لـ\(designer.label). ولو مش متاح هننبّهك قبل ما \(team.primary.label) يعمل التصميم بنفسه.", "Every screen, component, colour or usability change goes to \(designer.label). If it is not available, you are told before \(team.primary.label) designs anything itself.")
                } ?? model.text("من غيره، \(team.primary.label) والفواعلي هيعملوا التصميم زي أي شغل تاني.", "Without one, \(team.primary.label) and the workers design like any other work."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let designer = team.designer, !designer.isNative, model.setup.phases[designer] != .connected {
                    Text(model.text("هتكتب مفتاح اشتراكك في خطوة الحسابات.", "You enter your subscription key in the accounts step.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(model.text("الفواعلي", "Workers")).font(.headline)
                let available = selectable.filter { $0 != team.primary && $0 != team.advisor }
                if team.workers.isEmpty, !available.isEmpty {
                    Label(model.text("اختار واحد على الأقل. من غير فواعلي مفيش شغل هيتوزّع.", "Choose at least one. Without workers, no work is handed over."), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Workshop.warning).fixedSize(horizontal: false, vertical: true)
                }
                if available.isEmpty {
                    Text(model.text("فريقك الحالي أساسي ومستشار. تقدر تغيّر الأدوار في أي وقت.", "Your current team has a primary and an advisor. You can change roles at any time.")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(available, id: \.self) { agent in
                    Toggle(agent.label, isOn: Binding(get: { team.workers.contains(agent) }, set: { selected in
                        team.workers.removeAll { $0 == agent }
                        if selected { team.workers.append(agent) }
                    }))
                    if team.workers.contains(agent), !agent.isNative, model.setup.phases[agent] != .connected {
                        Text(model.text("هتكتب مفتاح اشتراكك في خطوة الحسابات.", "You enter your subscription key in the accounts step.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
