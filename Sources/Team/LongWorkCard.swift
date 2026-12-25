import SwiftUI

/// Work that goes on by itself: how far it is, what it waits for, and the user's say in it.
struct LongWorkCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if !model.longWork.isEmpty {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.text("الشغل الطويل", "Long work")).font(.headline)
                        Text(model.text("بيكمّل حتى لو قفلت المحادثة أو التطبيق.", "It goes on even if you close the chat or the app.")).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.longWork) { status in
                        if status.id != model.longWork.first?.id { Divider() }
                        LongWorkRow(status: status)
                    }
                }
            }
        }
    }
}

private struct LongWorkRow: View {
    @EnvironmentObject private var model: AppModel
    let status: LongWorkStatus
    @State private var confirmStop = false
    private var work: LongWork { status.work }
    private var progress: LongWorkProgress { status.progress }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(work.title).font(.callout.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 8)
                Text(status.label(arabic: model.arabic)).font(.caption.weight(.medium)).foregroundStyle(color)
                    .padding(.horizontal, 9).padding(.vertical, 3).background(color.opacity(0.15), in: Capsule())
            }
            ProgressView(value: progress.fraction).tint(color)
                .accessibilityLabel(work.title).accessibilityValue(status.summary(arabic: model.arabic))
            Text(status.summary(arabic: model.arabic)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            if let waiting = work.waiting, work.state == .running {
                Label(waiting.text(arabic: model.arabic), systemImage: waiting.needsUser ? "hand.raised" : "hourglass")
                    .font(.callout).foregroundStyle(waiting.needsUser ? .red : .secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                switch work.state {
                case .running:
                    Button(model.text("وقفة مؤقتة", "Pause")) { model.changeLongWork(work.id, .pause) }
                    Button(model.text("إيقاف…", "Stop…"), role: .destructive) { confirmStop = true }
                case .paused, .stopped:
                    Button(model.text("كمّل", "Resume")) { model.changeLongWork(work.id, .resume) }.buttonStyle(WorkshopPrimaryButtonStyle())
                case .finished:
                    if progress.failed + progress.skipped > 0 {
                        Button(model.text("جرّب اللي ما خلصش تاني", "Try the unfinished parts again")) { model.changeLongWork(work.id, .retry) }
                    }
                }
            }.controlSize(.small)
        }
        .accessibilityElement(children: .contain)
        .confirmationDialog(model.text("توقف الشغل ده؟", "Stop this work?"), isPresented: $confirmStop) {
            Button(model.text("أوقفه", "Stop it"), role: .destructive) { model.changeLongWork(work.id, .stop) }
            Button(model.text("إلغاء", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.text("اللي خلص محفوظ، واللي شغّال دلوقتي هيقف في نصه. تقدر تكمّله بعدين.", "What is finished stays. Parts under way stop where they are. You can resume it later."))
        }
    }

    private var color: Color {
        switch work.state {
        case .running: work.waiting == nil ? .blue : work.waiting?.needsUser == true ? .red : Workshop.warning
        case .paused, .stopped: .secondary
        case .finished: progress.failed > 0 ? Workshop.warning : .green
        }
    }
}
