import SwiftUI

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
                WorkshopSpinner()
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
                if issue.fixable { Button(model.text("أصلح الآن", "Fix now")) { model.settleAlert() }.buttonStyle(WorkshopPrimaryButtonStyle()) }
                Button { model.alert = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel(model.text("إخفاء التنبيه", "Dismiss"))
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            .background(Workshop.yellow.opacity(0.18))
        }
    }
}
