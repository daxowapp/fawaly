import SwiftUI

struct RunningWorkerControls: View {
    @EnvironmentObject private var model: AppModel
    let job: TeamJob
    @State private var requested = false

    var body: some View {
        HStack(spacing: 12) {
            WorkshopSpinner(name: model.text("شغّال", "Working"))
            Text(job.started, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(Workshop.quiet)
            Spacer()
            Button(role: .destructive) {
                do { try model.stopJob(job.id); requested = true } catch { model.report(error) }
            } label: {
                Text(model.text(requested ? "جاري الإيقاف…" : "وقّف المهمة", requested ? "Stopping…" : "Stop this task")).foregroundStyle(Workshop.danger)
            }.controlSize(.small).disabled(requested)
        }
    }
}

/// Who on the team is working, resting or ready, in the order work reaches them.
struct TeamCrewCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsRelay = false

    var body: some View {
        let crew = model.crew
        if !crew.isEmpty {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(model.text("الفواعليه دلوقتي", "Your workers now")).font(.headline)
                        Spacer()
                        Text(summary(crew)).font(.caption).foregroundStyle(Workshop.quiet)
                    }
                    ForEach(crew) { member in
                        if member.id != crew.first?.id { Divider() }
                        CrewRow(member: member)
                    }
                    Button(model.text("مين هيستلم لو حد وقف؟", "Who takes over if one stops?")) { showsRelay = true }
                        .popover(isPresented: $showsRelay, arrowEdge: .bottom) { RelayView().environmentObject(model) }
                }
            }
        }
    }

    private func summary(_ crew: [CrewMember]) -> String {
        let working = crew.filter { if case .working = $0.doing { true } else { false } }.count
        guard working > 0 else { return model.text("بالترتيب اللي اخترته", "In the order you chose") }
        return working == 1 ? model.text("واحد شغّال", "1 working") : model.text("\(working) شغالين مع بعض", "\(working) working at the same time")
    }
}

private struct CrewRow: View {
    @EnvironmentObject private var model: AppModel
    let member: CrewMember

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(member.place.map(String.init) ?? "✦").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Workshop.quiet).frame(width: 16)
                Text(member.agent.label).font(.callout.weight(.semibold))
                if member.place == nil { Text(model.text("مستشار التصميم", "Design advisor")).font(.caption).foregroundStyle(Workshop.quiet) }
                Spacer(minLength: 8)
                StatusPill(member.label(arabic: model.arabic), member.color)
            }
            Group {
                if explains { Text(member.text(arabic: model.arabic, named: true)).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(isWorking ? Color.primary : Workshop.quiet) }
                if let limits = model.limits[member.agent]?.line(arabic: model.arabic) { Text(limits).font(.caption).foregroundStyle(Workshop.quiet) }
                if case .working(let job) = member.doing {
                    if let note = job.note(arabic: model.arabic) { Text(note).font(.caption).foregroundStyle(Workshop.quiet) }
                    RunningWorkerControls(job: job).id(job.id)
                }
            }.padding(.leading, 24)
        }
        .accessibilityElement(children: .contain)
    }

    /// "Ready" says it all, and what needs the user is told in full at the top of the page.
    private var explains: Bool {
        switch member.doing {
        case .ready, .checking: false
        case .needsUser(let issue): !model.needs.contains(.issue(issue))
        default: true
        }
    }

    private var isWorking: Bool { if case .working = member.doing { true } else { false } }
}

extension CrewMember {
    var color: Color {
        switch doing {
        case .working: Workshop.info
        case .ready: Workshop.success
        case .resting, .waitingTurn: Workshop.warning
        case .needsUser: Workshop.danger
        case .setAside, .checking: Workshop.quiet
        }
    }
}
