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
    /// What's in the text field of the live transcript.
    @Published private(set) var draft = JottingDraft()
    /// Separate from the rest because it changes ten times a second.
    let meters = Meters()
    /// Something the user should know while recording, such as a missing permission.
    @Published private(set) var notice: Notice?
    /// The others play but nothing of them arrives. Stays when the notice is dismissed.
    private(set) var cannotHearOthers = false
    /// The language of this recording.
    @Published private(set) var language = ""
    /// Leaves you out of the notes. Muting yourself in the call app can't be seen from here.
    @Published var isMuted = false { didSet { pipes[.mic]?.isMuted = isMuted } }
    /// Seconds until the recording stops by itself, because the call is over or nobody has talked for long; else nil.
    @Published private(set) var stoppingIn: Int?
    private(set) var stopReason = StopRule.Reason.callEnded

    enum Notice: Equatable {
        case noSystemAudio, unheardOthers, noMicrophone, silentMicrophone, downloading(Double), failed(String)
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
    private var stopRule = StopRule(start: 0)
    private var lastSystemWord = 0.0
    private var lastMicWord = 0.0
    /// People were talking here before any call began, so the end of a call isn't the end of the conversation.
    private var beganInRoom = false
    private var warnedAboutMicrophone = false
    private var silenceWatch = SilenceWatch()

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
        draft = JottingDraft()
        meters.levels = [:]
        elapsed = 0
        micWords = []
        systemWords = []
        systemVoices = []
        micVoices = []
        isMuted = false
        stoppingIn = nil
        lastSystemWord = 0
        lastMicWord = 0
        beganInRoom = false
        warnedAboutMicrophone = false
        silenceWatch = SilenceWatch()
        cannotHearOthers = false
        takes = [:]
        language = settings.languages[0]
        origin = HostClock.now
        stopRule = StopRule(start: origin)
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
            let use = await Task.detached(operation: { CallApps.look() }).value
            stopRule.see(use, at: HostClock.now)
            await openCaptures(inRoom: use.call == nil)
            if let app = use.call {
                transcript?.app = app.name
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
            jot()
            let typed = transcript
            transcript = nil
            pipes = [:]
            state = .idle
            if var t = typed, !t.jottings.isEmpty { // typed while the models were being downloaded
                t.duration = HostClock.now - origin
                t.isFinished = true
                onFinished(t, nil)
            }
            notice = .failed("Couldn't start speech recognition. \(error.localizedDescription)")
            return
        }
        if stopRequested { await stop() }
    }

    /// For recordings from files: returns when all of it has been fed in.
    func waitForFiles() async { for f in files { await f.value } }

    /// Makes sure the speech models are there, telling the user if that takes a moment.
    private func install(_ language: String) async throws {
        let l = Locale(identifier: language)
        if await Transcriber.isInstalled(l) { return }
        notice = .downloading(0)
        defer { if case .downloading = notice { notice = nil } }
        try await Transcriber.install(l) { [weak self] p in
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
        let among = settings.languages
        let scores = await Engine.unlessStuck("language check") { (try? await Transcriber.confidence(audio, among: among)) ?? [] } ?? []
        let best = Task.isCancelled ? language : LanguageGuess.choose(current: language, scores: scores)
        log.info("language: \(scores.map { "\($0.language) \($0.confidence)" }.joined(separator: ", "), privacy: .public) -> \(best, privacy: .public)")
        guard best != language else { return }
        do { try await install(best) } catch { log.error("install: \(error.localizedDescription, privacy: .public)"); return }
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

    func type(_ s: String) { draft.type(s, at: HostClock.now - origin) }

    /// Keeps what's in the text field.
    func jot() {
        guard transcript != nil, let j = draft.take() else { return }
        transcript?.jottings.append(j)
        dirty = true
    }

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
        guard var t = transcript else { return }
        Assembler.live(&t, mic: micWords, micVoices: micVoices, system: systemWords, systemVoices: systemVoices, book: voices(), myName: settings.displayName)
        if state != .finishing { t.duration = elapsed }
        transcript = t
        dirty = true
        if state == .finishing { save() } // no ticker any more, and finishing can take minutes
    }

    /// Writes down what there is so far, the text field included. Whatever happens next can only cost words that are still
    /// being recognized.
    func save() {
        guard var t = transcript else { return }
        var d = draft
        if let j = d.take() { t.jottings.append(j) }
        dirty = false
        try? store.save(t)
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
                if n % 100 == 0, dirty { save() } // survives a crash
            }
        }
    }

    /// Every two seconds: is the call still on, and is its audio actually reaching us?
    private func checkCall() async {
        guard state == .recording, !captures.isEmpty else { return }
        let use = await Task.detached { CallApps.look() }.value
        let now = HostClock.now
        if let app = use.call {
            if stopRule.call == nil {
                if now - origin > 60, !micWords.isEmpty { beganInRoom = true } else { captures.first?.leaveRoom() }
            }
            if transcript?.app == nil { transcript?.app = app.name; transcript?.refreshTitle() }
        }
        stopRule.see(use, at: now)
        setReach()
        if settings.stopWhenCallEnds {
            switch stopRule.verdict(at: now, others: lastSystemWord, mine: lastMicWord, inRoom: isRoom) {
            case .stop: await stop(); return
            case .stopping(let why, let left): stopReason = why; stoppingIn = left
            case .goOn: stoppingIn = nil
            }
        } else { stoppingIn = nil }

        // Nothing but zeros: the wrong microphone is chosen, or it's switched off. Said once; it may be on purpose.
        let mine = pipes[.mic]?.heardAt ?? -1
        if notice == .silentMicrophone { if mine > now - 5 || isMuted { notice = nil } } else if !warnedAboutMicrophone, !isMuted, notice == nil, now - max(mine, origin) > 15 {
            warnedAboutMicrophone = true
            notice = .silentMicrophone
        }

        let heard = pipes[.system]?.heardAt ?? -1
        let v = silenceWatch.look(use, call: stopRule.call, at: now, heard: max(heard, origin), isAllowed: Permissions.systemAudio == .granted, canSay: notice == nil)
        cannotHearOthers = v.problem != nil
        if v.reopen { captures.last?.reopen() }
        if v.problem == nil, notice == .unheardOthers || (notice == .noSystemAudio && heard > origin) { notice = nil }
        if v.say { notice = v.problem == .notAllowed ? .noSystemAudio : .unheardOthers }
    }

    /// Hears the whole room, except in a call taken alone: there, only the person at the microphone should count.
    private func setReach() {
        pipes[.mic]?.listen(toRoom: stopRule.call == nil || isRoom)
    }
    private var isRoom: Bool { beganInRoom || Assembler.isRoom(micVoices, with: systemVoices) }

    func keepRecording() {
        stopRule.keepGoing(at: HostClock.now, after: stopReason)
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
        transcript?.duration = duration
        save()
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
        jot() // left in the field, maybe typed just now
        t.jottings = transcript?.jottings ?? []
        pipes = [:]
        files = []
        partial = [:]
        meters.levels = [:]
        endActivity()
        transcript = nil
        state = .idle
        onFinished(t, me)
    }

    /// Waits for the last words. A stuck engine can't cost you the note: each pipe gives up on it by itself.
    private func finishRecognition() async {
        await withTaskGroup(of: Void.self) { g in for p in pipes.values { g.addTask { await p.finish() } } }
    }

    /// For screenshots.
    func showSample(_ t: Transcript, notice: Notice? = nil) {
        self.notice = notice
        stoppingIn = 24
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
