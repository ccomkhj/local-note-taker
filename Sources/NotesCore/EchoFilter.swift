import Foundation

/// Without headphones, the microphone also hears the other people through the loudspeakers, and their words would
/// show up twice: once as them, once as you. This removes the second copy by lining the two word streams up.
public enum EchoFilter {
    /// How far apart the same word may be on the two tracks. Loudspeakers and air add a delay of up to
    /// ~0.3 s; the recognizer's own timing adds the rest.
    static let tolerance = 0.8

    /// Returns the mic words that are really yours.
    public static func clean(mic: [Word], system: [Word]) -> [Word] {
        guard !mic.isEmpty, !system.isEmpty else { return mic }
        let sys = system.map { (key($0.text), $0) }
        var match = [Int?](repeating: nil, count: mic.count) // the system word this one repeats
        var overlapped = [Bool](repeating: false, count: mic.count)
        var lo = 0
        for (i, w) in mic.enumerated() {
            while lo < sys.count, sys[lo].1.end < w.start - tolerance - 1 { lo += 1 }
            let k = key(w.text)
            var j = lo
            while j < sys.count, sys[j].1.start <= w.end + tolerance {
                let s = sys[j].1
                if min(s.end, w.end) - max(s.start, w.start) > -0.15 { overlapped[i] = true }
                let apart = abs(s.start - w.start)
                if apart <= tolerance, similar(k, sys[j].0), match[i].map({ apart < abs(sys[$0].1.start - w.start) }) ?? true { match[i] = j }
                j += 1
            }
        }
        let echoed = match.map { $0 != nil }
        /// Whether the mic words `r`, next to the echo of system word `at`, are misheard echo too: the others went on
        /// (`step` 1) or had been (`step` -1) talking about as much then.
        func isMisheard(_ r: Range<Int>, nextTo at: Int, step: Int) -> Bool {
            let from = mic[r.lowerBound].start - tolerance, to = mic[r.upperBound - 1].end + tolerance
            var n = 0, k = at + step
            while sys.indices.contains(k), sys[k].1.end >= from, sys[k].1.start <= to { n += 1; k += step }
            return n * 2 >= r.count
        }
        // Judge whole phrases, not single words: in a phrase that is mostly echo the leftovers are misheard echo;
        // in a phrase that is mostly not, the matches are coincidence ("yes", "the").
        var keep: [Word] = []
        var i = 0
        while i < mic.count {
            var j = i + 1
            while j < mic.count, mic[j].start - mic[j - 1].end < 0.6, !TurnBuilder.endsSentence(mic[j - 1].text) { j += 1 }
            let n = Double(j - i)
            let e = Double((i..<j).filter { echoed[$0] }.count)
            let o = Double((i..<j).filter { overlapped[$0] }.count)
            var a = i, b = j
            if e / n >= 0.5 && o / n >= 0.5 {
                // Mostly echo. What is left at either end is you, starting right after them or being cut off by them.
                // Word times are too rough to tell, but the order of the words isn't.
                let first = (i..<j).first { echoed[$0] }!, last = (i..<j).last { echoed[$0] }!
                if first - i >= 2, !isMisheard(i..<first, nextTo: match[first]!, step: -1) { keep += mic[i..<first] }
                // A single word there is mostly a misheard one, unless you went on talking.
                let goesOn = j < mic.count && !echoed[j] && mic[j].start - mic[j - 1].end < 1.5
                a = j - last > (goesOn ? 1 : 2) && !isMisheard((last + 1)..<j, nextTo: match[last]!, step: 1) ? last + 1 : j
            } else {
                // Mostly you, with a long stretch of echo before or after it in the same breath.
                let head = runLength(from: i, to: j, step: 1, echoed), tail = runLength(from: j - 1, to: i - 1, step: -1, echoed)
                if head >= 4 { a = i + head }
                if tail >= 4 { b = max(a, j - tail) }
            }
            keep += mic[a..<b]
            i = j
        }
        return keep
    }

    /// Length of the leading stretch that is echo, tolerating single misheard words inside it.
    private static func runLength(from: Int, to: Int, step: Int, _ e: [Bool]) -> Int {
        var n = 0, last = 0, misses = 0, i = from
        while i != to {
            n += 1
            if e[i] { last = n; misses = 0 } else { misses += 1; if misses > 1 { break } }
            i += step
        }
        return last
    }

    static func key(_ s: String) -> [Character] {
        Array(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func similar(_ a: [Character], _ b: [Character]) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        let n = max(a.count, b.count)
        if n < 4 { return false }
        return distance(a, b) <= n / 3
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]
            row[0] = i
            for j in 1...b.count {
                let t = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = t
            }
        }
        return row[b.count]
    }
}
