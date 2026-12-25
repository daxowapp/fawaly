import SwiftUI

struct TeamRoleEditor: View {
    @EnvironmentObject private var model: AppModel
    @Binding var team: TeamSettings
    @Binding var advisorMode: AdvisorMode
    private var selectable: [EngineAgent] { model.selectableAssistants }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.text("اختار فريقك", "Choose your team")).font(.title2.weight(.semibold))
            Text(model.text("هتكمّل شغلك في البرنامج اللي متعوّد عليه. الأساسي يقود الشغل، والمستشار يديله رأي مستقل، والفواعلي ينفّذوا الأجزاء اللي يفوّضها لهم، ومستشار التصميم يستلم كل شغل الواجهة (UI/UX).", "Keep working in the program you are used to. Your primary leads the work, an advisor provides an independent opinion, workers handle delegated tasks, and a design advisor takes all interface work (UI/UX).")).font(.callout).foregroundStyle(.secondary)
            PrimaryPicker(setup: model.setup, team: $team)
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
                    model.text("أي شاشة أو مكوّن أو ألوان أو تحسين تجربة استخدام هيروح لـ\(designer.label). ولو مش متاح هننبّهك قبل ما \(team.primary.name(arabic: model.arabic)) يعمل التصميم بنفسه.", "Every screen, component, colour or usability change goes to \(designer.label). If it is not available, you are told before \(team.primary.name(arabic: model.arabic)) designs anything itself.")
                } ?? model.text("من غيره، \(team.primary.name(arabic: model.arabic)) والفواعلي هيعملوا التصميم زي أي شغل تاني.", "Without one, \(team.primary.name(arabic: model.arabic)) and the workers design like any other work."))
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

/// Where the user writes their requests. What is on this Mac comes first, and each says
/// plainly whether it can be held to the team.
private struct PrimaryPicker: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var setup: SetupCoordinator
    @Binding var team: TeamSettings
    @State private var showAll = false

    private var found: [EngineAgent] { EngineAgent.primaryAgents.filter { $0 != .otherTool && (setup.found.contains($0) || $0 == team.primary) } }
    private var others: [EngineAgent] { EngineAgent.primaryAgents.filter { $0 != .otherTool && !found.contains($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.text("بتشتغل من أنهي برنامج؟", "Which program do you work in?")).font(.headline)
            Text(model.text("ده الأساسي: بتكلمه إنت، وهو بيوزّع الشغل على الفريق.", "This is your primary. You talk to it, and it hands work to the team.")).font(.caption).foregroundStyle(.secondary)
            ForEach(found, id: \.self, content: row)
            row(.otherTool)
            if !others.isEmpty {
                DisclosureGroup(model.text("برامج مش لاقيينها على الماك ده", "Programs not found on this Mac"), isExpanded: $showAll) {
                    VStack(spacing: 8) { ForEach(others, id: \.self, content: row) }.padding(.top, 8)
                }.font(.callout)
            }
        }
    }

    private func row(_ agent: EngineAgent) -> some View {
        let chosen = team.primary == agent, missing = agent != .otherTool && !setup.found.contains(agent)
        return Button { team.choosePrimary(agent) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle").foregroundStyle(chosen ? Workshop.success : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(agent.name(arabic: model.arabic)).font(.callout.weight(.semibold))
                        if missing { Text(model.text("مش لاقيينه على الماك", "Not found on this Mac")).font(.caption).foregroundStyle(Workshop.warning) }
                    }
                    Text(agent.honesty(arabic: model.arabic)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10).contentShape(Rectangle())
            .background(chosen ? Workshop.yellow.opacity(0.14) : .primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
