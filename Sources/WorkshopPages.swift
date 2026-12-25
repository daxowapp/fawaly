import SwiftUI

struct PrimaryConnectionPage: View {
    @EnvironmentObject private var model: AppModel
    let open: (AppPage) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let team = model.state.team {
                TeamHomeView(setup: model.setup, team: team, open: open)
            } else {
                WorkshopCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(model.text("لسه ما اخترتش فريقك", "You have not chosen your team yet")).font(.headline)
                        Button(model.text("اختار فريقك", "Choose your team")) { model.restartOnboarding() }.buttonStyle(WorkshopPrimaryButtonStyle()).disabled(model.busy)
                    }
                }
            }
        }
    }
}

struct UsagePage: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        // Only what has numbers or a bill. The rest would be a list of names.
        let services = model.nativeAgents.filter { !$0.isNative || model.billsPerUse($0) }
        VStack(alignment: .leading, spacing: 16) {
            if model.plans.isEmpty, services.isEmpty {
                WorkshopCard {
                    HStack {
                        Text(model.text("لسه مفيش حسابات متوصلة. أول ما توصّل واحد، استخدامه هيظهر هنا.", "No account is connected yet. Its use shows here once you connect one.")).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(model.text("وصّل حساب", "Connect an account")) { model.requestedPage = .contractors }.buttonStyle(WorkshopPrimaryButtonStyle())
                    }
                }
            }
            PlanLimitsCard()
            if !services.isEmpty {
                WorkshopFold(title: model.text("طلبات الخدمات بالمفتاح", "Requests to services with a key"), detail: model.text("عدد طلبات النهارده لكل خدمة، من سجل التطبيق.", "How many requests each service got today, from the app’s own record."), icon: "key") {
                    ForEach(services, id: \.self) { agent in
                        if agent != services.first { Divider() }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(agent.label).font(.callout.weight(.semibold))
                            if !agent.isNative { APIUsageSummary(agent: agent, root: model.dataDirectory, arabic: model.arabic) }
                            if model.billsPerUse(agent) { Text(model.text("رصيدك مش متاح من هنا. راجع حسابك عند الخدمة.", "Your balance is not available here. Check your provider account.")).font(.caption).foregroundStyle(Workshop.quiet) }
                        }
                    }
                }
            }
            WorkshopFold(title: model.text("سجل الشغل على الماك", "The record of work on this Mac"), detail: model.text("المهام المحفوظة: \(WorkshopCopy.number(model.savedJobs))", "Saved tasks: \(WorkshopCopy.number(model.savedJobs))"), icon: "tray.full") {
                Text(model.text("مراجعات الأساسي: \(model.teamJobs.reduce(0) { $0 + ($1.reviews?.count ?? 0) }) · استشارات محفوظة: \(model.consults.count) · مهام محلية: \(model.state.work.count)", "Primary reviews: \(model.teamJobs.reduce(0) { $0 + ($1.reviews?.count ?? 0) }) · Saved consultations: \(model.consults.count) · Local tasks: \(model.state.work.count)")).font(.callout)
                Text(model.text("المراجعات من أحدث \(WorkshopCopy.number(TeamActivitySnapshot.mostJobs)) مهمة، والاستشارات أحدث 100 سجل. دي أعداد شغل، مش قياس للتوكنز أو التكلفة.", "Reviews are counted in the newest \(WorkshopCopy.number(TeamActivitySnapshot.mostJobs)) tasks, and consultations in the latest 100 records. These count work, not tokens or cost.")).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
