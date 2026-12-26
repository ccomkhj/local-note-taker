import Foundation

/// Brings quiet voices up to a normal level before they are recognized. Somebody across the table reaches the
/// microphone ten to thirty times weaker than somebody in front of it, and the recognizer takes much of that for silence.
/// Works on sound as it comes in; only ever makes it louder.
public struct Leveler: Sendable {
    public struct Reach: Sendable {
        /// How loud speech should be (RMS), and the most it's amplified.
        var target: Float, most: Float
        /// For people around a table. Measured on office meetings: more than this finds hardly any more words.
        public static let room = Reach(target: 0.2, most: 80)
        /// For somebody at their own microphone: not enough to pull in the talk at the next desk.
        public static let near = Reach(target: 0.06, most: 4)
        /// Makes up for what `BareMicrophone` lacks and no more: up to 53 dB, to about what the Mac's microphone normally delivers.
        static let bare = Reach(target: 0.04, most: 450)
    }
    public var reach: Reach
    private static let frame = 320 // 20 ms
    /// How loud speech has been lately; nil until somebody has spoken.
    private var speech: Float?
    private var noise: Float?
    private var gain: Float = 1
    public init(_ reach: Reach = .room) { self.reach = reach }

    public mutating func process(_ x: [Float]) -> [Float] {
        var out = x
        for i in stride(from: 0, to: x.count, by: Leveler.frame) {
            let end = min(i + Leveler.frame, x.count)
            var e: Float = 0, peak: Float = 0
            for j in i..<end { e += x[j] * x[j]; peak = max(peak, abs(x[j])) }
            e = (e / Float(end - i)).squareRoot()
            // Somebody close by speaks right after a distant voice: down at once, not over the next few words.
            let ceiling = peak > 0 ? max(1, 2 / peak) : .infinity
            let old = min(gain, ceiling)
            if e > 1e-6 { // digital silence says nothing about the room
                let n = noise.map { e > $0 ? min(e, $0 * 1.002) : e } ?? e
                noise = n
                if e > 2.5 * n {
                    // Quick when somebody louder begins, so nothing gets too loud; slow the other way.
                    speech = speech.map { $0 + (e - $0) * (e > $0 ? 0.2 : 0.012) } ?? e
                }
                if let speech { gain = min(reach.most, max(1, reach.target / speech)) }
            }
            gain = min(gain, ceiling)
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

/// When another app has macOS clean up its voice, as Firefox does in calls, the Mac's own microphone delivers its three bare
/// microphones to everybody else instead of one finished signal. Those are 26 to 53 dB too quiet, depending on the Mac.
/// This brings them to the usual level and leaves every other microphone alone. It can begin and end while the device is open.
public struct BareMicrophone: Sendable {
    /// Kept while the microphone is back to normal: the next time it will lack about as much.
    private var leveler = Leveler(.bare)
    public init() {}

    /// Other devices with three channels, such as audio interfaces, deliver a normal level.
    public static func isBare(channels: Int, builtIn: Bool) -> Bool { builtIn && channels == 3 }

    /// 16 kHz mono sound that came from a device with so many channels.
    public mutating func process(_ x: [Float], channels: Int, builtIn: Bool) -> [Float] {
        BareMicrophone.isBare(channels: channels, builtIn: builtIn) ? leveler.process(x) : x
    }
}
