import Foundation

/// Remembers when there was speech on a track, by loudness against the room's noise. The recognizer skips much of what
/// it can't make out, but a voice can still be told by its sound.
public struct SpeechFinder: Sendable {
    private static let frame = 320 // 20 ms
    private let ratio: Float
    private var rest: [Float] = []
    private var noise: Float?
    /// One flag per frame since the beginning.
    private var loud: [Bool] = []
    public init(ratio: Float = 2.5) { self.ratio = ratio }

    public mutating func process(_ x: [Float]) {
        rest += x
        var i = 0
        while i + SpeechFinder.frame <= rest.count {
            var e: Float = 0
            for j in i..<(i + SpeechFinder.frame) { e += rest[j] * rest[j] }
            e = (e / Float(SpeechFinder.frame)).squareRoot()
            i += SpeechFinder.frame
            guard e > 1e-6 else { loud.append(false); continue } // digital silence says nothing about the room
            let n = noise.map { e > $0 ? min(e, $0 * 1.002) : e } ?? e
            noise = n
            loud.append(e > ratio * n)
        }
        rest.removeFirst(i)
    }

    /// Stretches of speech of some length within a time span, in seconds. Short bursts and short breaks don't count.
    public func speech(from: Double, to: Double, atLeast least: Double) -> [ClosedRange<Double>] {
        let a = max(0, Int(from * 50)), b = min(loud.count, Int(to * 50))
        guard b > a else { return [] }
        var out: [ClosedRange<Double>] = [], begin: Int?
        var count = (max(0, a - 7)..<min(loud.count, a + 7)).reduce(0) { $0 + (loud[$1] ? 1 : 0) } // around a frame: 7 before, 7 after
        for i in a...b {
            if i + 7 < loud.count, loud[i + 7] { count += 1 }
            let talking = i < b && count > 7
            if talking, begin == nil { begin = i }
            if !talking, let s = begin {
                if Double(i - s) / 50 >= least { out.append(Double(s) / 50...Double(i) / 50) }
                begin = nil
            }
            if i - 7 >= 0, i - 7 < loud.count, loud[i - 7] { count -= 1 }
        }
        return out
    }
}
