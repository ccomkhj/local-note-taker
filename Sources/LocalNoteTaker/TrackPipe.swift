import Foundation
import NotesCore
import os

/// One track from audio to attributed words: keeps time, feeds the recognizer, and works out who is speaking.
final class TrackPipe: @unchecked Sendable {
    struct Update: Sendable {
        /// Belongs to the end of the previous update.
        var punctuation: String
        var words: [Word]
        var speakers: [Int]
        var voices: [SpeakerSeparator.Voice]
    }
    let separator: SpeakerSeparator?
    private let origin: Double
    private let onUpdate: @Sendable (Update) async -> Void
    private let onPartial: @Sendable (String) -> Void
    private let queue: DispatchQueue

    // Confined to `queue`.
    private var timeline = Timeline()
    private var history = AudioHistory(seconds: 90, backlog: 1800)
    private var recognizer: (any Recognizer)?
    private var offset = 0.0
    /// Audio that arrived before the recognizer was ready, so the first words aren't lost.
    private var waiting: [Float] = []

    private let levelLock = OSAllocatedUnfairLock(initialState: (level: Float(0), heardAt: -1.0))
    /// Recent loudness, 0…1, for the meter.
    var level: Float { levelLock.withLock { $0.level } }
    /// Host time of the last buffer that wasn't digital silence.
    var heardAt: Double { levelLock.withLock { $0.heardAt } }

    /// `origin` is the host time at which the recording began.
    init(name: String, origin: Double, model: VoiceModel?, onUpdate: @escaping @Sendable (Update) async -> Void, onPartial: @escaping @Sendable (String) -> Void) {
        self.origin = origin
        self.onUpdate = onUpdate
        self.onPartial = onPartial
        separator = model.map { SpeakerSeparator(model: $0) }
        queue = DispatchQueue(label: "track.\(name)", qos: .userInitiated)
    }

    /// Sets or replaces the recognizer; a new language picks up where the old one left off.
    func setLanguage(_ locale: Locale, vocabulary: [String]) async throws {
        let old = await onQueue { () -> (any Recognizer)? in
            defer { self.recognizer = nil }
            return self.recognizer
        }
        await old?.finish()
        let start = await onQueue { self.timeline.seconds - Double(self.waiting.count) / Double(VoiceFeatures.sampleRate) }
        let new = try await Transcriber.recognizer(locale, vocabulary: vocabulary, onWords: { [weak self] in await self?.finished($0, offset: start) },
                                        onPartial: onPartial)
        await onQueue {
            new.feed(self.waiting)
            self.waiting = []
            self.recognizer = new
        }
    }

    func receive(_ x: [Float], hostTime: Double) {
        queue.async { [self] in
            let fill = min(timeline.silenceBefore(bufferAt: hostTime - origin, count: x.count), 3600 * VoiceFeatures.sampleRate)
            if fill > 0 { push([Float](repeating: 0, count: fill)) }
            push(x)
            var peak: Float = 0
            for v in x { peak = max(peak, abs(v)) }
            // -60…0 dB on a 0…1 scale
            let sound = peak > 0, l = max(0, min(1, 1 + log10(max(peak, 1e-6)) / 3))
            levelLock.withLock {
                $0.level = max(l, $0.level * 0.85)
                if sound { $0.heardAt = hostTime }
            }
        }
    }

    private func push(_ x: [Float]) {
        history.append(x)
        if let recognizer { recognizer.feed(x) } else { waiting += x }
    }

    private func finished(_ raw: [Word], offset: Double) async {
        let (punctuation, phrase) = Word.attachPunctuation(raw)
        guard !phrase.isEmpty else {
            if !punctuation.isEmpty { await onUpdate(Update(punctuation: punctuation, words: [], speakers: [], voices: separator?.liveVoices ?? [])) }
            return
        }
        let words = phrase.map { Word($0.text, $0.start + offset, $0.end + offset) }
        let slice = await onQueue {
            self.history.pendingFrom = words[words.count - 1].end - 1
            return self.history.slice(from: words[0].start - 1, to: words[words.count - 1].end + 1)
        }
        let speakers = separator?.add(words: words, audio: slice.audio, audioStart: slice.start) ?? [Int](repeating: 0, count: words.count)
        await onUpdate(Update(punctuation: punctuation, words: words, speakers: speakers, voices: separator?.liveVoices ?? []))
    }

    func finish() async {
        let t = await onQueue { () -> (any Recognizer)? in
            defer { self.recognizer = nil }
            return self.recognizer
        }
        await t?.finish()
    }

    private func onQueue<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: body()) } }
    }
}
