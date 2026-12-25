import AppKit
import SwiftUI

/// One question answered at a glance: how is the work going, and does it need me?
struct HomePage: View {
    @EnvironmentObject private var model: AppModel
    let open: (AppPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HomeStatusCard(open: open)
            if model.offersFirstTask, !model.needs.contains(where: { if case .issue = $0 { true } else { false } }) || model.firstTask != nil { WorkshopCard { FirstTaskView() } }
            if model.offersCloud { CloudOfferCard() }
            LongWorkCard()
            TeamCrewCard()
            WeekCard(open: open)
        }.task(id: model.state.team) { await model.checkTeamHealth() }
    }
}

/// The one thing to read on this page: whether the team works, and what it waits for.
struct HomeStatusCard: View {
    @EnvironmentObject private var model: AppModel
    let open: (AppPage) -> Void

    private enum Status { case checking, needsUser, working, ready }
    private var status: Status {
        if model.repairingTeam || model.health == nil { return .checking }
        if !model.needs.isEmpty { return .needsUser }
        return model.activeWorkCount > 0 ? .working : .ready
    }

    var body: some View {
        let needs = model.needs, notes = (model.health ?? []).filter { !$0.needsUser }
        WorkshopCard {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    symbol
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(Workshop.heading(22, ar: model.arabic)).accessibilityAddTraits(.isHeader)
                        if let detail { Text(detail).font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 0)
                }
                if !model.repairingTeam {
                    ForEach(needs) { need in
                        Divider()
                        row(need)
                    }
                    ForEach(model.repairFailures, id: \.self) { failure in
                        Text((failure.issue.agent.map { $0.label + ": " } ?? "") + WorkshopCopy.brand(WorkshopCopy.report(failure.message, arabic: model.arabic))).font(.caption).foregroundStyle(Workshop.quiet).textSelection(.enabled)
                    }
                    if !needs.isEmpty { Divider() }
                }
                HStack(spacing: 10) { actions }
                if !model.repairingTeam, !notes.isEmpty {
                    DisclosureGroup(model.text("ملاحظات، والشغل ماشي (\(notes.count))", "Notes, while work goes on (\(notes.count))")) { TeamIssueList(issues: notes, open: open).padding(.top, 10) }.font(.callout)
                }
            }
        }
    }

    @ViewBuilder private var symbol: some View {
        if status == .checking { WorkshopSpinner().frame(width: 40, height: 40) } else {
            let (name, color) = switch status {
            case .needsUser: ("hand.raised.fill", Workshop.warning)
            case .working: ("hammer.fill", Workshop.info)
            default: ("checkmark", Workshop.success)
            }
            Image(systemName: name).font(.system(size: 17, weight: .semibold)).foregroundStyle(color)
                .frame(width: 40, height: 40).background(color.opacity(0.15), in: Circle()).accessibilityHidden(true)
        }
    }

    private var title: String {
        switch status {
        case .checking: model.repairingTeam ? model.text("بنصلّح…", "Fixing…") : model.text("بنفحص الفريق…", "Checking the team…")
        case .needsUser: model.needs.count == 1 ? model.text("فيه حاجة محتاجاك", "One thing needs you") : model.text("محتاجك في \(model.needs.count)", "\(model.needs.count) things need you")
        case .working: model.text("الفريق شغّال", "Your team is working")
        case .ready: model.text("الفريق جاهز", "Your team is ready")
        }
    }

    private var detail: String? {
        switch status {
        case .checking: return model.repairingTeam ? model.repairStep?.text(arabic: model.arabic) : nil
        case .needsUser: return nil
        case .working: return model.activeWorkCount == 1 ? model.text("مهمة واحدة ماشية، ومش محتاجين منك حاجة.", "One task is under way, and nothing needs you.") : model.text("\(model.activeWorkCount) مهام ماشية، ومش محتاجين منك حاجة.", "\(model.activeWorkCount) tasks are under way, and nothing needs you.")
        case .ready: return model.state.team.map { model.text("اكتب شغلك في \($0.primary.name(arabic: true)) كالعادة، وهو يوزّعه على الفريق.", "Write your request in \($0.primary.name(arabic: false)) as usual. It hands the work to the team.") }
        }
    }

    @ViewBuilder private var actions: some View {
        if model.repairingTeam {
            Button(model.text("إلغاء", "Cancel")) { model.cancelRepair() }
        } else {
            let repairs = model.health?.contains(where: \.automatic) == true
            if repairs { Button(model.text("صلّح كل حاجة", "Fix everything")) { model.repairTeam() }.buttonStyle(WorkshopPrimaryButtonStyle()).disabled(model.busy || model.setup.busy) }
            if let primary = model.state.team?.primary, primary != .otherTool {
                let button = Button(model.text("افتح \(primary.label)", "Open \(primary.label)")) { PrimaryOpener.open(primary, model) }
                // One button stands out: the repair, while there is one to make.
                if repairs || status == .needsUser { button } else { button.buttonStyle(WorkshopPrimaryButtonStyle()) }
            }
            ReadinessButton()
        }
    }

    @ViewBuilder private func row(_ need: NeedsYou) -> some View {
        switch need {
        case .issue(let issue): TeamIssueList(issues: [issue], open: open)
        case .longWork(let status):
            entry(status.work.title, status.work.waiting.flatMap { status.work.state == .running ? $0.text(arabic: model.arabic) : nil } ?? model.text("خلص، وفيه أجزاء ما كملتش: ", "It ended without some of its parts: ") + status.summary(arabic: model.arabic)) {
                if status.work.state == .running { LongWorkFix(work: status.work) }
                else {
                    Button(model.text("جرّب اللي ما خلصش تاني", "Try the unfinished parts again")) { model.changeLongWork(status.id, .retry) }
                    leave(need)
                }
            }
        case .halfDone(let job):
            entry(job.title, model.text("المهمة دي ما كملتش عند \(job.worker.label)، وسابت ملفات متغيّرة: \(job.changedFileCount ?? 0).", "\(job.worker.label) did not finish this task, and it left changed files: \(job.changedFileCount ?? 0).")) {
                TaskChangesButton(job: job)
                leave(need)
            }
        }
    }

    private func entry(_ title: String, _ detail: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.semibold)).lineLimit(2)
            Text(detail).font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions() }.controlSize(.small)
        }.accessibilityElement(children: .contain)
    }

    private func leave(_ need: NeedsYou) -> some View { Button(model.text("سيبها زي ما هي", "Leave it as it is")) { model.settle(need.id) } }
}

/// The user sees one real task go to a worker and come back.
struct FirstTaskView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.firstTask {
            case nil:
                Text(model.text("جرّب أول مهمة", "Try your first task")).font(.headline)
                Text(model.text("واحد من فواعليتك هيعمل صفحة ترحيب صغيرة في فولدر تدريب، وتفتحها بنفسك. بتاخد دقيقة أو اتنين، وبتتحسب من اشتراكه زي أي مهمة.", "One of your workers makes a small welcome page in a practice folder, and you open it. It takes a minute or two and counts toward that worker’s plan like any task."))
                    .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                Button(model.text("ابعت أول مهمة", "Send the first task")) { model.startFirstTask() }.buttonStyle(WorkshopPrimaryButtonStyle())
            case .running(let since):
                HStack(spacing: 8) {
                    WorkshopSpinner()
                    Text(worker.map { model.text("\($0.label) شغّال على أول مهمة", "\($0.label) is working on your first task") } ?? model.text("بنسلّم أول مهمة…", "Handing over your first task…")).font(.headline)
                    Spacer()
                    Text(since, style: .timer).font(.callout.monospacedDigit()).foregroundStyle(Workshop.quiet)
                }
            case .made(let made):
                Label(model.text("\(made.job.worker.label) خلّص أول مهمة", "\(made.job.worker.label) finished your first task"), systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Workshop.success)
                if let primary = model.state.team?.primary {
                    Text(model.text("الفريق شغّال. ابدأ محادثة جديدة في \(primary.label) واطلب شغلك عادي، وهو هيوزّعه عليهم.", "Your team works. Start a new chat in \(primary.label) and ask for your work as usual. It hands the parts to them."))
                        .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button(model.text("افتح الصفحة", "Open the page")) { NSWorkspace.shared.open(made.page) }.buttonStyle(WorkshopPrimaryButtonStyle())
                    TaskChangesButton(job: made.job)
                    Spacer()
                    Button(model.text("تمام", "Done")) { model.closeFirstTask() }
                }
            case .failed(let reason):
                Label(model.text("أول مهمة ما كملتش", "The first task did not finish"), systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(Workshop.warning)
                Text(WorkshopCopy.brand(reason)).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(model.text("جرّب تاني", "Try again")) { model.startFirstTask() }.buttonStyle(WorkshopPrimaryButtonStyle())
                    ReadinessButton()
                    Spacer()
                    Button(model.text("بعدين", "Later")) { model.closeFirstTask() }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var worker: EngineAgent? { model.teamJobs.first { $0.status == "running" && $0.byUser == true }?.worker }
}

/// Whether work is being handed over at all, and what came of it in the past week.
struct WeekCard: View {
    @EnvironmentObject private var model: AppModel
    let open: (AppPage) -> Void

    var body: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(model.text("آخر 7 أيام", "The past 7 days")).font(.headline)
                    Spacer()
                    Button(model.text("كل المهام", "All tasks")) { open(.worklog) }
                }
                let week = model.week
                if week.finished + week.takenOver + week.sentBack + week.unfinished == 0 {
                    Text(model.text("لسه مفيش مهام راحت للفريق الأسبوع ده.", "No tasks went to the team this week.")).font(.callout).foregroundStyle(Workshop.quiet)
                } else { HStack(spacing: 10) {
                    number(week.finished, model.text("مهمة خلصت", "tasks finished"))
                    number(week.takenOver, model.text("كمّلها واحد تاني", "taken over by another worker"))
                    number(week.sentBack, model.text("رجعت من المراجعة", "sent back in review"))
                    number(week.unfinished, model.text("ما كملتش", "not finished"))
                }.fixedSize(horizontal: false, vertical: true) }
                if !week.shares.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(week.shares, id: \.worker) { share in
                            HStack(spacing: 10) {
                                Text(share.worker.label).font(.callout).lineLimit(1).frame(width: 130, alignment: .leading)
                                GeometryReader { space in Capsule().fill(Workshop.yellow).frame(width: max(6, space.size.width * Double(share.tasks) / Double(week.shares[0].tasks))) }.frame(height: 7)
                                Text("\(share.tasks)").font(.callout.monospacedDigit()).foregroundStyle(Workshop.quiet).frame(width: 52, alignment: .trailing)
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }
                if let primary = model.state.team?.primary, primary.takesDelegationRules, model.health?.contains(where: { $0.problem == .notConnected }) == false {
                    Divider()
                    pulse(primary)
                }
            }
        }
    }

    private func number(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(.title2.weight(.semibold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(10).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    /// The question a user cannot answer from a chat.
    private func pulse(_ primary: EngineAgent) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(model.text("\(primary.label) بيوزّع الشغل؟", "Is \(primary.label) handing work over?")).font(.callout.weight(.semibold))
                Spacer()
                Text(status(primary).text).font(.callout.weight(.semibold)).foregroundStyle(status(primary).color)
            }
            if model.pulse.lastSeen != nil {
                Text(model.text("سلّم \(model.pulse.delegated) مهمة، وعمل \(model.pulse.directEdits) تعديل بنفسه.", "It handed over \(model.pulse.delegated) tasks and made \(model.pulse.directEdits) edits itself.")).font(.caption).foregroundStyle(Workshop.quiet)
            } else {
                Text(model.text("اقفل المحادثة المفتوحة وافتح محادثة جديدة في \(primary.label). لازم تشوف أول سطر فيها: «الفواعلي شغّال».", "Close the open chat and start a new one in \(primary.label). It should begin with “Sudo Interns is on”."))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func status(_ primary: EngineAgent) -> (text: String, color: Color) {
        let pulse = model.pulse
        if pulse.lastSeen == nil { return (model.text("لسه ما استلمش الأوامر", "Not picked up yet"), Workshop.warning) }
        if pulse.delegated > 0 { return (model.text("أيوه", "Yes"), Workshop.success) }
        if pulse.directEdits > 0 { return (model.text("لأ، بيشتغل لوحده", "No, it works alone"), Workshop.danger) }
        return (model.text("متوصل ومستني أول شغل", "Connected, waiting for its first work"), Workshop.quiet)
    }
}

/// Who would get a task now, and who takes over if they stop. Nothing is sent.
struct RelayView: View {
    @EnvironmentObject private var model: AppModel
    @State private var kind = DelegationPolicy.Kind.general
    @State private var found: [EngineAgent]?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.text("مين هيستلم لو حد وقف؟", "Who takes over if one stops?")).font(.headline)
            Text(model.text("ده اللي هيحصل لو بعتّ مهمة دلوقتي. مفيش حاجة بتتبعت ومفيش حاجة بتتصرف.", "This is what happens to a task sent now. Nothing is sent and nothing is spent.")).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            Picker(model.text("نوع الشغل", "Kind of work"), selection: $kind) { ForEach(Array(DelegationPolicy.Kind.allCases).segments(arabic: model.arabic), id: \.self) { Text($0.title(arabic: model.arabic)).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            if let found {
                ForEach(Array(found.enumerated()), id: \.element) { index, worker in
                    HStack(spacing: 10) {
                        Text("\(index + 1)").font(.callout.weight(.bold).monospacedDigit()).frame(width: 26, height: 26).background(index == 0 ? Workshop.yellow.opacity(0.3) : .primary.opacity(0.055), in: Circle())
                        Text(index == 0 ? model.text("\(worker.label) يستلم", "\(worker.label) gets it") : model.text("لو \(found[index - 1].label) وقف، \(worker.label) يكمّل", "If \(found[index - 1].label) stops, \(worker.label) goes on")).font(.callout)
                    }
                }
                let designer = kind == .design ? model.state.team?.designer : nil
                if found.isEmpty {
                    Text(designer.map { model.text("\($0.label) مش هيقدر يستلم شغل التصميم دلوقتي، ومحدش بيعمله مكانه.", "\($0.label) cannot take design work now, and nobody does it in its place.") } ?? model.text("محدش يقدر يستلم الشغل ده دلوقتي.", "Nobody can take this work now."))
                        .font(.callout).foregroundStyle(Workshop.warning).fixedSize(horizontal: false, vertical: true)
                } else if designer != nil { last(model.text("شغل التصميم بيستنى مستشار التصميم. محدش بيعمله مكانه.", "Design work waits for your design advisor. Nobody does it in its place.")) }
                else { last(model.text("بعد كده المهمة بترجع للأساسي ويقولك.", "After that the task goes back to your primary, which tells you.")) }
                let out = model.crew.filter { member in !found.contains(member.agent) && (designer == nil ? member.place != nil : member.agent == designer) }
                if !out.isEmpty {
                    Divider()
                    ForEach(out) { member in
                        // Two texts, because a line that begins with a Latin name runs from the left.
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            // What the user has to do names the assistant itself.
                            if case .needsUser = member.doing {} else { Text(member.agent.label).fontWeight(.semibold).fixedSize() }
                            Text(member.text(arabic: model.arabic)).foregroundStyle(Workshop.quiet).lineLimit(2)
                        }.font(.caption).accessibilityElement(children: .combine)
                    }
                    if found.isEmpty, model.health?.contains(where: \.needsUser) == true { ReadinessButton() }
                }
            } else { WorkshopSpinner(name: model.text("بنشوف مين يقدر يستلم", "Finding who can take it")) }
        }
        .padding(18).frame(width: 430, alignment: .topLeading)
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .task(id: kind) { found = await model.relay(kind) }
    }

    private func last(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true) }
}

extension DelegationPolicy.Kind {
    func title(arabic: Bool) -> String {
        switch self {
        case .general: arabic ? "عام" : "General"
        case .code: arabic ? "برمجة" : "Code"
        case .research: arabic ? "بحث" : "Research"
        case .review: arabic ? "مراجعة" : "Review"
        case .design: arabic ? "تصميم" : "Design"
        }
    }
}
