import Foundation
import NotesCore
import os

/// One track from audio to attributed words: keeps time, feeds the recognizer, and works out who is speaking.
final class TrackPipe: @unchecked Sendable {
    struct Update: Sendable {
        /// Goes up when the track starts over in another language.
        var take: Int
        /// From when on the words of earlier takes are replaced.
        var takeStart: Double
        /// Belongs to the end of the previous update.
        var punctuation: String
        var words: [Word]
        var speakers: [Int]
        var voices: [SpeakerSeparator.Voice]
        /// Now and then: better speakers for all words of this take so far, these included.
        var revised: [Int]?
    }
    private let model: VoiceModel?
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
    private var language: (Locale, [String])?
    /// Counts recognizers, so that a late message from an old one can be told apart.
    private var generation = 0
    /// Words from recognizers before this one are no longer wanted.
    private var oldestValid = 0
    private var take = 0, takeStart = 0.0
    private var voices: SpeakerSeparator?
    /// Hears the sound as it is; goes on undisturbed when the recognizer changes.
    private let diarizer: Diarizer?
    /// Only the recognizer hears the louder version; it makes no difference for telling voices apart.
    private var leveler = Leveler(.near)
    private var finder = SpeechFinder()
    private var isRoom = false
    private var isEnding = false
    /// The finished words of this take.
    private var words: [Word] = []
    private var lastWordEnd = 0.0

    /// When the recognizer last gave a sign of life.
    private let progressAt = OSAllocatedUnfairLock(initialState: 0.0)
    /// Longer than loading a model or taking in half a minute of sound, for which there's no sign of life.
    private static let patience = 60.0
    /// How much audio the recognizer has been given.
    private var fed = 0.0
    private let levelLock = OSAllocatedUnfairLock(initialState: (level: Float(0), heardAt: -1.0, isMuted: false, loud: 0.0))
    /// While muted, the track goes on in silence.
    var isMuted: Bool {
        get { levelLock.withLock { $0.isMuted } }
        set { levelLock.withLock { $0.isMuted = newValue } }
    }
    /// Whether everybody around the Mac should be heard, or only the person at the microphone.
    func listen(toRoom room: Bool) {
        queue.async {
            self.isRoom = room
            self.leveler.reach = room ? .room : .near
        }
    }
    /// Recent loudness, 0…1, for the meter.
    var level: Float { levelLock.withLock { $0.level } }
    /// Host time of the last buffer that wasn't digital silence.
    var heardAt: Double { levelLock.withLock { $0.heardAt } }

    /// How many seconds of real sound there have been.
    var loudSeconds: Double { levelLock.withLock { $0.loud } }

    /// `origin` is the host time at which the recording began.
    init(name: String, origin: Double, model: VoiceModel?, onUpdate: @escaping @Sendable (Update) async -> Void, onPartial: @escaping @Sendable (String) -> Void) {
        self.origin = origin
        self.onUpdate = onUpdate
        self.onPartial = { [progressAt] s in
            progressAt.withLock { $0 = HostClock.now }
            onPartial(s)
        }
        self.model = model
        voices = model.map { SpeakerSeparator(model: $0) }
        diarizer = model != nil && ModelStore.has(.speakers) && !ScriptedRecognizer.isOn ? Diarizer() : nil
        queue = DispatchQueue(label: "track.\(name)", qos: .userInitiated)
    }

    /// Sets or replaces the recognizer; a new language picks up where the old one left off.
    func setLanguage(_ locale: Locale, vocabulary: [String]) async throws {
        await endRecognizer()
        await onQueue { self.language = (locale, vocabulary) }
        try await openRecognizer()
    }

    /// Starts recognizing with whatever audio is waiting.
    private func openRecognizer() async throws {
        let (language, id, start) = await onQueue { () -> ((Locale, [String])?, Int, Double) in
            self.generation += 1
            return (self.language, self.generation, self.timeline.seconds - Double(self.waiting.count) / Double(VoiceFeatures.sampleRate))
        }
        guard let language else { return }
        let new = try await Transcriber.recognizer(language.0, vocabulary: language.1, onWords: { [weak self] in await self?.finished($0, offset: start, from: id) },
                                                   onPartial: onPartial,
                                                   onProgress: { [progressAt] in progressAt.withLock { $0 = HostClock.now } },
                                                   onFailure: { [weak self] in self?.failed(id) })
        await onQueue {
            guard id == self.generation else { Task { await new.cancel() }; return }
            new.feed(self.leveler.process(self.waiting))
            self.fed = Double(self.waiting.count) / Double(VoiceFeatures.sampleRate)
            self.waiting = []
            self.recognizer = new
        }
    }

    /// Recognition broke off in the middle. Everything after the last finished word is still in memory: start over from there.
    private func failed(_ id: Int) {
        log.error("recognizer failed, starting a new one")
        queue.async { [self] in
            guard id == generation else { return }
            generation += 1
            replayUnfinished()
            reopen(after: 0.2)
        }
    }
    private func replayUnfinished() {
        recognizer = nil
        waiting = history.slice(from: lastWordEnd, to: timeline.seconds + 1).audio
    }
    /// Keeps trying: it may only be short of resources for a while.
    private func reopen(after delay: Double) {
        let id = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, await onQueue({ self.generation == id && !self.isEnding }) else { return }
            do { try await openRecognizer() } catch {
                log.error("reopen recognizer: \(error.localizedDescription, privacy: .public)")
                await onQueue { self.reopen(after: min(delay * 2, 10)) }
            }
        }
    }

    /// Lets go of the recognizer for a while. Nothing is lost: the next one starts after the last finished word.
    func pause() async {
        let old = await onQueue { () -> (any Recognizer)? in
            self.generation += 1
            self.oldestValid = self.generation
            defer { self.replayUnfinished() }
            return self.recognizer
        }
        await old?.cancel()
    }
    func resume() async {
        do { try await openRecognizer() } catch {
            log.error("resume: \(error.localizedDescription, privacy: .public)")
            await onQueue { self.reopen(after: 1) }
        }
    }

    /// Starts over in another language with all the audio still in memory. Returns the number of the new take and the
    /// time from which on earlier words are replaced.
    func startOver(_ locale: Locale, vocabulary: [String]) async -> (take: Int, from: Double) {
        await pause()
        let r = await onQueue { () -> (Int, Double) in
            let all = self.history.slice(from: 0, to: self.timeline.seconds + 1)
            self.waiting = all.audio
            self.lastWordEnd = all.start
            self.history.pendingFrom = all.start
            self.voices = self.model.map { SpeakerSeparator(model: $0) }
            self.language = (locale, vocabulary)
            self.take += 1
            self.words = []
            self.takeStart = all.start
            return (self.take, all.start)
        }
        await resume()
        return r
    }

    /// The latest stretch of sound, for finding out what language it is.
    func recentAudio(_ seconds: Double) async -> [Float] {
        await onQueue { self.history.slice(from: self.timeline.seconds - seconds, to: self.timeline.seconds + 1).audio }
    }
    var separator: SpeakerSeparator? { queue.sync { voices } }

    /// Gets the last words out of the recognizer. If that fails, the unfinished audio is waiting for the next one.
    private func endRecognizer() async {
        let old = await onQueue { () -> (any Recognizer)? in
            self.generation += 1
            defer { self.recognizer = nil }
            return self.recognizer
        }
        if let old, await !finish(old) {
            await onQueue {
                self.oldestValid = self.generation
                self.replayUnfinished()
            }
        }
    }

    /// Like `finish`, but gives up on a recognizer that has gone silent: a failed one may never answer.
    private func finish(_ r: any Recognizer) async -> Bool {
        // One that never got any audio doesn't answer at all. That's normal: the Mac may not have played a sound.
        if await onQueue({ self.fed == 0 }) {
            Task { await r.cancel() }
            return true
        }
        let result = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        Task {
            let ok = await r.finish()
            result.withLock { $0 = ok }
        }
        progressAt.withLock { $0 = HostClock.now }
        while true {
            if let ok = result.withLock({ $0 }) { return ok }
            // It may have a lot left to do, or be waiting for the other track. That's no reason to give up as long as the
            // engine gets on: starting over would only add to the work.
            if HostClock.now - max(progressAt.withLock { $0 }, Engine.shared.aliveAt) > TrackPipe.patience {
                log.error("recognizer hangs, giving up on it")
                Task { await r.cancel() }
                return false
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func receive(_ x: [Float], hostTime: Double) {
        let x = isMuted ? [Float](repeating: 0, count: x.count) : x
        queue.async { [self] in
            let fill = min(timeline.silenceBefore(bufferAt: hostTime - origin, count: x.count), 3600 * VoiceFeatures.sampleRate)
            if fill > 0 { push([Float](repeating: 0, count: fill)) }
            push(x)
            let peak = x.reduce(Float(0)) { max($0, abs($1)) }
            // -60…0 dB on a 0…1 scale
            let sound = peak > 0, l = max(0, min(1, 1 + log10(max(peak, 1e-6)) / 3))
            levelLock.withLock {
                $0.level = max(l, $0.level * 0.85)
                if sound { $0.heardAt = hostTime }
                if peak > 0.01 { $0.loud += Double(x.count) / Double(VoiceFeatures.sampleRate) }
            }
        }
    }

    private func push(_ x: [Float]) {
        history.append(x)
        finder.process(x)
        diarizer?.feed(x)
        if let recognizer {
            recognizer.feed(leveler.process(x))
            fed += Double(x.count) / Double(VoiceFeatures.sampleRate)
        } else { waiting += x }
    }

    private func finished(_ raw: [Word], offset: Double, from id: Int) async {
        progressAt.withLock { $0 = HostClock.now }
        let (punctuation, phrase) = Word.attachPunctuation(raw)
        let lose = id == 1 ? TrackPipe.loseAfter ?? .infinity : .infinity
        let words = phrase.map { Word($0.text, $0.start + offset, $0.end + offset) }.filter { $0.start <= lose }
        guard !words.isEmpty || !punctuation.isEmpty else { return }
        let state = await onQueue { () -> (slice: (audio: [Float], start: Double), voices: SpeakerSeparator?, take: (Int, Double), all: [Word], missed: [Missed])? in
            guard id >= self.oldestValid else { return nil }
            guard let a = words.first, let b = words.last else { return (([], 0), self.voices, (self.take, self.takeStart), [], []) }
            var missed = self.missed(from: self.lastWordEnd, to: a.start)
            for (x, y) in zip(words, words.dropFirst()) { missed += self.missed(from: x.end, to: y.start) }
            self.words += words
            self.lastWordEnd = max(self.lastWordEnd, b.end)
            self.history.pendingFrom = self.lastWordEnd - 1
            return (self.history.slice(from: a.start - 1, to: b.end + 1), self.voices, (self.take, self.takeStart), self.words, missed)
        }
        guard let state else { return }
        if let t = await diarizer?.turns() { state.voices?.turns = t }
        for m in state.missed { state.voices?.listen(to: m.stretches, audio: m.audio, start: m.start) }
        let speakers = words.isEmpty ? [] : state.voices?.add(words: words, audio: state.slice.audio, audioStart: state.slice.start)
            ?? [Int](repeating: 0, count: words.count)
        let revised = words.isEmpty ? nil : state.voices?.refine(words: state.all)
        await onUpdate(Update(take: state.take.0, takeStart: state.take.1, punctuation: punctuation, words: words, speakers: speakers, voices: state.voices?.liveVoices ?? [],
                              revised: revised))
    }

    private typealias Missed = (stretches: [ClosedRange<Double>], audio: [Float], start: Double)
    /// Speech between two words that the recognizer made nothing of. Only in a room, where that happens a lot; in a call
    /// it would mostly be music and other sounds. On `queue`.
    private func missed(from: Double, to: Double) -> [Missed] {
        guard isRoom, to - from >= 1 else { return [] }
        // Not the edges, which still belong to the words.
        let found = finder.speech(from: from + 0.15, to: to - 0.15, atLeast: 1)
        guard let a = found.first?.lowerBound, let b = found.last?.upperBound else { return [] }
        let s = history.slice(from: a, to: b)
        return [(found, s.audio, s.start)]
    }

    func finish() async {
        await onQueue { self.isEnding = true }
        await endRecognizer()
        await onQueue { self.replayLostEnd() }
        // Anything left over comes from a recognizer that failed or never got to start.
        for attempt in 0..<4 {
            guard await onQueue({ self.waiting.contains { abs($0) > 0.001 } }) else { break }
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            do { try await openRecognizer() } catch { continue }
            await endRecognizer()
        }
        let (rest, voices) = await onQueue { (self.words.isEmpty ? [] : self.missed(from: self.lastWordEnd, to: self.timeline.seconds), self.voices) }
        for m in rest { voices?.listen(to: m.stretches, audio: m.audio, start: m.start) }
        if let t = await diarizer?.turns(end: true) { voices?.turns = t }
    }

    /// For testing `replayLostEnd`: the first recognizer's words from this time on are lost.
    private static let loseAfter = ProcessInfo.processInfo.environment["LNT_LOSE_AFTER"].flatMap(Double.init)

    /// Now and then a recognizer ends without the last sentence. The sound is still in memory: have it heard again.
    private func replayLostEnd() {
        guard !words.isEmpty, waiting.isEmpty else { return }
        let end = timeline.seconds
        let lost = finder.speech(from: max(lastWordEnd + 0.2, end - 60), to: end, atLeast: 0.5)
        let seconds = lost.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        log.notice("sound until \(end, privacy: .public), words until \(self.lastWordEnd, privacy: .public), speech after that \(seconds, privacy: .public)")
        guard let from = lost.first?.lowerBound, seconds >= 1 else { return }
        let s = history.slice(from: max(from - 0.3, lastWordEnd), to: end + 1)
        waiting = s.audio
    }

    private func onQueue<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: body()) } }
    }
}
