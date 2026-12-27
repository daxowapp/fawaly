import Foundation
import SwiftUI

/// The restored Tasks & reviews ledger: one combined, searchable list of local
/// work results and team jobs, with independent primary review history kept
/// clearly separate from each worker report. The query rules are pure and live
/// in `TasksLedgerQuery` so they can be regression-tested without any UI.

enum LedgerFilter: String, CaseIterable, Identifiable, Sendable {
    case all, queued, running, needsReview, accepted, changes, rejected, failed, cancelled, handedOver, completed
    var id: Self { self }

    func label(_ arabic: Bool) -> String {
        switch self {
        case .all: arabic ? "الكل" : "All"
        case .queued: arabic ? "في الطابور" : "Queued"
        case .rejected: arabic ? "مرفوضة" : "Rejected"
        case .cancelled: arabic ? "ملغاة" : "Cancelled"
        case .running: arabic ? "شغّالة" : "Running"
        case .needsReview: arabic ? "محتاجة مراجعة" : "Needs review"
        case .accepted: arabic ? "مقبولة" : "Accepted"
        case .changes: arabic ? "طلب تعديل" : "Changes"
        case .failed: arabic ? "فاشلة" : "Failed"
        case .completed: arabic ? "مكتملة" : "Completed"
        case .handedOver: arabic ? "اتنقلت لغيره" : "Handed over"
        }
    }
}

enum LedgerStatus: String, Equatable, Sendable {
    case queued, running, needsReview, completed, accepted, changesRequested, rejected, failed, cancelled, handedOver

    init(jobStatus: String) {
        switch jobStatus {
        case "running": self = .running
        case "needs_handoff": self = .needsReview
        case "reviewed": self = .accepted
        case "changes_requested": self = .changesRequested
        case "rejected": self = .rejected
        case "completed": self = .completed
        case "cancelled": self = .cancelled
        case "handed_over": self = .handedOver
        default: self = .failed
        }
    }

    func label(_ arabic: Bool) -> String {
        switch self {
        case .queued: arabic ? "في الطابور" : "Queued"
        case .running: arabic ? "شغّالة" : "Running"
        case .needsReview: arabic ? "محتاجة مراجعة الأساسي" : "Needs primary review"
        case .completed: arabic ? "مكتملة" : "Completed"
        case .accepted: arabic ? "اتقبلت بعد المراجعة" : "Accepted after review"
        case .changesRequested: arabic ? "محتاجة تعديل" : "Changes requested"
        case .rejected: arabic ? "مرفوضة بعد المراجعة" : "Rejected after review"
        case .failed: arabic ? "فاشلة" : "Failed"
        case .cancelled: arabic ? "اتلغت" : "Cancelled"
        case .handedOver: arabic ? "اتنقلت لواحد تاني" : "Handed to another worker"
        }
    }
}

/// A ledger row is either a saved local task or a team job; nothing is copied,
/// so old records (including legacy jobs without reviews) pass through intact.
enum LedgerEntry: Identifiable, Equatable, Sendable {
    case work(WorkItem)
    case job(TeamJob)

    var id: UUID {
        switch self {
        case .work(let item): item.id
        case .job(let job): job.id
        }
    }

    var isTeamJob: Bool {
        if case .job = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .work(let item): item.title
        case .job(let job): job.title
        }
    }

    var detail: String {
        switch self {
        case .work(let item): item.details
        case .job: ""
        }
    }

    var created: Date {
        switch self {
        case .work(let item): item.created
        case .job(let job): job.started
        }
    }

    var finished: Date? {
        switch self {
        case .work(let item): item.completed
        case .job(let job): job.finished
        }
    }

    /// Chronological position: when the result landed, or when the row began.
    var sortDate: Date { finished ?? created }

    var status: LedgerStatus {
        switch self {
        case .work(let item): item.completed == nil ? .queued : .completed
        case .job(let job): job.reviewRequired && job.status == "completed" ? .needsReview : LedgerStatus(jobStatus: job.status)
        }
    }

    var resultText: String? {
        switch self {
        case .work(let item): item.result
        case .job(let job): job.result
        }
    }

    var workerLabel: String? {
        switch self {
        case .work: nil
        case .job(let job): job.worker.label
        }
    }

    var primaryLabel: String? {
        switch self {
        case .work: nil
        case .job(let job): job.primary?.label
        }
    }

    var reviews: [TeamReview] {
        switch self {
        case .work: []
        case .job(let job): job.reviews ?? []
        }
    }

    /// Finished team jobs the primary has not reviewed yet; the UI shows an
    /// explicit no-review note instead of pretending a review exists.
    var showsMissingReviewNotice: Bool {
        if case .job(let job) = self, job.byUser == true { return false }
        return isTeamJob && finished != nil && reviews.isEmpty && status != .handedOver
    }

    var searchableText: String {
        var parts = [title, detail]
        if let resultText { parts.append(resultText) }
        if let workerLabel { parts.append(workerLabel) }
        if let primaryLabel { parts.append(primaryLabel) }
        for review in reviews {
            parts.append(review.summary)
            parts.append(review.verification)
        }
        return parts.joined(separator: "\n")
    }

    func matches(_ filter: LedgerFilter) -> Bool {
        switch filter {
        case .all: true
        case .queued: status == .queued
        case .rejected: status == .rejected
        case .cancelled: status == .cancelled
        case .running: status == .running
        case .needsReview: status == .needsReview
        case .accepted: status == .accepted
        case .changes: status == .changesRequested
        case .failed: status == .failed
        case .completed: status == .completed
        case .handedOver: status == .handedOver
        }
    }

    func sourceLabel(_ arabic: Bool) -> String {
        isTeamJob ? (arabic ? "مهمة فريق" : "Team job") : (arabic ? "مهمة محلية" : "Local task")
    }
}

enum TasksLedgerQuery {
    /// Combined ledger, newest result first, with a deterministic tie-break so
    /// equal timestamps never shuffle between reloads.
    static func entries(work: [WorkItem], jobs: [TeamJob]) -> [LedgerEntry] {
        (work.map(LedgerEntry.work) + jobs.map(LedgerEntry.job)).sorted { lhs, rhs in
            if lhs.sortDate != rhs.sortDate { return lhs.sortDate > rhs.sortDate }
            if lhs.created != rhs.created { return lhs.created > rhs.created }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// The newest jobs with the older ones. A job can be in both, and the newer copy is right.
    static func joined(_ newest: [TeamJob], _ older: [TeamJob]) -> [TeamJob] {
        guard !older.isEmpty else { return newest }
        let known = Set(newest.map(\.id))
        return newest + older.filter { !known.contains($0.id) }
    }

    static func filtered(work: [WorkItem], jobs: [TeamJob], filter: LedgerFilter, search: String) -> [LedgerEntry] {
        entries(work: work, jobs: jobs).filter { $0.matches(filter) && matches($0, query: search) }
    }

    /// Case- and diacritic-insensitive match over title, details, worker report,
    /// worker/primary names, and every independent review's summary + evidence.
    /// A blank query matches everything under the current filter.
    static func matches(_ entry: LedgerEntry, query: String) -> Bool {
        let needle = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return true }
        return normalized(entry.searchableText).contains(needle)
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct TasksLedger: View {
    @EnvironmentObject private var model: AppModel
    @State private var filter = LedgerFilter.all
    @State private var search = ""
    @State private var opened: Set<UUID> = []

    /// What the search found. Nil without one.
    @State private var found: Set<UUID>?

    /// Read only when the user asks for them or searches, because there can be thousands.
    @State private var older: [TeamJob]?
    @State private var readingOlder = false

    private struct Search: Equatable { let words: String, work: [WorkItem], jobs: [TeamJob], older: Int? }

    private var jobs: [TeamJob] { TasksLedgerQuery.joined(model.teamJobs, older ?? []) }
    private var hidden: Int { older == nil && model.teamJobs.count >= TeamActivitySnapshot.mostJobs ? max(0, model.savedJobs - model.teamJobs.count) : 0 }

    var body: some View {
        let all = TasksLedgerQuery.entries(work: model.state.work, jobs: jobs)
        let entries = all.filter { $0.matches(filter) && found?.contains($0.id) != false }
        VStack(alignment: .leading, spacing: 14) {
            controls(all)
            if entries.isEmpty {
                emptyState(all)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        LedgerEntryRow(entry: entry, open: opened.contains(entry.id)) { if opened.remove(entry.id) == nil { opened.insert(entry.id) } }
                    }
                }
            }
        }.task(id: Search(words: search, work: model.state.work, jobs: model.teamJobs, older: older?.count)) { await look() }
    }

    private func readOlder() async {
        guard hidden > 0, !readingOlder else { return }
        readingOlder = true
        older = await model.everyJob()
        readingOlder = false
    }

    /// A long log takes a moment to read through, so it never holds up typing.
    private func look() async {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { found = nil; return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        await readOlder()
        guard !Task.isCancelled else { return }
        let words = search, work = model.state.work, jobs = jobs
        let ids = await Task.detached(priority: .userInitiated) {
            Set(TasksLedgerQuery.filtered(work: work, jobs: jobs, filter: .all, search: words).map(\.id))
        }.value
        if !Task.isCancelled { found = ids }
    }

    private func controls(_ all: [LedgerEntry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkshopField(model.text("ابحث في المهام…", "Search tasks…"), text: $search, arabic: model.arabic)
                .textFieldStyle(.roundedBorder)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LedgerFilter.allCases) { item in
                        let count = all.reduce(0) { $0 + ($1.matches(item) ? 1 : 0) }
                        // The rest show up once there is something under them.
                        if count > 0 || item == filter || item == .all { chip(item, count) }
                    }
                }
                .padding(.vertical, 2)
            }
            if hidden > 0 {
                let shown = WorkshopCopy.number(model.teamJobs.count), saved = WorkshopCopy.number(model.savedJobs)
                HStack(spacing: 10) {
                    Text(model.text("ظاهر هنا أحدث \(shown) مهمة من \(saved). البحث بيشمل الكل.", "These are the newest \(shown) of \(saved) tasks. Search covers all of them."))
                        .font(.caption).foregroundStyle(Workshop.quiet)
                    Button(model.text("اعرض الأقدم كمان", "Show the older ones too")) { Task { await readOlder() } }.controlSize(.small).disabled(readingOlder)
                    if readingOlder { WorkshopSpinner(name: model.text("بنقرا السجل", "Reading the history")) }
                }
            }
        }
    }

    private func chip(_ item: LedgerFilter, _ count: Int) -> some View {
        let selected = filter == item
        return Button { filter = item } label: {
            HStack(spacing: 6) { Text(item.label(model.arabic)); Text("\(count)").monospacedDigit().opacity(0.7) }
                .font(.callout)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .foregroundStyle(selected ? Color.black.opacity(0.85) : .primary)
                .background(selected ? Workshop.yellow : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(selected ? 0 : 0.15)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func emptyState(_ all: [LedgerEntry]) -> some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 6) {
                if all.isEmpty {
                    Label(model.text("لسه مفيش مهام", "No tasks yet"), systemImage: "tray")
                        .font(.headline)
                    Text(model.text("اكتب شغلك للأساسي كالعادة. كل مهمة يوزّعها هتظهر هنا بنتيجتها.",
                                    "Ask your primary for work as usual. Every task it hands out shows here with its result."))
                        .foregroundStyle(.secondary)
                } else if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label(model.text("مفيش عناصر تحت الفلتر ده", "Nothing under this filter yet"), systemImage: "line.3.horizontal.decrease.circle")
                        .font(.headline)
                    Text(model.text("جرّب فلتر تاني أو امسح البحث.", "Try another filter or clear the search."))
                        .foregroundStyle(.secondary)
                } else {
                    Label(model.text("مفيش نتايج بتطابق البحث ده", "No results match this search"), systemImage: "magnifyingglass")
                        .font(.headline)
                    Text(model.text("غيّر كلمة البحث أو الفلتر.", "Try a different search word or filter."))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LedgerEntryRow: View {
    let entry: LedgerEntry
    let open: Bool
    let toggle: () -> Void
    @EnvironmentObject private var model: AppModel

    var body: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: toggle) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).font(.callout.weight(.semibold)).lineLimit(open ? nil : 2).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Text(summaryLine).font(.caption).foregroundStyle(Workshop.quiet)
                        }
                        Spacer(minLength: 8)
                        StatusPill(entry.status.label(model.arabic), statusColor)
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Workshop.quiet).padding(.top, 5).accessibilityHidden(true)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                .accessibilityValue(open ? model.text("مفتوح", "Expanded") : model.text("مقفول", "Collapsed"))
                if case .job(let job) = entry, job.status == "running" { RunningWorkerControls(job: job) }
                if open { Divider(); details }
            }
        }
    }

    @ViewBuilder private var details: some View {
        if !entry.detail.isEmpty {
            Text(entry.detail).font(.callout).foregroundStyle(.secondary)
        }
        if case .work(let item) = entry, item.completed == nil {
            Text(model.text("دي من الطابور القديم. اكتب شغلك للأساسي في محادثته.", "This is from the old queue. Give your work to your primary in its chat.")).font(.caption).foregroundStyle(Workshop.quiet)
            Button(model.text("شيلها", "Remove")) { do { try model.removeTask(item.id) } catch { model.report(error) } }.controlSize(.small)
        }
        if let worker = entry.workerLabel {
            Text(workerLine(worker)).font(.caption).foregroundStyle(.secondary)
            if case .job(let job) = entry, let note = job.note(arabic: model.arabic) { Text(note).font(.caption.weight(.medium)) }
        }
        if let result = entry.resultText, !result.isEmpty {
            resultSection(entry.isTeamJob && entry.reviews.isEmpty ? WorkshopCopy.report(result, arabic: model.arabic) : result)
        }
        if case .job(let job) = entry, let total = job.changedFileCount { changesSection(job.changedFiles ?? [], total: total) }
        if case .job(let job) = entry, job.changedFileCount ?? 0 > 0, job.finished != nil { TaskChangesButton(job: job) }
        if entry.isTeamJob {
            reviewSection
        }
    }

    /// Two short facts that never change places: who did it, and when.
    private var summaryLine: String {
        WorkshopCopy.line([entry.workerLabel ?? entry.sourceLabel(model.arabic), WorkshopCopy.time(entry.sortDate, arabic: model.arabic, year: false)], arabic: model.arabic)
    }

    private func workerLine(_ worker: String) -> String {
        var line = model.text("نفّذها: ", "Worker: ") + worker
        if let primary = entry.primaryLabel {
            line += " · " + model.text("الأساسي: ", "Primary: ") + primary
        }
        return line
    }

    private var statusColor: Color {
        switch entry.status {
        case .running: Workshop.info
        case .needsReview, .changesRequested: Workshop.warning
        case .completed, .accepted: Workshop.success
        case .rejected, .failed: Workshop.danger
        case .queued, .cancelled, .handedOver: Workshop.quiet
        }
    }

    private func resultSection(_ result: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.isTeamJob ? model.text("التقرير", "Worker report") : model.text("النتيجة", "Result")).font(.caption.weight(.semibold))
            Text((try? AttributedString(markdown: result, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(result))
                .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A worker can say it finished without changing anything.
    @ViewBuilder private func changesSection(_ files: [String], total: Int) -> some View {
        if total == 0 {
            Label(model.text("المهمة دي ما غيّرتش أي ملف في المشروع.", "This worker did not change any project file."), systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(Workshop.warning)
        } else {
            DisclosureGroup(model.text("الملفات المتغيرة: \(total)", "Changed files: \(total)")) {
                Text(files.joined(separator: "\n") + (total > files.count ? "\n… +\(total - files.count)" : ""))
                    .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
        }
    }

    @ViewBuilder private var reviewSection: some View {
        if entry.reviews.isEmpty {
            if entry.showsMissingReviewNotice {
                Label(model.text("لسه مفيش مراجعة أساسي مستقلة متسجلة للمهمة دي.", "No independent primary review recorded for this job yet."),
                      systemImage: "questionmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.text("مراجعة الأساسي المستقلة", "Independent primary review"))
                    .font(.caption.weight(.semibold))
                ForEach(Array(entry.reviews.enumerated()), id: \.offset) { index, review in
                    reviewRow(review, index: index, total: entry.reviews.count)
                }
            }
            .padding(.top, 2)
        }
    }

    private func reviewRow(_ review: TeamReview, index: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(decisionLabel(review.decision))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(decisionColor(review.decision).opacity(0.16), in: Capsule())
                    .foregroundStyle(decisionColor(review.decision))
                Text(review.primary.label).font(.caption).foregroundStyle(.secondary)
                Text("·").foregroundStyle(.secondary)
                Text(WorkshopCopy.time(review.created, arabic: model.arabic)).font(.caption).foregroundStyle(.secondary)
                if let score = review.score {
                    Text("·").foregroundStyle(.secondary)
                    Text(model.text("التقييم ", "Score ") + "\(score)/5").font(.caption).foregroundStyle(.secondary)
                }
                if total > 1 {
                    Spacer(minLength: 4)
                    Text(model.text("مراجعة \(index + 1) من \(total)", "Review \(index + 1) of \(total)"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !review.summary.isEmpty {
                Text(review.summary).font(.callout).textSelection(.enabled)
            }
            DisclosureGroup(model.text("أدلة التحقق", "Verification evidence")) {
                Text(review.verification).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func decisionLabel(_ decision: TeamReview.Decision) -> String {
        switch decision {
        case .accepted: model.text("مقبول", "Accepted")
        case .changesRequested: model.text("طلب تعديل", "Changes requested")
        case .rejected: model.text("مرفوض", "Rejected")
        }
    }

    private func decisionColor(_ decision: TeamReview.Decision) -> Color {
        switch decision {
        case .accepted: Workshop.success
        case .changesRequested: Workshop.warning
        case .rejected: Workshop.danger
        }
    }
}
