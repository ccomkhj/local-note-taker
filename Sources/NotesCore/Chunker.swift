import Foundation

/// Cuts a running recording into pieces a recognizer can take in one go, at quiet moments so that no word is split.
public struct Chunker: Sendable {
    /// Longer pieces give the recognizer more to go by; it can't take more than 35 seconds.
    public var longest = 30.0
    /// From here on, a real pause is good enough to cut at.
    public var enough = 12.0
    public var pause = 0.7
    private static let frame = VoiceFeatures.sampleRate / 50 // 20 ms
    public init() {}

    /// Where to cut the audio collected so far, in samples, or nil if it's better to wait for more.
    public func cut(_ x: [Float]) -> Int? {
        let n = x.count / Chunker.frame
        guard Double(n) / 50 >= enough else { return nil }
        let e = (0..<n).map { i in x[(i * Chunker.frame)..<((i + 1) * Chunker.frame)].reduce(Float(0)) { $0 + $1 * $1 } / Float(Chunker.frame) }
        // Quiet, for this recording: well below its louder moments.
        let sorted = e.sorted(), quiet = max(sorted[n * 9 / 10] * 0.01, 1e-9)
        let need = Int(pause * 50)
        var run = 0
        for i in Int(enough * 50) - 1 - need..<n {
            run = e[i] <= quiet ? run + 1 : 0
            if run >= need, Double(i) / 50 >= enough - 1 { return (i - need / 2) * Chunker.frame }
        }
        guard Double(n) / 50 >= longest else { return nil }
        // Nobody stops talking: the quietest tenth of a second near the end has to do.
        let from = Int((longest - 6) * 50), to = n - 5
        let at = (from..<to).min { a, b in e[a..<(a + 5)].reduce(0, +) < e[b..<(b + 5)].reduce(0, +) }!
        return (at + 2) * Chunker.frame
    }
}
