import SwiftUI

/// How work is handed out. Every change is saved as it is made, so there is nothing to
/// remember and nothing to lose.
struct DelegationRulesPage: View {
    @EnvironmentObject private var model: AppModel
    let open: (AppPage) -> Void
    @State private var kind = DelegationPolicy.Kind.code
    @State private var confirmingPaidUse = false

    private var policy: DelegationPolicy {
        let policy = model.state.delegationPolicy ?? DelegationPolicy()
        return model.state.team.map(policy.following) ?? policy
    }
    private var advisors: AdvisorSettings { model.state.advisors }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            handingOut
            consulting
            if model.state.team?.workers.count ?? 0 > 1 {
                WorkshopFold(title: model.text("ترتيب مختلف لنوع شغل معيّن", "A different order for one kind of work"),
                             detail: model.text("من غيره، كل الشغل بيمشي بترتيب الفريق.", "Without one, all work follows the team’s order."), icon: "list.number") { orders }
            }
        }
        .disabled(!model.loaded || model.busy)
        .confirmationDialog(model.text("تسمح بمهام بفلوس؟", "Allow tasks that cost money?"), isPresented: $confirmingPaidUse) {
            Button(model.text("اسمح بالدفع حسب الاستخدام", "Allow pay per use")) { save(paid: true) }
            Button(model.text("إلغاء", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.text("المهام اللي هتروح لمساعد بيتحاسب بالاستخدام هتتخصم من رصيدك، ومش هنسألك قبل كل مهمة.", "Tasks given to a worker billed per use are charged to your balance, and you are not asked before each one."))
        }
    }

    // MARK: Parts

    private var handingOut: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.text("توزيع الشغل", "Handing out work")).font(.headline).accessibilityAddTraits(.isHeader)
                if let primary = model.state.team?.primary, primary.takesDelegationRules {
                    rule(model.text("\(primary.label) يوزّع الشغل الأول", "\(primary.label) hands work over first"),
                         model.text("مش هيعدّل ملفات مشروعك بنفسه غير لما يوزّع الشغل أو توافق إنت. التعديلات الصغيرة بتعدّي.", "It does not edit your project itself until it has handed work over or you agree. Small edits go through."),
                         isOn: Binding(get: { model.state.allowDirectEdits != true }, set: { save(directEdits: !$0) }))
                    Divider()
                }
                rule(model.text("الاشتراكات بس، من غير تكلفة زيادة", "Subscriptions only, at no extra cost"),
                     model.paidWorkersAllowed
                        ? model.text("المساعدين اللي بيتحاسبوا بالاستخدام ممكن ياخدوا مهام، وكل مهمة هتتخصم من رصيدك.", "Workers billed per use can take tasks, and each one is charged to your balance.")
                        : model.text("أي مساعد بيتحاسب بالاستخدام مش هياخد مهام.", "A worker billed per use gets no tasks."),
                     isOn: Binding(get: { !model.paidWorkersAllowed }, set: { on in if on { save(paid: false) } else { confirmingPaidUse = true } }))
                Divider()
                rule(model.text("أكتر من فواعلي في نفس الوقت", "Several workers at the same time"),
                     model.text("الشغل اللي يتقسم بيتوزّع على كل المتاحين مع بعض، فبيخلص أسرع.", "Work that divides well goes to everyone available together, so it ends sooner."),
                     isOn: Binding(get: { policy.oneAtATime != true }, set: { on in save { $0.oneAtATime = on ? nil : true } }))
                Divider()
                Stepper(value: Binding(get: { max(1, policy.timeoutSeconds / 60) }, set: { minutes in save { $0.timeoutSeconds = minutes * 60 } }), in: 1...60) {
                    words(model.text("أقصى وقت للمهمة: \(max(1, policy.timeoutSeconds / 60)) دقيقة", "Longest time for a task: \(max(1, policy.timeoutSeconds / 60)) min"),
                          model.text("لو المهمة عدّته، بتتوقف واللي بعده بيستلم.", "A task that passes it is stopped, and the next worker takes over."))
                }.accessibilityLabel(model.text("أقصى وقت للمهمة بالدقائق", "Longest time for a task in minutes"))
            }
        }
    }

    private var consulting: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.text("إمتى الأساسي يستشير؟", "When does your primary ask for advice?")).font(.headline).accessibilityAddTraits(.isHeader)
                if model.state.team?.advisor == nil {
                    HStack {
                        Text(model.text("لسه مفيش مستشار في فريقك.", "Your team has no advisor yet.")).font(.callout).foregroundStyle(Workshop.quiet)
                        Spacer(minLength: 8)
                        Button(model.text("اختار مستشار", "Choose an advisor")) { open(.connection) }
                    }
                } else {
                    Picker(model.text("إمتى يستشير", "When to ask"), selection: Binding(get: { advisors.mode }, set: { mode in save(advisors: { $0.mode = mode }) })) {
                        ForEach([AdvisorMode.important, .onRequest, .off].segments(arabic: model.arabic), id: \.self) { Text(title($0)).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(detail(advisors.mode)).font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                    if advisors.mode != .off {
                        Divider()
                        Stepper(model.text("أقصى عدد جولات نقاش: \(advisors.maxRounds)", "Discussion rounds at most: \(advisors.maxRounds)"),
                                value: Binding(get: { advisors.maxRounds }, set: { rounds in save(advisors: { $0.maxRounds = rounds }) }), in: AdvisorSettings.rounds)
                        Stepper(model.text("أقصى وقت للرد: \(advisors.timeoutMinutes) دقيقة", "Longest wait for an answer: \(advisors.timeoutMinutes) min"),
                                value: Binding(get: { advisors.timeoutMinutes }, set: { minutes in save(advisors: { $0.timeoutMinutes = minutes }) }), in: AdvisorSettings.minutes)
                    }
                }
            }
        }
    }

    /// The team page holds the order all work follows. This is only for what differs from it.
    private var orders: some View {
        let workers = model.state.team.map { policy.workers(kind: kind.rawValue, team: $0) } ?? []
        let own = policy.orders[kind.rawValue]?.isEmpty == false
        return VStack(alignment: .leading, spacing: 12) {
            Picker(model.text("نوع الشغل", "Kind of work"), selection: $kind) {
                ForEach(DelegationPolicy.Kind.ordered.filter { $0 != .general }.segments(arabic: model.arabic), id: \.self) { Text($0.title(arabic: model.arabic)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            ForEach(Array(workers.enumerated()), id: \.element) { index, worker in
                HStack(spacing: 10) {
                    WorkerPlace(place: index + 1)
                    Text(worker.label).font(.callout.weight(.medium))
                    Spacer(minLength: 4)
                    MoveButtons(name: worker.label, first: index == 0, last: index == workers.count - 1) { offset in
                        var order = workers
                        order.swapAt(index, index + offset)
                        save { $0.orders[kind.rawValue] = order }
                    }
                }
            }
            HStack {
                if own || workers == model.crew.filter({ $0.place != nil }).map(\.agent) {
                    Text(own ? model.text("الترتيب ده لنوع الشغل ده بس.", "This order is for this kind of work only.") : model.text("ماشي بترتيب الفريق.", "Follows the team’s order.")).font(.caption).foregroundStyle(Workshop.quiet)
                }
                Spacer(minLength: 8)
                if own { Button(model.text("ارجع لترتيب الفريق", "Go back to the team’s order")) { save { $0.orders.removeValue(forKey: kind.rawValue) } }.controlSize(.small) }
            }
        }
    }

    private func rule(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { words(title, detail).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch)
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func title(_ mode: AdvisorMode) -> String {
        switch mode {
        case .important: model.text("في القرارات المهمة", "Important decisions")
        case .onRequest: model.text("لما أطلب بس", "Only when I ask")
        case .off: model.text("ما يستشيرش", "Never")
        }
    }

    private func detail(_ mode: AdvisorMode) -> String {
        switch mode {
        case .important: model.text("قبل ما يعتمد خطة أو قرار مؤثر.", "Before it commits to a plan or a decision that matters.")
        case .onRequest: model.text("بيستشير بس لما تطلب منه رأي تاني.", "It asks only when you want a second opinion.")
        case .off: model.text("بيكمّل من غير ما يرجع للمستشار.", "It goes on without asking the advisor.")
        }
    }

    // MARK: Saving

    private func save(_ change: (inout DelegationPolicy) -> Void = { _ in }, advisors edit: (inout AdvisorSettings) -> Void = { _ in }, directEdits: Bool? = nil, paid: Bool? = nil) {
        var policy = policy, advisors = advisors
        change(&policy); edit(&advisors)
        do { try model.saveDelegationPolicy(policy, advisors: advisors, allowDirectEdits: directEdits, allowPaidWorkers: paid) } catch { model.report(error) }
    }
}

/// A worker's place in an order. The first one gets the work.
struct WorkerPlace: View {
    let place: Int
    var body: some View {
        Text("\(place)").font(.callout.weight(.bold).monospacedDigit()).frame(width: 28, height: 28)
            .background(place == 1 ? Workshop.yellow.opacity(0.3) : .primary.opacity(0.055), in: Circle())
    }
}

/// The "more" button, as large as the arrows it stands beside.
struct MoreIcon: View {
    var body: some View { Image(systemName: "ellipsis").font(.caption.weight(.semibold)).frame(width: 20, height: 22).contentShape(Rectangle()) }
}

/// Moves one worker a place up or down.
struct MoveButtons: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let first: Bool, last: Bool
    let move: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            button("chevron.up", model.text("قدّم \(name)", "Move \(name) earlier"), -1).disabled(first)
            button("chevron.down", model.text("أخّر \(name)", "Move \(name) later"), 1).disabled(last)
        }
    }

    private func button(_ image: String, _ label: String, _ offset: Int) -> some View {
        Button { move(offset) } label: { Image(systemName: image).font(.caption.weight(.semibold)).frame(width: 20, height: 22).contentShape(Rectangle()) }
            .buttonStyle(.bordered).help(label).accessibilityLabel(label)
    }
}
