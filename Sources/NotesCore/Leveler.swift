import Foundation

/// Brings quiet voices up to a normal level before they are recognized. Somebody across the table reaches the
/// microphone ten to thirty times weaker than somebody in front of it, and the recognizer takes much of that for silence.
/// Works on sound as it comes in; only ever makes it louder.
public struct Leveler: Sendable {
    /// How loud speech should be (RMS), and the most it's amplified.
    public var target: Float = 0.06, most: Float
    private static let frame = 320 // 20 ms
    /// How loud speech has been lately; nil until somebody has spoken.
    private var speech: Float?
    private var noise: Float?
    private var gain: Float = 1
    public init(most: Float = Leveler.room) { self.most = most }
    /// Enough for people across a table.
    public static let room: Float = 40
    /// For somebody at their own microphone: not enough to pull in the talk at the next desk.
    public static let near: Float = 4

    public mutating func process(_ x: [Float]) -> [Float] {
        var out = x
        for i in stride(from: 0, to: x.count, by: Leveler.frame) {
            let end = min(i + Leveler.frame, x.count)
            var e: Float = 0
            for j in i..<end { e += x[j] * x[j] }
            e = (e / Float(end - i)).squareRoot()
            let old = gain
            if e > 1e-6 { // digital silence says nothing about the room
                let n = noise.map { e > $0 ? min(e, $0 * 1.002) : e } ?? e
                noise = n
                if e > 2.5 * n {
                    // Quick when somebody louder begins, so nothing gets too loud; slow the other way.
                    speech = speech.map { $0 + (e - $0) * (e > $0 ? 0.2 : 0.012) } ?? e
                }
                if let speech { gain = min(most, max(1, target / speech)) }
            }
            let step = (gain - old) / Float(end - i)
            for j in i..<end { out[j] = Leveler.limit(x[j] * (old + step * Float(j - i + 1))) }
        }
        return out
    }

    /// Bends the loudest peaks instead of cutting them off.
    private static func limit(_ v: Float) -> Float {
        let a = abs(v)
        return a <= 0.5 ? v : (v < 0 ? -1 : 1) * (0.5 + 0.5 * tanh((a - 0.5) / 0.5))
    }
}
