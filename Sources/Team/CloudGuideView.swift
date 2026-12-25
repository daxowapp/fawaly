import AppKit
import SwiftUI

/// A short, dismissible offer on Home to connect Claude's cloud sessions too.
struct CloudOfferCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var guide = false

    var body: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(model.text("بتستخدم كلود في السحابة؟", "Do you use Claude in the cloud?")).font(.headline)
                Text(model.text("وصّل محادثات Claude Code السحابية بفريقك، عشان الشغل يتوزّع حتى لو المشروع مش على الماك.", "Connect your Claude Code cloud sessions to your team, so work is handed over even when the project is not on this Mac."))
                    .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(model.text("وصّلها", "Connect")) { guide = true }
                    Button(model.text("مش محتاجها", "Not for me")) { model.settle(CloudLink.offer) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $guide) { CloudGuideView().environmentObject(model) }
    }
}

/// The permanent way back to the steps, at the bottom of the team page for Claude.
struct CloudCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var guide = false

    var body: some View {
        WorkshopCard {
            HStack(spacing: 10) {
                Image(systemName: "cloud.fill").font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28).background(Workshop.yellow.opacity(0.18), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.text("كلود في السحابة", "Claude in the cloud")).font(.headline)
                    if let seen = model.cloudSeen {
                        Text(model.text("متوصلة. آخر مرة: \(WorkshopCopy.time(seen, arabic: true, year: false))", "Connected. Last opened: \(WorkshopCopy.time(seen, arabic: false, year: false))"))
                            .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(model.text("اختياري: خلّي محادثات كلود السحابية تستخدم الفريق.", "Optional: let Claude’s cloud sessions use the team."))
                            .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button(model.cloudSeen == nil ? model.text("وصّلها", "Connect") : model.text("الخطوات", "Show the steps")) { guide = true }
            }
        }
        .sheet(isPresented: $guide) { CloudGuideView().environmentObject(model) }
        .task { model.checkCloud() }
    }
}

/// The steps for adding the cloud plugin to the user's Claude account.
struct CloudGuideView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    private let root = Paths.rebuiltRoot()
    private var link: CloudLink { CloudLink(root: root) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.text("وصّل كلود السحابي بفريقك", "Connect Claude in the cloud to your team")).font(Workshop.heading(24, ar: model.arabic))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !link.hasClaudeApp() {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Workshop.warning).accessibilityHidden(true)
                            Text(model.text("تطبيق كلود مش متسطّب على الماك ده، والسحابة بتوصل للماك من خلاله.", "The Claude desktop app is not installed on this Mac. Cloud sessions reach the Mac through it."))
                                .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(model.text("نزّله", "Get it")) { NSWorkspace.shared.open(EngineAgent.claude.downloadPage) }.fixedSize()
                        }
                    }
                    if !link.hasDeveloperTools() {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Workshop.warning).accessibilityHidden(true)
                            Text(model.text("أدوات المطورين من أبل مش متسطّبة، ومحتاجينها عشان نجيب مشروعك من GitHub.", "Apple’s developer tools are not installed. They are needed to fetch your project from GitHub."))
                                .font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(model.text("سطّبها", "Install")) { do { try CloudLink.installDeveloperTools() } catch { model.report(error) } }.fixedSize()
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("1").font(.callout.weight(.bold).monospacedDigit())
                        Text(model.text("افتح صفحة الإضافات في حسابك على كلود، ودوس Add وبعدين Add marketplace.", "Open the plugins page of your Claude account and choose Add, then Add marketplace.")).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button(model.text("افتح الصفحة", "Open the page")) { NSWorkspace.shared.open(CloudLink.pluginsPage) }.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        step(2, model.text("الزق الاسم ده وشغّل Sync automatically، وبعدها ضيف الإضافة اللي عليها الخوذة الصفرا.", "Paste this name, turn on Sync automatically, then add the plugin with the yellow helmet."))
                        HStack(spacing: 10) {
                            Text(CloudLink.marketplace).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer(minLength: 8)
                            Button(copied ? model.text("اتنسخ", "Copied") : model.text("انسخ", "Copy")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(CloudLink.marketplace, forType: .string)
                                copied = true
                            }.accessibilityLabel(model.text("انسخ اسم الإضافة", "Copy the marketplace name"))
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        .environment(\.layoutDirection, .leftToRight)
                    }
                    step(3, model.text("سيب تطبيق كلود مفتوح على الماك، بنفس الحساب.", "Keep the Claude app open on this Mac, signed in to the same account."))
                    step(4, model.text("ابدأ محادثة Claude Code جديدة في السحابة واطلب شغلك عادي.", "Start a new Claude Code session in the cloud and ask for your work as usual."))
                    if let seen = model.cloudSeen {
                        Label(model.text("متوصلة. آخر مرة: \(WorkshopCopy.time(seen, arabic: true, year: false))", "Connected. Last opened: \(WorkshopCopy.time(seen, arabic: false, year: false))"), systemImage: "checkmark.circle.fill").foregroundStyle(Workshop.success).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label(model.text("لسه ما اتوصلتش. ممكن تاخد لحد 20 دقيقة بعد الإضافة.", "Not connected yet. It can take up to 20 minutes after you add it."), systemImage: "circle.dotted").foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(model.text("الشغل بيتنفّذ على الماك ده، فلازم يكون صاحي. الملفات اللي المهمة محتاجاها بتروح لمزوّد المساعد، زي أي مهمة.", "The work runs on this Mac, so it has to be awake. The files a task needs go to the assistant’s provider, as with any task."))
                        .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            }
            HStack {
                Spacer()
                Button(model.text("تمام", "Done")) { dismiss(); Task { await model.checkTeamHealth() } }.buttonStyle(WorkshopPrimaryButtonStyle())
            }
        }
        .padding(28).frame(width: 620, height: 600)
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .task {
            while !Task.isCancelled {
                model.checkCloud()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").font(.callout.weight(.bold).monospacedDigit())
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
    }
}
