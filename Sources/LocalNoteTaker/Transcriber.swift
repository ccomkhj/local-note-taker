import AVFoundation
import CoreMedia
import NotesCore
import Speech

/// Finished words, in seconds of the audio fed to the recognizer.
typealias OnWords = @Sendable ([Word]) async -> Void
/// What it currently thinks is being said; replaced by the next call or by finished words.
typealias OnPartial = @Sendable (String) -> Void

/// What a track needs from speech recognition. The app uses `Transcriber`; tests on machines without Apple's speech
/// models use `ScriptedRecognizer`.
protocol Recognizer: Sendable {
    func feed(_ samples: [Float])
    /// Returns once every word spoken so far has been delivered.
    func finish() async
}

/// macOS's own on-device speech recognition for one track.
///
/// `SpeechTranscriber` is the model built for long conversations and distant voices. For languages it doesn't
/// cover, the dictation model stands in. Both run entirely on this Mac.
final class Transcriber: Recognizer, @unchecked Sendable {
    private let modules: [any SpeechModule]
    private let results: @Sendable (@escaping OnWords, @escaping OnPartial) async throws -> Void
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>
    private let feedInput: AsyncStream<AnalyzerInput>.Continuation
    private let format: AVAudioFormat
    private let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(VoiceFeatures.sampleRate), channels: 1, interleaved: false)!
    private let converter: AVAudioConverter?
    private var reader: Task<Void, Never>?

    init(locale: Locale, vocabulary: [String], onWords: @escaping OnWords, onPartial: @escaping OnPartial) async throws {
        let (module, results) = await Transcriber.module(locale)
        modules = [module]
        self.results = results
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: source) else {
            throw AudioError("The speech model for this language isn't installed yet.")
        }
        format = f
        converter = f == source ? nil : AVAudioConverter(from: source, to: f)
        (input, feedInput) = AsyncStream.makeStream()
        analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        if !vocabulary.isEmpty {
            let c = AnalysisContext()
            c.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(c)
        }
        reader = Task {
            do { try await results(onWords, onPartial) } catch {
                log.error("results: \(error.localizedDescription, privacy: .public)")
            }
        }
        try await analyzer.start(inputSequence: input)
    }

    func feed(_ x: [Float]) {
        guard !x.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(x.count)) else { return }
        b.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        guard let converter else { feedInput.yield(AnalyzerInput(buffer: b)); return }
        let cap = AVAudioFrameCount(Double(x.count) * format.sampleRate / source.sampleRate) + 64
        guard let o = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
        var given = false
        converter.convert(to: o, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return b
        }
        if o.frameLength > 0 { feedInput.yield(AnalyzerInput(buffer: o)) }
    }

    func finish() async {
        feedInput.finish()
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch {
            log.error("finish: \(error.localizedDescription, privacy: .public)")
            await analyzer.cancelAndFinishNow()
        }
        await reader?.value
    }

    // MARK: Choosing and installing the model

    static func recognizer(_ locale: Locale, vocabulary: [String], onWords: @escaping OnWords, onPartial: @escaping OnPartial) async throws -> any Recognizer {
        if ScriptedRecognizer.isOn { return ScriptedRecognizer(onWords: onWords, onPartial: onPartial) }
        return try await Transcriber(locale: locale, vocabulary: vocabulary, onWords: onWords, onPartial: onPartial)
    }

    private typealias Results = @Sendable (@escaping OnWords, @escaping OnPartial) async throws -> Void

    private static func module(_ locale: Locale) async -> (any SpeechModule, Results) {
        if SpeechTranscriber.isAvailable, let l = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let t = SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
            return (t, { onWords, onPartial in
                for try await r in t.results {
                    if r.isFinal { await onWords(words(r.text)) } else { onPartial(String(r.text.characters)) }
                }
            })
        }
        let l = await DictationTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        let t = DictationTranscriber(locale: l, contentHints: [.farField], transcriptionOptions: [.punctuation],
                                     reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
        return (t, { onWords, onPartial in
            for try await r in t.results {
                if r.isFinal { await onWords(words(r.text)) } else { onPartial(String(r.text.characters)) }
            }
        })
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
        return await AssetInventory.status(forModules: [module(locale).0]) == .installed
    }

    /// Asks macOS to fetch the language's speech model. It's shared with the rest of the system and kept up to date by it.
    static func install(_ locale: Locale, progress: @escaping @MainActor (Double) -> Void) async throws {
        let m = await module(locale).0
        var request: AssetInstallationRequest?
        do { request = try await AssetInventory.assetInstallationRequest(supporting: [m]) } catch {
            // macOS lets an app hold only a few languages at a time: let go of the others and ask again.
            for l in await AssetInventory.reservedLocales { await AssetInventory.release(reservedLocale: l) }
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
