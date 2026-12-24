import AppKit
import NotesCore

/// Runs one recording from the shortcut being pressed to the finished transcript.
@MainActor
final class Recorder: ObservableObject {
    enum State: Equatable { case idle, starting, recording, finishing }

    @Published private(set) var state = State.idle
    @Published private(set) var transcript: Transcript?
    /// Words still being recognized, shown greyed out.
    @Published private(set) var partial: [Track: String] = [:]
    @Published private(set) var elapsed = 0.0
    /// Separate from the rest because it changes ten times a second.
    let meters = Meters()
    /// Something the user should know while recording, such as a missing permission.
    @Published private(set) var notice: Notice?
    /// The language of this recording.
    @Published private(set) var language = ""
    /// Leaves you out of the notes. Muting yourself in the call app can't be seen from here.
    @Published var isMuted = false { didSet { pipes[.mic]?.isMuted = isMuted } }
    /// Seconds until the recording stops by itself, because the call is over or nobody has talked for long; else nil.
    @Published private(set) var stoppingIn: Int?
    private(set) var stopReason = StopReason.callEnded
    enum StopReason { case callEnded, silence }

    enum Notice: Equatable {
        case noSystemAudio, noMicrophone, silentMicrophone, downloading(Double), failed(String)
    }

    @MainActor final class Meters: ObservableObject {
        @Published fileprivate(set) var levels: [Track: Float] = [:]
    }

    private let settings: Settings
    private let store: NoteStore
    private let model: VoiceModel?
    var voices: () -> VoiceBook = { VoiceBook() }
    var onFinished: (Transcript, _ me: Speaker?) -> Void = { _, _ in }

    private var captures: [AudioCapture] = []
    private var pipes: [Track: TrackPipe] = [:]
    private var micWords: [TurnBuilder.Tagged] = []
    private var systemWords: [TurnBuilder.Tagged] = []
    private var systemVoices: [SpeakerSeparator.Voice] = []
    private var micVoices: [SpeakerSeparator.Voice] = []
    private var origin = 0.0
    private var ticker: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var dirty = false
    private var takes: [Track: Int] = [:]
    private var guessing: Task<Void, Never>?
    private var files: [Task<Void, Never>] = []
    private var stopRequested = false

    // Noticing the end of a call.
    private var sawCall = false
    private var callGoneSince: Double?
    /// "Keep going" was pressed: silence counts from there.
    private var quietFrom = 0.0
    private var keepGoing = false
    private var lastSystemWord = 0.0
    private var lastMicWord = 0.0
    /// People were talking here before any call began, so the end of a call isn't the end of the conversation.
    private var beganInRoom = false
    /// Long enough for a quiet stretch in a meeting; after a forgotten chat at the desk nobody wants the whole day.
    private static let longSilence = 20.0 * 60
    private var warnedAboutMicrophone = false
    private var lastReopen = 0.0
    private var playingSilentlySince: Double?

    init(settings: Settings, store: NoteStore, model: VoiceModel?) {
        self.settings = settings
        self.store = store
        self.model = model
    }

    var isActive: Bool { state != .idle }

    func toggle() {
        switch state {
        case .idle: Task { await start() }
        case .recording: Task { await stop() }
        case .starting: stopRequested = true // honoured as soon as starting is done
        case .finishing: break
        }
    }

    // MARK: Start

    /// Capture starts at once; the recognizer catches up when it's ready.
    func start(fileSources: [Track: URL]? = nil) async {
        guard state == .idle else { return }
        state = .starting
        stopRequested = false
        notice = nil
        partial = [:]
        meters.levels = [:]
        elapsed = 0
        micWords = []
        systemWords = []
        systemVoices = []
        micVoices = []
        sawCall = false
        callGoneSince = nil
        keepGoing = false
        quietFrom = 0
        isMuted = false
        stoppingIn = nil
        lastSystemWord = 0
        lastMicWord = 0
        beganInRoom = false
        warnedAboutMicrophone = false
        playingSilentlySince = nil
        takes = [:]
        language = settings.languages[0]
        origin = HostClock.now
        var t = Transcript(title: "", startedAt: Date(), locale: language)
        t.refreshTitle()
        transcript = t
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Taking notes")

        for track in [Track.mic, .system] {
            pipes[track] = TrackPipe(name: track.rawValue, origin: origin, model: model, onUpdate: { [weak self] u in
                await self?.heard(track, u)
            }, onPartial: { [weak self] s in
                Task { @MainActor in
                    guard let self, s != self.partial[track] ?? "" else { return } // the same again isn't more talk
                    self.partial[track] = s
                    if !s.isEmpty { self.talked(on: track) }
                }
            })
        }
        if let fileSources {
            files = fileSources.map { track, url in
                let pipe = pipes[track]!, origin = origin
                return Task.detached { try? await FilePlayer.play(url, into: pipe, origin: origin) }
            }
        } else {
            let app = await Task.detached(operation: { CallApps.current() }).value
            await openCaptures(inRoom: app == nil)
            if let app {
                sawCall = true
                transcript?.app = app
                transcript?.refreshTitle()
            }
        }
        setReach()
        startTicker()

        do {
            try await install(language)
            try await setLanguage(Locale(identifier: language))
            state = .recording
        } catch {
            log.error("start: \(error.localizedDescription, privacy: .public)")
            await closeCaptures()
            endActivity()
            transcript = nil
            pipes = [:]
            state = .idle
            notice = .failed("Couldn't start speech recognition. \(error.localizedDescription)")
            return
        }
        if stopRequested { await stop() }
    }

    /// For recordings from files: returns when all of it has been fed in.
    func waitForFiles() async { for f in files { await f.value } }

    /// Makes sure macOS has the speech model, telling the user if that takes a moment.
    private func install(_ language: String) async throws {
        let l = Locale(identifier: language)
        if await Transcriber.isInstalled(l) { return }
        notice = .downloading(0)
        defer { if case .downloading = notice { notice = nil } }
        try await Transcriber.install(l, keeping: settings.languages.map(Locale.init(identifier:))) { [weak self] p in
            if case .downloading = self?.notice { self?.notice = .downloading(p) }
        }
    }

    private func openCaptures(inRoom: Bool) async {
        let mic = pipes[.mic]!, system = pipes[.system]!
        let m = AudioCapture(.microphone(uid: settings.microphone), inRoom: inRoom) { mic.receive($0, hostTime: $1) }
        let s = AudioCapture(.system) { system.receive($0, hostTime: $1) }
        captures = [m, s]
        // The microphone first: opening it can switch a headset's audio route, which would restart the other one.
        if await !Permissions.requestMicrophone() { notice = .noMicrophone } else {
            do { try await m.start() } catch { notice = .noMicrophone }
        }
        do { try await s.start() } catch { notice = .noSystemAudio }
    }

    private func closeCaptures() async {
        for c in captures { await c.stop() }
        captures = []
    }

    private var vocabulary: [String] { settings.words + voices().people.filter { !$0.isMe }.map(\.name) }

    private func setLanguage(_ l: Locale) async throws {
        let words = vocabulary
        async let a: Void = pipes[.mic]!.setLanguage(l, vocabulary: words)
        async let b: Void = pipes[.system]!.setLanguage(l, vocabulary: words)
        _ = try await (a, b)
    }

    /// Switch language from here on, chosen by the user.
    func use(language l: String) async {
        guard state == .recording, l != language else { return }
        guessing?.cancel()
        await guessing?.value
        guessing = Task {} // no more guessing in this recording
        do {
            try await install(l)
            guard state == .recording else { return }
            try await setLanguage(Locale(identifier: l))
            language = l
            transcript?.locale = l
        } catch { notice = .failed("Couldn't switch language. \(error.localizedDescription)") }
    }

    /// If the user speaks several languages, find out which one this is and do the beginning over if it isn't the usual one.
    private func guessLanguage(minimum: Double) {
        guard guessing == nil, settings.languages.count > 1, let pipe = pipes.values.max(by: { $0.loudSeconds < $1.loudSeconds }),
              pipe.loudSeconds >= minimum else { return }
        guessing = Task { [weak self] in await self?.findLanguage(pipe) }
    }

    private func findLanguage(_ pipe: TrackPipe) async {
        let audio = await pipe.recentAudio(20)
        var scores: [(language: String, confidence: Double)] = [], paused = false
        for l in settings.languages {
            let locale = Locale(identifier: l)
            guard await Transcriber.isInstalled(locale) else { continue }
            var c = try? await Transcriber.confidence(audio, locale).0
            if c == nil, !paused {
                // macOS limits how many recognizers may run at once.
                paused = true
                for p in pipes.values { await p.pause() }
                c = try? await Transcriber.confidence(audio, locale).0
            }
            if let c { scores.append((l, c)) }
            if Task.isCancelled { break }
        }
        let best = Task.isCancelled ? language : LanguageGuess.choose(current: language, scores: scores)
        log.info("language: \(scores.map { "\($0.language) \($0.confidence)" }.joined(separator: ", "), privacy: .public) -> \(best, privacy: .public)")
        guard best != language else {
            if paused { for p in pipes.values { await p.resume() } }
            return
        }
        language = best
        transcript?.locale = best
        for (track, p) in pipes {
            let (take, from) = await p.startOver(Locale(identifier: best), vocabulary: vocabulary)
            replaceWords(track, take: take, from: from)
            partial[track] = nil
        }
    }

    private func revise(_ words: inout [TurnBuilder.Tagged], _ speakers: [Int]?) {
        guard let speakers, speakers.count <= words.count else { return }
        let first = words.count - speakers.count
        for (i, k) in speakers.enumerated() { words[first + i].speaker = "s\(k + 1)" }
    }

    /// A new take of a track makes the words of the old one void.
    private func replaceWords(_ track: Track, take: Int, from: Double) {
        guard take > takes[track, default: 0] else { return }
        takes[track] = take
        if track == .mic { micWords.removeAll { $0.word.start >= from }; micVoices = [] }
        if track == .system { systemWords.removeAll { $0.word.start >= from }; systemVoices = [] }
    }

    // MARK: While recording

    private func talked(on track: Track) {
        if track == .mic { lastMicWord = HostClock.now } else { lastSystemWord = HostClock.now }
    }

    private func heard(_ track: Track, _ u: TrackPipe.Update) {
        guard u.take >= takes[track, default: 0] else { return } // still in the wrong language
        replaceWords(track, take: u.take, from: u.takeStart) // the new take can be faster than the news about it
        partial[track] = nil
        switch track {
        case .mic:
            if !micWords.isEmpty { micWords[micWords.count - 1].word.addPunctuation(u.punctuation) }
            micWords += zip(u.words, u.speakers).map { .init($0, "s\($1 + 1)") }
            revise(&micWords, u.revised)
            micVoices = u.voices
            talked(on: .mic)
        case .system:
            if !systemWords.isEmpty { systemWords[systemWords.count - 1].word.addPunctuation(u.punctuation) }
            systemWords += zip(u.words, u.speakers).map { .init($0, "s\($1 + 1)") }
            revise(&systemWords, u.revised)
            systemVoices = u.voices
            talked(on: .system)
        }
        guard state != .finishing, var t = transcript else { return }
        Assembler.live(&t, mic: micWords, micVoices: micVoices, system: systemWords, systemVoices: systemVoices, book: voices(), myName: settings.displayName)
        t.duration = elapsed
        transcript = t
        dirty = true
    }

    private func startTicker() {
        ticker = Task { [weak self] in
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                n += 1
                let e = HostClock.now - origin
                if Int(e) != Int(elapsed) { elapsed = e }
                let l = pipes.mapValues { (($0.level * 12).rounded() / 12) }
                if l != meters.levels { meters.levels = l }
                if n % 10 == 0, state == .recording { guessLanguage(minimum: LanguageGuess.enough) }
                if n % 20 == 0 { await checkCall() }
                if n % 100 == 0, dirty, let t = transcript { dirty = false; try? store.save(t) } // survives a crash
            }
        }
    }

    /// Every two seconds: is the call still on, and is its audio actually reaching us?
    private func checkCall() async {
        guard state == .recording, !captures.isEmpty else { return }
        let (app, playing) = await Task.detached { (CallApps.current(), CallApps.isAnythingPlaying()) }.value
        let now = HostClock.now
        if let app {
            if !sawCall, now - origin > 60, !micWords.isEmpty { beganInRoom = true }
            if !sawCall, !beganInRoom { captures.first?.leaveRoom() }
            sawCall = true
            callGoneSince = nil
            stoppingIn = nil
            if transcript?.app == nil { transcript?.app = app; transcript?.refreshTitle() }
        } else if sawCall, callGoneSince == nil {
            callGoneSince = now
            keepGoing = false
        }
        setReach()
        if settings.stopWhenCallEnds {
            var left: Int?
            if !keepGoing, let gone = callGoneSince {
                // Some apps let go of the microphone while muted, so also wait for the others to go quiet. In a room, the
                // app that let go may have been anything, and people may talk on.
                let quiet = now - max(gone, lastSystemWord, beganInRoom || Assembler.isRoom(micVoices, with: systemVoices) ? lastMicWord : 0)
                if quiet >= 40 { await stop(); return }
                if quiet >= 10 { left = Int(40 - quiet); stopReason = .callEnded }
            }
            let silent = now - max(origin, quietFrom, lastSystemWord, lastMicWord)
            if left == nil, silent >= Recorder.longSilence {
                if silent >= Recorder.longSilence + 60 { await stop(); return }
                left = Int(Recorder.longSilence + 60 - silent)
                stopReason = .silence
            }
            stoppingIn = left
        } else { stoppingIn = nil }

        // Nothing but zeros: the wrong microphone is chosen, or it's switched off. Said once; it may be on purpose.
        let mine = pipes[.mic]?.heardAt ?? -1
        if notice == .silentMicrophone { if mine > now - 5 || isMuted { notice = nil } } else if !warnedAboutMicrophone, !isMuted, notice == nil, now - max(mine, origin) > 15 {
            warnedAboutMicrophone = true
            notice = .silentMicrophone
        }

        // Another app is playing and we get pure digital silence: the permission is missing.
        let heard = pipes[.system]?.heardAt ?? -1
        if playing, now - max(heard, origin) > 8 {
            if playingSilentlySince == nil { playingSilentlySince = now }
            if now - playingSilentlySince! > 6 {
                if Permissions.systemAudio != .granted, notice == nil { notice = .noSystemAudio }
                // A tap opened before the permission was given stays silent; a new one doesn't.
                if now - lastReopen > 15 { lastReopen = now; captures.last?.reopen() }
            }
        } else {
            playingSilentlySince = nil
            if notice == .noSystemAudio, heard > origin { notice = nil }
        }
    }

    /// Hears the whole room, except in a call taken alone: there, only the person at the microphone should count.
    private func setReach() {
        let alone = sawCall && !beganInRoom && !Assembler.isRoom(micVoices, with: systemVoices)
        pipes[.mic]?.amplify(upTo: alone ? Leveler.near : Leveler.room)
    }

    func keepRecording() {
        if stopReason == .callEnded { keepGoing = true }
        quietFrom = HostClock.now
        stoppingIn = nil
    }

    func dismissNotice() { notice = nil }

    // MARK: Stop

    func stop() async {
        guard state == .recording else { return }
        state = .finishing
        stoppingIn = nil
        ticker?.cancel()
        var duration = HostClock.now - origin
        await closeCaptures()
        guessLanguage(minimum: 1.5) // a short recording may end before there was enough to go by
        await guessing?.value
        await finishRecognition()
        guessing = nil

        guard var t = transcript else { return }
        duration = max(duration, micWords.last?.word.end ?? 0, systemWords.last?.word.end ?? 0)
        t.duration = duration
        if ProcessInfo.processInfo.environment["LNT_DEBUG"] != nil {
            for (n, w) in [("mic", micWords.map(\.word)), ("system", systemWords.map(\.word))] {
                print("[\(n)]", w.map { String(format: "%.1f:%@", $0.start, $0.text.trimmingCharacters(in: .whitespaces)) }.joined(separator: " "))
            }
        }
        let input = Assembler.Input(mic: micWords.map(\.word), system: systemWords.map(\.word),
                                    micSeparator: pipes[.mic]?.separator, systemSeparator: pipes[.system]?.separator)
        let book = voices(), name = settings.displayName
        let (done, me) = await Task.detached(priority: .userInitiated) { () -> (Transcript, Speaker?) in
            var x = t
            let me = Assembler.assemble(&x, input, voices: book, myName: name)
            x.isFinished = true
            return (x, me)
        }.value
        t = done
        pipes = [:]
        files = []
        partial = [:]
        meters.levels = [:]
        endActivity()
        transcript = nil
        state = .idle
        onFinished(t, me)
    }

    /// Waits for the last words. A stuck recognizer can't cost you the note: each pipe gives up on it by itself.
    private func finishRecognition() async {
        await withTaskGroup(of: Void.self) { g in for p in pipes.values { g.addTask { await p.finish() } } }
    }

    /// For screenshots.
    func showSample(_ t: Transcript) {
        state = .recording
        transcript = t
        elapsed = 47
        meters.levels = [.mic: 0.5, .system: 0.75]
        partial = [.system: "and then we could"]
    }

    private func endActivity() {
        ticker?.cancel()
        ticker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}
