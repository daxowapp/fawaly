import SwiftUI

/// Work that goes on by itself: how far it is, what it waits for, and the user's say in it.
struct LongWorkCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var showAll = false
    private static let few = 3

    var body: some View {
        // What needs the user comes first, then what is under way.
        let all = model.longWork.enumerated().sorted { ($0.element.urgency, $0.offset) < ($1.element.urgency, $1.offset) }.map(\.element)
        let shown = showAll ? all : Array(all.prefix(Self.few))
        if !all.isEmpty {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.text("الشغل الطويل", "Long work")).font(.headline)
                        Text(model.text("بيكمّل حتى لو قفلت المحادثة أو التطبيق.", "It goes on even if you close the chat or the app.")).font(.caption).foregroundStyle(Workshop.quiet)
                    }
                    ForEach(shown) { status in
                        if status.id != shown.first?.id { Divider() }
                        LongWorkRow(status: status)
                    }
                    if all.count > Self.few {
                        Button(showAll ? model.text("اعرض أقل", "Show less") : model.text("اعرض الكل (\(all.count))", "Show all (\(all.count))")) { showAll.toggle() }
                            .buttonStyle(.link)
                    }
                }
            }
        }
    }
}

private extension LongWorkStatus {
    var urgency: Int {
        switch work.state {
        case .running: work.waiting?.needsUser == true ? 0 : 1
        case .paused: 2
        case .finished: 3
        case .stopped: 4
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
                Text(work.title).font(.callout.weight(.semibold)).lineLimit(2).help(work.title)
                Spacer(minLength: 8)
                Text(status.label(arabic: model.arabic)).font(.caption.weight(.medium)).foregroundStyle(color).fixedSize()
                    .padding(.horizontal, 9).padding(.vertical, 3).background(color.opacity(0.12), in: Capsule())
            }
            LongWorkBar(fraction: progress.fraction, color: color)
                .accessibilityElement().accessibilityLabel(work.title).accessibilityValue(status.summary(arabic: model.arabic))
            Text(status.summary(arabic: model.arabic)).font(.callout.monospacedDigit()).foregroundStyle(Workshop.quiet)
            if let waiting = work.waiting, work.state == .running {
                Label(waiting.text(arabic: model.arabic), systemImage: waiting.needsUser ? "hand.raised" : "hourglass")
                    .font(.callout).foregroundStyle(waiting.needsUser ? Workshop.danger : Workshop.quiet).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                switch work.state {
                case .running:
                    LongWorkFix(work: work)
                    Button(model.text("وقفة مؤقتة", "Pause")) { model.changeLongWork(work.id, .pause) }
                    Button(role: .destructive) { confirmStop = true } label: { Text(model.text("إيقاف…", "Stop…")).foregroundStyle(Workshop.danger) }
                case .paused, .stopped:
                    Button { model.changeLongWork(work.id, .resume) } label: { Text(model.text("كمّل", "Resume")).fontWeight(.semibold) }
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
        case .running: work.waiting == nil ? Workshop.info : work.waiting?.needsUser == true ? Workshop.danger : Workshop.warning
        case .paused, .stopped: Workshop.quiet
        case .finished: progress.failed > 0 ? Workshop.warning : Workshop.success
        }
    }
}

/// The one thing only the user can do, wherever they read that it is needed.
struct LongWorkFix: View {
    @EnvironmentObject private var model: AppModel
    let work: LongWork

    var body: some View {
        if work.waiting?.reason == .access, let path = work.workspace {
            let folder = URL(fileURLWithPath: path).lastPathComponent
            Button { model.allowLongWork(work) } label: { Text(model.text("اسمح بالتعديل في «\(folder)»", "Allow changes in “\(folder)”")).fontWeight(.semibold) }.help(path)
        } else if work.waiting?.reason == .workers {
            Button { model.requestedPage = .contractors } label: { Text(model.text("افتح المساعدين", "Open assistants")).fontWeight(.semibold) }
        }
    }
}

/// The system's own bar takes neither the state's colour nor a track that shows in the dark.
private struct LongWorkBar: View {
    let fraction: Double
    let color: Color
    private let height: CGFloat = 7

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Workshop.quiet.opacity(0.32))
                if fraction > 0 { Capsule().fill(color).frame(width: max(height, space.size.width * min(1, fraction))) }
            }
        }.frame(height: height)
    }
}
