import Foundation

/// Something the note taker typed during the conversation, because it mattered to them. Nobody said it, so it's no `Line`:
/// speakers, turns, echo and voices never get to see it.
public struct Jotting: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// Seconds from the start of the recording.
    public var at: Double
    public var text: String
    public init(id: UUID = UUID(), at: Double, text: String) {
        self.id = id
        self.at = at
        self.text = text
    }
    /// What it's called wherever a line has its speaker.
    public static let label = "Typed note"
}

/// The text in the field, until it becomes a jotting.
public struct JottingDraft: Equatable, Sendable {
    public private(set) var text = ""
    /// The moment it's about is when typing began. By the time it's finished, the talk has moved on.
    private var began = 0.0
    public init() {}

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    public mutating func type(_ s: String, at now: Double) {
        if trimmed.isEmpty { began = now }
        text = s
    }
    /// Empties the field. Nil if there was nothing in it.
    public mutating func take() -> Jotting? {
        defer { self = JottingDraft() }
        return trimmed.isEmpty ? nil : Jotting(at: began, text: trimmed)
    }
}

extension Transcript {
    public enum Entry: Identifiable, Equatable, Sendable {
        case line(Line), jotting(Jotting)
        public var id: UUID {
            switch self {
            case .line(let l): l.id
            case .jotting(let j): j.id
            }
        }
    }

    /// What was said and what was typed, in the order it began.
    public var entries: [Entry] {
        var out: [Entry] = [], rest = jottings[...]
        for l in lines {
            while let j = rest.first, j.at < l.start { out.append(.jotting(j)); rest.removeFirst() }
            out.append(.line(l))
        }
        return out + rest.map(Entry.jotting)
    }

    /// Corrects a line or a jotting. Without text it goes away.
    public mutating func setText(of id: UUID, to text: String) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = lines.firstIndex(where: { $0.id == id }) {
            if s.isEmpty { lines.remove(at: i) } else { lines[i].text = s }
        } else if let i = jottings.firstIndex(where: { $0.id == id }) {
            if s.isEmpty { jottings.remove(at: i) } else { jottings[i].text = s }
        }
    }
}
