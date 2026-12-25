import AppKit
import SwiftUI

/// The steps for adding the team to a program this app does not know.
struct ToolGuideView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied: String?
    @State private var seen: ClientSeen?
    private let root = Paths.rebuiltRoot()
    private var guide: ToolGuide { ToolGuide(root: root) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.text("ضيف الفريق في أي برنامج", "Add the team to any program")).font(Workshop.heading(24, ar: model.arabic))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    step(1, model.text("افتح إعدادات MCP في برنامجك، وضيف السطور دي. لو عندك أدوات تانية هناك، ضيف fawaly_team بس جنبهم.", "Open the MCP settings of your program and add these lines. If other tools are already there, add only fawaly_team next to them."), guide.settings)
                    step(2, model.text("لو البرنامج بيطلب أمر واحد بدل الإعدادات، استخدم ده.", "If the program asks for one command instead, use this."), guide.command, typed: true)
                    step(3, model.text("حط التعليمات دي في ملف القواعد بتاع البرنامج (زي AGENTS.md أو Rules)، عشان يوزّع الشغل من نفسه.", "Put these instructions in the program's rules file, such as AGENTS.md or Rules, so that it hands work out by itself."), ToolGuide.instructions)
                    step(4, model.text("ابدأ محادثة جديدة هناك واطلب أي شغل. أول ما البرنامج يفتح الربط هنقولك هنا.", "Start a new conversation there and ask for something. As soon as the program opens the connection, you see it here."), nil)
                    if let seen {
                        Label(model.text("آخر برنامج فتح الربط: \(WorkshopCopy.names([seen.name], arabic: true))، \(WorkshopCopy.time(seen.at, arabic: true))", "Last opened by \(seen.name), \(WorkshopCopy.time(seen.at, arabic: false))"), systemImage: "checkmark.circle.fill").foregroundStyle(Workshop.success)
                    } else {
                        Label(model.text("لسه مفيش برنامج فتح الربط.", "No program has opened the connection yet."), systemImage: "circle.dotted").foregroundStyle(.secondary)
                    }
                    Text(EngineAgent.otherTool.honesty(arabic: model.arabic)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                seen = ClientSeen.load(.otherTool, root: root)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func step(_ number: Int, _ text: String, _ content: String?, typed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(number)").font(.callout.weight(.bold).monospacedDigit())
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let content {
                    Button(copied == content ? model.text("اتنسخ", "Copied") : model.text("انسخ", "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(content, forType: .string)
                        copied = content
                    }.accessibilityLabel(model.text("انسخ الخطوة \(number)", "Copy step \(number)"))
                }
            }
            if let content {
                Group {
                    // Broken over two lines, an option such as --client reads as two words. What keeps
                    // it whole must not be copied, so only the button copies this one.
                    if typed { Text(content.replacingOccurrences(of: "-", with: "-\u{2060}")) } else { Text(content).textSelection(.enabled) }
                }
                    .font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }
}
