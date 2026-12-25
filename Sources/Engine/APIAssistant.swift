import Foundation
import Security
import CryptoKit
import LocalAuthentication

struct APIAssistant: Codable, Equatable, Sendable {
    enum Format: String, Codable, CaseIterable { case openAI, anthropic }
    let agent: EngineAgent
    var endpoint: URL
    var model: String
    var format: Format
    var enabled = true
    /// Guards the balance of a service billed per use. A plan has limits of its own.
    var dailyRequestLimit = 500
    var maxRounds = 12
    /// Reply size requested from the service for each round. Nil keeps the
    /// default, which every supported service accepts; a larger value must be
    /// one the chosen model allows, or the service rejects the request.
    var maxOutputTokens: Int?
    /// Work runs on the user's plan through Claude Code, a tool the plan supports,
    /// instead of on the provider's pay-per-use API. Nil means pay-per-use.
    var subscription: Bool?
    var usesPlan: Bool { subscription == true }
    static let defaultOutputTokens = 4096
    /// Without a limit of the user's own. DeepSeek and GLM think before they answer and
    /// allow far more, so the small default ended ordinary texts half way.
    static func usualReplyLimit(_ agent: EngineAgent) -> Int { [.deepseek, .zai].contains(agent) ? 32768 : defaultOutputTokens }
    var replyLimit: Int { maxOutputTokens ?? Self.usualReplyLimit(agent) }
    static let outputTokenRange = 1024...65536
    var local: Bool { ["localhost", "127.0.0.1", "[::1]", "::1"].contains(endpoint.host?.lowercased() ?? "") }
    var keyAccount: String { agent.rawValue + ":" + SHA256.hash(data: Data(endpoint.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined() }

    func validate() throws {
        guard !agent.isNative, OfficialModels.valid(model), (1...10000).contains(dailyRequestLimit), (1...32).contains(maxRounds),
              maxOutputTokens.map(Self.outputTokenRange.contains) ?? true,
              let parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.scheme == "https" || (parts.scheme == "http" && local),
              parts.path.hasSuffix(format == .anthropic ? "/messages" : "/chat/completions") else {
            throw FawalyError.invalid("Choose a valid HTTPS service endpoint, model and request limits. HTTP is allowed only on this Mac.")
        }
        if [.ollama, .lmstudio].contains(agent) && !local { throw FawalyError.invalid("Local assistants must use a loopback address on this Mac.") }
        let fixedHosts: [EngineAgent: String] = [.zai: "api.z.ai", .minimax: "api.minimax.io", .deepseek: "api.deepseek.com", .openrouter: "openrouter.ai", .geminiAPI: "generativelanguage.googleapis.com"]
        if let expected = fixedHosts[agent], host != expected { throw FawalyError.invalid("This provider must use its official API host. Choose a custom service for another host.") }
        if usesPlan {
            guard let plan = Self.plan(agent), format == .anthropic, endpoint == plan.messages else {
                throw FawalyError.invalid("A subscription must use the provider's official plan address.")
            }
        }
        if agent == .openrouter && (format != .openAI || endpoint.absoluteString != "https://openrouter.ai/api/v1/chat/completions") {
            throw FawalyError.invalid("OpenRouter must use its official chat endpoint.")
        }
    }
    struct Plan {
        /// The base address a plan key works with.
        let base: String
        let model: String
        /// The plan's model for Claude Code's small background requests.
        let smallModel: String
        /// The text models its publisher names for the plan. Neither has a list a plan key can ask for.
        let models: [String]
        var messages: URL { URL(string: base + "/v1/messages")! }
    }

    static func plan(_ agent: EngineAgent) -> Plan? {
        switch agent {
        case .zai: Plan(base: "https://api.z.ai/api/anthropic", model: "glm-5.4[1m]", smallModel: "glm-5.3-flash[1m]",
                         models: ["glm-5.4[1m]", "glm-5.3", "glm-5.3-flash[1m]"])
        case .minimax: Plan(base: "https://api.minimax.io/anthropic", model: "MiniMax-M4[1m]", smallModel: "MiniMax-M4[1m]",
                             models: ["MiniMax-M4[1m]", "MiniMax-M3.1-Flash[1m]", "DeepSeek-Flash[1m]"])
        default: nil
        }
    }

    /// A new connection starts on the plan where the provider has one, because a
    /// pay-per-use key costs money the user may not expect.
    static func suggested(_ agent: EngineAgent) -> Self { preset(agent).billed(byPlan: true) ?? preset(agent) }

    /// The same assistant billed the other way. A model name from one is not carried
    /// over, because the two do not offer the same list.
    func billed(byPlan: Bool) -> Self? {
        if usesPlan == byPlan { return self }
        var next = Self.preset(agent)
        if byPlan {
            guard let plan = Self.plan(agent) else { return nil }
            next = Self(agent: agent, endpoint: plan.messages, model: plan.model, format: .anthropic, subscription: true)
        }
        next.enabled = enabled
        next.dailyRequestLimit = dailyRequestLimit
        next.maxRounds = maxRounds
        next.maxOutputTokens = maxOutputTokens ?? next.maxOutputTokens
        return next
    }

    /// MiniMax and Z.AI bill by the kind of key, not by the address. A pay-per-use key on
    /// the plan's address still charges the balance, so it is never moved to the plan.
    func canUseKey(of old: Self?) -> Bool { old.map { $0.usesPlan == usesPlan } ?? true }

    /// Models on this Mac cost nothing, so nothing holds them back.
    private static let localRequestLimit = 10000

    static func preset(_ agent: EngineAgent) -> Self {
        switch agent {
        case .zai: .init(agent: agent, endpoint: URL(string: "https://api.z.ai/api/paas/v4/chat/completions")!, model: "glm-5.3", format: .openAI)
        case .minimax: .init(agent: agent, endpoint: URL(string: "https://api.minimax.io/anthropic/v1/messages")!, model: "MiniMax-M3.1-Flash", format: .anthropic, dailyRequestLimit: 5000)
        case .deepseek: .init(agent: agent, endpoint: URL(string: "https://api.deepseek.com/chat/completions")!, model: "deepseek-flash", format: .openAI)
        // Thinking counts as output here, and the default leaves little room for the answer.
        case .geminiAPI: .init(agent: agent, endpoint: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!, model: "gemini-4-neon", format: .openAI, maxOutputTokens: 32768)
        case .openrouter: .init(agent: agent, endpoint: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, model: "", format: .openAI)
        case .ollama: .init(agent: agent, endpoint: URL(string: "http://localhost:11434/v1/chat/completions")!, model: "", format: .openAI, dailyRequestLimit: localRequestLimit)
        case .lmstudio: .init(agent: agent, endpoint: URL(string: "http://localhost:1234/v1/chat/completions")!, model: "", format: .openAI, dailyRequestLimit: localRequestLimit)
        case .anthropicAPI: .init(agent: agent, endpoint: URL(string: "https://api.anthropic.com/v1/messages")!, model: "", format: .anthropic)
        default: .init(agent: agent, endpoint: URL(string: "https://api.openai.com/v1/chat/completions")!, model: "", format: .openAI)
        }
    }
}

struct APIAssistantStore: Sendable {
    /// One saved assistant. A record without the mark was written when every assistant
    /// started at 100 requests a day, so that number was not the user's choice.
    private struct Record: Codable {
        var assistant: APIAssistant
        private enum Mark: CodingKey { case limitReviewed }

        init(_ assistant: APIAssistant) { self.assistant = assistant }
        init(from decoder: Decoder) throws {
            assistant = try APIAssistant(from: decoder)
            let reviewed = try decoder.container(keyedBy: Mark.self).decodeIfPresent(Bool.self, forKey: .limitReviewed) ?? false
            // A higher limit on any other service could cost the user money.
            if !reviewed, assistant.dailyRequestLimit == 100, assistant.agent == .minimax || assistant.local {
                assistant.dailyRequestLimit = APIAssistant.preset(assistant.agent).dailyRequestLimit
            }
        }
        func encode(to encoder: Encoder) throws {
            try assistant.encode(to: encoder)
            var container = encoder.container(keyedBy: Mark.self)
            try container.encode(true, forKey: .limitReviewed)
        }
    }

    let root: URL
    private var file: URL { root.appendingPathComponent("api-assistants.json") }
    func all() throws -> [APIAssistant] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let info = try file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 65536 else { throw FawalyError.invalid("Invalid assistant configuration file.") }
        let values = try JSONDecoder().decode([Record].self, from: Data(contentsOf: file)).map(\.assistant)
        for value in values { try value.validate() }
        guard Set(values.map(\.agent)).count == values.count else { throw FawalyError.invalid("Duplicate assistant configuration.") }
        return values
    }
    func load(_ agent: EngineAgent) throws -> APIAssistant? { try all().first { $0.agent == agent } }
    func save(_ value: APIAssistant) throws {
        try value.validate()
        var values = try all(); values.removeAll { $0.agent == value.agent }; values.append(value)
        try write(values)
    }
    func remove(_ agent: EngineAgent) throws { try write(all().filter { $0.agent != agent }) }
    private func write(_ values: [APIAssistant]) throws {
        try Paths.ensurePrivateDirectory(root)
        try JSONEncoder().encode(values.map(Record.init)).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

enum APIAssistantKeychain {
    private static func query(_ assistant: APIAssistant) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: AppIdentity.bundle + ".api", kSecAttrAccount as String: assistant.keyAccount]
    }
    static func contains(_ assistant: APIAssistant) -> Bool { SecItemCopyMatching(query(assistant) as CFDictionary, nil) == errSecSuccess }
    /// Whether work can use this key. Only a process that may not show a Keychain
    /// prompt reads it, because there a key it cannot read is as good as missing.
    static func usable(_ assistant: APIAssistant) -> Bool {
        var interaction: DarwinBoolean = true
        guard SecKeychainGetUserInteractionAllowed(&interaction) == errSecSuccess, !interaction.boolValue else { return contains(assistant) }
        return (try? read(assistant)).map { !$0.isEmpty } ?? false
    }
    /// Reads without ever asking, for a check that runs on its own.
    static func readableQuietly(_ assistant: APIAssistant) -> Bool {
        var previous: DarwinBoolean = true
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return contains(assistant) }
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return (try? read(assistant)).map { !$0.isEmpty } ?? false
    }
    /// Asks the user to approve access, then saves the key again so that this app
    /// owns the item and its background process can read it without asking.
    static func restoreAccess(_ assistant: APIAssistant) throws {
        let key = try read(assistant, allowInteraction: true)
        guard !key.isEmpty else { throw FawalyError.invalid("No key is saved for this service. Enter it in Assistants & plans.") }
        try remove(assistant)
        try save(key, for: assistant)
    }
    /// The key to use for `next`. A provider with a fixed official host keeps its key
    /// when only the way it is billed changes. A custom service never does.
    static func carried(from old: APIAssistant?, to next: APIAssistant, allowInteraction: Bool) throws -> String {
        guard next.canUseKey(of: old) else { return "" }
        let current = try read(next, allowInteraction: allowInteraction)
        guard current.isEmpty, let old, old.agent == next.agent, APIAssistant.plan(next.agent) != nil, old.endpoint.host == next.endpoint.host else { return current }
        return try read(old, allowInteraction: allowInteraction)
    }
    static func read(_ assistant: APIAssistant, allowInteraction: Bool = false) throws -> String {
        var value = query(assistant); value[kSecReturnData as String] = true
        // A headless MCP worker cannot surface a Keychain approval reliably.
        // MCP also disables legacy file-keychain interaction at process entry;
        // LAContext alone covers only the modern authentication path.
        let context = LAContext()
        context.interactionNotAllowed = !allowInteraction
        value[kSecUseAuthenticationContext as String] = context
        var data: CFTypeRef?
        let result = SecItemCopyMatching(value as CFDictionary, &data)
        if result == errSecItemNotFound { return "" }
        guard result == errSecSuccess, let bytes = data as? Data, let key = String(data: bytes, encoding: .utf8) else {
            throw FawalyError.invalid("Keychain access is unavailable. In Fawaly, open Assistants & plans, manage this service, and choose Save & test to approve access or enter its key again. No provider request was sent.")
        }
        return key
    }
    static func save(_ key: String, for assistant: APIAssistant) throws {
        guard !key.isEmpty, key.utf8.count <= 16384, !key.contains(where: \.isNewline) else { throw FawalyError.invalid("Enter a valid service key.") }
        let attributes = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query(assistant) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(assistant); item.merge(attributes) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw FawalyError.invalid("The service key could not be saved in Keychain.") }
        } else if status != errSecSuccess { throw FawalyError.invalid("The service key could not be updated in Keychain.") }
    }
    static func remove(_ assistant: APIAssistant) throws {
        let status = SecItemDelete(query(assistant) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw FawalyError.invalid("The service key could not be removed from Keychain.") }
    }
}
