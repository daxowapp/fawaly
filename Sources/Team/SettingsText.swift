import Foundation

/// JSON settings as the user wrote them. Changes one value and leaves everything else
/// where it was, with the comments and trailing commas that some editors allow.
struct SettingsText {
    private struct Malformed: Error {}
    private struct Member { var key: String, start: Int, value: Range<Int>, comma: Int? }
    private var bytes: [UInt8]
    var text: String { String(decoding: bytes, as: UTF8.self) }

    init(_ text: String) { bytes = Array(text.utf8) }

    /// The settings as a program reads them, or nil when they are not valid.
    var object: [String: Any]? {
        guard let start = try? skipSpace(0) else { return nil }
        if start == bytes.count { return [:] }
        guard let plain = try? plain() else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(plain)) as? [String: Any]
    }

    /// Sets `name` inside the top-level object `section`, or takes it out when `value` is nil.
    /// False when that could not be done without touching anything else.
    mutating func set(_ section: String, _ name: String, to value: [String: Any]?) -> Bool {
        guard var expected = object, expected[section] == nil || expected[section] is [String: Any] else { return false }
        var entries = expected[section] as? [String: Any] ?? [:]
        guard value != nil || entries[name] != nil else { return true }
        entries[name] = value
        expected[section] = entries
        var changed = self
        do {
            if try changed.skipSpace(0) == changed.bytes.count { changed.bytes += Array("{}\n".utf8) }
            let top = try changed.skipSpace(0)
            // Programs differ on which copy of a repeated key counts, so such a file stays as it is.
            guard try changed.members(top).filter({ $0.key == section }).count < 2 else { return false }
            if try !changed.members(top).contains(where: { $0.key == section }) { try changed.insert(section, [:], in: top, depth: 1) }
            guard let object = try changed.members(top).first(where: { $0.key == section })?.value.lowerBound,
                  try changed.members(object).filter({ $0.key == name }).count < 2 else { return false }
            if let old = try changed.members(object).first(where: { $0.key == name }) {
                if let value { changed.bytes.replaceSubrange(old.value, with: try Self.written(value, depth: 2)) }
                else { try changed.remove(old, in: object) }
            } else if let value { try changed.insert(name, value, in: object, depth: 2) }
        } catch { return false }
        // A file with something unexpected in it stays as it is.
        guard let result = changed.object, Self.same(result, expected) else { return false }
        self = changed
        return true
    }

    private static func same(_ one: [String: Any], _ other: [String: Any]) -> Bool {
        let bytes = [one, other].map { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) }
        return bytes[0] != nil && bytes[0] == bytes[1]
    }

    private static func written(_ value: [String: Any], depth: Int) throws -> [UInt8] {
        let data = try JSONSerialization.data(withJSONObject: value, options: value.isEmpty ? [] : [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let indent = String(repeating: "  ", count: depth)
        return Array(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\n", with: "\n" + indent).utf8)
    }

    private mutating func insert(_ key: String, _ value: [String: Any], in object: Int, depth: Int) throws {
        let empty = try members(object).isEmpty, indent = String(repeating: "  ", count: depth)
        let line = Array("\n\(indent)\"\(key)\": ".utf8) + (try Self.written(value, depth: depth))
        let end = empty ? Array(("\n" + String(repeating: "  ", count: depth - 1)).utf8) : Array(",".utf8)
        bytes.insert(contentsOf: line + end, at: object + 1)
    }

    private mutating func remove(_ member: Member, in object: Int) throws {
        var start = member.start
        while start > 0, [32, 9, 10, 13].contains(bytes[start - 1]) { start -= 1 }
        if let comma = member.comma { bytes.removeSubrange(start...comma); return }
        // The last one leaves the comma before it behind, which plain JSON does not allow.
        let before = try members(object).last { $0.value.upperBound <= start }?.comma
        bytes.removeSubrange(start..<member.value.upperBound)
        if let before { bytes.remove(at: before) }
    }

    // MARK: Reading

    private func skipSpace(_ from: Int) throws -> Int {
        var at = from
        while at < bytes.count {
            if [32, 9, 10, 13].contains(bytes[at]) || (at == 0 && bytes.starts(with: [0xEF, 0xBB, 0xBF])) { at += bytes[at] == 0xEF ? 3 : 1; continue }
            guard bytes[at] == 47, at + 1 < bytes.count else { return at }
            if bytes[at + 1] == 47 { while at < bytes.count, bytes[at] != 10 { at += 1 } }
            else if bytes[at + 1] == 42 {
                at += 2
                while at + 1 < bytes.count, !(bytes[at] == 42 && bytes[at + 1] == 47) { at += 1 }
                guard at + 1 < bytes.count else { throw Malformed() }
                at += 2
            } else { throw Malformed() }
        }
        return at
    }

    private func skipString(_ from: Int) throws -> Int {
        var at = from + 1
        while at < bytes.count, bytes[at] != 34 { at += bytes[at] == 92 ? 2 : 1 }
        guard at < bytes.count else { throw Malformed() }
        return at + 1
    }

    private func skipValue(_ from: Int) throws -> Int {
        guard from < bytes.count else { throw Malformed() }
        if bytes[from] == 34 { return try skipString(from) }
        var at = from
        guard [123, 91].contains(bytes[from]) else {
            while at < bytes.count, ![44, 125, 93, 47, 32, 9, 10, 13].contains(bytes[at]) { at += 1 }
            guard at > from else { throw Malformed() }
            return at
        }
        var depth = 0
        while true {
            at = try skipSpace(at)
            guard at < bytes.count else { throw Malformed() }
            switch bytes[at] {
            case 34: at = try skipString(at)
            case 123, 91: depth += 1; at += 1
            case 125, 93:
                depth -= 1; at += 1
                if depth == 0 { return at }
            default: at += 1
            }
        }
    }

    private func members(_ object: Int) throws -> [Member] {
        guard object < bytes.count, bytes[object] == 123 else { throw Malformed() }
        var found: [Member] = [], at = try skipSpace(object + 1)
        while at < bytes.count, bytes[at] != 125 {
            guard bytes[at] == 34 else { throw Malformed() }
            let start = at, named = try skipString(at)
            guard let key = try JSONSerialization.jsonObject(with: Data(bytes[start..<named]), options: .fragmentsAllowed) as? String else { throw Malformed() }
            at = try skipSpace(named)
            guard at < bytes.count, bytes[at] == 58 else { throw Malformed() }
            let value = try skipSpace(at + 1), end = try skipValue(value)
            at = try skipSpace(end)
            let comma = at < bytes.count && bytes[at] == 44 ? at : nil
            found.append(Member(key: key, start: start, value: value..<end, comma: comma))
            if comma != nil { at = try skipSpace(at + 1) }
        }
        guard at < bytes.count else { throw Malformed() }
        return found
    }

    /// The same settings without comments and trailing commas.
    private func plain() throws -> [UInt8] {
        var result: [UInt8] = [], at = 0
        while true {
            at = try skipSpace(at)
            guard at < bytes.count else { return result }
            // Two words that only a comment kept apart must not become one.
            if let last = result.last, ![44, 58, 123, 125, 91, 93, 34].contains(last), at > 0, [32, 9, 10, 13, 47].contains(bytes[at - 1]) { result.append(32) }
            let end = bytes[at] == 34 ? try skipString(at) : at + 1
            if [125, 93].contains(bytes[at]), result.last == 44 { result.removeLast() }
            result += bytes[at..<end]
            at = end
        }
    }
}
