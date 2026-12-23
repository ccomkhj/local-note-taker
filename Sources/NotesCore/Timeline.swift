import Foundation

/// Keeps a track's sample count in step with the wall clock. Audio devices come and go during a call (headphones
/// plugged in, AirPods connecting); the hole that leaves is filled with silence so both tracks stay aligned.
public struct Timeline: Sendable {
    public let rate: Double
    public private(set) var samples = 0
    /// Smaller holes are ordinary jitter.
    static let tolerance = 0.25
    public init(rate: Double = Double(VoiceFeatures.sampleRate)) { self.rate = rate }

    public var seconds: Double { Double(samples) / rate }

    /// `time` is when the buffer's first sample was captured, in seconds since the recording began.
    /// Returns how many samples of silence must precede it.
    public mutating func silenceBefore(bufferAt time: Double, count: Int) -> Int {
        let gap = time - seconds
        let fill = gap > Timeline.tolerance ? Int(gap * rate) : 0
        samples += fill + count
        return fill
    }
}

/// The last stretch of a track's audio, held in memory only until its words have been attributed.
public struct AudioHistory: Sendable {
    private var buffer: [Float] = []
    private var firstSample = 0
    let capacity: Int, backlog: Int
    /// Audio from here on (seconds) still waits for its words, for example while a speech model is being downloaded.
    public var pendingFrom = 0.0
    /// Keeps `seconds`, or up to `backlog` seconds while the recognizer is behind.
    public init(seconds: Double, backlog: Double = 0) {
        capacity = Int(seconds * Double(VoiceFeatures.sampleRate))
        self.backlog = max(capacity, Int(backlog * Double(VoiceFeatures.sampleRate)))
    }

    public mutating func append(_ x: [Float]) {
        buffer += x
        if buffer.count > capacity * 5 / 4 {
            let pending = firstSample + buffer.count - Int(pendingFrom * Double(VoiceFeatures.sampleRate))
            let drop = buffer.count - min(max(capacity, pending), backlog)
            // In larger steps: moving the rest of the buffer costs time.
            guard drop > capacity / 4 else { return }
            buffer.removeFirst(drop)
            firstSample += drop
        }
    }
    /// Audio between two times, clipped to what's still held, and the time it actually starts at.
    public func slice(from: Double, to: Double) -> (audio: [Float], start: Double) {
        let r = Double(VoiceFeatures.sampleRate)
        let a = min(max(Int(from * r) - firstSample, 0), buffer.count), b = min(max(Int(to * r) - firstSample, a), buffer.count)
        return (Array(buffer[a..<b]), Double(firstSample + a) / r)
    }
}
