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
    @State private var page: AppPage? = .home
    @FocusState private var sidebarFocus: AppSection?
    private var current: AppPage { page ?? .home }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    HStack(spacing: 9) {
                        Image(systemName: "hammer.fill").foregroundStyle(Workshop.yellow).accessibilityHidden(true)
                        Text(model.text("الفواعلي", "Fawaly")).font(Workshop.heading(26, ar: model.arabic))
                    }
                    Spacer()
                    Button(model.arabic ? "EN" : "عربي") { model.setArabic(!model.arabic) }.buttonStyle(.plain).accessibilityLabel(model.arabic ? "English" : "العربية")
                    Button { Task { await model.refreshTeamActivity(force: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).accessibilityLabel(model.text("تحديث النشاط", "Refresh activity"))
                }.padding(.horizontal, 24).padding(.top, 12)
                HazardStripe()
            }.background(.bar)
            HealthAlertBanner()
            HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    WorkshopGlyph(page: .rules, size: 36, active: false)
                        .padding(7).background(Workshop.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading) {
                        Text(model.text("الكبير يراجع", "The primary reviews")).font(Workshop.heading(19, ar: model.arabic))
                        Text(model.text("والفواعلي ينفّذوا", "Fawaly executes")).font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 14).padding(.top, 18)
                ScrollViewReader { sidebar in
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(AppSection.allCases) { item in
                            let selected = current.section == item, waiting = item == .home ? model.needs.count : 0
                            Button { if !selected { page = item.pages[0] } } label: {
                                HStack(spacing: 11) {
                                    WorkshopGlyph(page: item.pages[0], size: 27, active: selected)
                                    Text(item.title(model.arabic)).font(.callout.weight(selected ? .semibold : .regular))
                                    Spacer(minLength: 0)
                                    if waiting > 0 { Text("\(waiting)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Workshop.warning).padding(.horizontal, 7).padding(.vertical, 1).background(Workshop.yellow.opacity(0.25), in: Capsule()) }
                                }.padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? Workshop.yellow.opacity(0.23) : .clear, in: RoundedRectangle(cornerRadius: 12))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).focused($sidebarFocus, equals: item).id(item)
                                .accessibilityLabel(item.title(model.arabic) + (waiting > 0 ? model.text("، \(waiting) محتاجك", ", \(waiting) need you") : "")).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(.horizontal, 10)
                }
                .onChange(of: sidebarFocus) { _, focused in
                    if let focused { sidebar.scrollTo(focused, anchor: .center) }
                }
                }
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "mug.fill").foregroundStyle(Workshop.yellow).font(.title2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.text("القهوة علينا. الشغل عليهم.", "Coffee’s on us. Work’s on them.")).font(.caption.weight(.semibold))
                        Text(model.text("مفاتيحك على الماك. المهام للخدمات اللي تختارها.", "Keys on your Mac. Tasks go to your chosen services.")).font(.caption2).foregroundStyle(.secondary)
                    }
                }.padding(18)
            }
            .frame(width: 220).frame(maxHeight: .infinity).background(.bar)
            // Each side is read to its end, not line by line across both.
            .accessibilityElement(children: .contain)
                Divider()
                VStack(spacing: 0) {
                    if current.section.pages.count > 1 { tabs }
                    if page == .advisor {
                        AdvisorPage()
                    } else if page == .rules {
                        DelegationRulesPage(header: header(.rules))
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                header(page ?? .home)
                                switch page ?? .home {
                                case .worklog: TasksLedger()
                                case .connection: PrimaryConnectionPage { page = $0 }
                                case .rules: EmptyView()
                                case .hires: WorkerModelsPage()
                                case .contest: ComparisonPage()
                                case .contractors: services
                                case .skills: SkillsPage(activity: model.skillActivity)
                                case .daily: DeveloperDailyPage(daily: model.daily)
                                case .settings: settings
                                case .usage: UsagePage()
                                case .home, .advisor: HomePage { page = $0 }
                                }
                            }.padding(28)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .accessibilityElement(children: .contain)
            }
        }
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
        .tint(Workshop.actionInk)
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
            Text(model.text("نسخة \(model.offeredUpdate ?? "") نزلت، وهتاخد مكان النسخة اللي عندك. إعداداتك ومفاتيحك هتفضل زي ما هي.", "Version \(model.offeredUpdate ?? "") is available and takes the place of the one you have. Your settings and keys stay."))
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

    private func header(_ section: AppPage) -> some View {
        let subtitle: String
        switch section {
        case .home: subtitle = model.text("جهّز فريقك وتابع شغله، وكمّل محادثتك مع الأجنت الأساسي.", "Set up your team, follow its work, and keep chatting with your primary agent.")
        case .worklog: subtitle = model.text("نتائج المهام المحفوظة في الورشة دي.", "Task results saved in this workshop.")
        case .contractors: subtitle = model.text("حساباتك والمساعدون المرتبطون. أضف خدمة وعيّن دورها في الفريق.", "Your connected accounts and assistants. Add a service and assign its team role.")
        case .connection: subtitle = model.text("اربط الأساسي بفريقك وافتح محادثتك المعتادة.", "Connect your primary to the team and open your usual chat.")
        case .rules: subtitle = model.text("خلّي فريقك يعرف إمتى يستشير ومين يبدأ كل نوع شغل.", "Decide when to consult and who takes each type of task.")
        case .hires: subtitle = model.text("افحص بيانات الموديلات الرسمية المحفوظة محليًا.", "Inspect locally cached official model data.")
        case .skills: subtitle = model.text("سكيلز وذاكرة مشروع وقوالب تعليمات، مع الكريدت وفحص التداخل قبل التثبيت.", "Project skills, memory and instruction templates, with credit and overlap checks before installation.")
        case .daily: subtitle = model.text("جديد أدوات البرمجة والوكلاء، من المصدر إلى خطوة تقدر تجربها.", "Fresh tools and agent news. Original sources, practical next steps.")
        case .contest: subtitle = model.text("نفس المهمة في نسختين منفصلتين، والمراجعة قبل اختيار النتيجة.", "The same task in separate snapshots, reviewed before choosing a result.")
        case .usage: subtitle = model.text("أعداد المهام والاستشارات المحفوظة على الماك.", "Counts of tasks and consultations saved on this Mac.")
        case .settings: subtitle = model.text("اللغة وتخزين الورشة.", "Workshop language and storage.")
        default: subtitle = ""
        }
        return SectionHeader(title: section == .home ? model.text("وكيلك يخطّط. الفواعلي تنفّذ.", "Your agent plans. Fawaly executes.") : section.title(model.arabic), subtitle: subtitle, ar: model.arabic, page: section)
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(current.section.pages) { item in
                    Button { page = item } label: {
                        Text(item.title(model.arabic)).font(.callout.weight(current == item ? .semibold : .regular)).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(current == item ? Workshop.yellow.opacity(0.23) : .clear, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(current == item ? .isSelected : [])
                }
            }.padding(.horizontal, 24).padding(.vertical, 9)
        }.background(.bar).overlay(alignment: .bottom) { Divider() }
    }

    private var services: some View {
        VStack(alignment: .leading, spacing: 14) {
            EngineServicesCard()
            WorkshopCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label(model.text("خدمة نصية للاستشارات اليدوية", "Text service for consultations you start yourself"), systemImage: "text.bubble")
                    if let endpoint = model.state.provider {
                        Text(endpoint.model + " · " + endpoint.url.absoluteString).textSelection(.enabled)
                        Text(model.text("لو الخدمة بتطلب مفتاح، دخّله تاني بعد ما تعيد فتح التطبيق.", "If the service requires a key, re-enter it after reopening the app."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(model.text("إعداد خدمة نصية…", "Configure text service…")) { model.showProviderSheet = true }
                            .buttonStyle(WorkshopPrimaryButtonStyle())
                        if model.state.provider != nil {
                            Button(model.text("افصل الخدمة", "Disconnect"), role: .destructive) {
                                do { try model.disconnect() } catch { model.report(error) }
                            }
                        }
                    }.disabled(!model.loaded || model.busy)
                }
            }
        }
    }

    private var settings: some View { WorkshopSettingsPage() }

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
