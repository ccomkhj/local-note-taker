/// Who uses the microphone and who makes sound at one moment. By app, not by process: browsers and some call apps record
/// in one process and play from another.
public struct SoundUse: Sendable {
    public struct App: Hashable, Sendable {
        public var name: String
        /// One that's known for calls, unlike a dictation app, say.
        public var isCallApp: Bool
        public init(_ name: String, isCallApp: Bool = true) { self.name = name; self.isCallApp = isCallApp }
    }
    public private(set) var recording: [App] = [], playing: Set<App> = []
    public private(set) var isAnythingPlaying = false
    public init() {}

    /// Adds one process; without a name it only counts as sound.
    public mutating func add(_ app: App?, records: Bool, plays: Bool) {
        isAnythingPlaying = isAnythingPlaying || plays
        guard let app else { return }
        if records, !recording.contains(app) { recording.append(app) }
        if plays { playing.insert(app) }
    }
    /// The app that's on a call.
    public var call: App? { recording.first(where: \.isCallApp) ?? recording.first }
}

/// Decides when a recording ends by itself: the call is over, or nobody has talked for long. Times are seconds on one clock.
public struct StopRule: Sendable {
    public enum Reason: Sendable { case callEnded, silence }
    public enum Verdict: Equatable, Sendable { case goOn, stopping(Reason, in: Int), stop }

    /// Long enough for a quiet stretch in a meeting; after a forgotten chat at the desk nobody wants the whole day.
    static let longSilence = 20.0 * 60, notice = 60.0
    static let afterCall = 40.0, noticeAfterCall = 30.0

    private let start: Double
    public private(set) var call: SoundUse.App?
    private var goneSince: Double?
    private var playedAt = -Double.infinity
    /// "Keep going" was pressed: silence counts from there.
    private var quietFrom = -Double.infinity
    private var keepsGoing = false

    public init(start: Double) { self.start = start }

    public mutating func see(_ use: SoundUse, at now: Double) {
        if let c = use.call {
            // Muted in a call, you may use the microphone for something else. That doesn't become the call.
            if !(call.map(use.playing.contains) ?? false) { call = c }
            goneSince = nil
        } else if call != nil, goneSince == nil {
            goneSince = now
            keepsGoing = false
        }
        if let call, use.playing.contains(call) { playedAt = now }
    }

    /// `others` and `mine` say when there were last words on each side; `inRoom`, that mine may be a whole room's.
    public func verdict(at now: Double, others: Double, mine: Double, inRoom: Bool) -> Verdict {
        var talk = max(others, mine)
        if let goneSince, !keepsGoing {
            // Talk at your desk after a call taken alone isn't part of it. In a room, the app that let go of the microphone
            // may have been anything, and people may talk on.
            talk = max(goneSince, others, inRoom ? mine : goneSince)
            // Some apps let go of the microphone while you're muted. As long as they play, the call may be going on. Some
            // never stop playing, though: then it's the long silence that ends the note.
            let left = StopRule.afterCall - (now - max(talk, playedAt))
            if left <= 0 { return .stop }
            if left <= StopRule.noticeAfterCall { return .stopping(.callEnded, in: Int(left)) }
        }
        let left = StopRule.longSilence + StopRule.notice - (now - max(start, quietFrom, talk))
        if left <= 0 { return .stop }
        return left <= StopRule.notice ? .stopping(.silence, in: Int(left)) : .goOn
    }

    public mutating func keepGoing(at now: Double, after reason: Reason) {
        if reason == .callEnded { keepsGoing = true }
        quietFrom = now
    }
}

/// Notices when something plays but only digital silence arrives here, and decides what to do about it.
public struct SilenceWatch: Sendable {
    public enum Problem: Sendable { case notAllowed, unheard }
    public struct Verdict: Equatable, Sendable {
        /// Open the capture again. One opened before the permission was given stays silent; a new one doesn't.
        public var reopen = false
        /// As long as the others can't be heard.
        public var problem: Problem?
        /// Tell the user now.
        public var say = false
    }
    private var silentSince: Double?, callSilentSince: Double?
    private var reopenedAt = -Double.infinity
    private var hasSaid = false
    public init() {}

    /// `heard` is when there was last any sound; `canSay`, that there's room for a notice.
    public mutating func look(_ use: SoundUse, call: SoundUse.App?, at now: Double, heard: Double, isAllowed: Bool, canSay: Bool) -> Verdict {
        var v = Verdict()
        let silent = now - heard > 8
        silentSince = silent && use.isAnythingPlaying ? silentSince ?? now : nil
        // Other apps may well play silence. The one that's on a call is expected to be heard sooner or later.
        callSilentSince = silent && (call.map(use.playing.contains) ?? false) ? callSilentSince ?? now : nil
        guard let silentSince, now - silentSince > 6 else { return v }
        if now - reopenedAt > 15 {
            reopenedAt = now
            v.reopen = true
        }
        if !isAllowed {
            v.problem = .notAllowed
            v.say = canSay
        } else if let callSilentSince, now - callSilentSince >= 45 { // reopened several times by now
            v.problem = .unheard
            v.say = canSay && !hasSaid // once: maybe nobody is talking
            hasSaid = hasSaid || v.say
        }
        return v
    }
}

/// Decides when to offer taking notes, once per call. Holding the microphone isn't enough, or every voice message would
/// count: the same app has to play sound as well, and to do both on two looks in a row, because apps try things out for a moment.
public struct CallOffer: Sendable {
    public enum Step: Equatable, Sendable { case offer(SoundUse.App), withdraw }
    private var onCall: Set<SoundUse.App> = []
    /// Offered, or notes were taken. Forgotten once the app lets go of the microphone.
    private var handled: Set<SoundUse.App> = []
    private var offered: SoundUse.App?
    public init() {}

    public mutating func look(_ use: SoundUse, isTakingNotes: Bool) -> Step? {
        let holding = Set(use.recording.filter(\.isCallApp)), before = onCall
        onCall = holding.intersection(use.playing)
        handled.formIntersection(holding)
        if isTakingNotes { handled.formUnion(holding) } // also when you stop before the call is over
        if let offered, isTakingNotes || !holding.contains(offered) {
            self.offered = nil
            return .withdraw
        }
        guard let app = onCall.intersection(before).subtracting(handled).min(by: { $0.name < $1.name }) else { return nil }
        handled.insert(app)
        offered = app
        return .offer(app)
    }
}
