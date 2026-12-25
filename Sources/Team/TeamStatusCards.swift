import SwiftUI

/// What is missing before the team can work, with one button that repairs it.
struct TeamHealthCard: View {
    @EnvironmentObject private var model: AppModel
    let open: (AppPage) -> Void

    var body: some View {
        Group {
            if model.repairingTeam {
                WorkshopCard {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(model.repairStep?.text(arabic: model.arabic) ?? model.text("بنجهّز اللي ناقص…", "Repairing what is missing…"))
                        Spacer()
                        Button(model.text("إلغاء", "Cancel")) { model.cancelRepair() }
                    }
                }
            } else if let issues = model.health {
                WorkshopCard {
                    if issues.isEmpty {
                        HStack {
                            Label(model.text("الفريق جاهز ومتوصل", "The team is ready and connected"), systemImage: "checkmark.circle.fill").foregroundStyle(Workshop.success)
                            Spacer()
                            ReadinessButton()
                        }
                    } else { problems(issues) }
                }
            }
        }
    }

    private func problems(_ issues: [TeamIssue]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(issues.allSatisfy(\.advisory) ? model.text("الفريق شغّال، وفيه حاجات تستاهل تبص عليها", "The team works, and a few things are worth a look") : model.text("فيه حاجات ناقصة عشان الفريق يشتغل", "The team needs a few things before it can work"), systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(Workshop.warning)
            TeamIssueList(issues: issues, open: open)
            ForEach(model.repairFailures, id: \.self) { failure in
                Text((failure.issue.agent.map { $0.label + ": " } ?? "") + WorkshopCopy.brand(WorkshopCopy.report(failure.message, arabic: model.arabic))).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                if issues.contains(where: \.automatic) {
                    Button(model.text("صلّح كل حاجة", "Fix everything")) { model.repairTeam() }
                        .buttonStyle(WorkshopPrimaryButtonStyle()).disabled(model.busy || model.setup.busy)
                }
                ReadinessButton()
            }
        }
    }
}

/// Opens the full check, whatever its last result was.
struct ReadinessButton: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Button(model.text("فحص جاهزية النظام", "Check the system")) { model.openSetupCheck() }.disabled(model.showOnboarding || model.setup.busy)
    }
}

/// Tells the user on every page about something that went wrong while they worked.
struct HealthAlertBanner: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        if model.movingApp {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(model.text("بنقفل النسخة القديمة ونسيب الجديدة بس…", "Closing the old copy and keeping only the new one…")).font(.callout)
                Spacer()
            }.padding(.horizontal, 24).padding(.vertical, 10)
        } else if let notice = model.notice {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Workshop.success).accessibilityHidden(true)
                Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { model.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel(model.text("إخفاء", "Dismiss"))
            }.padding(.horizontal, 24).padding(.vertical, 10)
        }
        if let issue = model.alert {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Workshop.warning).accessibilityHidden(true)
                Text(model.describe(issue)).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(model.text("أصلح الآن", "Fix now")) { model.settleAlert() }.buttonStyle(WorkshopPrimaryButtonStyle())
                Button { model.alert = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel(model.text("إخفاء التنبيه", "Dismiss"))
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            .background(Workshop.yellow.opacity(0.18))
        }
    }
}

/// Answers the question a user cannot see from a chat: is work being handed over?
struct TeamPulseCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let primary = model.state.team?.primary, primary.takesDelegationRules, model.health?.contains(where: { $0.problem == .notConnected }) == false {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(model.text("الشغل بيتوزّع؟", "Is work being handed over?")).font(.headline)
                        Spacer()
                        Text(status.text).font(.callout.weight(.semibold)).foregroundStyle(status.color)
                    }
                    if let seen = model.pulse.lastSeen {
                        LabeledContent(model.text("مهام راحت للعمال آخر ٧ أيام", "Tasks given to workers in the past 7 days"), value: String(model.pulse.delegated))
                        LabeledContent(model.text("تعديلات عملها \(primary.label) بنفسه", "Edits \(primary.label) made itself"), value: String(model.pulse.directEdits))
                        HStack(spacing: 4) {
                            Text(model.text("آخر مرة \(primary.label) اشتغل مع الفريق:", "\(primary.label) last worked with the team:"))
                            Text(seen, format: .dateTime.day().month().hour().minute())
                        }.font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(model.text("اقفل المحادثة المفتوحة وافتح محادثة جديدة في \(primary.label). لازم تشوف أول سطر فيها: «الفواعلي شغّال».", "Close the open chat and start a new one in \(primary.label). It should begin with “Sudo Interns is on”."))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var status: (text: String, color: Color) {
        let pulse = model.pulse, name = model.state.team?.primary.label ?? ""
        if pulse.lastSeen == nil { return (model.text("\(name) لسه ما استلمش الأوامر", "\(name) has not picked up the team yet"), Workshop.warning) }
        if pulse.delegated > 0 { return (model.text("الشغل بيتوزّع", "Work is being handed over"), Workshop.success) }
        if pulse.directEdits > 0 { return (model.text("الشغل مش بيتوزّع", "Work is not being handed over"), Workshop.danger) }
        return (model.text("متوصل ومستني أول شغل", "Connected, waiting for its first work"), .secondary)
    }
}
