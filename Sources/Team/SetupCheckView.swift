import AppKit
import SwiftUI

/// Everything that is missing, each with the button that settles it.
struct TeamIssueList: View {
    @EnvironmentObject private var model: AppModel
    let issues: [TeamIssue]
    var open: (AppPage) -> Void = { _ in }
    /// Inside the card of the assistant itself: short, with the buttons below the text.
    var narrow = false
    @State private var editing: AssistantEdit?
    @State private var guide = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(issues, id: \.self) { TeamIssueRow(issue: $0, setup: model.setup, open: open, narrow: narrow, showGuide: { guide = true }) { editing = $0 } }
        }
        .sheet(isPresented: $guide) { ToolGuideView().environmentObject(model) }
        .assistantEditor($editing)
    }
}

private struct TeamIssueRow: View {
    @EnvironmentObject private var model: AppModel
    let issue: TeamIssue
    @ObservedObject var setup: SetupCoordinator
    let open: (AppPage) -> Void
    let narrow: Bool
    let showGuide: () -> Void
    let edit: (AssistantEdit) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let row = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
            row {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: issue.advisory ? "info.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(issue.advisory ? Color.secondary : Workshop.warning).accessibilityHidden(true)
                    Text(narrow ? issue.text(arabic: model.arabic) : model.describe(issue)).fixedSize(horizontal: false, vertical: true)
                }
                if !narrow { Spacer() }
                if issue.problem == .primarySignedOut, !setup.primarySigningIn {
                    Button(model.text("بستخدم تطبيق سطح المكتب بس", "I only use the desktop app")) { model.useDesktopPrimary() }.disabled(setup.busy)
                }
                if let title {
                    // Several of these can share a name, so what each one settles is read with it.
                    Button(title, action: act).disabled(model.busy || model.movingApp || setup.busy)
                        .accessibilityHint(issue.text(arabic: model.arabic))
                }
            }
            if issue.problem == .oldCopies {
                ForEach(model.placement.leftovers, id: \.url) { copy in
                    Text(copy.version + " · " + copy.url.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if issue.action == .signIn, let agent = issue.agent { ConnectionList(setup: setup, agents: [agent], named: true, narrow: narrow) }
            if issue.action == .signInPrimary { primarySignIn }
        }
    }

    @ViewBuilder private var primarySignIn: some View {
        if setup.primarySigningIn {
            HStack {
                WorkshopSpinner()
                Text(model.text("كمّل تسجيل الدخول في المتصفح", "Complete sign-in in your browser")).font(.caption)
                if let url = setup.browserURL {
                    Button(model.text("افتح صفحة تسجيل الدخول", "Open sign-in page")) { NSWorkspace.shared.open(url) }
                }
                Button(model.text("إلغاء", "Cancel")) { setup.cancel() }
            }
        } else if let problem = setup.primaryIssue {
            Text(WorkshopCopy.brand(WorkshopCopy.report(problem, arabic: model.arabic))).font(.caption).foregroundStyle(Workshop.warning).textSelection(.enabled)
        }
    }

    private var title: String? {
        switch issue.action {
        case .repair: model.text("صلّحها", "Fix")
        case .install: model.text("سطّب وافتح", "Install and open")
        case .openInstalled: model.text("افتح المتسطّبة", "Open the installed one")
        case .removeCopies: model.text("شيل القديم", "Remove old copies")
        case .buildTeam: issue.problem == .noTeam ? model.text("اختار فريقك", "Choose your team") : model.text("عدّل الفريق", "Edit team")
        case .getPrimary: model.text("نزّله", "Get it")
        case .signInPrimary: model.text("سجّل دخول", "Sign in")
        case .editAssistant: issue.problem == .keyNeeded ? model.text("اكتب المفتاح", "Enter key") : issue.offersPlan ? model.text("حوّل للاشتراك", "Use my subscription") : model.text("افتح إعداداته", "Open its settings")
        case .chooseProject: model.text("اختار الفولدر", "Choose folder")
        case .rules: model.text("قواعد التفويض", "Delegation rules")
        case .stopTask: model.text("وقّف المهمة", "Stop the task")
        // The check lists each assistant with its own test.
        case .test: model.showSetupCheck ? nil : model.text("جرّب الاتصال", "Test")
        case .update: model.text("حدّث", "Update")
        case .approveHooks: model.text("افتح \(issue.agent?.label ?? "")", "Open \(issue.agent?.label ?? "")")
        case .guide: model.text("خطوات الربط", "Show the steps")
        // The sign-in controls below the text have their own button.
        case .signIn, nil: nil
        }
    }

    private func act() {
        switch issue.action {
        case .repair: model.repairTeam()
        case .install: model.installThisCopy()
        case .openInstalled: model.openInstalledCopy()
        case .removeCopies: model.removeOldCopies()
        case .buildTeam: model.showSetupCheck = false
            if issue.problem == .noTeam { model.restartOnboarding() } else { model.editTeam() }
        case .getPrimary:
            NSWorkspace.shared.open((issue.agent ?? .claude).downloadPage)
        case .signInPrimary: if let agent = issue.agent { setup.signInPrimary(agent) }
        case .editAssistant: if let agent = issue.agent { edit(AssistantEdit(agent: agent, toPlan: issue.offersPlan)) }
        case .chooseProject: ProjectPicker.choose(model)
        case .rules: model.showSetupCheck = false; open(.rules)
        case .stopTask: if let agent = issue.agent { model.stopStuckTasks(agent) }
        case .test: model.openSetupCheck()
        case .update: model.showSetupCheck = false; open(.settings); model.updates.check(arabic: model.arabic)
        case .approveHooks: if let agent = issue.agent { PrimaryOpener.open(agent, model) }
        case .guide: showGuide()
        case .signIn, nil: break
        }
    }
}

/// Opens by itself after setup and at launch when something needs the user, so nobody
/// has to work out why the team is quiet.
struct SetupCheckView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject var setup: SetupCoordinator
    let open: (AppPage) -> Void

    private var readiness: Readiness { Readiness(issues: model.health, team: model.state.team) }
    private var assistants: [EngineAgent] { model.state.team?.supporters ?? [] }
    private var untested: [EngineAgent] { assistants.filter { model.assistantTests[$0] != nil || model.lastAnswer($0) == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(Workshop.heading(28, ar: model.arabic))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if model.repairingTeam {
                        HStack(spacing: 10) {
                            WorkshopSpinner()
                            Text(model.repairStep?.text(arabic: model.arabic) ?? model.text("بنجهّز اللي ناقص…", "Repairing what is missing…"))
                            Button(model.text("إلغاء", "Cancel")) { model.cancelRepair() }
                        }
                    }
                    ForEach(model.repairFailures, id: \.self) { failure in
                        Text((failure.issue.agent.map { $0.label + ": " } ?? "") + WorkshopCopy.brand(WorkshopCopy.report(failure.message, arabic: model.arabic))).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    // What to do next comes before the list of what is already done.
                    if readiness.complete, model.offersFirstTask { FirstTaskView().padding(16).background(Workshop.yellow.opacity(0.1), in: RoundedRectangle(cornerRadius: 12)) }
                    if readiness.complete, let primary = model.state.team?.primary {
                        Label(model.text("اقفل المحادثات المفتوحة في \(primary.name(arabic: true)) وابدأ محادثة جديدة، عشان يستلم الفريق.", "Close the open chats in \(primary.name(arabic: false)) and start a new one, so it picks up the team."), systemImage: "arrow.forward.circle")
                        if [.claude, .codex, .gemini].contains(primary) {
                            Text(model.text("لازم تشوف أول سطر فيها: «الفواعلي شغّال».", "It should begin with “Sudo Interns is on”.")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(readiness.steps, id: \.self) { ReadinessStepView(step: $0, readiness: readiness, assistants: assistants, open: open) }
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            }
            HStack {
                Button(model.text("افحص تاني", "Check again")) { Task { await model.checkAgain() } }.disabled(model.repairingTeam || setup.busy)
                Spacer()
                Button(readiness.complete ? model.text("تمام", "Done") : model.text("بعدين", "Later")) { dismiss() }.disabled(setup.busy || model.movingApp)
                if model.health?.contains(where: \.automatic) == true {
                    Button(model.text("صلّح كل حاجة", "Fix everything")) { model.repairTeam() }
                        .buttonStyle(WorkshopPrimaryButtonStyle()).disabled(model.busy || setup.busy || model.repairingTeam)
                }
            }
        }
        .padding(30)
        .frame(width: 680, height: 620)
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .interactiveDismissDisabled(setup.busy || model.movingApp)
        .onChange(of: setup.busy) { _, busy in if !busy { Task { await model.checkTeamHealth() } } }
        // The user comes back from the browser or an installer.
        .onChange(of: phase) { _, now in if now == .active, !setup.busy { Task { await model.checkTeamHealth() } } }
    }

    private var title: String {
        if model.health == nil { return model.text("بنفحص جاهزية النظام", "Checking the system…") }
        if !readiness.complete { return model.text("ناقص كام حاجة عشان الفريق يشتغل", "A few things are missing before the team can work") }
        if !untested.isEmpty { return model.text("كل حاجة متوصلة، فاضل تجربة الاتصال", "Everything is connected. Test the assistants next") }
        return model.text("الفريق جاهز", "The team is ready")
    }
}

/// One step of the check: ready, or what it needs with the button that settles it.
private struct ReadinessStepView: View {
    @EnvironmentObject private var model: AppModel
    let step: Readiness.Step
    let readiness: Readiness
    let assistants: [EngineAgent]
    let open: (AppPage) -> Void

    var body: some View {
        let status = readiness.status(step)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                icon(status).frame(width: 18).accessibilityHidden(true)
                Text(title).font(.headline)
                Spacer()
                Text(summary(status)).font(.caption).foregroundStyle(.secondary)
            }.accessibilityElement(children: .combine)
            Group {
                if case .needs(let issues) = status { TeamIssueList(issues: issues, open: open) }
                if step == .assistants, status != .waiting, status != .checking {
                    ForEach(assistants.filter { !blocked(status, $0) }, id: \.self) { AssistantReadinessRow(agent: $0) }
                }
            }.padding(.leading, 28)
        }
    }

    /// An assistant that still needs its tool, a key or a sign-in is named above, and has nothing to test.
    private func blocked(_ status: Readiness.Status, _ agent: EngineAgent) -> Bool {
        guard case .needs(let issues) = status else { return false }
        return issues.contains { $0.agent == agent && [.toolMissing, .signInNeeded, .keyNeeded, .keyUnreadable, .assistantPaused].contains($0.problem) }
    }

    @ViewBuilder private func icon(_ status: Readiness.Status) -> some View {
        switch status {
        case .checking: WorkshopSpinner()
        case .waiting: Image(systemName: "circle.dotted").foregroundStyle(.secondary)
        case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(Workshop.success)
        case .needs(let issues):
            let advice = issues.allSatisfy(\.advisory)
            Image(systemName: advice ? "info.circle.fill" : "exclamationmark.circle.fill").foregroundStyle(advice ? Color.secondary : Workshop.warning)
        }
    }

    private var primary: String { model.state.team?.primary.name(arabic: model.arabic) ?? model.text("الأساسي", "your primary") }

    private var title: String {
        switch step {
        case .copies: model.text("نسخة التطبيق", "This app")
        case .tools: model.text("البرامج اللي الفريق بيشتغل بيها", "Tools the team runs on")
        case .connection where model.state.team?.primary == .otherTool: model.text("الربط بالبرنامج بتاعك", "Connection to your program")
        case .connection: model.text("الربط بـ\(primary)", "Connection to \(primary)")
        case .signIn: model.text("دخول \(primary)", "\(primary) sign-in")
        case .assistants: model.text("المساعدين", "Assistants")
        case .project: model.text("فولدر المشروع", "Project folder")
        }
    }

    private func summary(_ status: Readiness.Status) -> String {
        switch status {
        case .checking: return model.text("بنفحص…", "Checking…")
        case .waiting: return model.text("هيتفحص بعد اللي فوقه", "Checked after the steps above")
        case .needs(let issues): return issues.allSatisfy(\.advisory) ? model.text("شغّال، وفيه ملاحظة", "Works, with a note") : model.text("محتاج خطوة", "Needs a step")
        case .ready: break
        }
        switch step {
        case .copies: return model.text("نسخة واحدة ومتسطّبة صح", "One copy, installed correctly")
        case .tools: return model.text("متسطّبة وسليمة", "Installed and intact")
        case .connection:
            guard model.state.team?.primary.takesDelegationRules == true else { return model.text("متوصل، والتوزيع بالتعليمات بس", "Connected. It follows instructions only") }
            return model.state.allowDirectEdits == true
                ? model.text("متوصل، بس إنت سامح له يعدّل من غير توزيع", "Connected, and you let it edit without delegating")
                : model.text("متوصل، وقواعد توزيع الشغل متركّبة", "Connected, with the delegation rules in place")
        case .signIn: return model.state.usesDesktopPrimary == true ? model.text("من جوه تطبيق سطح المكتب", "Handled in its desktop app") : model.text("مفيش مشكلة في الدخول", "No sign-in problem found")
        case .assistants: return model.text("الدخول والمفاتيح تمام", "Sign-ins and keys are in place")
        case .project: return model.text("فيه فولدر مسموح", "A folder is approved")
        }
    }
}

/// How one assistant is paid for, and whether it really answers.
private struct AssistantReadinessRow: View {
    @EnvironmentObject private var model: AppModel
    let agent: EngineAgent
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(agent.label).font(.callout.weight(.semibold))
                Text(billing).font(.caption).foregroundStyle(paid ? Workshop.warning : .secondary)
                Spacer()
                if model.assistantTests[agent] == .running {
                    WorkshopSpinner()
                    Text(model.text("بنجرّبه…", "Testing…")).font(.caption)
                } else {
                    if failure == nil, let answered = model.lastAnswer(agent) {
                        Label { Text(model.text("ردّ ", "Answered ") + WorkshopCopy.time(answered, arabic: model.arabic, year: false)) } icon: { Image(systemName: "checkmark.circle.fill") }
                            .font(.caption).foregroundStyle(Workshop.success)
                    } else if failure == nil {
                        Text(model.text("لسه ما اتجرّبش", "Not tested yet")).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(model.text("جرّب الاتصال", "Test")) { if paid { confirming = true } else { model.testAssistant(agent) } }
                        .accessibilityLabel(model.text("جرّب اتصال \(agent.label)", "Test \(agent.label)"))
                }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(Workshop.warning).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
        .confirmationDialog(model.text("الاختبار ده بفلوس", "This test costs money"), isPresented: $confirming) {
            Button(model.text("ابعت الاختبار", "Send the test")) { model.testAssistant(agent) }
            Button(model.text("إلغاء", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.text("هنبعت طلب قصير واحد لـ\(agent.label)، وهيتخصم من رصيد الدفع بالاستخدام.", "One short request goes to \(agent.label) and is charged to your pay-per-use balance."))
        }
    }

    private var failure: String? { if case .failed(let message) = model.assistantTests[agent] { message } else { nil } }
    private var paid: Bool { model.billing(agent) == "provider_account" }
    private var billing: String {
        switch model.billing(agent) {
        case "subscription": model.text("على اشتراكك", "On your subscription")
        case "local_endpoint": model.text("على الماك، من غير تكلفة", "On this Mac, free")
        default: model.text("بيتحاسب بالاستخدام", "Billed per use")
        }
    }
}
