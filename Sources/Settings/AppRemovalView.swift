import SwiftUI

struct AppRemovalView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var withData = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.text("شيل التطبيق من الماك", "Remove the app from this Mac")).font(.headline)
            Text(model.text("هنفصل الفريق عن Claude Code وCodex وGemini والمحررات ونشيل التعليمات اللي حطيناها عندهم، وبعدها التطبيق يروح لسلة المهملات ويقفل. باقي إعداداتهم وحساباتك عندهم زي ما هي.", "This disconnects the team from Claude Code, Codex, Gemini and your editors and takes back the rules it added there. Then the app moves to the Trash and quits. The rest of their settings and your accounts there stay as they are."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Toggle(model.text("امسح كمان إعداداتي وسجل الشغل والحسابات والمفاتيح اللي في التطبيق", "Also delete my settings, history, and the accounts and keys in the app"), isOn: $withData)
            Text(withData ? model.text("الإعدادات والسجل هيروحوا لسلة المهملات. المفاتيح هتتمسح نهائي، وهتحتاج تدخلها تاني لو رجعت.", "Settings and history move to the Trash. Keys are deleted for good, and you would enter them again if you come back.")
                : model.text("إعداداتك ومفاتيحك هتفضل على الماك، ولو نزّلت التطبيق تاني هتلاقيها.", "Your settings and keys stay on this Mac, ready if you install the app again."))
                .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.callout).foregroundStyle(Workshop.danger).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(model.text("إلغاء", "Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if model.movingApp { WorkshopSpinner(name: model.text("بنشيل التطبيق", "Removing the app")) }
                Button(model.text("شيل التطبيق", "Remove the app"), role: .destructive) {
                    problem = nil
                    model.removeApp(withData: withData) { problem = $0 }
                }.tint(Workshop.danger)
            }
            .disabled(model.movingApp)
        }.padding(24).frame(width: 520)
            .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
            .interactiveDismissDisabled(model.movingApp)
    }
}
