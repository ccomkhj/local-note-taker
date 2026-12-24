import AVFoundation
import NotesCore

/// Plays an audio file into a track as if it had been captured live, as fast as possible or at `LNT_PACE` times
/// real time. Used by `--transcribe`.
enum FilePlayer {
    static func play(_ url: URL, into pipe: TrackPipe, origin: Double) async throws {
        let pace = ProcessInfo.processInfo.environment["LNT_PACE"].flatMap(Double.init)
        var t = origin
        try await read(url) { x in
            pipe.receive(x, hostTime: t)
            t += Double(x.count) / Double(VoiceFeatures.sampleRate)
            if let pace { try? await Task.sleep(for: .seconds(Double(x.count) / Double(VoiceFeatures.sampleRate) / pace)) }
        }
    }

    /// The sound of a file in pieces, as the app hears it.
    static func read(_ url: URL, _ use: ([Float]) async -> Void) async throws {
        let f = try AVAudioFile(forReading: url)
        guard let resampler = Resampler(from: f.processingFormat.sampleRate) else { throw AudioError("Unsupported file.") }
        while f.framePosition < f.length {
            guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 4800) else { return }
            try f.read(into: b)
            if b.frameLength == 0 { break }
            await use(resampler.convert(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))))
        }
    }
}
