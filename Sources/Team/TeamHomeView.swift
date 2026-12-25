import AppKit
import SwiftUI

/// The team at a glance: who leads, who advises, who takes the work and in which order.
/// Every role can be filled, changed or emptied right here.
struct TeamHomeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var setup: SetupCoordinator
    let team: TeamSettings
    let open: (AppPage) -> Void
    @State private var editing: AssistantEdit?
    @State private var guide = false

    private var locked: Bool { model.busy || setup.busy || model.repairingTeam }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            primary
            workers
            advisors
            project
        }
        .assistantEditor($editing)
        .sheet(isPresented: $guide) { ToolGuideView().environmentObject(model) }
        .onChange(of: setup.connected) { _, _ in
            model.refreshEngine()
            Task { await model.checkTeamHealth() }
        }
    }

    // MARK: Roles

    private var primary: some View {
        let issues = (model.health ?? []).filter { $0.agent == team.primary && !$0.advisory }
        // What it needs has the same button below, or a better one.
        let offered = issues.contains { [.getPrimary, .approveHooks, .guide].contains($0.action) }
        return WorkshopCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    icon("crown.fill", size: 46, strong: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.text("الأساسي: \(team.primary.name(arabic: true))", "Primary: \(team.primary.name(arabic: false))")).font(.title3.weight(.semibold))
                        Text(model.text("بتكلمه إنت، وهو بيوزّع الشغل ويراجعه.", "You talk to it. It hands out the work and reviews it.")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(model.text("غيّره", "Change")) { model.editTeam() }.disabled(locked)
                    if offered { EmptyView() } else if team.primary == .otherTool {
                        Button(model.text("خطوات الربط", "Show the steps")) { guide = true }.buttonStyle(WorkshopPrimaryButtonStyle())
                    } else {
                        Button(model.text("افتح \(team.primary.label)", "Open \(team.primary.label)")) { PrimaryOpener.open(team.primary, model) }.buttonStyle(WorkshopPrimaryButtonStyle()).fixedSize()
                    }
                }
                if team.primary == .claude {
                    Label(model.text("ابدأ محادثة جديدة من تبويب Code، وعلى الماك ده.", "Start a new chat in the Code tab, on this Mac."), systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                if team.primary == .gemini {
                    Label(model.text("بيشتغل من أداة جوجل الرسمية Antigravity، على اشتراكك.", "Runs in Google's official Antigravity tool, on your subscription."), systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                if team.primary.isLeadOnly {
                    Label(team.primary.honesty(arabic: model.arabic), systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !issues.isEmpty { Divider(); TeamIssueList(issues: issues, open: open) }
            }
        }
    }

    private var workers: some View {
        let crew = model.crew.filter { $0.place != nil }
        return WorkshopCard {
            VStack(alignment: .leading, spacing: 12) {
                heading(model.text("الفواعليه", "Workers"), model.text("الشغل بيبدأ برقم 1، ولو وقف أو خلص حده اللي بعده بيستلم.", "Work starts with number 1. If it stops or runs out, the next one takes over.")) {
                    addMenu(.worker, title: model.text("ضيف فواعلي", "Add a worker"), empty: team.workers.isEmpty)
                }
                if crew.isEmpty {
                    Label(model.text("لسه مفيش فواعليه، فمفيش شغل هيتوزّع. ضيف واحد على الأقل.", "No workers yet, so no work is handed over. Add at least one."), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(Workshop.warning).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(crew.enumerated()), id: \.element.id) { index, member in
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        WorkerPlace(place: index + 1)
                        TeamMemberView(member: member, open: open)
                        HStack(spacing: 6) {
                            if crew.count > 1 { MoveButtons(name: member.agent.label, first: index == 0, last: index == crew.count - 1) { model.moveWorker(member.agent, by: $0) } }
                            more(member.agent, .worker)
                        }.disabled(locked)
                    }.accessibilityElement(children: .contain)
                }
            }
        }
    }

    private var advisors: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 12) {
                heading(model.text("المستشارين", "Advisors"), model.text("مش لازم تعيّنهم، بس بيحسّنوا النتيجة.", "Optional, and they make the result better.")) { EmptyView() }
                Divider()
                seat(.designer, team.designer, title: model.text("مستشار التصميم", "Design advisor"), icon: "paintbrush.fill", detail: model.text("بياخد كل شغل الشاشات وتجربة الاستخدام.", "Takes all screen and usability work."))
                Divider()
                seat(.advisor, team.advisor, title: model.text("المستشار", "Advisor"), icon: "bubble.left.and.bubble.right.fill", detail: model.text("رأي تاني قبل القرارات المهمة.", "A second opinion before important decisions."))
            }
        }
    }

    /// A role one assistant holds. Empty, it offers the assistants who can take it.
    private func seat(_ role: TeamSettings.Role, _ agent: EngineAgent?, title: String, icon name: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon(name, size: 28)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                }
                if let agent { TeamMemberView(member: model.member(agent), open: open) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let agent { more(agent, role).disabled(locked) } else { addMenu(role, title: model.text("اختار", "Choose")).accessibilityLabel(model.text("اختار \(title)", "Choose: \(title)")) }
        }.accessibilityElement(children: .contain)
    }

    private var project: some View {
        WorkshopCard {
            HStack(spacing: 10) {
                icon("folder.fill", size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.text("فولدر المشروع", "Project folder")).font(.headline)
                    if let project = model.state.projectDirectory {
                        Text(project.path).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                    } else {
                        Text(model.text("الفواعليه بيشتغلوا جوّه الفولدر اللي تسمح بيه بس.", "Workers only work inside the folder you allow.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if model.state.projectDirectory != nil {
                    Button(model.text("امنع الفواعليه", "Remove access")) { do { try model.removeProject() } catch { model.report(error) } }.disabled(model.busy)
                    Button(model.text("غيّره…", "Change…")) { ProjectPicker.choose(model) }.disabled(model.busy)
                } else {
                    Button(model.text("اختار الفولدر…", "Choose folder…")) { ProjectPicker.choose(model) }.buttonStyle(WorkshopPrimaryButtonStyle()).disabled(model.busy)
                }
            }
        }
    }

    // MARK: Parts

    private func icon(_ name: String, size: CGFloat, strong: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: size * 0.42, weight: .semibold))
            .frame(width: size, height: size)
            .background(Workshop.yellow.opacity(strong ? 0.32 : 0.18), in: Circle())
            .accessibilityHidden(true)
    }

    private func heading(_ title: String, _ detail: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(detail).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action()
        }
    }

    /// What is seldom done to a member: its key, someone else in its place, and leaving.
    private func more(_ agent: EngineAgent, _ role: TeamSettings.Role) -> some View {
        Menu {
            if !agent.isNative { Button(model.text("إعدادات الربط…", "Connection settings…")) { editing = AssistantEdit(agent: agent) } }
            if role != .worker { Menu(model.text("حط حد مكانه", "Put another in its place")) { choices(role) } }
            Divider()
            Button(model.text("شيله من الدور ده", "Remove from this role"), role: .destructive) { model.remove(agent, from: role) }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).menuIndicator(.hidden).fixedSize()
            .help(model.text("خيارات \(agent.label)", "Options for \(agent.label)")).accessibilityLabel(model.text("خيارات \(agent.label)", "Options for \(agent.label)"))
    }

    private func addMenu(_ role: TeamSettings.Role, title: String, empty: Bool = false) -> some View {
        let menu = Menu { choices(role)
        } label: { Text(title) }
            .menuStyle(.button).fixedSize().disabled(locked)
        // An empty role stands out, because filling it is the next thing to do.
        return Group { if empty { menu.buttonStyle(WorkshopPrimaryButtonStyle()) } else { menu } }
    }

    @ViewBuilder private func choices(_ role: TeamSettings.Role) -> some View {
        let all = team.candidates(for: role, from: model.selectableAssistants)
        let ready = all.filter(model.nativeAgents.contains), others = all.filter { !model.nativeAgents.contains($0) }
        if !ready.isEmpty { Section(model.text("متوصلين وجاهزين", "Connected and ready")) { ForEach(ready, id: \.self) { choice($0, role) } } }
        if !others.isEmpty { Section(model.text("محتاجين ربط الأول", "Need connecting first")) { ForEach(others, id: \.self) { choice($0, role) } } }
        Divider()
        Button(model.text("خدمة تانية…", "Another service…")) { open(.contractors) }
    }

    private func choice(_ agent: EngineAgent, _ role: TeamSettings.Role) -> some View {
        Button(agent.label + " · " + access(agent)) {
            model.assign(agent, to: role)
            // The key is the one thing missing, so ask for it at once.
            if !agent.isNative, !model.nativeAgents.contains(agent) { editing = AssistantEdit(agent: agent, toPlan: APIAssistant.plan(agent) != nil) }
        }
    }

    private func access(_ agent: EngineAgent) -> String {
        switch agent {
        case .codex: return model.text("اشتراك ChatGPT", "ChatGPT subscription")
        case .claude: return model.text("اشتراك Claude", "Claude subscription")
        case .kimi: return model.text("اشتراك Kimi", "Kimi subscription")
        case .gemini: return model.text("اشتراك Google", "Google subscription")
        default:
            if !model.nativeAgents.contains(agent) { return APIAssistant.plan(agent) != nil ? model.text("بمفتاح اشتراكك", "With your subscription key") : model.text("بمفتاح", "With a key") }
            return switch model.billing(agent) {
            case "subscription": model.text("على اشتراكك", "On your subscription")
            case "local_endpoint": model.text("على الماك", "On this Mac")
            default: model.text("بالدفع حسب الاستخدام", "Pay per use")
            }
        }
    }
}

/// Opens the program the user writes their requests in.
@MainActor enum PrimaryOpener {
    static func open(_ primary: EngineAgent, _ model: AppModel) {
        let identifier = switch primary { case .codex: "com.openai.codex"; case .gemini: "com.google.antigravity"; case .claude: "com.anthropic.claudefordesktop"; default: "" }
        let link = ClientLink(root: Paths.rebuiltRoot(), application: Paths.rebuiltRoot())
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) ?? link.app(primary) else {
            if primary.isLeadOnly { NSWorkspace.shared.open(primary.downloadPage) } else { openInTerminal(primary, model) }
            return
        }
        NSWorkspace.shared.openApplication(at: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { Task { @MainActor in model.report(error) } }
        }
    }

    private static func openInTerminal(_ primary: EngineAgent, _ model: AppModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = model.text("ابدأ الجلسة", "Start session")
        panel.message = model.text("اختار مشروعك. الفواعلي هيفتح جلسة الأجنت الأساسي في تطبيق الطرفية تلقائيًا.", "Choose your project. Fawaly opens your primary agent’s session in Terminal automatically.")
        panel.presentInWorkshop { response in
            guard response == .OK, let directory = panel.url else { return }
            do {
                guard let executable = primary.executable() else { throw FawalyError.invalid("Prepare your primary agent in Fawaly setup first.") }
                let launchers = Paths.rebuiltRoot().appendingPathComponent("launchers", isDirectory: true)
                try Paths.ensurePrivateDirectory(launchers)
                let script = launchers.appendingPathComponent(primary.rawValue + ".command")
                func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                let command = "#!/bin/zsh\ncd -- " + quoted(directory.path) + " || exit 1\nexec " + quoted(executable.path) + "\n"
                try command.write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
                guard NSWorkspace.shared.open(script) else { throw FawalyError.invalid("The primary agent’s session could not be opened.") }
            } catch { model.report(error) }
        }
    }
}

/// One assistant in a role: how it is doing, what pays for it, its model, and the button
/// for whatever it still needs.
private struct TeamMemberView: View {
    @EnvironmentObject private var model: AppModel
    let member: CrewMember
    let open: (AppPage) -> Void

    private var agent: EngineAgent { member.agent }
    private var issues: [TeamIssue] { (model.health ?? []).filter { $0.agent == agent && ($0.stopsItsAgent || $0.offersPlan) } }
    /// Just added, and its check has not come back yet.
    private var unknown: Bool { member.doing == .ready && !model.nativeAgents.contains(agent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(agent.label).font(.callout.weight(.semibold))
                if unknown { StatusPill(model.text("بنتأكد منه…", "Checking…"), Workshop.quiet) } else { StatusPill(member.label(arabic: model.arabic), member.color) }
                Spacer(minLength: 0)
            }
            if connected {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { payment; AssistantModelPicker(agent: agent) }
                    VStack(alignment: .leading, spacing: 6) { payment; AssistantModelPicker(agent: agent) }
                }
            }
            switch member.doing {
            case .resting, .waitingTurn, .working, .setAside: note
            case .ready, .needsUser: EmptyView()
            }
            if !issues.isEmpty { TeamIssueList(issues: issues, open: open, narrow: true).font(.callout) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Nothing pays for an assistant that is not connected yet, and it has no models to offer.
    private var connected: Bool { !unknown && !issues.contains { [.signInNeeded, .keyNeeded, .toolMissing].contains($0.problem) } }

    private var note: some View {
        Text(member.text(arabic: model.arabic)).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
    }

    private var payment: some View { PaymentLabel(agent: agent) }
}

/// What pays for an assistant's work.
struct PaymentLabel: View {
    @EnvironmentObject private var model: AppModel
    let agent: EngineAgent

    var body: some View { label.font(.caption.weight(.medium)).lineLimit(1).fixedSize() }

    @ViewBuilder private var label: some View {
        switch model.billing(agent) {
        case "subscription": Label(model.text("اشتراك", "Subscription"), systemImage: "checkmark.seal.fill").foregroundStyle(Workshop.success)
        case "local_endpoint": Label(model.text("على الماك", "On this Mac"), systemImage: "desktopcomputer").foregroundStyle(.secondary)
        default: Label(model.text("بالدفع", "Pay per use"), systemImage: "creditcard.fill").foregroundStyle(Workshop.warning)
        }
    }
}

enum ProjectPicker {
    @MainActor private static var selecting = false

    /// Lets the user approve one project folder for the workers.
    @MainActor static func choose(_ model: AppModel) {
        guard !selecting else { return }
        selecting = true
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = model.text("اسمح للفواعلي", "Allow workers")
        panel.message = model.text("الفواعلي المربوطين هيقدروا يقرأوا ويعدّلوا ملفات الفولدر ده أثناء المهام اللي الأساسي يفوّضها لهم. راجع التعديلات بعد التنفيذ.", "Connected workers can read and edit this folder during tasks delegated by your primary. Review changes after each run.")
        panel.presentInWorkshop { response in
            selecting = false
            guard response == .OK, let url = panel.url else { return }
            do { try model.allowProject(url) } catch { model.report(error) }
        }
    }
}
