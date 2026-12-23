import Foundation

/// Turns loose words from several speakers into readable turns.
public enum TurnBuilder {
    /// A same-speaker pause longer than this starts a new paragraph.
    public static let joinGap = 8.0
    /// A pause this long ends an utterance, so somebody else can be slotted in.
    static let utteranceGap = 0.7

    public struct Tagged: Sendable {
        public var word: Word
        public var speaker: String
        public init(_ word: Word, _ speaker: String) {
            self.word = word
            self.speaker = speaker
        }
    }

    /// `streams` are independent word sequences (one per track), each in time order.
    public static func lines(_ streams: [[Tagged]]) -> [Line] {
        var utterances: [Line] = []
        for stream in streams {
            var cur: [Tagged] = []
            func flush() {
                guard let f = cur.first, let l = cur.last else { return }
                let text = clean(cur.map(\.word.text).joined())
                if !text.isEmpty {
                    utterances.append(Line(speaker: f.speaker, start: f.word.start, end: l.word.end, text: text))
                }
                cur = []
            }
            for t in stream {
                if let p = cur.last,
                   p.speaker != t.speaker || t.word.start - p.word.end > utteranceGap || endsSentence(p.word.text) {
                    flush()
                }
                cur.append(t)
            }
            flush()
        }
        utterances.sort { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }
        var out: [Line] = []
        for u in utterances {
            if let last = out.last, last.speaker == u.speaker, u.start - last.end < joinGap {
                out[out.count - 1].text = join([last.text, u.text])
                out[out.count - 1].end = max(last.end, u.end)
            } else {
                out.append(u)
            }
        }
        return out
    }

    static func endsSentence(_ w: String) -> Bool {
        guard let c = w.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".?!。？！".contains(c)
    }

    /// Words carry the spaces the recognizer gave them (none in Chinese or Japanese), so within an utterance they
    /// are simply strung together. Between utterances a space goes in where the script uses them.
    static func join(_ parts: [String]) -> String {
        var s = ""
        for p in parts { s += (needsSpace(s, p) ? " " : "") + p }
        return clean(s)
    }

    public static func needsSpace(_ left: String, _ right: String) -> Bool {
        guard let a = left.last, let b = right.first else { return false }
        return !a.isWhitespace && !b.isWhitespace && !(isUnspaced(a) || isUnspaced(b))
    }

    private static func clean(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// Scripts written without spaces between words. Korean uses spaces, so it isn't here.
    static func isUnspaced(_ c: Character) -> Bool {
        guard let u = c.unicodeScalars.first?.value else { return false }
        return (0x3000...0x30FF).contains(u) || (0x3400...0x9FFF).contains(u) || (0xFF00...0xFFEF).contains(u)
            || (0x0E00...0x0E7F).contains(u)
    }
}
