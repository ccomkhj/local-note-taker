import Foundation

/// Lets several recognizers decide together. They make different mistakes, so where most of them agree they're usually
/// right. The first one leads: its words, spelling and times stay unless a majority says something else. No word is ever
/// voted out: the others miss quiet words more often than the first one makes one up.
public enum WordVote {
    /// `others` are the plain texts the other recognizers made of the same sound. `terms` are words the user expects to
    /// hear, names for example: one recognizer is enough for those.
    public static func decide(_ lead: [Word], _ others: [String], terms: [String] = []) -> [Word] {
        let voters = others.map { $0.split(whereSeparator: \.isWhitespace).map(String.init).filter { !key($0).isEmpty } }
            // In lively talk some recognizers skip what's hard to hear. Whoever left out that much has no say.
            .filter { !$0.isEmpty && Double($0.count) >= 0.9 * Double(lead.count) }
        let expected = Dictionary(terms.map { (key($0), $0) }, uniquingKeysWith: { a, _ in a })
        // One against one is no majority.
        guard !lead.isEmpty, voters.count >= 2 || (voters.count == 1 && !expected.isEmpty) else { return lead }
        let keys = lead.map { key($0.text) }
        let opinions = voters.map { align(keys, $0) }
        let majority = (voters.count + 1) / 2 + 1

        var out: [Word] = []
        for i in 0...lead.count {
            if let extra = agreed(opinions.map { $0.before[i] }, majority) {
                // A comma or full stop before the new words belongs after them, if that's where the others have it.
                var marks = ""
                if let l = out.last, let c = l.text.last, c.isPunctuation, opinions.contains(where: { $0.before[i].last?.last?.isPunctuation == true }),
                   !opinions.contains(where: { i > 0 && $0.at[i - 1]?.last?.isPunctuation == true }) {
                    marks = String(c)
                    out[out.count - 1].text.removeLast()
                }
                let from = i > 0 ? lead[i - 1].end : max(0, lead[0].start - 0.3), to = i < lead.count ? max(from, lead[i].start) : from + 0.3
                let step = (to - from) / Double(extra.count)
                for (n, w) in extra.enumerated() { out.append(Word(" " + w, from + Double(n) * step, from + Double(n + 1) * step)) }
                out[out.count - 1].text += marks
            }
            guard i < lead.count else { break }
            // Figures are a way of writing, not of hearing: "20" stays, whoever says "twenty".
            guard !keys[i].isEmpty, !keys[i].contains(where: \.isNumber) else { out.append(lead[i]); continue }
            let said = opinions.map { $0.at[i] }
            if let term = expected[keys[i]] ?? said.lazy.compactMap({ $0.flatMap { expected[key($0)] } }).first {
                out.append(Word(dress(term, like: lead[i].text), lead[i].start, lead[i].end))
                continue
            }
            if let w = agreed(said.map { $0.map { [$0] } ?? [] }, majority)?.first, key(w) != keys[i] {
                out.append(Word(dress(w, like: lead[i].text), lead[i].start, lead[i].end))
            } else { out.append(lead[i]) }
        }
        return out
    }

    /// What at least `majority` of them say, in the spelling with the most capitals: some recognizers write none.
    private static func agreed(_ said: [[String]], _ majority: Int) -> [String]? {
        var groups: [[String]: [[String]]] = [:]
        for s in said where !s.isEmpty { groups[s.map(key), default: []].append(s) }
        guard let g = groups.values.first(where: { $0.count >= majority }) else { return nil }
        func capitals(_ x: [String]) -> Int { x.joined().filter(\.isUppercase).count }
        return g.max { capitals($0) < capitals($1) }!.map { $0.trimmingCharacters(in: .punctuationCharacters) }
    }

    /// Gives a word the spacing, punctuation and capital of the one it replaces.
    private static func dress(_ w: String, like old: String) -> String {
        let front = old.prefix { !$0.isLetter && !$0.isNumber }, back = String(old.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
        let isCapital = old.first(where: \.isLetter)?.isUppercase == true
        return front + (isCapital ? w.prefix(1).uppercased() + w.dropFirst() : w) + back
    }

    private static let same = ["mister": "mr", "missus": "mrs", "misses": "mrs", "doctor": "dr", "okay": "ok"]
    static func key(_ s: String) -> String {
        let k = String(s.lowercased().filter { $0.isLetter || $0.isNumber })
        return same[k] ?? k
    }

    /// For each word of `lead`, what the other one has there, and what it has before each of them and at the end.
    static func align(_ lead: [String], _ other: [String]) -> (at: [String?], before: [[String]]) {
        let o = other.map(key), n = lead.count, m = o.count, w = m + 1
        var d = [Int32](repeating: 0, count: (n + 1) * w)
        for i in 0...n { d[i * w] = Int32(i) }
        for j in 0...m { d[j] = Int32(j) }
        for i in 0..<n {
            for j in 0..<m {
                d[(i + 1) * w + j + 1] = min(d[i * w + j] + (lead[i] == o[j] ? 0 : 1), d[i * w + j + 1] + 1, d[(i + 1) * w + j] + 1)
            }
        }
        var at = [String?](repeating: nil, count: n), before = [[String]](repeating: [], count: n + 1), i = n, j = m
        while i > 0 || j > 0 {
            if i > 0, j > 0, d[i * w + j] == d[(i - 1) * w + j - 1] + (lead[i - 1] == o[j - 1] ? 0 : 1) {
                i -= 1; j -= 1
                at[i] = other[j]
            } else if i > 0, d[i * w + j] == d[(i - 1) * w + j] + 1 { i -= 1 } else {
                j -= 1
                before[i].insert(other[j], at: 0)
            }
        }
        return (at, before)
    }
}
