import Foundation

/// What a task changed in one file, line by line.
struct FileDiff: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case same, added, removed }
    struct Line: Equatable, Sendable {
        let kind: Kind
        /// Its number in the file before and after. Nil where the line is not there.
        var old: Int?, new: Int?
        let text: String
    }
    enum Content: Equatable, Sendable {
        /// Runs of lines with a few unchanged ones around each change.
        case text([[Line]])
        /// Not text, too long to compare, or without a copy.
        case binary, long, missing
        /// Only its permissions are different.
        case unchanged
    }

    static let longest = 2_000_000, mostLines = 20_000, mostChanges = 4_000, context = 3

    static func compare(_ before: URL?, _ after: URL?) -> Content {
        func read(_ file: URL?) -> Data?? {
            guard let file else { return .some(nil) }
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path) { return Data(("→ " + target).utf8) }
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= longest else { return .none }
            return (try? Data(contentsOf: file)).map { .some($0) }
        }
        guard case .some(let old) = read(before), case .some(let new) = read(after) else { return .long }
        if old == new { return .unchanged }
        let texts = [old, new].map { data in data.map { $0.contains(0) ? nil : String(data: $0, encoding: .utf8) } ?? "" }
        guard let one = texts[0], let two = texts[1] else { return .binary }
        return compare(lines(one), lines(two))
    }

    private static func lines(_ text: String) -> [Substring] {
        var lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    static func compare(_ old: [Substring], _ new: [Substring]) -> Content {
        guard old.count <= mostLines, new.count <= mostLines else { return .long }
        // What is the same at both ends is most of a file, and need not be compared.
        var start = 0, end = 0
        while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
        while end < min(old.count, new.count) - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        let one = Array(old[start..<(old.count - end)]), two = Array(new[start..<(new.count - end)])
        var removed = Set<Int>(), added = Set<Int>()
        if one.count + two.count <= mostChanges {
            for step in two.difference(from: one) {
                switch step {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): added.insert(offset)
                }
            }
        } else { removed = Set(one.indices); added = Set(two.indices) }
        var all: [Line] = []
        for index in max(0, start - context)..<start { all.append(Line(kind: .same, old: index + 1, new: index + 1, text: String(old[index]))) }
        var left = 0, right = 0
        while left < one.count || right < two.count {
            if left < one.count, removed.contains(left) { all.append(Line(kind: .removed, old: start + left + 1, text: String(one[left]))); left += 1 }
            else if right < two.count, added.contains(right) { all.append(Line(kind: .added, new: start + right + 1, text: String(two[right]))); right += 1 }
            else { all.append(Line(kind: .same, old: start + left + 1, new: start + right + 1, text: String(one[left]))); left += 1; right += 1 }
        }
        for step in 0..<min(end, context) {
            let from = old.count - end + step, to = new.count - end + step
            all.append(Line(kind: .same, old: from + 1, new: to + 1, text: String(old[from])))
        }
        let changes = all.indices.filter { all[$0].kind != .same }
        guard let first = changes.first else { return .unchanged }
        var hunks: [[Line]] = [], from = max(0, first - context), last = first
        for index in changes.dropFirst() {
            if index - last > context * 2 {
                hunks.append(Array(all[from...(last + context)]))
                from = index - context
            }
            last = index
        }
        hunks.append(Array(all[from...min(all.count - 1, last + context)]))
        return .text(hunks)
    }
}
