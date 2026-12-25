import AppKit
import SwiftUI

enum AppPage: String, CaseIterable, Identifiable {
    case home, advisor, contractors, worklog, usage, settings, contest, connection, rules, skills, daily

    var id: Self { self }
    var section: AppSection { AppSection.allCases.first { $0.pages.contains(self) } ?? .home }

    func title(_ arabic: Bool) -> String {
        switch self {
        case .home: arabic ? "الرئيسية" : "Home"
        case .connection: arabic ? "الفريق" : "Team"
        case .rules: arabic ? "القواعد" : "Rules"
        case .advisor: arabic ? "الاستشارات" : "Consultations"
        case .contractors: arabic ? "الحسابات" : "Accounts"
        case .worklog: arabic ? "المهام" : "Tasks"
        case .usage: arabic ? "الاستخدام والحدود" : "Usage & limits"
        case .settings: arabic ? "الإعدادات" : "Settings"
        case .skills: arabic ? "المهارات" : "Skills"
        case .daily: arabic ? "أخبار البرمجة" : "Developer Daily"
        case .contest: arabic ? "مقارنة المساعدين" : "Compare assistants"
        }
    }
}

/// The five places of the app. The pages of one are tabs at its top.
enum AppSection: String, CaseIterable, Identifiable {
    case home, team, work, tools, settings

    var id: Self { self }
    var pages: [AppPage] {
        switch self {
        case .home: [.home]
        case .team: [.connection, .contractors, .rules]
        case .work: [.worklog, .advisor, .usage]
        case .tools: [.skills, .contest, .daily]
        case .settings: [.settings]
        }
    }
    func title(_ arabic: Bool) -> String {
        switch self {
        case .home: arabic ? "الرئيسية" : "Home"
        case .team: arabic ? "الفريق" : "Team"
        case .work: arabic ? "الشغل" : "Work"
        case .tools: arabic ? "الأدوات" : "Tools"
        case .settings: arabic ? "الإعدادات" : "Settings"
        }
    }
}

enum AppResources {
    static let bundle = Bundle.main
}

enum Workshop {
    static let yellow = Color(red: 0.96, green: 0.71, blue: 0.19)
    static let card = Color(nsColor: .controlBackgroundColor)
    // Yellow remains the brand accent; interactive text needs readable ink on light cards.
    static let actionInk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 1, green: 0.76, blue: 0.36, alpha: 1)
            : NSColor(red: 0.48, green: 0.26, blue: 0.02, alpha: 1)
    })
    // Semantic warning ink remains readable on both light and dark cards.
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 1, green: 0.76, blue: 0.36, alpha: 1)
            : NSColor(red: 0.48, green: 0.26, blue: 0.02, alpha: 1)
    })
    // Status colours that can also be read as small text, on the card and on their own tint.
    static let info = ink(light: (0, 0.29, 0.62), dark: (0.60, 0.80, 1))
    static let success = ink(light: (0.04, 0.36, 0.13), dark: (0.52, 0.90, 0.58))
    static let danger = ink(light: (0.64, 0.05, 0.05), dark: (1, 0.68, 0.64))
    static let quiet = ink(light: (0.32, 0.32, 0.34), dark: (0.76, 0.76, 0.78))
    private static func ink(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let (red, green, blue) = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(red: red, green: green, blue: blue, alpha: 1)
        })
    }
    static func heading(_ size: CGFloat, ar: Bool) -> Font {
        ar ? .custom("Lalezar-Regular", size: size, relativeTo: .title) : .system(size: size, weight: .semibold, design: .rounded)
    }
}

@MainActor
enum WorkshopAccessibility {
    static func announce(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        AccessibilityNotification.Announcement(text).post()
    }
}

/// The top of every page: where the user is, and the pages beside this one. It stays in
/// place while the page below it scrolls.
struct PageHeader: View {
    @EnvironmentObject private var model: AppModel
    let page: AppPage
    let open: (AppPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.section.title(model.arabic)).font(Workshop.heading(27, ar: model.arabic)).accessibilityAddTraits(.isHeader)
                    Text(page.purpose(model)).font(.callout).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                WorkshopIllustration(page: page, compact: true).id(page)
            }
            if page.section.pages.count > 1 {
                HStack(spacing: 4) { ForEach(page.section.pages) { tab($0) } }
                    .padding(3).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tab(_ item: AppPage) -> some View {
        let selected = page == item
        return Button { open(item) } label: {
            Text(item.title(model.arabic)).font(.callout.weight(selected ? .semibold : .regular)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(selected ? Workshop.yellow.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension AppPage {
    /// What the page is for, in one plain sentence.
    @MainActor func purpose(_ model: AppModel) -> String {
        switch self {
        case .home: model.text("حال فريقك دلوقتي، واللي محتاج منك حاجة.", "How your team is doing now, and what needs you.")
        case .connection: model.text("مين بيعمل إيه في فريقك.", "Who does what on your team.")
        case .contractors: model.text("الحسابات اللي فريقك بيشتغل بيها.", "The accounts your team works with.")
        case .rules: model.text("إزاي الشغل بيتوزّع. أي تغيير بيتحفظ على طول.", "How work is handed out. Every change is saved at once.")
        case .worklog: model.text("كل مهمة راحت للفريق، ونتيجتها.", "Every task the team was given, and its result.")
        case .advisor: model.text("الأسئلة اللي الأساسي سألها لمستشاره، والقرار.", "What your primary asked its advisor, and what it decided.")
        case .usage: model.text("المستخدم والباقي من اشتراكاتك.", "What is used and left of your subscriptions.")
        case .skills: model.text("تعليمات جاهزة بتخلّي فريقك أشطر في نوع شغل معيّن.", "Ready-made instructions that make your team better at one kind of work.")
        case .contest: model.text("نفس المهمة لاتنين، وإنت تختار الأحسن.", "One task for two assistants, and you choose the better result.")
        case .daily: model.text("جديد أدوات البرمجة من مصادرها.", "What is new in developer tools, from the source.")
        case .settings: model.text("اللغة والتنبيهات والتحديثات.", "Language, notifications and updates.")
        }
    }
}

/// A part of a page most people never need. It says what is inside, and opens on a click.
struct WorkshopFold<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let detail: String
    let icon: String
    /// The content is made of cards itself, so it goes under this one and not inside it.
    var holdsCards = false
    @ViewBuilder var content: Content
    @State private var opened = false
    @Environment(\.showsFolds) private var showsFolds
    private var open: Bool { opened || showsFolds }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 14) {
                    switcher
                    if open, !holdsCards { Divider(); content }
                }
            }
            if open, holdsCards { content }
        }
    }

    private var switcher: some View {
        Button { opened.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Workshop.actionInk).frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Workshop.quiet).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityValue(open ? model.text("مفتوح", "Expanded") : model.text("مقفول", "Collapsed"))
    }
}

/// A picture of a page can show what its folds hold.
private struct ShowsFoldsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var showsFolds: Bool { get { self[ShowsFoldsKey.self] } set { self[ShowsFoldsKey.self] = newValue } } }

/// How something is doing, in a word or two.
struct StatusPill: View {
    let text: String
    let color: Color
    init(_ text: String, _ color: Color) { self.text = text; self.color = color }
    var body: some View {
        Text(text).font(.caption.weight(.medium)).foregroundStyle(color).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 3).background(color.opacity(0.15), in: Capsule())
    }
}

struct WorkshopCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Workshop.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.09)))
    }
}

struct WorkshopPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.callout.weight(.semibold))
            .padding(.horizontal, 13).padding(.vertical, 8)
            .background(Workshop.yellow.opacity(configuration.isPressed ? 0.72 : 1), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(.black.opacity(0.86))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Color.primary : .clear, lineWidth: 2).padding(-3))
            .opacity(enabled ? 1 : 0.5)
    }
}

struct WorkerAvatar: View {
    let id: String
    let size: CGFloat
    var body: some View {
        Image(systemName: id == AppModel.preview ? "hammer.fill" : "sparkle.magnifyingglass")
            .font(.system(size: size * 0.43, weight: .semibold))
            .frame(width: size, height: size)
            .background(Workshop.yellow.opacity(0.20), in: Circle())
            .accessibilityHidden(true)
    }
}

struct HazardStripe: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.8)))
            for x in stride(from: -12.0, through: size.width + 24, by: 30) {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x, y: 0)); stripe.addLine(to: CGPoint(x: x + 18, y: 0))
                stripe.addLine(to: CGPoint(x: x + 6, y: size.height)); stripe.addLine(to: CGPoint(x: x - 12, y: size.height))
                stripe.closeSubpath(); context.fill(stripe, with: .color(Workshop.yellow))
            }
        }.frame(height: 6).accessibilityHidden(true)
    }
}
