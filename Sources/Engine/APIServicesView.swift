import SwiftUI
import Darwin

struct APIServicesView: View {
    @EnvironmentObject private var model: AppModel
    let configured: Set<EngineAgent>
    let configure: (EngineAgent) -> Void
    var body: some View {
        WorkshopCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.text("أضف مساعدًا", "Add an assistant")).font(.headline)
                Text(model.text("اربط مفتاح خدمتك أو موديل شغّال على الماك، وبعدها عيّنه مستشار أو فواعلي. المفتاح في Keychain، ومفيش تحويل مدفوع تلقائي لو خدمة وقفت.", "Connect your service key or a model running on this Mac, then assign it as advisor or worker. Keys stay in Keychain. A failure never triggers automatic paid fallback.")).font(.caption).foregroundStyle(.secondary)
                ForEach(EngineAgent.allCases.filter { !$0.isNative && !configured.contains($0) }, id: \.self) { agent in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(agent.label).font(.callout.weight(.semibold))
                            ServiceAccessLinks(agent: agent, arabic: model.arabic, endpoint: APIAssistant.preset(agent).endpoint)
                        }
                        Spacer()
                        Button(model.text("إضافة…", "Add…")) { configure(agent) }.disabled(model.busy || model.setup.busy).accessibilityLabel(model.text("إضافة \(agent.label)", "Add \(agent.label)"))
                    }
                }
            }
        }
    }
}

struct APIServiceEditor: View {
    let agent: EngineAgent
    let root: URL
    let arabic: Bool
    /// Opened to move from pay per use to the subscription.
    var toPlan = false
    let changed: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var endpoint = ""
    @State private var model = ""
    @State private var key = ""
    /// The sheet is opened to give a key. A pasted one must not land in the model field.
    @FocusState private var typingKey: Bool
    @State private var format = APIAssistant.Format.openAI
    @State private var byPlan = false
    @State private var limitText = ""
    @State private var roundsText = "12"
    @State private var replyText = String(APIAssistant.defaultOutputTokens)
    @State private var enabled = true
    @State private var hasSavedKey = false
    @State private var working = false
    @State private var issue: String?
    @State private var note: String?
    @State private var operation: Task<Void, Never>?
    @State private var saved: APIAssistant?
    @State private var availableModels: [String] = []
    /// A plan's models are chosen from a list. Another name is written.
    @State private var writesModel = false
    /// Not a valid identifier, so no model can have it.
    private static let other = "…"
    private var planModels: [String] { byPlan ? APIAssistant.plan(agent)?.models ?? [] : [] }
    @State private var modelSearch = ""
    @State private var authorizedKey = false
    @State private var signInFeedback: String?
    private var displayedModels: [String] {
        let matches = availableModels.filter { modelSearch.isEmpty || $0.localizedCaseInsensitiveContains(modelSearch) }
        return Array(Set(matches + (model.isEmpty ? [] : [model]))).sorted()
    }
    private var localSettingsOnly: Bool {
        guard let saved else { return false }
        return key.isEmpty && URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) == saved.endpoint && model.trimmingCharacters(in: .whitespacesAndNewlines) == saved.model && format == saved.format && byPlan == saved.usesPlan
    }
    private func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
    private var planNote: String {
        agent == .zai
            ? text("الشغل بيتحسب على GLM Coding Plan، وبيتنفّذ من خلال Claude Code لأنه من الأدوات اللي الاشتراك بيدعمها. هات المفتاح من صفحة اشتراكك.", "Work counts against your GLM Coding Plan and runs through Claude Code, a tool the plan supports. Use the key from your plan page.")
            : text("الشغل بيتحسب على اشتراك MiniMax، وبيتنفّذ من خلال Claude Code. استخدم مفتاح الاشتراك، مش مفتاح API العادي.", "Work counts against your MiniMax plan and runs through Claude Code. Use the plan key, not a pay-as-you-go API key.")
    }
    /// The saved key is for paying per use, and the plan has a key of its own.
    private var needsPlanKey: Bool { byPlan && saved.map { !$0.usesPlan } == true }
    private var keyPlaceholder: String {
        if hasSavedKey, saved?.usesPlan == byPlan { return text("مفتاح جديد اختياري؛ المحفوظ يفضل في Keychain", "Optional replacement key; saved key stays in Keychain") }
        if byPlan { return text("مفتاح الاشتراك", "Subscription key") }
        if [.zai, .minimax, .deepseek, .geminiAPI, .openrouter].contains(agent) { return text("مفتاح خدمة API", "API key") }
        return text("مفتاح الخدمة؛ اختياري للسيرفر المحلي", "Service key; optional for a local server")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
          ScrollView {
           VStack(alignment: .leading, spacing: 14) {
            Text(agent.label).font(.title2.weight(.semibold))
            if APIAssistant.plan(agent) != nil {
                Picker(text("الحساب والدفع", "How you pay"), selection: $byPlan) {
                    ForEach([true, false].segments(arabic: arabic), id: \.self) { plan in
                        Text(plan ? text("اشتراكي", "My subscription") : text("الدفع حسب الاستخدام", "Pay per use")).tag(plan)
                    }
                }.pickerStyle(.segmented)
                Text(byPlan ? planNote : text("بيتحسب من رصيد حساب API المستقل، مش من اشتراكك.", "Charged to your separate API balance, not to your subscription.")).font(.caption).foregroundStyle(.secondary)
            }
            if needsPlanKey {
                Label(text("مفتاحك المحفوظ بتاع الدفع بالاستخدام، والخدمة بتحاسبك على حسب نوع المفتاح. هات مفتاح الاشتراك من صفحة حسابك وحطه هنا مرة واحدة.", "Your saved key is for pay per use, and the service bills by the kind of key. Get your subscription key from your account page and enter it here once."), systemImage: "key.fill")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            ServiceAccessLinks(agent: agent, arabic: arabic, endpoint: URL(string: endpoint))
            if agent == .openrouter {
                Button(text("تسجيل الدخول إلى OpenRouter…", "Sign in to OpenRouter…")) { signInToOpenRouter() }.buttonStyle(WorkshopPrimaryButtonStyle())
                Text(text("اربط من المتصفح أو أدخل مفتاحك. الطلبات تُحسب من رصيد OpenRouter، وليس اشتراكات المواقع الأخرى. القائمة تعرض موديلات نصية تدعم أدوات الفواعلي، ومفيش اختيار تلقائي لموديل بديل.", "Connect in your browser or enter a key. Requests use your OpenRouter credits, not other website subscriptions. The list shows text models supporting Fawaly's tools. No alternative model is selected automatically.")).font(.caption).foregroundStyle(.secondary)
                if let signInFeedback { Text(signInFeedback).font(.caption) }
            }
            if !byPlan {
                WorkshopField(text("رابط الطلب الكامل", "Full request endpoint"), text: $endpoint).textFieldStyle(.roundedBorder)
            }
            if [.openAIAPI, .anthropicAPI].contains(agent) {
                Picker(text("صيغة الخدمة", "API format"), selection: $format) {
                    Text("OpenAI-compatible").tag(APIAssistant.Format.openAI)
                    Text("Anthropic-compatible").tag(APIAssistant.Format.anthropic)
                }
            }
            if !planModels.isEmpty {
                Picker(text("الموديل", "Model"), selection: Binding(get: { writesModel ? Self.other : model }, set: { value in
                    writesModel = value == Self.other
                    if !writesModel { model = value }
                })) {
                    ForEach(planModels + (writesModel || planModels.contains(model) ? [] : [model]), id: \.self) { Text($0).tag($0) }
                    Divider()
                    Text(text("اكتب اسم موديل…", "Enter a model name…")).tag(Self.other)
                }
            }
            if planModels.isEmpty || writesModel { WorkshopField(text("معرّف الموديل", "Model ID"), text: $model).textFieldStyle(.roundedBorder) }
            if !availableModels.isEmpty {
                WorkshopField(text("ابحث باسم الموديل أو الشركة", "Search model or provider"), text: $modelSearch, arabic: arabic).textFieldStyle(.roundedBorder)
                Picker(text("الموديلات المتاحة", "Available models"), selection: $model) {
                    Text(text("اختار موديل…", "Choose a model…")).tag("")
                    ForEach(displayedModels, id: \.self) { Text($0).tag($0) }
                }
                Text(text("\(displayedModels.count) موديل في القائمة", "\(displayedModels.count) models listed")).font(.caption).foregroundStyle(.secondary)
            }
            SecureField(keyPlaceholder, text: $key).accessibilityLabel(keyPlaceholder).textFieldStyle(.roundedBorder).focused($typingKey)
            if format == .openAI {
                Button(text("اقرأ الموديلات المتاحة", "Load available models")) { loadModels() }
                Text(text("قراءة القائمة مش مهمة للموديل. للمساعد المحلي افتح Ollama أو LM Studio وحمّل موديل الأول.", "Listing models is not a generation task. For local assistants, open Ollama or LM Studio and load a model first.")).font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup(text("حدود الاستخدام", "Usage limits")) {
              VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(text("حد طلبات الموديل في اليوم (UTC)", "Daily model request cap (UTC)")); Spacer()
                TextField("500", text: $limitText).textFieldStyle(.roundedBorder).frame(width: 90).accessibilityLabel(text("حد الطلبات اليومي", "Daily request cap"))
            }
            if byPlan {
                Text(text("الحد ده بيحمي رصيد الدفع بالاستخدام. على الاشتراك، حدود باقتك هي اللي بتمشي.", "This cap protects a pay-per-use balance. On a subscription, your plan's own limits apply.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(text("أقصى جولات للمهمة", "Maximum rounds per task")); Spacer()
                TextField("12", text: $roundsText).textFieldStyle(.roundedBorder).frame(width: 90).accessibilityLabel(text("أقصى جولات للمهمة", "Maximum task rounds"))
            }
            HStack {
                Text(text("حد الرد في كل جولة (tokens)", "Reply limit per round (tokens)")); Spacer()
                TextField(String(APIAssistant.usualReplyLimit(agent)), text: $replyText).textFieldStyle(.roundedBorder).frame(width: 90).accessibilityLabel(text("حد الرد في كل جولة", "Reply limit per round"))
            }
            Text(text("زوّده بس لو الموديل بيسمح برد أطول؛ لو أكبر من حد الموديل، الخدمة هترفض الطلب.", "Raise it only if the model allows longer replies; above the model's own limit, the service rejects the request.")).font(.caption).foregroundStyle(.secondary)
              }.padding(.top, 10)
            }
            Toggle(text("فعّل المساعد", "Enable assistant"), isOn: $enabled)
            Text(text("الحفظ والاختبار هيبعتوا طلبًا نصيًا قصيرًا للرابط ده ويُحسبوا من حسابك. عند تعيين المساعد لشغل مشروع، السياق والملفات المصرّح بها تتبعت للخدمة. حد الطلبات محلي، مش حد مصاريف بالدولار. السيرفر المحلي ممكن يستخدم موديلات سحابية حسب إعداداته.", "Save & test sends a short text request to this endpoint using your account. Assigned project work sends authorized context and files to the service. The request cap is local, not a dollar spending limit. A local server may use cloud models depending on its configuration.")).font(.caption).foregroundStyle(.secondary)
           }
          }.disabled(working)
            // Beside the buttons, because the sheet is longer than the window and hides its end.
            if let issue { Text(issue).font(.callout).foregroundStyle(Workshop.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if let note { Label(note, systemImage: "checkmark.circle").font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if working {
                    Button(text("إلغاء العملية", "Cancel operation")) { operation?.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button(note == nil ? text("إلغاء", "Cancel") : text("تمام", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
                    if hasSavedKey || (try? APIAssistantStore(root: root).load(agent)) != nil {
                        Button(text("إزالة الربط والمفتاح", "Remove connection & key"), role: .destructive) { remove() }
                    }
                }
                Spacer()
                if working { WorkshopSpinner(name: text("لحظات…", "Working…")) }
                Button(text("حفظ واختبار", "Save & test")) { saveAndTest() }.disabled(working || model.isEmpty || needsPlanKey && key.isEmpty)
                if authorizedKey { Button(text("احفظ الربط", "Save connection")) { saveAuthorizedConnection() }.buttonStyle(WorkshopPrimaryButtonStyle()).disabled(working || model.isEmpty) }
                if localSettingsOnly { Button(text("احفظ الإعدادات", "Save settings")) { saveLocalSettings() }.buttonStyle(WorkshopPrimaryButtonStyle()).disabled(working) }
            }
        }.padding(24).frame(width: 650, height: min(720, max(400, (NSScreen.main?.visibleFrame.height ?? 820) - 100)))
        .defaultFocus($typingKey, true)
        .onAppear {
            typingKey = true
            do {
                saved = try APIAssistantStore(root: root).load(agent)
                let profile = toPlan ? saved?.billed(byPlan: true) ?? .suggested(agent) : saved ?? .suggested(agent)
                byPlan = profile.usesPlan
                endpoint = profile.endpoint.absoluteString; model = profile.model; format = profile.format
                limitText = String(profile.dailyRequestLimit); roundsText = String(profile.maxRounds); enabled = profile.enabled
                replyText = String(profile.replyLimit)
                hasSavedKey = APIAssistantKeychain.contains(profile)
                if agent == .openrouter { loadModels() }
            } catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
        }
        .onDisappear { operation?.cancel() }
        .onChange(of: endpoint) { _, _ in availableModels = [] }
        .onChange(of: byPlan) { _, plan in
            // The saved choice comes back as it was; the other way starts from its defaults.
            writesModel = false
            let base = saved ?? .preset(agent)
            guard let profile = base.usesPlan == plan ? base : base.billed(byPlan: plan) else { return }
            endpoint = profile.endpoint.absoluteString; model = profile.model; format = profile.format
        }
        .environment(\.layoutDirection, arabic ? .rightToLeft : .leftToRight)
    }
    private func profile(modelOverride: String? = nil) throws -> APIAssistant {
        guard let limit = integer(limitText), (1...10000).contains(limit), let rounds = integer(roundsText), (1...32).contains(rounds),
              let reply = integer(replyText), APIAssistant.outputTokenRange.contains(reply) else {
            throw FawalyError.invalid(text("حد الطلبات اليومي من ١ إلى ١٠٠٠٠، والجولات من ١ إلى ٣٢، وحد الرد من ١٠٢٤ إلى ٦٥٥٣٦.", "Choose a daily cap from 1 to 10000, a round limit from 1 to 32 and a reply limit from 1024 to 65536."))
        }
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw FawalyError.invalid("Enter a service URL.") }
        let profile = APIAssistant(agent: agent, endpoint: url, model: modelOverride ?? model.trimmingCharacters(in: .whitespacesAndNewlines), format: format, enabled: enabled, dailyRequestLimit: limit, maxRounds: rounds,
                                   maxOutputTokens: reply == APIAssistant.usualReplyLimit(agent) ? nil : reply, subscription: byPlan ? true : nil)
        try profile.validate(); return profile
    }
    private func integer(_ input: String) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 5 else { return nil }
        var digits = ""
        for character in trimmed {
            guard let value = character.wholeNumberValue, (0...9).contains(value) else { return nil }
            digits += String(value)
        }
        return Int(digits)
    }
    private func signInToOpenRouter() {
        working = true; issue = nil; signInFeedback = nil
        operation = Task {
            defer { working = false; operation = nil }
            do {
                key = try await OpenRouterSignIn().signIn(arabic: arabic)
                authorizedKey = true
                signInFeedback = text("تم التفويض. اختار الموديل واضغط احفظ الربط؛ الحفظ وحده لا يرسل مهمة مدفوعة. تقدر تدير المفتاح من رابط حساب OpenRouter.", "Authorized. Choose a model and Save connection; saving alone sends no paid model task. Manage the key using the OpenRouter account link.")
                NSApp.activate(ignoringOtherApps: true)
            } catch is CancellationError { issue = text("اتلغى تسجيل الدخول. الربط المحفوظ ما اتغيّرش.", "Sign-in cancelled. Saved connections were not changed.") }
            catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
        }
    }
    private func saveAuthorizedConnection() {
        guard authorizedKey, agent == .openrouter else { return }
        do {
            let value = try profile()
            try ClientLauncher(root: root).refuseSecondCopy(Bundle.main.executableURL)
            let locks = try EngineConfiguration(root: root).lockAssistant(agent)
            defer { locks.forEach { release(lock: $0) } }
            try APIAssistantKeychain.save(key, for: value)
            try APIAssistantStore(root: root).save(value)
            key = ""; changed(true); dismiss()
        } catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
    }
    private func saveAndTest() {
        working = true; issue = nil; note = nil
        operation = Task {
            defer { working = false; operation = nil }
            do {
                let profile = try profile()
                try ClientLauncher(root: root).refuseSecondCopy(Bundle.main.executableURL)
                let old = try APIAssistantStore(root: root).load(agent)
                let supplied = key
                let credential = supplied.isEmpty ? try APIAssistantKeychain.carried(from: old, to: profile, allowInteraction: true) : supplied
                if agent == .minimax, profile.usesPlan, let old, !old.usesPlan, !supplied.isEmpty, supplied == (try? APIAssistantKeychain.read(old, allowInteraction: true)) {
                    throw FawalyError.invalid("This is your pay-per-use key. Enter the key from your MiniMax subscription page.")
                }
                guard !credential.contains(where: \.isNewline), credential.utf8.count <= 16384 else { throw FawalyError.invalid("Enter a valid service key.") }
                // A plan runs as a worker, which cannot start while its assistant is locked.
                let limit = profile.usesPlan ? try await testPlan(profile, credential) : nil
                let locks = try EngineConfiguration(root: root).lockAssistant(agent)
                defer { locks.forEach { release(lock: $0) } }
                if !profile.usesPlan {
                    var worker = APIWorker(root: root)
                    worker.credential = { _ in credential }
                    _ = try await worker.run(profile, prompt: AgentWorker.testPrompt, workspace: nil, timeout: 45)
                }
                try Task.checkCancellation()
                if !credential.isEmpty, !supplied.isEmpty || !APIAssistantKeychain.contains(profile) { try APIAssistantKeychain.save(credential, for: profile) }
                try APIAssistantStore(root: root).save(profile)
                if let old, old.keyAccount != profile.keyAccount { try APIAssistantKeychain.remove(old) }
                key = ""; changed(true)
                if let limit { saved = profile; hasSavedKey = true; note = limit } else { dismiss() }
            } catch is CancellationError { issue = text("اتوقف الاختبار. الإعدادات الجديدة ما اتحفظتش.", "Test stopped. New settings were not saved.") }
            catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
        }
    }
    /// What to tell a user whose key works but whose plan has no use left now. Nil after an answer.
    private func testPlan(_ profile: APIAssistant, _ credential: String) async throws -> String? {
        guard !credential.isEmpty else { throw FawalyError.invalid(text("اكتب مفتاح الاشتراك الأول.", "Enter your subscription key first.")) }
        if EngineAgent.claude.executable(root: root) == nil { _ = try await RuntimeInstaller(root: root).repair(.claude) }
        let configuration = EngineConfiguration(root: root)
        do { try await AgentWorker(configuration: configuration).test(agent, plan: (profile, credential)); return nil }
        catch where PlanLimit.names(error.localizedDescription) {
            return PlanLimits.savedNote(await PlanLimitsReader(configuration: configuration).read(agent, key: credential), arabic: arabic)
        }
    }
    private func remove() {
        do {
            let locks = try EngineConfiguration(root: root).lockAssistant(agent)
            defer { locks.forEach { release(lock: $0) } }
            if let old = try APIAssistantStore(root: root).load(agent) { try APIAssistantKeychain.remove(old) }
            try APIAssistantStore(root: root).remove(agent)
            key = ""; changed(false); dismiss()
        } catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
    }
    private func saveLocalSettings() {
        guard localSettingsOnly else { return }
        do {
            let locks = try EngineConfiguration(root: root).lockAssistant(agent)
            defer { locks.forEach { release(lock: $0) } }
            try APIAssistantStore(root: root).save(profile())
            changed(true); dismiss()
        } catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
    }
    private func loadModels() {
        working = true; issue = nil
        operation = Task {
            defer { working = false; operation = nil }
            do {
                let assistant = try profile(modelOverride: "model-list")
                let supplied = key
                var worker = APIWorker(root: root)
                worker.credential = { value in supplied.isEmpty ? try APIAssistantKeychain.read(value, allowInteraction: true) : supplied }
                availableModels = try await worker.models(assistant)
                if availableModels.isEmpty { issue = text("الخدمة لم تعرض موديلات. تقدر تكتب معرّف الموديل يدويًا.", "No models were listed. You can enter a model ID manually.") }
            } catch is CancellationError { issue = text("اتوقف الطلب.", "Request stopped.") }
            catch { issue = WorkshopCopy.problem(error, arabic: arabic) }
        }
    }
}
