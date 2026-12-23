import AVFoundation
import NotesCore

/// Plays an audio file into a track as if it had been captured live, faster than real time. Used by `--transcribe`.
enum FilePlayer {
    static func play(_ url: URL, into pipe: TrackPipe, origin: Double) throws {
        let f = try AVAudioFile(forReading: url)
        guard let resampler = Resampler(from: f.processingFormat.sampleRate) else { throw AudioError("Unsupported file.") }
        var t = origin
        while f.framePosition < f.length {
            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4800) else { return }
            try f.read(into: b)
            if b.frameLength == 0 { break }
            let x = resampler.convert(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))))
            pipe.receive(x, hostTime: t)
            t += Double(x.count) / Double(VoiceFeatures.sampleRate)
        }
    }
}
