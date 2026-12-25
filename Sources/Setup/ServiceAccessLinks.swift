import SwiftUI

struct ServiceAccessLinks: View {
    let agent: EngineAgent
    let arabic: Bool
    var region = KimiRegion.global
    var endpoint: URL? = nil
    /// Inside a menu each link is a row of its own.
    var inMenu = false
    private func text(_ ar: String, _ en: String) -> String { WorkshopCopy.text(ar, en, arabic: arabic) }
    @ViewBuilder var body: some View {
        if inMenu { rows } else { HStack { rows }.font(.caption).tint(Workshop.info) }
    }
    private var rows: some View { ForEach(links, id: \.url) { Link($0.label, destination: $0.url) } }
    private struct Item { let label: String; let url: URL }
    private func link(_ ar: String, _ en: String, _ url: String) -> Item { Item(label: text(ar, en), url: URL(string: url)!) }
    private var links: [Item] {
        switch agent {
        case .codex: return [link("حساب ChatGPT والاشتراك", "ChatGPT account & subscription", "https://chatgpt.com/")]
        case .claude: return [link("حساب Claude والاشتراك", "Claude account & subscription", "https://claude.ai/")]
        case .kimi: return [link("حساب Kimi والاشتراك", "Kimi account & subscription", region == .global ? "https://www.kimi.ai/" : "https://www.kimi.com/")]
        case .gemini: return [link("اشتراك Google AI", "Google AI subscription", "https://one.google.com/ai"), link("عن أداة Gemini الرسمية", "About Google's Gemini tool", "https://antigravity.google/product/antigravity-cli")]
        case .geminiAPI: return [link("مفاتيح Gemini API", "Gemini API keys", "https://aistudio.google.com/apikey"), link("الأسعار", "Pricing", "https://ai.google.dev/gemini-api/docs/pricing")]
        case .zai: return [link("المفاتيح وحساب GLM", "GLM account & keys", "https://z.ai/manage-apikey/apikey-list"), link("دليل الاشتراك", "Subscription guide", "https://docs.z.ai/devpack/tool/claude")]
        case .minimax: return [link("مفتاح اشتراك MiniMax", "MiniMax subscription key", "https://platform.minimax.io/console/plan"), link("دليل الربط", "Connection guide", "https://platform.minimax.io/docs/m-plan/quickstart")]
        case .deepseek: return [link("تسجيل الدخول ومفاتيح DeepSeek", "DeepSeek sign-in & keys", "https://platform.deepseek.com/api_keys")]
        case .openrouter: return [link("مفاتيح وحساب OpenRouter", "OpenRouter account & keys", "https://openrouter.ai/settings/keys"), link("الموديلات والأسعار", "Models & pricing", "https://openrouter.ai/models")]
        case .ollama: return [link("تنزيل وتجهيز Ollama", "Set up Ollama", "https://ollama.com/download")]
        case .lmstudio: return [link("تنزيل وتجهيز LM Studio", "Set up LM Studio", "https://lmstudio.ai/download")]
        // Programs that only lead the team have no service account here.
        case .cursor, .copilot, .devin, .zed, .otherTool: return []
        case .openAIAPI, .anthropicAPI:
            if endpoint?.host == "api.openai.com" { return [link("حساب OpenAI ومفاتيح API", "OpenAI API account & keys", "https://platform.openai.com/api-keys")] }
            if endpoint?.host == "api.anthropic.com" { return [link("حساب Anthropic ومفاتيح API", "Anthropic API account & keys", "https://console.anthropic.com/settings/keys")] }
            guard let endpoint, var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
                  parts.user == nil, parts.password == nil, ["https", "http"].contains(parts.scheme) else { return [] }
            parts.path = ""; parts.query = nil; parts.fragment = nil
            return parts.url.map { [Item(label: text("افتح موقع الخدمة المختارة", "Open the selected service website"), url: $0)] } ?? []
        }
    }
}
