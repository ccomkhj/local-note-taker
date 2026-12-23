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
    @Published private(set) var levels: [Track: Float] = [:]
    /// Something the user should know while recording, such as a missing permission.
    @Published private(set) var notice: Notice?
    /// Seconds until the recording stops because the call is over; nil when it isn't.
    @Published private(set) var stoppingIn: Int?

    enum Notice: Equatable {
        case noSystemAudio, noMicrophone, downloading(Double), failed(String)
    }

    private let settings: Settings
    private let store: NoteStore
    private let model: VoiceModel?
    var voices: () -> VoiceBook = { VoiceBook() }
    var onFinished: (Transcript, _ me: Speaker?) -> Void = { _, _ in }

    private var captures: [AudioCapture] = []
    private var pipes: [Track: TrackPipe] = [:]
    private var micWords: [Word] = []
    private var systemWords: [TurnBuilder.Tagged] = []
    private var systemVoices: [SpeakerSeparator.Voice] = []
    private var origin = 0.0
    private var ticker: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var dirty = false
    private var stopRequested = false

    // Noticing the end of a call.
    private var sawCall = false
    private var callGoneSince: Double?
    private var keepGoing = false
    private var lastSystemWord = 0.0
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
        levels = [:]
        elapsed = 0
        micWords = []
        systemWords = []
        systemVoices = []
        sawCall = false
        callGoneSince = nil
        keepGoing = false
        stoppingIn = nil
        lastSystemWord = 0
        playingSilentlySince = nil
        origin = HostClock.now
        let app = CallApps.current()
        sawCall = app != nil
        var t = Transcript(title: "", startedAt: Date(), app: app, locale: settings.language)
        t.refreshTitle()
        transcript = t
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Taking notes")

        for track in [Track.mic, .system] {
            pipes[track] = TrackPipe(name: track.rawValue, origin: origin, model: model, onUpdate: { [weak self] u in
                Task { @MainActor in self?.heard(track, u) }
            }, onPartial: { [weak self] s in
                Task { @MainActor in self?.partial[track] = s }
            })
        }
        if let fileSources {
            for (track, url) in fileSources { try? FilePlayer.play(url, into: pipes[track]!, origin: origin) }
        } else {
            await openCaptures()
        }
        startTicker()

        do {
            let locale = settings.locale
            if await !Transcriber.isInstalled(locale) {
                notice = .downloading(0)
                try await Transcriber.install(locale) { [weak self] p in
                    if case .downloading = self?.notice { self?.notice = .downloading(p) }
                }
                if case .downloading = notice { notice = nil }
            }
            try await setLanguage(locale)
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

    private func openCaptures() async {
        let mic = pipes[.mic]!, system = pipes[.system]!
        let m = AudioCapture(.microphone(uid: settings.microphone)) { mic.receive($0, hostTime: $1) }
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

    private func setLanguage(_ l: Locale) async throws {
        let people = voices().people.filter { !$0.isMe }.map(\.name)
        let words = settings.words + people
        async let a: Void = pipes[.mic]!.setLanguage(l, vocabulary: words)
        async let b: Void = pipes[.system]!.setLanguage(l, vocabulary: words)
        _ = try await (a, b)
    }

    /// Switch language without stopping.
    func changeLanguage() async {
        guard state == .recording else { return }
        do {
            let l = settings.locale
            if await !Transcriber.isInstalled(l) {
                notice = .downloading(0)
                try await Transcriber.install(l) { [weak self] in self?.notice = .downloading($0) }
                notice = nil
            }
            guard state == .recording else { return }
            try await setLanguage(l)
            transcript?.locale = settings.language
        } catch { notice = .failed("Couldn't switch language. \(error.localizedDescription)") }
    }

    // MARK: While recording

    private func heard(_ track: Track, _ u: TrackPipe.Update) {
        partial[track] = nil
        switch track {
        case .mic: micWords += u.words
        case .system:
            systemWords += zip(u.words, u.speakers).map { .init($0, "s\($1 + 1)") }
            systemVoices = u.voices
            lastSystemWord = HostClock.now
        }
        guard state != .finishing, var t = transcript else { return }
        Assembler.live(&t, mic: micWords, system: systemWords, systemVoices: systemVoices, book: voices(), myName: settings.displayName)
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
                if l != levels { levels = l }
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
            sawCall = true
            callGoneSince = nil
            stoppingIn = nil
            if transcript?.app == nil { transcript?.app = app; transcript?.refreshTitle() }
        } else if sawCall, callGoneSince == nil {
            callGoneSince = now
            keepGoing = false
        }
        if settings.stopWhenCallEnds, !keepGoing, let gone = callGoneSince {
            // Some apps let go of the microphone while muted, so also wait for the others to go quiet.
            let quiet = now - max(gone, lastSystemWord)
            if quiet >= 40 { await stop(); return }
            stoppingIn = quiet >= 10 ? Int(40 - quiet) : nil
        }

        // Another app is playing and we get pure digital silence: the permission is missing.
        let heard = pipes[.system]?.heardAt ?? -1
        if playing, now - max(heard, origin) > 8 {
            if playingSilentlySince == nil { playingSilentlySince = now }
            if now - playingSilentlySince! > 6, Permissions.systemAudio != .granted, notice == nil { notice = .noSystemAudio }
        } else {
            playingSilentlySince = nil
            if notice == .noSystemAudio, heard > origin { notice = nil }
        }
    }

    func continueAfterCall() {
        keepGoing = true
        stoppingIn = nil
    }

    func dismissNotice() { notice = nil }

    // MARK: Stop

    func stop() async {
        guard state == .recording else { return }
        state = .finishing
        stoppingIn = nil
        ticker?.cancel()
        let duration = HostClock.now - origin
        await closeCaptures()
        async let a: Void? = pipes[.mic]?.finish()
        async let b: Void? = pipes[.system]?.finish()
        _ = await (a, b)
        await Task.yield() // let the last updates land
        try? await Task.sleep(for: .milliseconds(50))

        guard var t = transcript else { return }
        t.duration = duration
        let input = Assembler.Input(mic: micWords, system: systemWords.map(\.word),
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
        partial = [:]
        levels = [:]
        endActivity()
        transcript = nil
        state = .idle
        onFinished(t, me)
    }

    /// For screenshots.
    func showSample(_ t: Transcript) {
        state = .recording
        transcript = t
        elapsed = 47
        levels = [.mic: 0.35, .system: 0.75]
        partial = [.system: "and then we could"]
    }

    private func endActivity() {
        ticker?.cancel()
        ticker = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}
