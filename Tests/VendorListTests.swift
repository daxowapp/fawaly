import CryptoKit
import Foundation
import Testing
@testable import FawalyApp

private struct Publisher {
    let key = Curve25519.Signing.PrivateKey()
    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    func sign(_ list: VendorList) throws -> Data {
        let payload = try JSONEncoder().encode(list)
        return try JSONEncoder().encode(["payload": payload, "signature": key.signature(for: payload)])
    }
}

@Test func onlyANewerListSignedByThisPublisherChangesWhoseToolsAreAccepted() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-vendors-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let publisher = Publisher(), key = publisher.publicKey
    let list = VendorList(revision: 2, teams: ["kimi": ["2J9472RW75", "NEWTEAM123"]])
    #expect(try !VendorList.keep(Publisher().sign(list), root: root, key: key), "someone else signed it")
    #expect(VendorList.current(root: root, key: key) == .builtIn)
    #expect(try VendorList.keep(publisher.sign(list), root: root, key: key))
    #expect(try !VendorList.keep(publisher.sign(.init(revision: 1, teams: [:])), root: root, key: key), "an old list is not played back")
    let current = VendorList.current(root: root, key: key)
    #expect(current.requirement(.kimi)?.contains("\"NEWTEAM123\"") == true)
    #expect(current.requirement(.codex)?.contains("\"2DC432GLL2\"") == true, "a tool the list leaves out keeps its built-in team")
    #expect(current.requirement(.minimax) == nil)
    #expect(VendorList.current(root: root, key: Publisher().publicKey) == .builtIn, "the saved list is checked again")
}

@Test func aSignedListWithAnythingButTeamIDsIsRefused() throws {
    let publisher = Publisher()
    for teams in [["kimi": ["A\" or anchor apple"]], ["kimi": []], ["minimax": ["2J9472RW75"]], ["kimi": ["2J9472RW75\n"]]] {
        #expect(try VendorList.signed(publisher.sign(.init(revision: 3, teams: teams)), key: publisher.publicKey) == nil)
    }
}
