import Foundation

/// Works out who said which word on one track.
///
/// While recording, each finished phrase is cut into short windows, each window becomes a voice fingerprint, and
/// the phrase gets a provisional speaker. When recording stops, all fingerprints are grouped again with full
/// hindsight and every word is assigned for good. Audio itself is never kept.
public final class SpeakerSeparator {
    public struct Tuning: Sendable {
        /// With fewer fingerprints than this, plain similarity decides; there's no network to speak of yet.
        public var networkFrom = 80
        /// Groups more similar than this are the same person, in short recordings.
        public var mergeThreshold: Float = 0.45
        /// The same for the average voices of whole groups, which are much less noisy.
        public var sameVoice: Float = 0.66
        /// The same after grouping by network, which rarely splits one person in two.
        public var sameVoiceInNetwork: Float = 0.72
        /// Live: a phrase less similar than this to every known voice starts a new speaker.
        public var liveThreshold: Float = 0.3
        /// Voices heard for less than this in total are folded into the closest other voice.
        public var minSpeakerSeconds = 6.0
        public var window = 1.5
        public var hop = 0.75
        /// How strongly to resist changing speaker between neighbouring windows.
        public var switchPenalty: Float = 0.15
        public init() {}
    }

    struct Window { var start: Double, end: Double, voice: [Float]; var length: Double { end - start } }
    public struct Voice: Sendable {
        public var voice: [Float]
        public var seconds: Double
        /// One person's own fingerprints vary; this much of a voice this different is another person.
        static func isSomebodyElse(_ voice: [Float], _ seconds: Double, main: [Float], of all: Double) -> Bool {
            seconds >= 12 && seconds >= 0.05 * all && Vec.dot(voice, main) < 0.5
        }
    }
    public struct Result: Sendable {
        /// Speaker index per word, numbered in order of first appearance.
        public var assignment: [Int]
        public var voices: [Voice]
    }

    private let model: VoiceModel?
    public var tuning: Tuning
    private var windows: [Window] = []
    private var live: [(sum: [Float], seconds: Double)] = []
    /// Who was speaking when, if something else has found that out. Then the fingerprints only say what each of them
    /// sounds like, to recognize people from one recording to the next.
    public var turns: [SpeakerTurn] = []

    public init(model: VoiceModel?, tuning: Tuning = Tuning()) {
        self.model = model
        self.tuning = tuning
    }

    /// Feed one finished phrase. `audio` covers `[audioStart, …)` at 16 kHz and should include the words.
    /// Returns a provisional speaker index per word.
    @discardableResult
    public func add(words: [Word], audio: [Float], audioStart: Double) -> [Int] {
        let rate = Double(VoiceFeatures.sampleRate)
        var out = [Int](repeating: 0, count: words.count)
        guard let model else { return out }
        for r in SpeakerSeparator.regions(words) {
            let a = words[r.lowerBound].start, b = max(words[r.upperBound - 1].end, a + 0.1)
            // Very short phrases get a little context, or there's nothing to go by.
            let pad = max(0, 0.6 - (b - a)) / 2
            let s = max(0, Int((a - pad - audioStart) * rate)), e = min(audio.count, Int((b + pad - audioStart) * rate))
            guard e - s >= 4800 else {
                for i in r { out[i] = currentLiveSpeaker(at: words[i].mid) }
                continue
            }
            let added = embed(audio[s..<e], from: audioStart + Double(s) / rate, model)
            windows += added
            let ids = added.map { assignLive($0) }
            for i in r {
                let m = words[i].mid
                let k = added.indices.min { abs(mid(added[$0]) - m) < abs(mid(added[$1]) - m) }!
                out[i] = ids[k]
            }
        }
        return out
    }

    /// For tests: add a fingerprint as if it had been computed.
    func addWindow(start: Double, end: Double, voice: [Float]) { windows.append(Window(start: start, end: end, voice: voice)) }
    func keepWindows(_ wanted: (Double, Double) -> Bool) { windows.removeAll { !wanted($0.start, $0.end) } }

    /// Speech the recognizer made nothing of still says who was talking, and with few words every bit counts.
    /// `audio` begins at `start`; each of `stretches` is one uninterrupted piece of speech in it.
    public func listen(to stretches: [ClosedRange<Double>], audio: [Float], start: Double) {
        guard let model else { return }
        let rate = Double(VoiceFeatures.sampleRate)
        for r in stretches {
            let s = max(0, Int((r.lowerBound - start) * rate)), e = min(audio.count, Int((r.upperBound - start) * rate))
            guard e - s >= 4800 else { continue }
            windows += embed(audio[s..<e], from: start + Double(s) / rate, model)
        }
    }

    /// Cuts a piece of speech into overlapping windows and takes the fingerprint of each.
    private func embed(_ audio: ArraySlice<Float>, from: Double, _ model: VoiceModel) -> [Window] {
        let mel = VoiceFeatures.logMel(audio)
        let frames = mel.count / VoiceFeatures.bands
        let w = Int(tuning.window * 100), h = Int(tuning.hop * 100)
        var starts = [0]
        if frames > w {
            let n = Int((Double(frames - w) / Double(h)).rounded(.up))
            starts = (0...n).map { $0 * (frames - w) / max(n, 1) }
        }
        return starts.map { t in
            let n = min(w, frames - t)
            let v = model.embed(mel: mel[(t * VoiceFeatures.bands)..<((t + n) * VoiceFeatures.bands)])
            let t0 = from + Double(t) / 100
            return Window(start: t0, end: t0 + Double(n) / 100 + 0.015, voice: v)
        }
    }

    private func mid(_ w: Window) -> Double { (w.start + w.end) / 2 }

    /// Stretches of words without a real pause.
    static func regions(_ words: [Word]) -> [Range<Int>] {
        var out: [Range<Int>] = [], a = 0
        for i in words.indices.dropFirst() where words[i].start - words[i - 1].end > 0.35 {
            out.append(a..<i)
            a = i
        }
        if !words.isEmpty { out.append(a..<words.count) }
        return out
    }

    // MARK: Live

    /// The voices told apart so far, indexed like the result of `add`.
    public var liveVoices: [Voice] { live.map { Voice(voice: Vec.normalized($0.sum), seconds: $0.seconds) } }

    private var lastLive = 0
    private func currentLiveSpeaker(at: Double) -> Int { lastLive }

    private func assignLive(_ w: Window) -> Int {
        var best = -1, score: Float = -2
        for (i, c) in live.enumerated() {
            let s = Vec.dot(Vec.normalized(c.sum), w.voice) + (i == lastLive ? tuning.switchPenalty / 2 : 0)
            if s > score { score = s; best = i }
        }
        // Too short to be sure it's somebody new.
        if best < 0 || (score < tuning.liveThreshold && w.length >= 1.2) {
            live.append(([Float](repeating: 0, count: w.voice.count), 0))
            best = live.count - 1
        }
        for i in w.voice.indices { live[best].sum[i] += w.voice[i] * Float(w.length) }
        live[best].seconds += w.length
        lastLive = best
        return best
    }

    private var refinedAt = 0.0
    /// Every so often while recording, groups everything so far again and continues from there, so that early mistakes
    /// don't stay on screen. Returns the new speakers of all `words`, or nil when it isn't time yet.
    public func refine(words: [Word]) -> [Int]? {
        if !turns.isEmpty {
            let r = finish(words: words)
            live = r.voices.map { v in (v.voice.map { $0 * Float(max(v.seconds, 1)) }, v.seconds) }
            lastLive = r.assignment.last ?? 0
            return r.assignment
        }
        let heard = windows.reduce(0) { $0 + $1.length }
        // Less often as the recording grows: grouping takes longer and changes less.
        guard heard - refinedAt > max(30, refinedAt * 0.15) else { return nil }
        refinedAt = heard
        let r = finish(words: words)
        guard !r.voices.isEmpty else { return nil }
        live = r.voices.map { v in (v.voice.map { $0 * Float(max(v.seconds, 1)) }, max(v.seconds, 1)) }
        lastLive = r.assignment.last ?? 0
        return r.assignment
    }

    // MARK: Final

    /// Assign all words with hindsight. `words` are the track's final words (a subset of what was fed is fine).
    public func finish(words: [Word]) -> Result {
        let ws = windows.sorted { $0.start < $1.start }
        if !turns.isEmpty, !words.isEmpty { return follow(turns, words, ws) }
        guard !ws.isEmpty, !words.isEmpty else {
            return Result(assignment: [Int](repeating: 0, count: words.count), voices: [])
        }
        var (path, centers) = group(ws, network: false)
        if ws.count >= tuning.networkFrom {
            // The network likes to find several people. Unless one of the two ways finds a clearly different voice, it's one.
            let (p, c) = group(ws, network: true)
            if !isOneVoice(ws, path, centers) || !isOneVoice(ws, p, c) {
                centers = clearest(ws, c)
                path = smooth(ws, centers)
            }
        }

        var assignment = wordSpeakers(words, ws, path, centers)
        // Renumber by first appearance.
        var order: [Int: Int] = [:]
        for k in assignment where order[k] == nil { order[k] = order.count }
        var voices = [Voice](repeating: Voice(voice: [], seconds: 0), count: order.count)
        for (k, n) in order {
            voices[n] = Voice(voice: centers[k], seconds: speechSeconds(ws.indices.filter { path[$0] == k }.map { ws[$0] }))
        }
        assignment = assignment.map { order[$0]! }
        return Result(assignment: assignment, voices: voices)
    }

    /// The words by turns, and the voice of each person from the moments when nobody else was speaking.
    private func follow(_ turns: [SpeakerTurn], _ words: [Word], _ ws: [Window]) -> Result {
        let t = SpeakerTurns(turns), who = t.assign(words)
        var order: [Int] = []
        for k in who where !order.contains(k) { order.append(k) }
        let voices = order.map { k in
            let own = ws.filter { t.isAlone(k, $0.start, $0.end) }
            return Voice(voice: own.isEmpty ? [] : Vec.weightedMean(own.map { ($0.voice, $0.length) }), seconds: t.seconds(k))
        }
        return Result(assignment: who.map { order.firstIndex(of: $0)! }, voices: voices)
    }

    /// Does everybody but the main speaker sound like them, or say next to nothing?
    private func isOneVoice(_ ws: [Window], _ path: [Int], _ centers: [[Float]]) -> Bool {
        let seconds = centers.indices.map { k in speechSeconds(ws.indices.filter { path[$0] == k }.map { ws[$0] }) }
        let main = seconds.indices.max { seconds[$0] < seconds[$1] }!, all = seconds.reduce(0, +)
        return !seconds.indices.contains { $0 != main && Voice.isSomebodyElse(centers[$0], seconds[$0], main: centers[main], of: all) }
    }

    /// The speaker of every window, and what each of them sounds like.
    private func group(_ ws: [Window], network: Bool) -> ([Int], [[Float]]) {
        var centers = cluster(ws, network: network)
        var path: [Int] = []
        for _ in 0..<4 {
            path = smooth(ws, centers)
            // Re-estimate each voice; drop the ones that turned out to be next to nothing.
            var kept: [([Float], Double)] = [], dropped = false
            for k in centers.indices {
                let mine = ws.indices.filter { path[$0] == k }
                let secs = speechSeconds(mine.map { ws[$0] })
                if centers.count > 1, secs < min(tuning.minSpeakerSeconds, speechSeconds(ws) * 0.15) { dropped = true; continue }
                kept.append((Vec.weightedMean(mine.map { (ws[$0].voice, ws[$0].length) }), secs))
            }
            if kept.isEmpty { kept = [(Vec.weightedMean(ws.map { ($0.voice, $0.length) }), 1)] }
            let joined = join(kept, network ? tuning.sameVoiceInNetwork : tuning.sameVoice)
            dropped = dropped || joined.count < kept.count
            centers = joined
            if dropped { path = smooth(ws, centers) }
        }
        return (smooth(ws, centers), centers)
    }

    /// Bases each voice on the half of its windows that stand out most from the other voices: the rest are often two
    /// people at once.
    private func clearest(_ ws: [Window], _ centers: [[Float]]) -> [[Float]] {
        guard centers.count > 1 else { return centers }
        var centers = centers
        for _ in 0..<3 {
            let path = smooth(ws, centers)
            var lead = [[(margin: Float, window: Int)]](repeating: [], count: centers.count)
            for i in ws.indices {
                let own = path[i], s = centers.map { Vec.dot($0, ws[i].voice) }
                lead[own].append((s[own] - s.indices.filter { $0 != own }.map { s[$0] }.max()!, i))
            }
            centers = centers.indices.map { k in
                guard lead[k].count >= 4 else { return centers[k] }
                let best = lead[k].sorted { $0.margin != $1.margin ? $0.margin > $1.margin : $0.window < $1.window }.prefix((lead[k].count + 1) / 2)
                return Vec.weightedMean(best.map { (ws[$0.window].voice, ws[$0.window].length) })
            }
        }
        return centers
    }

    /// Groups whose average voices are nearly the same are one person split in two.
    private func join(_ groups: [([Float], Double)], _ same: Float) -> [[Float]] {
        var g = groups
        while g.count > 1 {
            var best: Float = -2, a = 0, b = 0
            for i in g.indices { for j in 0..<i { let s = Vec.dot(g[i].0, g[j].0); if s > best { best = s; a = j; b = i } } }
            if best < same { break }
            g[a] = (Vec.weightedMean([g[a], g[b]]), g[a].1 + g[b].1)
            g.remove(at: b)
        }
        return g.map(\.0)
    }

    /// Covered time, counting overlapping windows once.
    private func speechSeconds(_ ws: [Window]) -> Double {
        var t = 0.0, end = -1.0
        for w in ws.sorted(by: { $0.start < $1.start }) {
            t += max(0, w.end - max(w.start, end))
            end = max(end, w.end)
        }
        return t
    }

    private func cluster(_ all: [Window], network: Bool) -> [[Float]] {
        var items = all.filter { network || $0.length >= 1.0 }.map { ($0.voice, $0.length) }
        if items.isEmpty { items = all.map { ($0.voice, $0.length) } }
        // Very long meetings: average neighbours first so the pairwise table stays small.
        let limit = 2400
        while items.count > limit {
            let joined = stride(from: 0, to: items.count, by: 2).flatMap { i -> [([Float], Double)] in
                guard i + 1 < items.count else { return [items[i]] }
                if Vec.dot(items[i].0, items[i + 1].0) < tuning.mergeThreshold { return [items[i], items[i + 1]] }
                return [(Vec.weightedMean([items[i], items[i + 1]]), items[i].1 + items[i + 1].1)]
            }
            if joined.count < items.count * 9 / 10 { items = joined; continue }
            // Nothing left to average: an even sample will do.
            let step = Double(items.count) / Double(limit)
            items = (0..<limit).map { items[Int(Double($0) * step)] }
        }
        if network {
            let g = Spectral.groups(items.map(\.0))
            return (0...g.max()!).compactMap { k in
                let mine = items.indices.filter { g[$0] == k }.map { items[$0] }
                return mine.isEmpty ? nil : Vec.weightedMean(mine)
            }
        }
        return joinBottomUp(items)
    }

    /// Start with every window on its own and keep joining the two most similar groups.
    private func joinBottomUp(_ items: [([Float], Double)]) -> [[Float]] {
        let n = items.count
        // Average linkage equals the dot product of the groups' (unnormalized) mean vectors.
        var sim = [Float](repeating: -2, count: n * n)
        for i in 0..<n { for j in 0..<i { let s = Vec.dot(items[i].0, items[j].0); sim[i * n + j] = s; sim[j * n + i] = s } }
        var size = items.map { Float($0.1) }, alive = Array(0..<n)
        var nearest = [Int](repeating: 0, count: n)
        func refresh(_ i: Int) {
            var b = -1, s: Float = -3
            for j in alive where j != i && sim[i * n + j] > s { s = sim[i * n + j]; b = j }
            nearest[i] = b
        }
        if n > 1 { for i in 0..<n { refresh(i) } }
        var members = (0..<n).map { [$0] }
        while alive.count > 1 {
            var a = -1, s: Float = -3
            for i in alive where sim[i * n + nearest[i]] > s { s = sim[i * n + nearest[i]]; a = i }
            if s < tuning.mergeThreshold { break }
            let b = nearest[a], wa = size[a] / (size[a] + size[b]), wb = 1 - wa
            alive.removeAll { $0 == b }
            for j in alive where j != a {
                let v = wa * sim[a * n + j] + wb * sim[b * n + j]
                sim[a * n + j] = v
                sim[j * n + a] = v
            }
            size[a] += size[b]
            members[a] += members[b]
            if alive.count > 1 {
                refresh(a)
                for j in alive where j != a && (nearest[j] == a || nearest[j] == b) { refresh(j) }
            }
        }
        return alive.map { k in Vec.weightedMean(members[k].map { items[$0] }) }
    }

    /// Best speaker sequence: each window prefers its most similar voice, and changing speaker costs something —
    /// less so after a pause.
    private func smooth(_ ws: [Window], _ centers: [[Float]]) -> [Int] {
        let K = centers.count
        if K == 1 { return [Int](repeating: 0, count: ws.count) }
        var score = [Float](repeating: 0, count: K)
        var back = [[Int]]()
        back.reserveCapacity(ws.count)
        for (i, w) in ws.enumerated() {
            let gap = i > 0 ? w.start - ws[i - 1].end : 10
            let pen = gap > 0.3 ? tuning.switchPenalty * 0.4 : tuning.switchPenalty
            let bestPrev = score.indices.max { score[$0] < score[$1] }!
            var next = score, b = [Int](repeating: 0, count: K)
            let confidence = Float(min(1, w.length / tuning.window))
            for k in 0..<K {
                if score[k] >= score[bestPrev] - pen { next[k] = score[k]; b[k] = k } else { next[k] = score[bestPrev] - pen; b[k] = bestPrev }
                next[k] += Vec.dot(centers[k], w.voice) * confidence
            }
            score = next
            back.append(b)
        }
        var k = score.indices.max { score[$0] < score[$1] }!
        var path = [Int](repeating: 0, count: ws.count)
        for i in ws.indices.reversed() { path[i] = k; k = back[i][k] }
        return path
    }

    /// Each word takes the speaker of the windows around it, and changes of speaker are moved to the nearest
    /// natural boundary: people rarely swap in the middle of a phrase.
    private func wordSpeakers(_ words: [Word], _ ws: [Window], _ path: [Int], _ centers: [[Float]]) -> [Int] {
        var out = [Int](repeating: 0, count: words.count)
        var lo = 0
        for (i, w) in words.enumerated() {
            while lo + 1 < ws.count, ws[lo].end < w.start - 3 { lo += 1 }
            var vote = [Int: Double](), j = lo, nearest = lo
            while j < ws.count, ws[j].start < w.end + 3 {
                let c = mid(ws[j])
                if ws[j].start <= w.mid, ws[j].end >= w.mid {
                    vote[path[j], default: 0] += 1 / (0.15 + abs(c - w.mid))
                }
                if abs(c - w.mid) < abs(mid(ws[nearest]) - w.mid) { nearest = j }
                j += 1
            }
            out[i] = vote.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? path[nearest]
        }
        var i = 1
        while i < words.count {
            if out[i] != out[i - 1] {
                var best = i, bestCost = SpeakerSeparator.boundaryCost(words, i)
                for j in max(1, i - 4)...min(words.count - 1, i + 4) where abs(words[j].start - words[i].start) < 1.2 {
                    // Don't jump across another change.
                    let r = min(i, j)..<max(i, j)
                    if r.contains(where: { $0 != i && $0 > 0 && out[$0] != out[$0 - 1] }) { continue }
                    let c = SpeakerSeparator.boundaryCost(words, j) + 0.12 * Double(abs(j - i))
                    if c < bestCost { best = j; bestCost = c }
                }
                if best < i { for k in best..<i { out[k] = out[i] } }
                if best > i { for k in i..<best { out[k] = out[i - 1] } }
                i = max(i, best)
            }
            i += 1
        }
        return out
    }

    private static func boundaryCost(_ w: [Word], _ i: Int) -> Double {
        if TurnBuilder.endsSentence(w[i - 1].text) { return 0 }
        return 1 - min(0.8, max(0, w[i].start - w[i - 1].end) * 2)
    }
}
