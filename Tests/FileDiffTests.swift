import Foundation
import Testing
@testable import FawalyApp

private func lines(_ text: String) -> [Substring] { text.split(separator: "\n", omittingEmptySubsequences: false) }

@Test func aDiffShowsTheChangedLinesWithTheirNumbers() throws {
    let old = (1...40).map { "line \($0)" }, new = old.enumerated().flatMap { $0 == 4 ? ["five", "and a half"] : $0 == 29 ? [] : [$1] }
    guard case .text(let hunks) = FileDiff.compare(old.map { $0[...] }, new.map { $0[...] }) else { Issue.record("no text"); return }
    #expect(hunks.count == 2)
    #expect(hunks[0].map(\.text) == ["line 2", "line 3", "line 4", "line 5", "five", "and a half", "line 6", "line 7", "line 8"])
    #expect(hunks[0].map(\.kind) == [.same, .same, .same, .removed, .added, .added, .same, .same, .same])
    #expect(hunks[0][3].old == 5 && hunks[0][3].new == nil && hunks[0][5].new == 6 && hunks[0][8].old == 8 && hunks[0][8].new == 9)
    #expect(hunks[1].filter { $0.kind != .same } == [.init(kind: .removed, old: 30, text: "line 30")])
}

@Test func aDiffHandlesNewRemovedRepeatedAndHugeFiles() {
    #expect(FileDiff.compare([], lines("a\nb")) == .text([[.init(kind: .added, new: 1, text: "a"), .init(kind: .added, new: 2, text: "b")]]))
    #expect(FileDiff.compare(lines("a"), []) == .text([[.init(kind: .removed, old: 1, text: "a")]]))
    #expect(FileDiff.compare(lines("x\nx"), lines("x\nx\nx")) == .text([[.init(kind: .same, old: 1, new: 1, text: "x"), .init(kind: .same, old: 2, new: 2, text: "x"), .init(kind: .added, new: 3, text: "x")]]))
    let many = (0..<5_000).map { Substring("a\($0)") }, other = (0..<5_000).map { Substring("b\($0)") }
    guard case .text(let hunks) = FileDiff.compare(many, other) else { Issue.record("no text"); return }
    #expect(hunks.count == 1 && hunks[0].count == 10_000)
    #expect(FileDiff.compare(Array(repeating: "x", count: 20_001), []) == .long)
}

@Test func aDiffOfFilesKnowsPicturesLinksAndPermissions() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fawaly-diff-" + UUID().uuidString)
    try Paths.ensurePrivateDirectory(folder); defer { try? FileManager.default.removeItem(at: folder) }
    func file(_ name: String, _ data: Data) throws -> URL { let url = folder.appendingPathComponent(name); try data.write(to: url); return url }
    let text = try file("a", Data("one\ntwo\n".utf8)), picture = try file("b", Data([0, 1, 2]))
    #expect(FileDiff.compare(text, picture) == .binary && FileDiff.compare(text, text) == .unchanged)
    #expect(FileDiff.compare(text, nil) == .text([[.init(kind: .removed, old: 1, text: "one"), .init(kind: .removed, old: 2, text: "two")]]))
    let link = folder.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/etc/passwd")
    #expect(FileDiff.compare(nil, link) == .text([[.init(kind: .added, new: 1, text: "→ /etc/passwd")]]), "a link is shown, not followed")
}
