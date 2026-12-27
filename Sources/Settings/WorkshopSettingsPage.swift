import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WorkshopSettingsPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var dialogOpen = false
    @State private var requestingNotifications = false
    @State private var sendingTestNotification = false
    @State private var notificationFeedback: String?
    @State private var pendingBackup: PreferencesBackup?
    @State private var feedback: String?
    @State private var catalog: SignedCatalog?
    @State private var launchAtLogin = WorkshopLoginItem.enabled
    @State private var showLicenses = false
    @State private var problemReport: ProblemReport?
    @State private var showRemoval = false
    private var preferences: WorkshopPreferences { model.state.preferences ?? WorkshopPreferences() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkshopCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.text("الشكل واللغة", "Language and appearance")).font(.headline)
                    Picker(model.text("اللغة", "Language"), selection: Binding(get: { model.arabic }, set: model.setArabic)) {
                        ForEach([true, false].segments(arabic: model.arabic), id: \.self) { Text($0 ? "العربية" : "English").tag($0) }
                    }.pickerStyle(.segmented)
                    Picker(model.text("المظهر", "Appearance"), selection: Binding(get: { preferences.appearance ?? "system" }, set: { value in save { $0.appearance = value == "system" ? nil : value } })) {
                        ForEach(["system", "light", "dark"].segments(arabic: model.arabic), id: \.self) {
                            Text($0 == "system" ? model.text("زي النظام", "System") : $0 == "light" ? model.text("فاتح", "Light") : model.text("داكن", "Dark")).tag($0)
                        }
                    }.pickerStyle(.segmented)
                }
            }
            WorkshopCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.text("التنبيهات والشغل في الخلفية", "Notifications and background work")).font(.headline)
                    Toggle(model.text("نبّهني لما مهمة تخلص", "Notify me when a task finishes"), isOn: Binding(get: { preferences.notifications }, set: setNotifications))
                        .disabled(requestingNotifications || sendingTestNotification)
                    if preferences.notifications {
                        HStack {
                            Button(model.text("جرّب تنبيه", "Send test notification")) { testNotification() }
                                .disabled(sendingTestNotification)
                            if sendingTestNotification { WorkshopSpinner(name: model.text("بنبعت التنبيه", "Sending the notification")) }
                        }
                    }
                    if let notificationFeedback { Text(notificationFeedback).font(.caption).foregroundStyle(.secondary) }
                    Toggle(model.text("راجع تسجيل الدخول كل صباح", "Check saved sign-ins each morning"), isOn: Binding(get: { preferences.morningCheck }, set: { value in save { $0.morningCheck = value } }))
                    if preferences.morningCheck {
                        Picker(model.text("الساعة", "Time"), selection: Binding(get: { preferences.morningHour }, set: { value in save { $0.morningHour = value } })) {
                            ForEach(0..<24) { hour in Text(String(format: "%02d:00", hour)).tag(hour) }
                        }
                    }
                    Toggle(model.text("خلّي الماك صاحي وهو في الشاحن لحد ما الشغل الطويل يخلص", "Keep my Mac awake on power until long work is finished"), isOn: Binding(get: { preferences.keepAwake ?? true }, set: { value in save { $0.keepAwake = value } }))
                    Toggle(model.text("افتح الفواعلي مع تسجيل الدخول للماك", "Open Fawaly when I log in to my Mac"), isOn: Binding(get: { launchAtLogin }, set: { enabled in
                        do { try WorkshopLoginItem.setEnabled(enabled); launchAtLogin = WorkshopLoginItem.enabled } catch { model.report(error) }
                    }))
                    if WorkshopLoginItem.needsApproval {
                        Button(model.text("وافق من إعدادات تسجيل الدخول", "Approve in Login Items settings")) { WorkshopLoginItem.openSettings() }
                    }
                    Text(model.text("تقدر تقفل النافذة والفواعلي يفضل شغّال من شريط القوائم. إنهاء التطبيق بيوقف الفحص والتنبيهات.", "You can close the window and Fawaly keeps running in the menu bar. Quitting the app stops checks and notifications.")).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
            WorkshopCard { WorkshopUpdatesView(updates: model.updates, arabic: model.arabic) }
            WorkshopFold(title: model.text("نسخة احتياطية ومزامنة", "Backup and sync"), detail: model.text("انقل إعداداتك لماك تاني.", "Take your preferences to another Mac."), icon: "arrow.triangle.2.circlepath") {
                PreferencesSyncView(sync: model.preferencesSync)
                Divider()
                Text(model.text("نسخة في ملف", "A copy in a file")).font(.headline)
                Text(model.text("احفظ اللغة والقواعد وموعد الفحص في ملف. تقدر تحفظه في iCloud Drive وتنقله لماك تاني. الحسابات والمفاتيح وإذن التنبيهات وملفات المشاريع وسجل الشغل بيفضلوا على الماك ده.", "Save language, delegation rules and check time in a file. Save it in iCloud Drive to carry it to another Mac. Accounts, keys, notification permission, project files and history stay on this Mac.")).font(.callout)
                HStack {
                    Button(model.text("تصدير الإعدادات…", "Export preferences…")) { exportPreferences() }
                    Button(model.text("استيراد نسخة…", "Import backup…")) { importPreferences() }
                }.disabled(dialogOpen || model.busy)
                if let feedback { Label(feedback, systemImage: "info.circle").font(.caption) }
            }
            WorkshopFold(title: model.text("مساعدة", "Help"), detail: model.text("فحص النظام، والبلاغات، والموقع.", "The system check, reports and the website."), icon: "questionmark.circle") {
                HStack {
                    ReadinessButton()
                    Button(model.text("بلّغ عن مشكلة…", "Report a problem…")) { problemReport = model.problemReport() }
                }
                Link(model.text("موقع الفواعلي وتنزيل الماك", "Fawaly website & Mac download"), destination: URL(string: "https://daxow.com/fawaly")!)
                Link(model.text("سياسة الخصوصية الأصلية", "Original privacy policy"), destination: URL(string: "https://daxow.com/fawaly/privacy")!)
            }
            WorkshopFold(title: model.text("متقدّم", "Advanced"), detail: model.text("الملفات، وفحص الحسابات، وتفاصيل الربط، وشيل التطبيق.", "Files, account checks, connection details and removing the app."), icon: "wrench.and.screwdriver") {
                Text(model.text("الملفات", "Files")).font(.headline)
                Text(model.text("الشغل وسجله محفوظين محليًا. عند تنفيذ مهمة، السياق والملفات اللي سمحت بيها ممكن تتبعت لمزوّد المساعد المختار.", "Work and history are saved locally. During a task, authorized context and files may be sent to the selected assistant’s provider.")).font(.caption).foregroundStyle(Workshop.quiet).fixedSize(horizontal: false, vertical: true)
                Text(model.dataDirectory.path).font(.caption.monospaced()).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                HStack {
                    Button(model.text("افتح ملفات الورشة", "Open workshop files")) { NSWorkspace.shared.open(model.dataDirectory) }
                    Button(model.text("إعادة قراءة السجل", "Reload saved data")) { model.load() }
                }
                Divider()
                Text(model.text("الحسابات", "Accounts")).font(.headline)
                HStack {
                    Button(model.text("راجع الحسابات دلوقتي", "Check accounts now")) { Task { await model.checkAccountsNow() } }
                        .disabled(model.checkingAccounts || model.showOnboarding || model.teamJobs.contains(where: { $0.status == "running" }))
                    if model.checkingAccounts { WorkshopSpinner(name: model.text("بنراجع الحسابات", "Checking accounts")) }
                }
                if let summary = model.accountCheckSummary { Text(summary).font(.caption) }
                Divider()
                Text(model.text("تفاصيل الربط", "Connection details")).font(.headline)
                Text(model.text("الأساسي بيكلّم الفريق عن طريق MCP، والربط محفوظ من الإعداد.", "Your primary reaches the team through MCP, and setup saved the connection.")).font(.caption).foregroundStyle(Workshop.quiet)
                Text("status · roster_get · delegate · delegate_batch · delegate_long · long_work · consult · consult_decide · review · stop").font(.caption.monospaced()).textSelection(.enabled).environment(\.layoutDirection, .leftToRight)
                Divider()
                Text(model.text("كتالوج الخدمات", "Provider catalog")).font(.headline)
                if let catalog {
                    Text(model.text("نسخة موقّعة بتاريخ ", "Signed snapshot dated ") + String(catalog.publishedAt.prefix(10))).font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup(model.text("المقاولون في الكتالوج: \(catalog.providers.count)", "Providers in the catalog: \(catalog.providers.count)")) {
                        ForEach(catalog.providers) { entry in
                            HStack {
                                Text(entry.name).font(.callout)
                                Spacer()
                                if let docs = entry.docsURL { Link(model.text("دليل الخدمة", "Provider guide"), destination: docs) }
                            }.padding(.vertical, 3)
                        }
                    }
                }
                Text(model.text("التحديث لازم يكون موقّعًا من ناشر الفواعلي. الكتالوج مرجع للخدمات؛ ربط الحسابات بيتم من صفحة الحسابات.", "Updates must carry the Fawaly publisher’s signature. The catalog is a provider reference; accounts connect on the Accounts page.")).font(.caption).foregroundStyle(.secondary)
                Button(model.text("استيراد كتالوج موقّع…", "Import signed catalog…")) { importCatalog() }.disabled(dialogOpen)
                Divider()
                Button(model.text("شيل التطبيق من الماك…", "Remove the app from this Mac…")) { showRemoval = true }.disabled(model.busy || model.movingApp)
            }
            WorkshopFold(title: model.text("عن الفواعلي", "About Fawaly"), detail: model.text("صاحب الفكرة والاسم، والتراخيص.", "Who had the idea and the name, and the licences."), icon: "heart.text.square") {
                Text(model.text("الفكرة والاسم — شكر خاص", "Original idea & name — special thanks")).font(.headline)
                Text(model.text("أحمد نجدي — Ahmed Nagdy", "Ahmed Nagdy — أحمد نجدي")).font(.title3.weight(.semibold))
                Text(model.text("أحمد نجدي هو صاحب الفكرة الأساسية للمشروع واسم «الفواعلي». أخذنا الفكرة وطوّرناها وأضفنا عليها لتصبح تطبيقًا أصليًا للماك. كل الشكر والتقدير له على الفكرة والاسم.", "Ahmed Nagdy created the original idea and the Arabic name «الفواعلي». We developed and expanded the idea into a native Mac app. Our thanks and appreciation for the idea and name."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Link(model.text("موقع أحمد نجدي", "Ahmed Nagdy’s website"), destination: URL(string: "https://nagdy.me/")!)
                Text(model.text("التطوير وإعادة البناء: Daxow والمساهمون.", "Development and reconstruction: Daxow and contributors.")).font(.caption).foregroundStyle(.secondary)
                Divider()
                Text(model.text("النسخة الرسمية مجانية وهتفضل مجانية. اشتراكات واستخدام خدمات الذكاء الاصطناعي منفصلة.", "The official app is free and will remain free. AI service subscriptions and usage are separate.")).font(.caption)
                Link(model.text("الكود المصدر — AGPL-3.0-or-later", "Source code — AGPL-3.0-or-later"), destination: URL(string: "https://github.com/daxowapp/fawaly")!)
                Button(model.text("اقرأ تراخيص البرامج", "Read software licenses")) { showLicenses = true }
            }
        }
        .onAppear { do { catalog = try SignedCatalog.load(root: model.dataDirectory) } catch { model.report(error) } }
        .sheet(isPresented: $showLicenses) { WorkshopLicenses(arabic: model.arabic) }
        .sheet(isPresented: $showRemoval) { AppRemovalView() }
        .sheet(isPresented: Binding(get: { problemReport != nil }, set: { if !$0 { problemReport = nil } })) {
            if let problemReport { ProblemReportView(report: problemReport) }
        }
        .confirmationDialog(model.text("استيراد الإعدادات؟", "Import these preferences?"), isPresented: Binding(get: { pendingBackup != nil }, set: { if !$0 { pendingBackup = nil } })) {
            Button(model.text("استيراد", "Import")) {
                guard let backup = pendingBackup else { return }
                do { try model.importPreferences(backup); feedback = model.text("اتسترجعت الإعدادات.", "Preferences restored.") } catch { model.report(error) }
                pendingBackup = nil
            }
            Button(model.text("إلغاء", "Cancel"), role: .cancel) { pendingBackup = nil }
        } message: {
            Text(model.text("هتتغيّر اللغة وسياسة المستشار وترتيب الفواعليه المرتبطين حاليًا وموديلات المساعدين وموعد الفحص. راجع النسخة قبل التأكيد.", "This changes language, advisor policy, the order of currently assigned workers, assistant models, and check time."))
        }
    }
    private func save(_ update: (inout WorkshopPreferences) -> Void) {
        var value = preferences; update(&value)
        do { try model.savePreferences(value) } catch { model.report(error) }
    }
    private func setNotifications(_ enabled: Bool) {
        notificationFeedback = nil
        if !enabled { save { $0.notifications = false }; return }
        requestingNotifications = true
        Task {
            defer { requestingNotifications = false }
            do {
                let granted = try await WorkshopNotifications.authorize()
                save { $0.notifications = granted }
                if !granted { notificationFeedback = model.text("تقدر تسمح بالتنبيهات من إعدادات النظام.", "You can allow notifications in System Settings.") }
            } catch { model.report(error) }
        }
    }
    private func testNotification() {
        sendingTestNotification = true
        notificationFeedback = nil
        Task {
            defer { sendingTestNotification = false }
            do {
                let delivered = try await WorkshopNotifications.sendTest(arabic: model.arabic)
                notificationFeedback = delivered
                    ? model.text("الماك أكّد وصول التنبيه. وضع التركيز ممكن يخفي البانر.", "macOS confirmed delivery. Focus settings may hide the banner.")
                    : model.text("اترسل الطلب لكن الماك لسه ما أكّدش وصوله. راجع التنبيهات ووضع التركيز في إعدادات النظام.", "Request sent, but macOS has not confirmed delivery. Check Notifications and Focus in System Settings.")
            } catch { model.report(error) }
        }
    }
    private func exportPreferences() {
        dialogOpen = true
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "Fawaly-preferences.json"
        panel.presentInWorkshop { result in
            dialogOpen = false
            guard result == .OK, let file = panel.url else { return }
            do { try PreferencesBackup(state: model.state).write(to: file); feedback = model.text("اتحفظت نسخة الإعدادات.", "Preferences backed up.") } catch { model.report(error) }
        }
    }
    private func importPreferences() {
        dialogOpen = true
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.presentInWorkshop { result in
            dialogOpen = false
            guard result == .OK, let file = panel.url else { return }
            do { pendingBackup = try PreferencesBackup.read(file) } catch { model.report(error) }
        }
    }
    private func importCatalog() {
        dialogOpen = true
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.presentInWorkshop { result in
            dialogOpen = false
            guard result == .OK, let file = panel.url else { return }
            do { catalog = try SignedCatalog.importFile(file, root: model.dataDirectory); feedback = model.text("الكتالوج الموقّع اتحفظ.", "Signed catalog imported.") } catch { model.report(error) }
        }
    }
}
