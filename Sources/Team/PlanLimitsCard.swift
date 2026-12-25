import SwiftUI

/// Every subscription on the team, with what its provider officially says is used.
struct PlanLimitsCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let plans = model.plans
        if !plans.isEmpty {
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
                    Text(model.text("الأرقام دي من المزوّد نفسه، وبتشمل استخدامك بره التطبيق كمان. القراءة مش بتستهلك من الاشتراك.", "These numbers come from the provider and include what you use outside this app. Reading them uses nothing from your plan."))
                        .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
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
                    ProgressView(value: Double(window.used), total: 100).tint(window.used >= 90 ? Workshop.warning : Workshop.info).accessibilityHidden(true)
                    if let renewal = window.renewal(arabic: model.arabic) { Text(renewal).font(.caption).foregroundStyle(Workshop.quiet) }
                }.accessibilityElement(children: .combine)
            }
        } else if PlanLimits.readable.contains(agent), !model.nativeAgents.contains(agent) {
            Text(model.text("غير متاح: المساعد ده مش متوصل من جوه التطبيق.", "Not available: this assistant is not signed in inside the app.")).font(.callout).foregroundStyle(Workshop.quiet)
        } else if PlanLimits.readable.contains(agent) {
            Text(model.readingLimits ? model.text("بنسأل المزوّد…", "Asking the provider…") : model.text("المزوّد ما ردّش بالأرقام دلوقتي. هنسأله تاني بعد شوية.", "The provider did not give the numbers now. It is asked again in a while."))
                .font(.callout).foregroundStyle(Workshop.quiet)
        } else {
            Text(model.text("غير متاح: المزوّد مش بيدّي الأرقام دي للتطبيقات بطريقة رسمية. هتلاقيها في حسابك عنده.", "Not available: this provider has no official way to give apps these numbers. You find them in your account there."))
                .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            ServiceAccessLinks(agent: agent, arabic: model.arabic)
        }
    }
}
