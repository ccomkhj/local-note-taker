import Foundation
import NotesCore
import os

/// Finished words, in seconds of the audio fed to the recognizer.
typealias OnWords = @Sendable ([Word]) async -> Void
/// What it currently thinks is being said; replaced by the next call or by finished words.
typealias OnPartial = @Sendable (String) -> Void

/// What a track needs from speech recognition. The app uses `Transcriber`; tests on machines too small for the models
/// use `ScriptedRecognizer`.
protocol Recognizer: Sendable {
    func feed(_ samples: [Float])
    /// Returns once every word spoken so far has been delivered; false if recognition broke off before that.
    func finish() async -> Bool
    /// Stop at once; what hasn't been delivered isn't wanted any more.
    func cancel() async
}

/// Speech recognition for one track, on this Mac.
///
/// The sound is cut into pieces of up to half a minute. For English, three recognizers write down each piece and decide
/// together (`WordVote`); for other languages it's one. Until a piece is complete, a quick look at it is shown.
final class Transcriber: Recognizer, @unchecked Sendable {
    private let engine: Engine
    private let language: String
    private let vocabulary: [String]
    private let onWords: OnWords, onPartial: OnPartial
    private let onProgress: @Sendable () -> Void, onFailure: @Sendable () -> Void
    private let chunker = Chunker()
    private let queue = DispatchQueue(label: "transcriber", qos: .userInitiated)

    // Confined to `queue`.
    private var audio: [Float] = []
    private var start = 0
    private var lookedAt = 0
    private var last: Task<Bool, Never>?
    private var looking = false, ended = false, cancelled = false
    private var piecesLeft = 0
    private var breakAfter = ProcessInfo.processInfo.environment["LNT_BREAK_AFTER"].flatMap(Double.init).map { Int($0 * 16000) }
    private static let didBreak = OSAllocatedUnfairLock(initialState: false)

    /// `onProgress` is called whenever some audio has been worked through, silence included.
    /// `onFailure` is called at most once, if recognition ends without having been asked to.
    private init(language: String, vocabulary: [String], engine: Engine, onWords: @escaping OnWords, onPartial: @escaping OnPartial,
                 onProgress: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable () -> Void) {
        self.language = language
        self.vocabulary = vocabulary
        self.engine = engine
        self.onWords = onWords
        self.onPartial = onPartial
        self.onProgress = onProgress
        self.onFailure = onFailure
        engine.retain()
    }
    deinit { engine.release() }

    static func recognizer(_ locale: Locale, vocabulary: [String], onWords: @escaping OnWords, onPartial: @escaping OnPartial,
                           onProgress: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable () -> Void) async throws -> any Recognizer {
        if ScriptedRecognizer.isOn { return ScriptedRecognizer(onWords: onWords, onPartial: onPartial) }
        guard let l = code(locale) else { throw AudioError("\(displayName(locale)) isn't one of the languages the app understands.") }
        guard await isInstalled(locale) else { throw AudioError("The speech models aren't installed yet.") }
        return Transcriber(language: l, vocabulary: vocabulary, engine: .shared, onWords: onWords, onPartial: onPartial, onProgress: onProgress, onFailure: onFailure)
    }

    func feed(_ x: [Float]) {
        queue.async { [self] in
            guard !ended else { return }
            if let n = breakAfter { // for testing recovery
                breakAfter = n - x.count
                if n <= x.count, !Self.didBreak.withLock({ let was = $0; $0 = true; return was }) { fail(); return }
            }
            audio += x
            // After a delay, minutes of audio arrive at once.
            while let n = chunker.cut(audio) { take(n) }
            look()
        }
    }

    /// Hands a piece over to be recognized. Pieces are delivered in order.
    private func take(_ n: Int) {
        let piece = Array(audio[..<n]), offset = Double(start) / Double(VoiceFeatures.sampleRate), before = last
        audio.removeFirst(n)
        start += n
        lookedAt = 0
        piecesLeft += 1
        last = Task { [weak self] in
            guard await before?.value ?? true, let self else { return false }
            guard !queue.sync(execute: { self.cancelled }) else { return false }
            do {
                let words = Self.isSilent(piece) ? [] : try await recognize(piece)
                queue.sync { self.piecesLeft -= 1 }
                onProgress()
                if !words.isEmpty { await onWords(words.map { Word($0.text, $0.start + offset, $0.end + offset) }) }
                return true
            } catch {
                log.error("recognizer: \(error.localizedDescription, privacy: .public)")
                queue.async { self.fail() }
                return false
            }
        }
    }

    private func recognize(_ piece: [Float]) async throws -> [Word] {
        let (language, vocabulary) = (language, vocabulary)
        let lead = try await engine.run { try $0.recognize(piece, with: .words, language: language, times: true) }.words
        guard !lead.isEmpty else { return [] }
        var others: [String] = []
        for f in ModelStore.opinions(for: language) {
            others.append(try await engine.run { try $0.recognize(piece, with: f, language: language, times: false, vocabulary: vocabulary) }.text)
            onProgress()
        }
        return WordVote.decide(lead, others, terms: vocabulary)
    }

    /// Every few seconds, a first impression of the piece that's still being spoken. Only when there's time for it.
    private func look() {
        guard !looking, piecesLeft == 0, audio.count - lookedAt >= 3 * VoiceFeatures.sampleRate, !Self.isSilent(audio) else { return }
        looking = true
        lookedAt = audio.count
        let now = audio, begin = start, language = language
        Task { [weak self, engine] in
            let text = try? await engine.run { try $0.recognize(now, with: .words, language: language, times: false).text }
            self?.looked(text, at: begin)
        }
    }
    private func looked(_ text: String?, at begin: Int) {
        queue.async { [self] in
            looking = false
            guard !ended, begin == start, let text, !text.isEmpty else { return }
            onPartial(text)
        }
    }

    /// Nothing but the faintest hiss: recognizers make things up when they get no speech at all.
    private static func isSilent(_ x: [Float]) -> Bool { !x.contains { abs($0) > 0.002 } }

    private func fail() {
        guard !ended else { return }
        ended = true
        onFailure()
    }

    func finish() async -> Bool {
        let (task, ok) = queue.sync { () -> (Task<Bool, Never>?, Bool) in
            guard !ended else { return (nil, false) }
            if !audio.isEmpty { take(audio.count) }
            ended = true
            return (last, true)
        }
        return ok ? await task?.value ?? true : false
    }

    func cancel() async { queue.sync { ended = true; cancelled = true; audio = [] } }

    // MARK: Languages and models

    /// What the recognizer knows, with the region most people would expect.
    private static let known = ["en-US", "de-DE", "fr-FR", "es-ES", "it-IT", "pt-PT", "nl-NL", "pl-PL", "el-GR", "ar-SA", "ja-JP", "zh-CN", "ko-KR", "vi-VN"]
    private static func code(_ l: Locale) -> String? {
        l.language.languageCode.map(\.identifier).flatMap { c in known.contains { $0.hasPrefix(c + "-") } ? c : nil }
    }
    static func languages() async -> [Locale] { known.map(Locale.init(identifier:)).sorted { displayName($0) < displayName($1) } }

    static func modelName(_ l: Locale) -> String {
        guard let c = code(l) else { return "none" }
        return ([.words] + ModelStore.opinions(for: c)).map(\.name).joined(separator: " + ")
    }
    static func displayName(_ l: Locale) -> String { Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier }

    static func isInstalled(_ l: Locale) async -> Bool {
        ScriptedRecognizer.isOn || code(l).map { ModelStore.files(for: $0).allSatisfy(ModelStore.has) } ?? false
    }
    static func install(_ l: Locale, progress: @escaping @MainActor (Double) -> Void) async throws {
        guard let c = code(l) else { throw AudioError("\(displayName(l)) isn't one of the languages the app understands.") }
        try await ModelStore.fetch(ModelStore.files(for: c), progress: progress)
    }

    /// How likely each of these languages is to be the one spoken, 0…1.
    static func confidence(_ audio: [Float], among ids: [String]) async throws -> [(language: String, confidence: Double)] {
        let codes = ids.map { code(Locale(identifier: $0)) }
        let p = try await Engine.shared.run { try $0.languages(audio, among: Array(Set(codes.compactMap { $0 }))) }
        return zip(ids, codes).compactMap { id, c in c.flatMap { p[$0] }.map { (id, $0) } }
    }
}
