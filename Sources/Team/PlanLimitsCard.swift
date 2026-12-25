import SwiftUI

/// Every subscription on the team, with what its provider officially says is used.
struct PlanLimitsCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let all = model.plans, plans = all.filter(PlanLimits.readable.contains), silent = all.filter { !PlanLimits.readable.contains($0) }
        if !all.isEmpty {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text(model.text("حدود اشتراكاتك", "Your plan limits")).font(.headline)
                    ForEach(plans, id: \.self) { agent in
                        if agent != plans.first { Divider() }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(agent.label).font(.callout.weight(.semibold))
                                Spacer()
                                if let limits = model.limits[agent], !limits.current().isEmpty {
                                    let time = WorkshopCopy.clock(limits.read, arabic: model.arabic)
                                    Text(model.text("اتقرت \(time)", "Read at \(time)")).font(.caption).foregroundStyle(Workshop.quiet)
                                }
                            }
                            detail(agent)
                        }
                    }
                    if !plans.isEmpty { Text(model.text("الأرقام دي من المزوّد نفسه، وبتشمل استخدامك بره التطبيق كمان. القراءة مش بتستهلك من الاشتراك.", "These numbers come from the provider and include what you use outside this app. Reading them uses nothing from your plan."))
                        .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true) }
                    if !silent.isEmpty {
                        if !plans.isEmpty { Divider() }
                        // The same reason holds for each of them, so it is said once.
                        Text(model.text("دول مش بيدّوا الأرقام للتطبيقات بطريقة رسمية. هتلاقيها في حسابك عندهم:", "These have no official way to give apps the numbers. You find them in your account there:"))
                            .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                        ForEach(silent, id: \.self) { agent in
                            HStack { Text(agent.label).font(.callout.weight(.semibold)); Spacer(minLength: 8); ServiceAccessLinks(agent: agent, arabic: model.arabic) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.task { await model.refreshLimits() }
        }
    }

    @ViewBuilder private func detail(_ agent: EngineAgent) -> some View {
        let windows = model.limits[agent]?.current() ?? []
        if !windows.isEmpty {
            ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(window.name(arabic: model.arabic))
                        Spacer()
                        Text(model.text("مستخدم \(window.used)%", "\(window.used)% used")).monospacedDigit()
                    }.font(.callout)
                    WorkshopBar(fraction: Double(window.used) / 100, color: window.used >= 90 ? Workshop.warning : Workshop.info).accessibilityHidden(true)
                    if let renewal = window.renewal(arabic: model.arabic) { Text(renewal).font(.caption).foregroundStyle(Workshop.quiet) }
                }.accessibilityElement(children: .combine)
            }
        } else if !model.nativeAgents.contains(agent) {
            Text(model.text("غير متاح: المساعد ده مش متوصل من جوه التطبيق.", "Not available: this assistant is not signed in inside the app.")).font(.callout).foregroundStyle(Workshop.quiet)
        } else {
            Text(model.readingLimits ? model.text("بنسأل المزوّد…", "Asking the provider…") : model.text("المزوّد ما ردّش بالأرقام دلوقتي. هنسأله تاني بعد شوية.", "The provider did not give the numbers now. It is asked again in a while."))
                .font(.callout).foregroundStyle(Workshop.quiet)
        }
    }
}
