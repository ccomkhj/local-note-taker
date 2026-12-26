import Foundation

/// A line with a checkbox in a report: `- [ ] **Who**: what, by when`.
public struct ReportTask: Hashable, Identifiable, Sendable {
    /// Tells the task from all others in the report, whether or not it's done and wherever its line has moved to.
    public struct ID: Hashable, Sendable {
        var line: String
        /// Lines may be there more than once: this is the `number`th of `count`.
        var number = 1, count = 1
    }
    public private(set) var id: ID
    public private(set) var isDone: Bool
    /// Nil if the task doesn't begin with a name in bold.
    public private(set) var who: String?
    /// The rest, with its inline Markdown.
    public private(set) var what: String

    /// What the standard template has Claude write for a task that no one took on.
    public var isNobodys: Bool { who?.lowercased() == "nobody yet" }

    public static func all(in report: String) -> [ReportTask] { find(in: Array(report.utf8)).map(\.task) }

    /// Where to write what in the file, one byte, to tick the task off or bring it back. Nil if the task is
    /// gone or already that way.
    static func change(_ id: ID, done: Bool, in file: Data) -> (at: Int, to: UInt8)? {
        find(in: Array(file)).first { $0.task.id == id && $0.task.isDone != done }.map { ($0.box, UInt8(ascii: done ? "x" : " ")) }
    }

    private static let blank = CharacterSet.whitespacesAndNewlines.union(["\u{FEFF}"])

    /// The tasks, each with the place of the character between its brackets. Works on bytes, because the places have to
    /// be right whatever else is in the file.
    private static func find(in file: [UInt8]) -> [(task: ReportTask, box: Int)] {
        var out: [(task: ReportTask, box: Int)] = [], fence: Substring?, goesOn = false, start = 0
        for bytes in file.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            defer { start += bytes.count + 1 }
            let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: blank)
            if let f = fence {
                if s.count >= f.count, s.allSatisfy({ $0 == f.first }) { fence = nil }
                continue
            }
            if let f = openingFence(s) { fence = f; goesOn = false; continue }
            if let (mark, text) = Report.item(s), mark == "☐" || mark == "☑", let box = bytes.firstIndex(of: UInt8(ascii: "[")) {
                let (who, what) = split(text.trimmingCharacters(in: .whitespaces))
                var line = s
                line.replaceSubrange(line.range(of: mark == "☐" ? "[ ]" : "[x]", options: .caseInsensitive)!, with: "[]")
                out.append((ReportTask(id: ID(line: line), isDone: mark == "☑", who: who, what: what), start + box - bytes.startIndex + 1))
                goesOn = true
            } else if goesOn, case .text(let more)? = Report.blocks(s).first {
                out[out.count - 1].task.what += " " + more
            } else {
                goesOn = false
            }
        }
        var seen: [String: Int] = [:]
        for i in out.indices { seen[out[i].task.id.line, default: 0] += 1; out[i].task.id.number = seen[out[i].task.id.line]! }
        for i in out.indices { out[i].task.id.count = seen[out[i].task.id.line]! }
        return out
    }

    /// The backticks or tildes that begin a block of code.
    private static func openingFence(_ s: String) -> Substring? {
        guard let c = s.first, c == "`" || c == "~" else { return nil }
        let f = s.prefix { $0 == c }
        return f.count >= 3 && !(c == "`" && s.dropFirst(f.count).contains("`")) ? f : nil
    }

    /// "**Anna**: send it" → Anna, send it. The colon may be inside the bold, and some languages have their own.
    private static func split(_ s: String) -> (who: String?, what: String) {
        guard let bold = ["**", "__"].first(where: s.hasPrefix), let end = s.dropFirst(2).range(of: bold) else { return (nil, s) }
        var who = s.dropFirst(2)[..<end.lowerBound], what = s[end.upperBound...].drop(while: \.isWhitespace)
        let colons: Set<Character> = [":", "："]
        if let c = who.last, colons.contains(c) { who.removeLast() } else if let c = what.first, colons.contains(c) { what.removeFirst() } else { return (nil, s) }
        let name = who.trimmingCharacters(in: .whitespaces), rest = what.trimmingCharacters(in: .whitespaces)
        return name.isEmpty || rest.isEmpty ? (nil, s) : (name, rest)
    }
}
