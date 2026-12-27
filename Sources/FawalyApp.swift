import SwiftUI
import CoreText

@main
enum FawalyEntry {
    @MainActor
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let command = arguments.first, ["mcp", "work", "hook", "status", "codex-login", "allow-workspace", "deny-workspace", "--help"].contains(command) {
            let code = await EngineCLI.run(arguments)
            exit(code)
        }
        FawalyApp.main()
    }
}

struct FawalyApp: App {
    @NSApplicationDelegateAdaptor(WorkshopLifecycle.self) private var lifecycle
    @StateObject private var model: AppModel

    init() {
        // Verification launches opt into a separate store; production always uses its existing store.
        var root = Paths.rebuiltRoot()
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FAWALY_VERIFICATION_ROOT"], path.hasPrefix("/") {
            root = URL(fileURLWithPath: path, isDirectory: true)
        } else if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-test-host-" + UUID().uuidString)
        }
        #endif
        _model = StateObject(wrappedValue: AppModel(root: root))
        if let font = Bundle.main.url(forResource: "Lalezar-Regular", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
        }
    }

    var body: some Scene {
        Window(model.arabic ? "الفواعلي" : "Sudo Interns", id: "workshop") {
            WorkshopWindow()
                .environmentObject(model)
                .frame(minWidth: 830, minHeight: 620)
                .navigationTitle(model.arabic ? "الفواعلي" : WorkshopCopy.englishName)
        }
        .defaultSize(width: 1060, height: 760)
        .commands { WorkshopWindowCommands(model: model) }
        MenuBarExtra(model.arabic ? "الفواعلي" : "Sudo Interns", systemImage: "hammer.fill") {
            WorkshopMenu().environmentObject(model)
        }

    }
}

struct WorkshopWindow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var phase
    @State private var page = AppPage.home

    var body: some View {
        WorkshopLayout(page: $page)
        .task {
            WorkshopLifecycle.model = model
            WorkshopLifecycle.showWorkshop = { openWindow(id: "workshop") }
            model.startMonitoring()
        }
        .onChange(of: phase) { _, now in if now == .active { Task { await model.watchTeam(after: 60) } } }
        .onChange(of: model.requestedPage) { _, requested in
            if let requested { page = requested; model.requestedPage = nil }
        }
        .confirmationDialog(model.text("إنهاء الفواعلي؟", "Quit Fawaly?"), isPresented: $model.confirmQuit) {
            Button(model.text("إنهاء وإيقاف المهام التابعة للتطبيق", "Quit and stop app-owned work"), role: .destructive) { WorkshopLifecycle.allowQuitOnce = true; NSApp.terminate(nil) }
            Button(model.text("إلغاء", "Cancel"), role: .cancel) {}
        } message: {
            Text(model.text("فيه شغل لسه شغّال. المهام التابعة للواجهة هتتوقف وقد تترك تعديلات جزئية تحتاج مراجعة. مهام MCP في برنامج الأساسي منفصلة.", "Work is still active. App-owned work will stop and may leave partial edits to review. MCP jobs in your primary client run separately."))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in LoginProcess.cancelAll(); WorkerProcess.cancelAll() }
        .preferredColorScheme(model.state.preferences?.appearance == "light" ? .light : model.state.preferences?.appearance == "dark" ? .dark : nil)
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .sheet(isPresented: $model.showOnboarding, onDismiss: { Task { await model.offerSetupCheck() } }) { OnboardingView(setup: model.setup) }
        .sheet(isPresented: $model.showSetupCheck, onDismiss: model.postponeAdvice) { SetupCheckView(setup: model.setup) { page = $0 } }
        .sheet(isPresented: $model.showProviderSheet) { ProviderSheet() }
        .alert(model.text("فيه نسخة جديدة من الفواعلي", "A new version of Sudo Interns is out"), isPresented: Binding(
            get: { model.offeredUpdate != nil },
            set: { if !$0 { model.offeredUpdate = nil } }
        )) {
            Button(model.text("حدّث دلوقتي", "Update now")) { model.startUpdate() }
            Button(model.text("بعدين", "Later"), role: .cancel) { model.offeredUpdate = nil }
        } message: {
            Text(model.text("نسخة \(model.offeredUpdate ?? "") نزلت، وهتاخد مكان النسخة اللي عندك. إعداداتك ومفاتيحك هتفضل زي ما هي. لما التنزيل يخلص، الفواعلي هيقفل ويفتح لوحده.", "Version \(model.offeredUpdate ?? "") is available and takes the place of the one you have. Your settings and keys stay. Once it is downloaded, Sudo Interns closes and opens again by itself."))
        }
        .alert(model.text("الفواعلي", "Fawaly"), isPresented: Binding(
            get: { model.problem != nil },
            set: { if !$0 { model.problem = nil } }
        )) {
            Button(model.text("تمام", "OK"), role: .cancel) { model.problem = nil }
        } message: {
            Text(model.problem ?? "")
        }
    }
}

/// The sidebar and the page beside it.
struct WorkshopLayout: View {
    @EnvironmentObject private var model: AppModel
    @Binding var page: AppPage
    @FocusState private var sidebarFocus: AppSection?

    var body: some View {
        VStack(spacing: 0) {
            HazardStripe()
            HealthAlertBanner()
            HStack(spacing: 0) {
                sidebar.frame(width: 210).frame(maxHeight: .infinity).background(.bar)
                    // Each side is read to its end, not line by line across both.
                    .accessibilityElement(children: .contain)
                Divider()
                VStack(spacing: 0) {
                    PageHeader(page: page) { page = $0 }
                    Divider()
                    ScrollView {
                        content.frame(maxWidth: 860, alignment: .topLeading).padding(28).frame(maxWidth: .infinity)
                    }.id(page)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .accessibilityElement(children: .contain)
            }
        }
        .environment(\.layoutDirection, model.arabic ? .rightToLeft : .leftToRight)
        .tint(Workshop.actionInk)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .home: HomePage { page = $0 }
        case .connection: PrimaryConnectionPage { page = $0 }
        case .contractors: EngineServicesCard()
        case .rules: DelegationRulesPage { page = $0 }
        case .worklog: TasksLedger()
        case .advisor: AdvisorPage()
        case .usage: UsagePage()
        case .skills: SkillsPage(activity: model.skillActivity)
        case .contest: ComparisonPage()
        case .daily: DeveloperDailyPage(daily: model.daily)
        case .settings: WorkshopSettingsPage()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 9) {
                Image(systemName: "hammer.fill").foregroundStyle(Workshop.yellow).accessibilityHidden(true)
                Text(model.text("الفواعلي", "Fawaly")).font(Workshop.heading(24, ar: model.arabic))
            }.padding(.horizontal, 20).padding(.top, 18)
            ScrollViewReader { sidebar in
                ScrollView {
                    VStack(spacing: 4) { ForEach(AppSection.allCases) { place($0) } }.padding(.horizontal, 10)
                }
                .onChange(of: sidebarFocus) { _, focused in
                    if let focused { sidebar.scrollTo(focused, anchor: .center) }
                }
            }
            crewAtWork.padding(.horizontal, 20).padding(.bottom, 18)
        }
    }

    private func place(_ item: AppSection) -> some View {
        let selected = page.section == item, waiting = item == .home ? model.needs.count : 0
        return Button { if !selected { page = item.pages[0] } } label: {
            HStack(spacing: 11) {
                WorkshopGlyph(page: item.pages[0], size: 24, active: selected)
                Text(item.title(model.arabic)).font(.body.weight(selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if waiting > 0 { Text("\(waiting)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Workshop.warning).padding(.horizontal, 7).padding(.vertical, 1).background(Workshop.yellow.opacity(0.25), in: Capsule()) }
            }.padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Workshop.yellow.opacity(0.23) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).focused($sidebarFocus, equals: item).id(item)
            .accessibilityLabel(item.title(model.arabic) + (waiting > 0 ? model.text("، \(waiting) محتاجك", ", \(waiting) need you") : "")).accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Seen from every page, so nobody has to go back to know whether work is moving.
    private var crewAtWork: some View {
        let working = model.activeWorkCount
        return Button { page = working > 0 ? .worklog : .home } label: {
            HStack(spacing: 8) {
                Circle().fill(working > 0 ? Workshop.info : Workshop.quiet.opacity(0.5)).frame(width: 8, height: 8)
                Text(working > 0 ? model.text("شغّال دلوقتي: \(working)", "Working now: \(working)") : model.text("مفيش شغل دلوقتي", "No work right now"))
                    .font(.callout).foregroundStyle(Workshop.quiet).monospacedDigit()
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct ProviderSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = ""
    @State private var modelID = ""
    @State private var key = ""
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.text("خدمة نصية متوافقة", "Compatible text service")).font(.headline)
            TextField("HTTPS …/chat/completions", text: $endpoint).textFieldStyle(.roundedBorder).accessibilityLabel(model.text("رابط الخدمة", "Service address"))
            WorkshopField(model.text("معرّف الموديل", "Model ID"), text: $modelID).textFieldStyle(.roundedBorder)
            SecureField(model.text("مفتاح اختياري للجلسة دي", "Optional key for this session"), text: $key)
                .accessibilityLabel(model.text("مفتاح اختياري للجلسة دي", "Optional key for this session"))
                .textFieldStyle(.roundedBorder)
            Text(model.text("حفظ الإعدادات مش بيبعت طلب. مفتاح الوصول بيختفي عند إغلاق التطبيق.", "Saving does not send a request. The access key is discarded when the app closes."))
                .font(.caption).foregroundStyle(.secondary)
            if let issue { Text(issue).foregroundStyle(Workshop.danger) }
            HStack {
                Button(model.text("إلغاء", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(model.text("حفظ", "Save")) {
                    do {
                        try model.configure(EndpointSettings(endpoint: endpoint, model: modelID), key: key)
                        dismiss()
                    } catch { issue = WorkshopCopy.problem(error, arabic: model.arabic) }
                }.buttonStyle(WorkshopPrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(model.busy)
            }
        }.padding(24).frame(width: 510)
            .onAppear {
                endpoint = model.state.provider?.url.absoluteString ?? ""
                modelID = model.state.provider?.model ?? ""
            }
    }
}
