import AVFoundation
import CoreMedia
import NotesCore
import os
import Speech

/// Finished words, in seconds of the audio fed to the recognizer.
typealias OnWords = @Sendable ([Word]) async -> Void
/// What it currently thinks is being said; replaced by the next call or by finished words.
typealias OnPartial = @Sendable (String) -> Void

/// What a track needs from speech recognition. The app uses `Transcriber`; tests on machines without Apple's speech
/// models use `ScriptedRecognizer`.
protocol Recognizer: Sendable {
    func feed(_ samples: [Float])
    /// Returns once every word spoken so far has been delivered; false if recognition broke off before that.
    func finish() async -> Bool
    /// Stop at once; what hasn't been delivered isn't wanted any more.
    func cancel() async
}

/// macOS's own on-device speech recognition for one track.
///
/// `SpeechTranscriber` is the model built for long conversations and distant voices. For languages it doesn't
/// cover, the dictation model stands in. Both run entirely on this Mac.
final class Transcriber: Recognizer, @unchecked Sendable {
    private let modules: [any SpeechModule]
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let feedInput: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(VoiceFeatures.sampleRate), channels: 1, interleaved: false)!
    private let converter: AVAudioConverter?
    private var reader: Task<Bool, Never>?
    private let finishing = OSAllocatedUnfairLock(initialState: false)
    private var breakAfter = ProcessInfo.processInfo.environment["LNT_BREAK_AFTER"].flatMap(Double.init).map { Int($0 * 16000) }
    private static let didBreak = OSAllocatedUnfairLock(initialState: false)
    private let isBroken = OSAllocatedUnfairLock(initialState: false)

    /// `onProgress` is called whenever some audio has been worked through, silence included.
    /// `onFailure` is called at most once, if recognition ends without having been asked to.
    init(locale: Locale, vocabulary: [String], onWords: @escaping OnWords, onPartial: @escaping OnPartial, onProgress: @escaping @Sendable () -> Void,
         onFailure: @escaping @Sendable () -> Void) async throws {
        let (module, results) = await Transcriber.module(locale)
        modules = [module]
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: source) else {
            throw AudioError("The speech model for this language isn't installed yet.")
        }
        format = f
        converter = f == source ? nil : AVAudioConverter(from: source, to: f)
        (input, feedInput) = AsyncStream.makeStream()
        analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .lingering))
        await analyzer.setVolatileRangeChangedHandler { _, _, _ in onProgress() }
        if !vocabulary.isEmpty {
            let c = AnalysisContext()
            c.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(c)
        }
        reader = Task { [finishing, isBroken] in
            var ok = true
            do { try await results { if $1 { await onWords(Transcriber.words($0)) } else { onPartial(String($0.characters)) } } } catch {
                log.error("results: \(error.localizedDescription, privacy: .public)")
                ok = false
            }
            if !finishing.withLock({ $0 }) { onFailure(); return false }
            return ok && !isBroken.withLock { $0 }
        }
        do { try await analyzer.start(inputSequence: input) } catch {
            finishing.withLock { $0 = true } // reported by throwing
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    func feed(_ x: [Float]) {
        if let n = breakAfter { // for testing recovery
            breakAfter = n - x.count
            if n <= x.count, !Transcriber.didBreak.withLock({ let was = $0; $0 = true; return was }) {
                breakAfter = nil
                isBroken.withLock { $0 = true }
                Task { [analyzer] in await analyzer.cancelAndFinishNow() }
            }
        }
        // In pieces of a second at most: after a delay, minutes of audio arrive at once.
        for i in stride(from: 0, to: x.count, by: VoiceFeatures.sampleRate) {
            let piece = Array(x[i..<min(x.count, i + VoiceFeatures.sampleRate)])
            if let b = Transcriber.convert(piece, from: source, to: format, using: converter) { feedInput.yield(AnalyzerInput(buffer: b)) }
        }
    }

    private static func convert(_ x: [Float], from source: AVAudioFormat, to format: AVAudioFormat, using converter: AVAudioConverter?) -> AVAudioPCMBuffer? {
        guard !x.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(x.count)) else { return nil }
        b.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        guard let converter else { return b }
        let cap = AVAudioFrameCount(Double(x.count) * format.sampleRate / source.sampleRate) + 64
        guard let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return nil }
        var given = false
        converter.convert(to: o, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return b
        }
        return o.frameLength > 0 ? o : nil
    }

    func finish() async -> Bool {
        finishing.withLock { $0 = true }
        feedInput.finish()
        Task { [analyzer] in
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch {
                log.error("finish: \(error.localizedDescription, privacy: .public)")
                await analyzer.cancelAndFinishNow()
            }
        }
        // The results end when the analyzer is done, for better or worse. Waiting for the analyzer itself isn't safe:
        // once it has failed it may never answer.
        return await reader?.value ?? false
    }

    func cancel() async {
        finishing.withLock { $0 = true }
        feedInput.finish()
        await analyzer.cancelAndFinishNow()
    }

    // MARK: Choosing and installing the model

    static func recognizer(_ locale: Locale, vocabulary: [String], onWords: @escaping OnWords, onPartial: @escaping OnPartial,
                           onProgress: @escaping @Sendable () -> Void, onFailure: @escaping @Sendable () -> Void) async throws -> any Recognizer {
        if ScriptedRecognizer.isOn { return ScriptedRecognizer(onWords: onWords, onPartial: onPartial) }
        return try await Transcriber(locale: locale, vocabulary: vocabulary, onWords: onWords, onPartial: onPartial, onProgress: onProgress, onFailure: onFailure)
    }

    /// Reads a module's results to the end; the flag says whether the text is final.
    private typealias Results = @Sendable (@escaping @Sendable (AttributedString, Bool) async -> Void) async throws -> Void

    private static func module(_ locale: Locale) async -> (any SpeechModule, Results) {
        if SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let t = SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [.volatileResults],
                                      attributeOptions: [.audioTimeRange, .transcriptionConfidence])
            return (t, { use in for try await r in t.results { await use(r.text, r.isFinal) } })
        }
        let l = await DictationTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        let t = DictationTranscriber(locale: l, contentHints: ProcessInfo.processInfo.environment["LNT_HINT"] == "none" ? [] : [.farField], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults],
                                     attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        return (t, { use in for try await r in t.results { await use(r.text, r.isFinal) } })
    }

    /// How sure Apple's recognizer for a language is about a piece of audio, 0…1, and what it understood.
    static func confidence(_ audio: [Float], _ locale: Locale) async throws -> (Double, String) {
        let (module, results) = await module(locale)
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(VoiceFeatures.sampleRate), channels: 1, interleaved: false)!
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: source),
              let buffer = convert(audio, from: source, to: format, using: format == source ? nil : AVAudioConverter(from: source, to: format)) else {
            throw AudioError("No speech model for \(locale.identifier).")
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let reader = Task { () -> (Double, String) in
            let sum = OSAllocatedUnfairLock(initialState: (score: 0.0, weight: 0.0, text: ""))
            try await results { text, isFinal in
                guard isFinal else { return }
                sum.withLock { x in
                    for run in text.runs {
                        let t = String(text[run.range].characters)
                        x.text += t
                        guard let c = run.transcriptionConfidence, let r = run.audioTimeRange, r.duration.isNumeric else { continue }
                        x.score += c * r.duration.seconds
                        x.weight += r.duration.seconds
                    }
                }
            }
            return sum.withLock { ($0.weight > 0 ? $0.score / $0.weight : 0, $0.text) }
        }
        let (stream, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        feed.yield(AnalyzerInput(buffer: buffer))
        feed.finish()
        do {
            try await analyzer.start(inputSequence: stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await reader.value
    }

    private static func words(_ text: AttributedString) -> [Word] {
        var out: [Word] = []
        for run in text.runs {
            let s = String(text[run.range].characters)
            if let r = run.audioTimeRange, r.start.isNumeric, r.end.isNumeric {
                out += Word.split(s, r.start.seconds, r.end.seconds)
            } else if !out.isEmpty {
                out[out.count - 1].text += s // stray spacing or punctuation
            }
        }
        // Results are separate phrases: make sure they don't run into the previous one.
        if let f = out.first, TurnBuilder.needsSpace("a", f.text) { out[0].text = " " + f.text }
        return out
    }

    static func languages() async -> [Locale] {
        var all = await SpeechTranscriber.supportedLocales
        for l in await DictationTranscriber.supportedLocales
        where !all.contains(where: { $0.identifier(.bcp47) == l.identifier(.bcp47) }) { all.append(l) }
        return all.sorted { displayName($0) < displayName($1) }
    }

    static func modelName(_ l: Locale) async -> String { String(describing: type(of: await module(l).0)) }

    static func displayName(_ l: Locale) -> String {
        Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier
    }

    static func isInstalled(_ locale: Locale) async -> Bool {
        if ScriptedRecognizer.isOn { return true }
        let m = await module(locale).0
        guard await AssetInventory.status(forModules: [m]) == .installed else { return false }
        // The model may be here because of another app. This one still has to claim the language.
        if let l = (m as? any LocaleDependentSpeechModule)?.selectedLocales.first, await !AssetInventory.reservedLocales.contains(where: { $0.identifier(.bcp47) == l.identifier(.bcp47) }) {
            do { try await AssetInventory.reserve(locale: l) } catch { return false } // `install` makes room
        }
        return true
    }

    /// Asks macOS to fetch the language's speech model. It's shared with the rest of the system and kept up to date by it.
    /// `keeping` are other languages the user wants, not to be given up for this one.
    static func install(_ locale: Locale, keeping: [Locale] = [], progress: @escaping @MainActor (Double) -> Void) async throws {
        let m = await module(locale).0
        var request: AssetInstallationRequest?
        do { request = try await AssetInventory.assetInstallationRequest(supporting: [m]) } catch {
            // macOS lets an app hold only a few languages at a time: let go of the others and ask again.
            let keep = Set(keeping.map { $0.identifier(.bcp47) })
            for l in await AssetInventory.reservedLocales where !keep.contains(l.identifier(.bcp47)) { await AssetInventory.release(reservedLocale: l) }
            request = try await AssetInventory.assetInstallationRequest(supporting: [m])
        }
        guard let request else { return }
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watch.cancel() }
        try await request.downloadAndInstall()
    }
}
