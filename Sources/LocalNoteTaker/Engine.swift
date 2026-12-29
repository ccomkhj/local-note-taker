import CTranscribe
import Foundation
import NotesCore
import os

/// The seam to transcribe.cpp, which runs the speech models on this Mac: nothing else in the app knows about it.
///
/// Both tracks share the models, and the graphics processor does one thing at a time, so all work goes through one queue.
/// The models take up a few gigabytes; they're loaded for a recording and let go soon after it.
final class Engine: @unchecked Sendable {
    static let shared = Engine()
    private let queue = DispatchQueue(label: "engine", qos: .userInitiated)
    // Confined to `queue`.
    private var models: [ModelStore.File: OpaquePointer] = [:]
    private var sessions: [ModelStore.File: OpaquePointer] = [:]
    fileprivate var diarizing: Set<OpaquePointer> = []
    private var users = 0
    private var isOver = false
    private let alive = OSAllocatedUnfairLock(initialState: 0.0)
    /// When it last got on with anything, for whichever track. A slow Mac may need long for a piece, but not for a word.
    var aliveAt: Double { alive.withLock { $0 } }
    /// Longer than loading a model or taking in half a minute of sound, for which there's no sign of life.
    private static let patience = ProcessInfo.processInfo.environment["LNT_PATIENCE"].flatMap(Double.init) ?? 60
    /// For testing what happens when the library hangs: it does so after this many seconds of its first recording.
    private static let hangAfter = ProcessInfo.processInfo.environment["LNT_HANG_AFTER"].flatMap(Double.init)

    /// Waits for something that needs the engine, but gives up (nil) once nothing has moved for a minute, neither here nor,
    /// going by `lastSign`, with whoever asks. The library can hang, and that mustn't cost anybody the note.
    static func unlessStuck<T: Sendable>(_ what: String, lastSign: @escaping @Sendable () -> Double = { 0 }, _ work: @escaping @Sendable () async -> T) async -> T? {
        // Given up on before: don't wait as long again for each of the things still to be done, only see whether it's back.
        if shared.wasStuck.withLock({ $0 }) {
            guard await Patience.wait(patience / 6, now: { HostClock.now }, lastSign: { 0 }, for: { (try? await shared.run { _ in true }) ?? false }) == true else { return nil }
            shared.wasStuck.withLock { $0 = false }
        }
        let r = await Patience.wait(patience, now: { HostClock.now }, lastSign: { max(lastSign(), shared.aliveAt) }, for: work)
        if r == nil {
            log.error("\(what, privacy: .public) hangs, giving up on it")
            shared.wasStuck.withLock { $0 = true }
        }
        return r
    }
    private let wasStuck = OSAllocatedUnfairLock(initialState: false)

    private init() {
        // Its running commentary is of no interest; failures come back as status codes.
        transcribe_log_set({ _, _, _ in }, nil)
    }

    /// In order, without waiting for it.
    func post(_ body: @escaping (Engine) -> Void) { queue.async { body(self); self.signOfLife() } }
    private func signOfLife() { alive.withLock { $0 = HostClock.now } }
    func run<T>(_ body: @escaping (Engine) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { let r = Result { try body(self) }; self.signOfLife(); c.resume(with: r) } }
    }

    /// Keeps the models in memory until as many `release`s.
    func retain() {
        queue.async { self.users += 1 }
        if let s = Self.hangAfter { queue.asyncAfter(deadline: .now() + s) { while true { sleep(60) } } }
    }
    func release() {
        queue.asyncAfter(deadline: .now() + 20) { [self] in
            users -= 1
            if users == 0 { unload() }
        }
    }
    /// Before the app quits: the graphics driver crashes if models are still around then. If the engine is too busy to let
    /// go of them, or stuck, this ends the program right here, without the driver getting a say.
    func shutDown(code: Int32 = 0) {
        let done = DispatchSemaphore(value: 0)
        queue.async { self.isOver = true; self.unload(); done.signal() }
        if done.wait(timeout: .now() + 5) == .success { return }
        log.notice("quitting while the engine is busy")
        fflush(stdout)
        _exit(code)
    }

    private func unload() {
        for s in diarizing { transcribe_diarize_session_free(s) }
        for s in sessions.values { transcribe_session_free(s) }
        for m in models.values { transcribe_model_free(m) }
        diarizing = []
        sessions = [:]
        models = [:]
    }

    // MARK: On the queue

    static func check(_ s: transcribe_status, _ what: String) throws {
        guard s == TRANSCRIBE_OK else { throw AudioError("\(what): \(String(cString: transcribe_status_string(Int32(s.rawValue))))") }
    }

    fileprivate func model(_ f: ModelStore.File) throws -> OpaquePointer {
        if let m = models[f] { return m }
        guard !isOver else { throw CancellationError() }
        var p = transcribe_model_load_params(), m: OpaquePointer?
        transcribe_model_load_params_init(&p)
        try Engine.check(transcribe_model_load_file(ModelStore.url(f).path, &p, &m), "Loading \(f.name)")
        models[f] = m!
        return m!
    }

    private func session(_ f: ModelStore.File) throws -> OpaquePointer {
        if let s = sessions[f] { return s }
        var p = transcribe_session_params(), s: OpaquePointer?
        transcribe_session_params_init(&p)
        try Engine.check(transcribe_session_init(try model(f), &p, &s), "Preparing \(f.name)")
        sessions[f] = s!
        // Asked after every word whether to stop. Never; but it shows that the work goes on.
        transcribe_set_abort_callback(s, { Unmanaged<Engine>.fromOpaque($0!).takeUnretainedValue().signOfLife(); return false }, Unmanaged.passUnretained(self).toOpaque())
        signOfLife() // loading takes a while, too
        return s!
    }

    /// Recognizes up to half a minute of sound. Word times are only given where the model has them.
    func recognize(_ audio: [Float], with f: ModelStore.File, language: String, times: Bool, vocabulary: [String] = []) throws -> (text: String, words: [Word]) {
        let s = try session(f)
        var p = transcribe_run_params()
        transcribe_run_params_init(&p)
        p.timestamps = times ? TRANSCRIBE_TIMESTAMPS_WORD : TRANSCRIBE_TIMESTAMPS_NONE
        let terms = transcribe_model_supports(try model(f), TRANSCRIBE_FEATURE_VOCABULARY) ? vocabulary : []
        let copies = terms.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let status = copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { v in
            language.withCString { l in
                if f.takesLanguage { p.language = l }
                if !v.isEmpty { p.vocabulary = v.baseAddress; p.n_vocabulary = Int32(v.count) }
                return audio.withUnsafeBufferPointer { transcribe_run(s, $0.baseAddress, Int32($0.count), &p) }
            }
        }
        // Too short to say anything.
        if status == TRANSCRIBE_ERR_INPUT_TOO_SHORT { return ("", []) }
        // Cut off after very many words, or going round in circles: what there is counts.
        if status != TRANSCRIBE_ERR_OUTPUT_TRUNCATED, status != TRANSCRIBE_ERR_OUTPUT_REPETITION { try Engine.check(status, "Recognizing") }
        var words: [Word] = []
        for i in 0..<(times ? transcribe_n_words(s) : 0) {
            var w = transcribe_word()
            transcribe_word_init(&w)
            guard transcribe_get_word(s, i, &w) == TRANSCRIBE_OK, let t = w.text else { continue }
            let text = String(cString: t)
            words.append(Word((TurnBuilder.needsSpace("a", text) ? " " : "") + text, Double(w.t0_ms) / 1000, Double(w.t1_ms) / 1000))
        }
        return (String(cString: transcribe_full_text(s)).trimmingCharacters(in: .whitespacesAndNewlines), words)
    }

    /// How likely each of these languages is, 0…1 together.
    func languages(_ audio: [Float], among codes: [String]) throws -> [String: Double] {
        var sp = transcribe_langid_session_params(), s: OpaquePointer?
        transcribe_langid_session_params_init(&sp)
        try Engine.check(transcribe_langid_session_init(try model(.language), &sp, &s), "Preparing the language check")
        defer { transcribe_langid_session_free(s) }
        let copies = codes.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        var p = transcribe_langid_params(), r = transcribe_langid_result()
        transcribe_langid_params_init(&p)
        transcribe_langid_result_init(&r)
        let status = copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { a in
            p.allowed = a.baseAddress
            p.n_allowed = Int32(a.count)
            return audio.withUnsafeBufferPointer { transcribe_langid_run(s, $0.baseAddress, Int32($0.count), &p) }
        }
        try Engine.check(status, "Checking the language")
        try Engine.check(transcribe_langid_get_result(s, &r), "Checking the language")
        var out: [String: Double] = [:]
        for i in 0..<r.n_candidates {
            var c = transcribe_langid_candidate()
            transcribe_langid_candidate_init(&c)
            guard transcribe_langid_get_candidate(s, i, &c) == TRANSCRIBE_OK, let code = c.code else { continue }
            out[String(cString: code)] = Double(c.p) * Double(r.allowed_mass)
        }
        return out
    }
}

/// Tells who is speaking when on one track, while it's being recorded.
final class Diarizer: @unchecked Sendable {
    private let engine: Engine
    // Confined to the engine's queue.
    private var session: OpaquePointer?
    private var waiting: [Float] = []
    private var failed = false

    init(engine: Engine = .shared) {
        self.engine = engine
        engine.retain()
    }
    deinit {
        let s = session, e = engine
        e.post { e in if let s, e.diarizing.remove(s) != nil { transcribe_diarize_session_free(s) } }
        e.release()
    }

    func feed(_ x: [Float]) {
        engine.post { [self] e in
            waiting += x
            // A second at a time is plenty, and easier on the battery.
            if waiting.count >= VoiceFeatures.sampleRate { process(e) }
        }
    }

    /// Everybody's turns so far, in seconds of the track. After `end`, of all of it.
    func turns(end: Bool = false) async -> [SpeakerTurn] {
        (try? await engine.run { [self] e in
            process(e)
            guard let session, e.diarizing.contains(session) else { return [] }
            if end, !failed { transcribe_diarize_stream_flush(session) }
            return (0..<transcribe_diarize_n_segments(session)).compactMap { i in
                var s = transcribe_speaker_segment()
                transcribe_speaker_segment_init(&s)
                guard transcribe_diarize_get_segment(session, i, &s) == TRANSCRIBE_OK else { return nil }
                return SpeakerTurn(Int(s.speaker_id), Double(s.t0_ms) / 1000, Double(s.t1_ms) / 1000)
            }
        }) ?? []
    }

    private func process(_ e: Engine) {
        guard !failed, !waiting.isEmpty else { waiting = []; return }
        do {
            if session == nil { try open(e) }
            guard let session, e.diarizing.contains(session) else { return }
            try Engine.check(transcribe_diarize_stream_feed(session, waiting, Int32(waiting.count)), "Telling speakers apart")
        } catch {
            // The words matter more: go on without, and let the voice fingerprints decide.
            log.error("diarizer: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
        waiting = []
    }

    private func open(_ e: Engine) throws {
        var sp = transcribe_diarize_session_params()
        transcribe_diarize_session_params_init(&sp)
        try Engine.check(transcribe_diarize_session_init(try e.model(.speakers), &sp, &session), "Preparing to tell speakers apart")
        e.diarizing.insert(session!)
        var ext = transcribe_nemotron3_diar_diarize_ext()
        transcribe_nemotron3_diar_diarize_ext_init(&ext)
        ext.preset = TRANSCRIBE_NEMOTRON3_DIAR_PRESET_VERY_HIGH_LATENCY
        let status = withUnsafePointer(to: &ext) { x in
            x.withMemoryRebound(to: transcribe_ext.self, capacity: 1) { f in
                var p = transcribe_diarize_params()
                transcribe_diarize_params_init(&p)
                p.family = f
                return transcribe_diarize_stream_begin(session, &p)
            }
        }
        try Engine.check(status, "Preparing to tell speakers apart")
    }
}
