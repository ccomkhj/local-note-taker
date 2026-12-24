import Foundation

/// Somebody speaking from one moment to another. Turns of different people may overlap.
public struct SpeakerTurn: Equatable, Sendable {
    public var speaker: Int
    public var start: Double
    public var end: Double
    public init(_ speaker: Int, _ start: Double, _ end: Double) {
        self.speaker = speaker
        self.start = start
        self.end = end
    }
}

/// Decides who said each word from who was speaking when. That's easy while one person talks; when several do, hardly
/// anybody takes over in mid-sentence. So all words are decided together (Viterbi) instead of one by one.
public struct SpeakerTurns: Sendable {
    /// Chosen on seven AMI meetings; five others confirmed it.
    public struct Tuning: Sendable {
        /// What it costs to change speaker in mid-sentence, after a pause, and after the end of a sentence.
        public var midSentence = 3.0, afterPause = 0.3, afterSentence = 0.0
        public var pause = 0.6
        /// What it costs to give a word to somebody who wasn't speaking.
        public var silent = 9.0
        /// Word times are a little off: how far speaking just before or after counts.
        public var nearby = 0.8
        public init() {}
    }

    private let ids: [Int]
    private let turns: [[SpeakerTurn]]
    public var tuning = Tuning()

    public init(_ all: [SpeakerTurn]) {
        let by = Dictionary(grouping: all, by: \.speaker)
        ids = by.keys.sorted()
        turns = ids.map { by[$0]!.sorted { $0.start < $1.start } }
    }

    /// The speaker of each word, as numbered in the turns. Words must be in time order.
    public func assign(_ words: [Word]) -> [Int] {
        guard !ids.isEmpty, !words.isEmpty else { return [Int](repeating: 0, count: words.count) }
        var score = [Double](repeating: 0, count: ids.count), from: [[Int]] = []
        for (n, w) in words.enumerated() {
            let a = w.start, b = max(w.end, a + 0.05)
            var change = 0.0
            if n > 0 {
                let p = words[n - 1]
                change = TurnBuilder.endsSentence(p.text) ? tuning.afterSentence : a - max(p.end, p.start + 0.05) > tuning.pause ? tuning.afterPause : tuning.midSentence
            }
            let top = score.indices.max { score[$0] < score[$1] }!, before = score
            var origin = Array(ids.indices)
            for k in ids.indices {
                if n > 0, before[top] - change > before[k] { score[k] = before[top] - change; origin[k] = top }
                let speaking = max(share(k, a, b), tuning.nearby * share(k, a - 0.4, b + 0.4))
                score[k] -= tuning.silent * (1 - speaking)
            }
            from.append(origin)
        }
        var k = score.indices.max { score[$0] < score[$1] }!, out = [Int](repeating: 0, count: words.count)
        for n in words.indices.reversed() { out[n] = ids[k]; k = from[n][k] }
        return out
    }

    /// How much of a time span somebody was speaking, 0…1.
    private func share(_ k: Int, _ a: Double, _ b: Double) -> Double {
        let t = turns[k]
        var lo = 0, hi = t.count // first turn that begins after `a`
        while lo < hi { let m = (lo + hi) / 2; if t[m].start <= a { lo = m + 1 } else { hi = m } }
        var sum = 0.0, i = max(0, lo - 1)
        while i < t.count, t[i].start < b { sum += max(0, min(b, t[i].end) - max(a, t[i].start)); i += 1 }
        return sum / (b - a)
    }

    /// Whether only this person was speaking during a time span.
    func isAlone(_ speaker: Int, _ a: Double, _ b: Double) -> Bool {
        ids.indices.allSatisfy { ids[$0] == speaker ? share($0, a, b) > 0.8 : share($0, a, b) < 0.1 }
    }
    func seconds(_ speaker: Int) -> Double { ids.firstIndex(of: speaker).map { turns[$0].reduce(0) { $0 + $1.end - $1.start } } ?? 0 }
}
