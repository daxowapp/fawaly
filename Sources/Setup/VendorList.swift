import CryptoKit
import Foundation

/// Whose signature a tool has to carry. A publisher can change its Apple team, and then a
/// new app version would be needed only to install its tool again. So a newer list can be
/// published next to the app's updates, signed with the same key as those.
struct VendorList: Codable, Equatable, Sendable {
    /// Only a higher number replaces a list, so an old one cannot be played back.
    let revision: Int
    let teams: [String: [String]]

    static let builtIn = VendorList(revision: 0, teams: [
        "codex": ["2DC432GLL2"], // OpenAI OpCo, LLC
        "claude": ["Q6L2SF6YDW"], // Anthropic PBC
        "kimi": ["2J9472RW75"], // Beijing Moonshot Technology Co., Ltd
        "gemini": ["EQHXZ8M8AV"] // Google LLC
    ])
    static let source = URL(string: "https://raw.githubusercontent.com/daxowapp/fawaly/main/updates/vendors.json")!
    static let updateKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""

    private struct Envelope: Codable { let payload: Data, signature: Data }

    /// The list in a signed file, or nil when this publisher did not sign it or it is not sound.
    static func signed(_ data: Data, key: String) -> VendorList? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let raw = Data(base64Encoded: key), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(envelope.signature, for: envelope.payload),
              let list = try? JSONDecoder().decode(VendorList.self, from: envelope.payload), list.isSound else { return nil }
        return list
    }

    /// The names go into a code requirement, so nothing but a team ID may pass.
    private var isSound: Bool {
        teams.allSatisfy { agent, teams in
            EngineAgent(rawValue: agent)?.isNative == true && (1...3).contains(teams.count)
                && teams.allSatisfy { $0.range(of: #"\A[A-Z0-9]{10}\z"#, options: .regularExpression) != nil }
        }
    }

    private static func saved(_ root: URL) -> URL { root.appendingPathComponent("vendors.json") }

    /// The newest list this Mac has. The saved one is checked again each time it is read.
    static func current(root: URL, key: String = updateKey) -> VendorList {
        guard let data = try? Data(contentsOf: saved(root)), let list = signed(data, key: key), list.revision > builtIn.revision else { return builtIn }
        return list
    }

    /// Keeps a list that is signed and newer than the one here.
    @discardableResult
    static func keep(_ data: Data, root: URL, key: String = updateKey) throws -> Bool {
        guard let list = signed(data, key: key), list.revision > current(root: root, key: key).revision else { return false }
        try data.write(to: saved(root), options: .atomic)
        return true
    }

    /// There is usually no list at all, because the built-in one is right.
    static func refresh(root: URL) async {
        let session = RuntimeInstaller.session(unattended: true)
        defer { session.invalidateAndCancel() }
        guard let data = try? await RuntimeInstaller.metadata(source, session: session, limit: 16 * 1024) else { return }
        _ = try? keep(data, root: root)
    }

    /// What codesign has to find. An assistant a newer list does not name keeps its built-in team.
    func requirement(_ agent: EngineAgent) -> String? {
        guard let teams = teams[agent.rawValue] ?? Self.builtIn.teams[agent.rawValue] else { return nil }
        return "anchor apple generic and (" + teams.map { "certificate leaf[subject.OU] = \"" + $0 + "\"" }.joined(separator: " or ") + ")"
    }
}
