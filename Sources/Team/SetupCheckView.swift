import AppKit
import SwiftUI

/// Everything that is missing, each with the button that settles it.
struct TeamIssueList: View {
    @EnvironmentObject private var model: AppModel
    let issues: [TeamIssue]
    var open: (AppPage) -> Void = { _ in }
    @State private var editing: EngineAgent?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(issues, id: \.self) { TeamIssueRow(issue: $0, setup: model.setup, open: open) { editing = $0 } }
        }
        .assistantEditor($editing)
    }
}

private struct TeamIssueRow: View {
    @EnvironmentObject private var model: AppModel
    let issue: TeamIssue
    @ObservedObject var setup: SetupCoordinator
    let open: (AppPage) -> Void
    let edit: (EngineAgent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: issue.advisory ? "info.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(issue.advisory ? Color.secondary : Workshop.warning).accessibilityHidden(true)
                Text(issue.text(arabic: model.arabic)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let title { Button(title, action: act).disabled(model.busy || model.movingApp || setup.busy) }
            }
            if issue.problem == .oldCopies {
                ForEach(model.placement.leftovers, id: \.url) { copy in
                    Text(copy.version + " · " + copy.url.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if issue.action == .signIn, let agent = issue.agent { ConnectionList(setup: setup, agents: [agent]) }
            if issue.action == .signInPrimary { primarySignIn }
        }
    }

    @ViewBuilder private var primarySignIn: some View {
        if setup.primarySigningIn {
            HStack {
                ProgressView().controlSize(.small)
                Text(model.text("كمّل تسجيل الدخول في المتصفح", "Complete sign-in in your browser")).font(.caption)
                if let url = setup.browserURL {
                    Button(model.text("افتح صفحة تسجيل الدخول", "Open sign-in page")) { NSWorkspace.shared.open(url) }
                }
                Button(model.text("إلغاء", "Cancel")) { setup.cancel() }
            }
        } else if let problem = setup.primaryIssue {
            Text(WorkshopCopy.brand(problem)).font(.caption).foregroundStyle(Workshop.warning).textSelection(.enabled)
        }
    }

    private var title: String? {
        switch issue.action {
        case .repair: model.text("صلّحها", "Fix")
        case .install: model.text("سطّب وافتح", "Install and open")
        case .openInstalled: model.text("افتح المتسطّبة", "Open the installed one")
        case .removeCopies: model.text("شيل القديم", "Remove old copies")
        case .buildTeam: model.text("اختار فريقك", "Choose your team")
        case .getPrimary: model.text("نزّله", "Get it")
        case .signInPrimary: model.text("سجّل دخول", "Sign in")
        case .editAssistant: issue.problem == .keyNeeded ? model.text("اكتب المفتاح", "Enter key") : [.paidUse, .planAvailable].contains(issue.problem) ? model.text("حوّل للاشتراك", "Use my subscription") : model.text("افتح إعداداته", "Open its settings")
        case .chooseProject: model.text("اختار الفولدر", "Choose folder")
        case .rules: model.text("قواعد التفويض", "Delegation rules")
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
        case .getPrimary: NSWorkspace.shared.open(URL(string: issue.agent == .codex ? "https://openai.com/codex/" : "https://claude.com/download")!)
        case .signInPrimary: if let agent = issue.agent { setup.signInPrimary(agent) }
        case .editAssistant: if let agent = issue.agent { edit(agent) }
        case .chooseProject: ProjectPicker.choose(model)
        case .rules: model.showSetupCheck = false; open(.rules)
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

    private var issues: [TeamIssue] { model.health ?? [] }
    private var needed: [TeamIssue] { issues.filter { !$0.advisory } }
    private var advice: [TeamIssue] { issues.filter(\.advisory) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(Workshop.heading(28, ar: model.arabic))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if model.repairingTeam {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(model.repairStep?.text(arabic: model.arabic) ?? model.text("بنجهّز اللي ناقص…", "Repairing what is missing…"))
                            Button(model.text("إلغاء", "Cancel")) { model.cancelRepair() }
                        }
                    }
                    if !needed.isEmpty { TeamIssueList(issues: needed, open: open) }
                    ForEach(model.repairFailures, id: \.self) { failure in
                        Text((failure.issue.agent.map { $0.label + ": " } ?? "") + WorkshopCopy.brand(failure.message)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if !advice.isEmpty {
                        Text(model.text("تنبيهات", "Worth knowing")).font(.headline)
                        TeamIssueList(issues: advice, open: open)
                    }
                    if needed.isEmpty, let primary = model.state.team?.primary {
                        Label(model.text("اقفل المحادثات المفتوحة في \(primary.label) وابدأ محادثة جديدة، عشان يستلم الفريق.", "Close the open chats in \(primary.label) and start a new one, so it picks up the team."), systemImage: "arrow.right.circle")
                        if primary == .claude {
                            Text(model.text("لازم تشوف أول سطر فيها: «الفواعلي شغّال».", "It should begin with “Sudo Interns is on”.")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            }
            HStack {
                Button(model.text("افحص تاني", "Check again")) { Task { await model.checkTeamHealth() } }.disabled(model.repairingTeam || setup.busy)
                Spacer()
                Button(needed.isEmpty ? model.text("تمام", "Done") : model.text("بعدين", "Later")) { dismiss() }.disabled(setup.busy || model.movingApp)
                if needed.contains(where: \.automatic) {
                    Button(model.text("صلّح كل حاجة", "Fix everything")) { model.repairTeam() }
                        .buttonStyle(WorkshopPrimaryButtonStyle()).disabled(model.busy || setup.busy || model.repairingTeam)
                }
            }
        }
        .padding(30)
        .frame(width: 680, height: 560)
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .interactiveDismissDisabled(setup.busy || model.movingApp)
        .onChange(of: setup.busy) { _, busy in if !busy { Task { await model.checkTeamHealth() } } }
        // The user comes back from the browser or an installer.
        .onChange(of: phase) { _, now in if now == .active, !setup.busy { Task { await model.checkTeamHealth() } } }
    }

    private var title: String {
        if !needed.isEmpty { return model.text("ناقص كام حاجة عشان الفريق يشتغل", "A few things are missing before the team can work") }
        return model.text("الفريق جاهز", "The team is ready")
    }
}
