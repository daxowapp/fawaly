import AppKit
import SwiftUI

/// Opens the changes of a task, when their earlier versions are still kept.
struct TaskChangesButton: View {
    @EnvironmentObject private var model: AppModel
    let job: TeamJob
    @State private var record: Checkpoints.Record?
    @State private var open = false

    var body: some View {
        HStack(spacing: 10) {
            if let record {
                Button(model.text("شوف التعديلات أو ارجع فيها…", "See the changes or take them back…")) { open = true }.controlSize(.small)
                if record.undone != nil { Text(model.text("رجعت في المهمة دي", "You took this task back")).font(.caption.weight(.medium)).foregroundStyle(Workshop.info) }
            }
        }
        .task(id: job.finished) {
            let points = model.checkpoints, id = job.id
            record = await Task.detached(priority: .utility) { points.load(id) }.value
        }
        .sheet(isPresented: $open) { if let record { TaskChangesView(job: job, record: Binding(get: { record }, set: { self.record = $0 })) } }
    }
}

struct TaskChangesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let job: TeamJob
    @Binding var record: Checkpoints.Record
    @State private var selected: String?
    @State private var content: FileDiff.Content?
    @State private var notes: [TaskNote] = []
    @State private var writing: TaskNote?
    @State private var plan: Checkpoints.Plan?
    @State private var asking = false
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.title).font(.headline).lineLimit(2)
                    Text(summary).font(.caption).foregroundStyle(Workshop.quiet)
                }
                Spacer()
                Button(model.text("تم", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if record.uncertain == true {
                Label(model.text("المهمة دي اتقطعت قبل ما تخلص، فممكن تلاقي هنا تعديلات عملتها إنت بعدها.", "This worker was cut off, so changes you made after it may be in here too."), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Workshop.warning).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) { ForEach(record.changes, id: \.path) { row($0) } }
                }.frame(width: 240)
                Divider()
                diff.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }.frame(maxHeight: .infinity)
            if let writing { editor(writing) }
            Divider()
            footer
        }
        .padding(20).frame(width: 900, height: 640)
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .onAppear { selected = selected ?? record.changes.first?.path }
        .task(id: selected) { await show() }
        .confirmationDialog(question, isPresented: $asking, titleVisibility: .visible) {
            if let plan, !plan.ready.isEmpty {
                Button(plan.complete ? actionTitle : model.text("كمّل في الباقي (\(plan.ready.count))", "Go on with the rest (\(plan.ready.count))"), role: .destructive) { turn(partly: !plan.complete) }
            }
            Button(model.text("إلغاء", "Cancel"), role: .cancel) {}
        } message: { Text(explanation) }
    }

    private var summary: String {
        let count = record.changes.count
        return model.text("\(job.worker.label) · الملفات المتغيرة: \(count)", "\(job.worker.label) · \(count) changed file\(count == 1 ? "" : "s")")
            + (record.undone != nil ? model.text(" · رجعت فيها", " · Taken back") : "")
    }

    private func row(_ change: Checkpoints.Change) -> some View {
        let (sign, color): (String, Color) = change.before == nil ? ("plus", Workshop.success) : change.after == nil ? ("minus", Workshop.danger) : ("pencil", Workshop.info)
        let count = notes.filter { $0.path == change.path }.count
        return Button { selected = change.path } label: {
            HStack(spacing: 6) {
                Image(systemName: sign).font(.caption.weight(.semibold)).foregroundStyle(color).frame(width: 14)
                Text(change.path).font(.caption.monospaced().weight(selected == change.path ? .bold : .regular)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                if count > 0 { Text("\(count)").font(.caption2.weight(.semibold)).padding(.horizontal, 6).background(Workshop.info.opacity(0.18), in: Capsule()) }
            }
            .padding(.horizontal, 6).padding(.vertical, 5).contentShape(Rectangle())
            .background(selected == change.path ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).environment(\.layoutDirection, .leftToRight).help(change.path)
        .accessibilityAddTraits(selected == change.path ? .isSelected : [])
        .accessibilityLabel(change.path + ", " + (change.before == nil ? model.text("ملف جديد", "new file") : change.after == nil ? model.text("ملف اتمسح", "deleted file") : model.text("ملف اتعدّل", "changed file")))
    }

    // MARK: One file

    @ViewBuilder private var diff: some View {
        switch content {
        case nil: WorkshopSpinner(name: model.text("بنقارن الملف", "Comparing the file"))
        case .text(let hunks):
            let rows = Self.rows(hunks), width = Self.width(rows)
            GeometryReader { space in
                ScrollView([.vertical, .horizontal]) {
                    // A lazy stack takes the width of what is on the screen, so the longest line sets it here.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            if let line = row.line { self.line(line, visible: space.size.width) }
                            else { Text("⋯").foregroundStyle(Workshop.quiet).padding(.vertical, 4).padding(.leading, 36) }
                        }
                    }
                    .frame(width: max(width, space.size.width), alignment: .leading)
                    .frame(minHeight: space.size.height, alignment: .topLeading)
                }
            }.environment(\.layoutDirection, .leftToRight)
        case .binary: note(model.text("ده مش ملف نصي، فمش هينفع نوري الفرق.", "This is not a text file, so there is no comparison to show."))
        case .long: note(model.text("الملف كبير على العرض هنا.", "This file is too long to show here."))
        case .missing: note(model.text("مفيش نسخة محفوظة من الملف ده.", "There is no saved copy of this file."))
        case .unchanged: note(model.text("المحتوى زي ما هو، واللي اتغيّر أذونات الملف بس.", "The content is the same. Only the file's permissions changed."))
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(Workshop.quiet) }

    /// One line of the comparison, or the gap between two parts of the file.
    private struct Row: Identifiable { let id: Int, line: FileDiff.Line? }
    private static func rows(_ hunks: [[FileDiff.Line]]) -> [Row] {
        hunks.enumerated().flatMap { ($0.offset > 0 ? [nil] : []) + $0.element.map(Optional.some) }.enumerated().map { Row(id: $0.offset, line: $0.element) }
    }
    private static let fontSize = 11.0, numberWidth = 40.0, signWidth = 10.0, gap = 8.0
    private static func shown(_ text: String) -> String { text.isEmpty ? " " : String(text.prefix(2_000)).replacingOccurrences(of: "\t", with: "    ") }
    /// Other scripts and emoji can be wider than a Latin letter in the same font.
    private static func width(_ rows: [Row]) -> CGFloat {
        let letter = ("0" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)]).width
        let longest = rows.map { $0.line.map { shown($0.text).unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } } ?? 0 }.max() ?? 0
        return numberWidth + signWidth + 2 * gap + CGFloat(longest) * letter + 24
    }

    private func line(_ line: FileDiff.Line, visible: CGFloat) -> some View {
        let color: Color = switch line.kind { case .added: Workshop.success; case .removed: Workshop.danger; case .same: .clear }
        let own = selected.flatMap { path in notes.first { $0.id == TaskNote(path: path, line: line, text: "").id } }
        return VStack(alignment: .leading, spacing: 0) {
            Button { selected.map { writing = own ?? TaskNote(path: $0, line: line, text: "") } } label: {
                HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
                    Text((line.new ?? line.old).map(String.init) ?? "").foregroundStyle(Workshop.quiet).frame(width: Self.numberWidth, alignment: .trailing)
                    Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").foregroundStyle(color).frame(width: Self.signWidth)
                    Text(Self.shown(line.text)).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                }
                .font(.system(size: Self.fontSize, design: .monospaced)).padding(.vertical, 1.5).background(color.opacity(0.12)).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(spoken(line)).help(model.text("دوس عشان تكتب ملاحظة على السطر ده", "Click to write a note on this line"))
            if let own {
                Text(own.text).font(.caption).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(Workshop.info.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    .frame(width: max(200, visible - 90)).padding(.leading, 60).padding(.vertical, 3)
            }
        }
    }

    private func spoken(_ line: FileDiff.Line) -> String {
        let number = (line.new ?? line.old).map(String.init) ?? "", text = line.text.trimmingCharacters(in: .whitespaces)
        let place = switch line.kind {
        case .added: model.text("سطر \(number) اتضاف", "Line \(number) added")
        case .removed: model.text("سطر \(number) اتشال", "Line \(number) removed")
        case .same: model.text("سطر \(number)", "Line \(number)")
        }
        return place + ": " + (text.isEmpty ? model.text("فاضي", "empty") : String(text.prefix(2_000)))
    }

    private func show() async {
        content = nil
        guard let change = record.changes.first(where: { $0.path == selected }) else { return }
        let points = model.checkpoints, project = record.project
        let found = await Task.detached(priority: .userInitiated) { () -> FileDiff.Content in
            let before = points.copy(change.path, change.before, of: project), after = points.copy(change.path, change.after, of: project)
            guard (change.before == nil) == (before == nil), (change.after == nil) == (after == nil) else { return .missing }
            return FileDiff.compare(before, after)
        }.value
        if !Task.isCancelled { content = found }
    }

    // MARK: Notes

    private func editor(_ note: TaskNote) -> some View {
        HStack {
            WorkshopField(model.text("ملاحظتك على السطر ده", "Your note on this line"), text: Binding(get: { writing?.text ?? "" }, set: { writing?.text = $0 }), arabic: model.arabic)
                .textFieldStyle(.roundedBorder).onSubmit(keep)
            Button(model.text("احفظ الملاحظة", "Keep note"), action: keep)
            Button(model.text("إلغاء", "Cancel")) { writing = nil }
        }
    }

    /// An empty note takes the old one away.
    private func keep() {
        guard var note = writing else { return }
        note.text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        notes.removeAll { $0.id == note.id }
        if !note.text.isEmpty { notes.append(note) }
        writing = nil
    }

    // MARK: Taking it back

    private var footer: some View {
        HStack(spacing: 10) {
            Button(actionTitle) { ask() }.disabled(working)
            if working { WorkshopSpinner(name: model.text("لحظات…", "Working…")) }
            if let message { Text(message).font(.caption).foregroundStyle(Workshop.quiet).lineLimit(2) }
            Spacer()
            if record.undone == nil {
                if notes.isEmpty { Text(model.text("دوس على أي سطر عشان تكتب ملاحظة.", "Click a line to write a note.")).font(.caption).foregroundStyle(Workshop.quiet) }
                Button(notes.isEmpty ? model.text("ابعت الملاحظات", "Send notes") : model.text("ابعت الملاحظات (\(notes.count)) لـ\(job.worker.label)", "Send \(notes.count) note\(notes.count == 1 ? "" : "s") to \(job.worker.label)")) {
                    model.send(notes, on: job, project: record.project)
                    notes = []
                    message = model.text("اتبعتت. هتلاقي المهمة الجديدة في الشغل.", "Sent. The new task is in your work list.")
                }.buttonStyle(.borderedProminent).disabled(notes.isEmpty || working)
            }
        }
    }

    private var actionTitle: String { record.undone == nil ? model.text("ارجع في التعديل ده", "Take this task back") : model.text("رجّع التعديل تاني", "Bring the changes back") }

    private var question: String {
        guard let plan else { return "" }
        if plan.ready.isEmpty { return model.text("مفيش حاجة نرجع فيها", "There is nothing to take back") }
        let files = WorkshopCopy.files(plan.ready.count, arabic: model.arabic)
        return record.undone == nil ? model.text("نرجّع \(files) لشكل ما قبل المهمة؟", "Put \(files) back as before this task?")
            : model.text("نرجّع تعديلات المهمة في \(files)؟", "Bring this task's changes back in \(files)?")
    }

    private var explanation: String {
        guard let plan else { return "" }
        func names(_ paths: [String]) -> String { paths.prefix(6).joined(separator: "\n") + (paths.count > 6 ? "\n… +\(paths.count - 6)" : "") }
        var parts: [String] = []
        if !plan.changedSince.isEmpty { parts.append(model.text("الملفات دي اتغيّرت بعد المهمة، ومش هنلمسها:", "These changed after the task and stay as they are:") + "\n" + names(plan.changedSince)) }
        if !plan.notSaved.isEmpty { parts.append(model.text("الملفات دي مفيش منها نسخة محفوظة:", "There is no saved copy of these:") + "\n" + names(plan.notSaved)) }
        if !plan.ready.isEmpty { parts.append(model.text("تقدر ترجّعها تاني من نفس المكان لمدة \(Checkpoints.days) يوم.", "You can change your mind here for \(Checkpoints.days) days.")) }
        return parts.joined(separator: "\n\n")
    }

    private func ask() {
        let points = model.checkpoints, record = record
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                plan = try await Task.detached(priority: .userInitiated) { try points.plan(record) }.value
                asking = true
            } catch { message = WorkshopCopy.problem(error, arabic: model.arabic) }
        }
    }

    private func turn(partly: Bool) {
        working = true
        Task {
            defer { working = false }
            do {
                // The binding still gives the old record right after it is set.
                let turned = try await model.turn(record.job, partly: partly)
                record = turned
                message = turned.undone == nil ? model.text("التعديلات رجعت.", "The changes are back.") : model.text("رجّعنا الملفات زي ما كانت.", "The files are as they were before.")
            } catch { message = WorkshopCopy.problem(error, arabic: model.arabic) }
        }
    }
}
