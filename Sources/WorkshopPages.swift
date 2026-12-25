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
            DisclosureGroup(model.text("تفاصيل الربط", "Connection details")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.text("ربط MCP محفوظ أثناء الإعداد. توفر الحساب محليًا وحده مش إثبات تنفيذ؛ التقارير وأدلة المراجعة بتظهر في السجل.", "MCP is saved during setup. Local account availability alone does not prove execution; inspect reports and review evidence in the ledger."))
                    Text("roster_get · delegate · delegate_batch · delegate_long · long_work · consult · consult_decide · review · stop").monospaced().textSelection(.enabled)
                }.font(.caption).foregroundStyle(.secondary).padding(.top, 6)
            }.font(.callout).padding(.horizontal, 4)
        }
    }
}

struct UsagePage: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PlanLimitsCard()
            WorkshopCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.text("النشاط المحلي", "Local activity")).font(.headline)
                    Text(model.text("مهام الفريق المحفوظة: \(WorkshopCopy.number(model.savedJobs)) · مراجعات الأساسي: \(model.teamJobs.reduce(0) { $0 + ($1.reviews?.count ?? 0) })", "Saved team tasks: \(WorkshopCopy.number(model.savedJobs)) · Primary reviews: \(model.teamJobs.reduce(0) { $0 + ($1.reviews?.count ?? 0) })"))
                    Text(model.text("مهام محلية: \(model.state.work.count) · استشارات محفوظة: \(model.consults.count)", "Local tasks: \(model.state.work.count) · Saved consultations: \(model.consults.count)"))
                    Text(model.text("المراجعات من أحدث \(WorkshopCopy.number(TeamActivitySnapshot.mostJobs)) مهمة، والاستشارات أحدث 100 سجل. هذه أعداد نشاط وليست قياسًا للتوكنز أو التكلفة أو التوفير.", "Reviews are counted in the newest \(WorkshopCopy.number(TeamActivitySnapshot.mostJobs)) tasks; consultations include the latest 100 records. These are activity counts, not token, cost or savings measurements.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(EngineAgent.allCases, id: \.self) { agent in
                WorkshopCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(agent.label).font(.headline)
                        Text(model.nativeAgents.contains(agent) ? (agent.isNative ? model.text("تسجيل الدخول متاح محليًا", "Local sign-in available") : model.text("إعداد الخدمة محفوظ ومفعّل", "Service configured and enabled")) : model.text("غير متاح حاليًا", "Currently unavailable"))
                        if !agent.isNative { APIUsageSummary(agent: agent, root: model.dataDirectory, arabic: model.arabic) }
                        if model.billsPerUse(agent) { Text(model.text("رصيدك مش متاح من هنا. راجع حسابك عند الخدمة.", "Your balance is not available here. Check your provider account.")).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }
}
