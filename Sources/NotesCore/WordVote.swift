import Foundation

/// Lets several recognizers decide together. They make different mistakes, so where most of them agree they're usually
/// right. The first one leads: its words, spelling and times stay unless a majority says something else. No word is ever
/// voted out: the others miss quiet words more often than the first one makes one up.
public enum WordVote {
    /// `others` are the plain texts the other recognizers made of the same sound. `terms` are words the user expects to
    /// hear, names for example: one recognizer is enough for those, if it heard all words of the term.
    public static func decide(_ lead: [Word], _ others: [String], terms: [String] = []) -> [Word] {
        let voters = others.map { $0.split(whereSeparator: \.isWhitespace).map(String.init).filter { !key($0).isEmpty } }
            // In lively talk some recognizers skip what's hard to hear. Whoever left out that much has no say.
            .filter { !$0.isEmpty && Double($0.count) >= 0.9 * Double(lead.count) }
        // One against one is no majority.
        guard !lead.isEmpty, voters.count >= 2 || (voters.count == 1 && !terms.isEmpty) else { return lead }
        let keys = lead.map { key($0.text) }
        var opinions = voters.map { align(keys, $0) }
        let expected = find(terms, keys, &opinions)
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
            if let e = expected[i] {
                out += Word.split(dress(e, like: lead[i].text), lead[i].start, lead[i].end)
                continue
            }
            // Figures are a way of writing, not of hearing: "20" stays, whoever says "twenty".
            guard !keys[i].isEmpty, !keys[i].contains(where: \.isNumber) else { out.append(lead[i]); continue }
            let said = opinions.map { $0.at[i] }
            if let w = agreed(said.map { $0.map { [$0] } ?? [] }, majority)?.first, key(w) != keys[i] {
                out.append(Word(dress(w, like: lead[i].text), lead[i].start, lead[i].end))
            } else { out.append(lead[i]) }
        }
        return out
    }

    /// What to write instead of which word of the lead, because somebody heard an expected term there. Words of the term
    /// the lead has nothing for join the one next to them and share its time; they're taken out of `opinions`.
    private static func find(_ terms: [String], _ keys: [String], _ opinions: inout [(at: [String?], before: [[String]])]) -> [Int: String] {
        // Longer terms first, so that "Kim" doesn't get in the way of "Huijo Kim". Some write "Data Dog" as one word.
        var wanted: [(keys: [String], words: [String])] = []
        for t in terms {
            let words = t.split(whereSeparator: \.isWhitespace).map(String.init).filter { !key($0).isEmpty }
            if !words.isEmpty { wanted.append((words.map(key), words)) }
            if words.count > 1 { wanted.append(([key(t)], [t])) }
        }
        wanted.sort { $0.keys.count > $1.keys.count }
        // Everybody's words in a row, the lead's first: each stands for the word `at` of the lead, or is the `extra`th before it.
        typealias Heard = (key: String, at: Int, extra: Int?)
        var rows: [[Heard]] = [keys.enumerated().filter { !$1.isEmpty }.map { ($1, $0, nil) }]
        for o in opinions {
            var row: [Heard] = []
            for (i, extras) in o.before.enumerated() {
                for (n, w) in extras.enumerated() { row.append((key(w), i, n)) }
                if i < keys.count, let w = o.at[i] { row.append((key(w), i, nil)) }
            }
            rows.append(row)
        }
        var out: [Int: String] = [:]
        for t in wanted {
            for r in rows.indices {
                for from in 0..<max(0, rows[r].count - t.keys.count + 1) {
                    let heard = rows[r][from..<(from + t.keys.count)], own = heard.filter { $0.extra == nil }
                    guard heard.map(\.key) == t.keys, var at = own.first?.at,
                          own.allSatisfy({ out[$0.at] == nil && (keys[$0.at] == $0.key || !keys[$0.at].contains(where: \.isNumber)) }) else { continue }
                    for (j, w) in zip(heard.indices, t.words) {
                        if let n = rows[r][j].extra { opinions[r - 1].before[rows[r][j].at][n] = "" } else { at = rows[r][j].at }
                        out[at] = out[at].map { $0 + " " + w } ?? w
                        rows[r][j].key = ""
                    }
                }
            }
        }
        for o in opinions.indices { for i in opinions[o].before.indices { opinions[o].before[i].removeAll(where: \.isEmpty) } }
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
