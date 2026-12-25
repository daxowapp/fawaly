import AppKit
import SwiftUI

struct ProblemReportView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let report: ProblemReport
    @State private var words = ""
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(model.text("بلّغ عن مشكلة", "Report a problem")).font(.headline)
                Spacer()
                Button(model.text("تم", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(model.text("التطبيق مش بيبعت أي حاجة لوحده. اكتب اللي حصل، وراجع التقرير اللي تحت، وبعدين انسخه أو افتحه على GitHub.", "The app sends nothing by itself. Write what happened, look at the report below, then copy it or open it on GitHub."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            TextField(model.text("إيه اللي حصل؟ وكنت بتعمل إيه؟", "What happened, and what were you doing?"), text: $words, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
                // A text field does not follow the direction of its window by itself.
                .multilineTextAlignment(model.arabic ? .trailing : .leading).environment(\.layoutDirection, .leftToRight)
            ScrollView {
                Text(report.text(words)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .environment(\.layoutDirection, .leftToRight)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            Text(model.text("التقرير مفيهوش أسماء مشاريعك أو ملفاتك أو مهامك، ولا حساباتك ولا مفاتيحك. اللي بيتنشر على GitHub أي حد يقدر يشوفه.", "The report leaves out your projects, files, tasks, accounts and keys. Anyone can see what is posted on GitHub."))
                .font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(model.text("انسخ التقرير", "Copy the report")) {
                    copy()
                    feedback = model.text("اتنسخ.", "Copied.")
                }
                Button(model.text("افتحه على GitHub", "Open it on GitHub")) {
                    let address = report.address(words)
                    if !address.whole { copy() }
                    NSWorkspace.shared.open(address.url)
                    feedback = address.whole ? model.text("راجعه هناك ودوس الإرسال بنفسك.", "Look it over there and submit it yourself.")
                        : model.text("التقرير طويل، فنسخناه ليك. الصقه في الصفحة اللي اتفتحت.", "The report is long, so it was copied. Paste it into the page that opened.")
                }.buttonStyle(.borderedProminent)
                if let feedback { Text(feedback).font(.caption).foregroundStyle(Workshop.quiet) }
            }
        }.padding(24).frame(width: 620, height: 560)
            .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.text(words), forType: .string)
    }
}
