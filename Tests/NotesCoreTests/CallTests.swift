import Testing
@testable import NotesCore

private let zoom = SoundUse.App("Zoom"), dictation = SoundUse.App("Dictation", isCallApp: false)
private func use(recording: [SoundUse.App] = [], playing: [SoundUse.App] = []) -> SoundUse {
    var u = SoundUse()
    for a in recording { u.add(a, records: true, plays: false) }
    for a in playing { u.add(a, records: false, plays: true) }
    return u
}

@Suite struct Stopping {
    /// A call that began at 0 and in which the others last said something at `others`. Looks every two seconds, like the app.
    private func run(until end: Double, others: Double = 0, mine: (Double) -> Double = { _ in 0 }, inRoom: Bool = false, press: Double? = nil,
                     _ use: (Double) -> SoundUse) -> (stopped: Double?, warned: Double?, reason: StopRule.Reason?) {
        var r = StopRule(start: 0), warned: Double?, reason: StopRule.Reason?, press = press
        for t in stride(from: 0.0, through: end, by: 2) {
            r.see(use(t), at: t)
            switch r.verdict(at: t, others: min(t, others), mine: mine(t), inRoom: inRoom) {
            case .stop: return (t, warned, reason)
            case .stopping(let why, _):
                if warned == nil { warned = t; reason = why }
                if let p = press, t >= p { press = nil; r.keepGoing(at: t, after: why) }
            case .goOn: break
            }
        }
        return (nil, warned, reason)
    }
    private let onCall = use(recording: [zoom], playing: [zoom]), muted = use(playing: [zoom]), over = use()

    @Test func stopsSoonAfterACall() {
        let r = run(until: 1000, others: 98) { $0 < 100 ? onCall : over }
        #expect(r.stopped == 140 && r.warned == 110 && r.reason == .callEnded)
    }
    @Test func waitsForTheOthersToGoQuiet() {
        #expect(run(until: 1000, others: 130) { $0 < 100 ? onCall : over }.stopped == 170)
    }
    @Test func mutedIsNotOver() {
        // The app lets go of the microphone while you're muted, and the others are silent for five minutes.
        let r = run(until: 402, others: 98) { $0 < 100 ? onCall : muted }
        #expect(r.stopped == nil && r.warned == nil)
    }
    @Test func hangingUpWhileMutedStopsWithNotice() {
        let r = run(until: 1000, others: 98) { $0 < 100 ? onCall : $0 < 400 ? muted : over }
        #expect(r.stopped == 438 && r.warned == 408) // last seen playing at 398
    }
    @Test func anotherAppPlayingDoesNotHoldIt() {
        #expect(run(until: 1000, others: 98) { $0 < 100 ? onCall : use(playing: [.init("Music", isCallApp: false)]) }.stopped == 140)
    }
    @Test func anAppThatNeverStopsPlayingStillEnds() {
        // Even when you go on talking to somebody at your desk.
        let r = run(until: 5000, others: 98, mine: { $0 }) { $0 < 100 ? onCall : muted }
        #expect(r.stopped == 100 + 21 * 60 && r.reason == .silence)
    }
    @Test func dictatingWhileMutedIsNotTheCall() {
        let r = run(until: 402, others: 98) { $0 < 100 ? onCall : $0 < 120 ? use(recording: [dictation], playing: [zoom]) : muted }
        #expect(r.stopped == nil)
    }
    @Test func keepGoingMeansIt() {
        let r = run(until: 5000, others: 98, press: 112) { $0 < 100 ? onCall : over }
        #expect(r.stopped == 112 + 21 * 60 && r.reason == .callEnded)
    }
    @Test func aRoomTalksOn() {
        #expect(run(until: 1000, others: 98, mine: { $0 }, inRoom: true) { $0 < 100 ? onCall : over }.stopped == nil)
    }
    @Test func withoutACallOnlySilenceEndsIt() {
        let r = run(until: 5000, mine: { min($0, 600) }) { _ in over }
        #expect(r.stopped == 600 + 21 * 60 && r.warned == 600 + 20 * 60 && r.reason == .silence)
    }
}

@Suite struct NotHearingTheOthers {
    /// Looks every two seconds; `heard` says when there was last a sound.
    private func run(until end: Double, allowed: Bool = true, canSay: (Double) -> Bool = { _ in true }, heard: (Double) -> Double = { _ in 0 },
                     _ use: (Double) -> SoundUse) -> (said: [Double], problem: [Double], reopened: [Double]) {
        var w = SilenceWatch(), r: (said: [Double], problem: [Double], reopened: [Double]) = ([], [], [])
        for t in stride(from: 0.0, through: end, by: 2) {
            let v = w.look(use(t), call: zoom, at: t, heard: heard(t), isAllowed: allowed, canSay: canSay(t))
            if v.say { r.said.append(t) }
            if v.problem != nil { r.problem.append(t) }
            if v.reopen { r.reopened.append(t) }
        }
        return r
    }
    private let onCall = use(recording: [zoom], playing: [zoom])

    @Test func saysSoOnceAfterReopeningDidNotHelp() {
        let r = run(until: 300) { _ in onCall }
        #expect(r.said == [56])
        #expect(r.reopened.filter { $0 < 56 }.count >= 2)
        #expect(r.problem.first == 56 && r.problem.last == 300) // the menu bar shows it all the while
    }
    @Test func goesAwayWhenSoundReturns() {
        // Silent for the first 100 seconds, and again from 200 on.
        let r = run(until: 300, heard: { $0 < 100 ? 0 : min($0, 200) }) { _ in onCall }
        #expect(r.said == [56])
        #expect(r.problem.contains(98) && !r.problem.contains { (100...200).contains($0) } && r.problem.last == 300)
    }
    @Test func waitsUntilThereIsRoomToSayIt() {
        #expect(run(until: 300, canSay: { $0 >= 120 }) { _ in onCall }.said == [120])
    }
    @Test func anotherAppPlayingSilenceIsNoProblem() {
        let r = run(until: 300) { _ in use(recording: [zoom], playing: [.init("Music", isCallApp: false)]) }
        #expect(r.problem.isEmpty)
    }
    @Test func nothingPlayingIsNoProblem() {
        let r = run(until: 300) { _ in use(recording: [zoom]) }
        #expect(r.problem.isEmpty && r.reopened.isEmpty)
    }
    @Test func theCallGetsItsOwnTime() {
        // Music has been playing silence for long when the call begins.
        #expect(run(until: 300) { $0 < 100 ? use(playing: [.init("Music", isCallApp: false)]) : onCall }.said == [146])
    }
    @Test func withoutPermissionItSaysSoRightAway() {
        #expect(run(until: 30, allowed: false) { _ in use(playing: [dictation]) }.said.first == 18)
    }
}

@Suite struct Offering {
    private let onCall = use(recording: [zoom], playing: [zoom]), over = use()
    private func steps(_ looks: SoundUse..., takingNotes: Set<Int> = []) -> [CallOffer.Step?] {
        var o = CallOffer()
        return looks.enumerated().map { o.look($1, isTakingNotes: takingNotes.contains($0)) }
    }
    @Test func offersOncePerCall() {
        #expect(steps(onCall, onCall, onCall, over, onCall, onCall) == [nil, .offer(zoom), nil, .withdraw, nil, .offer(zoom)])
    }
    @Test func aVoiceMessageIsNoCall() {
        let message = use(recording: [zoom])
        #expect(steps(message, message, message) == [nil, nil, nil])
        // Nor with music from another app.
        let music = use(recording: [zoom], playing: [.init("Chrome")])
        #expect(steps(music, music, music) == [nil, nil, nil])
        // Nor right after listening to one.
        #expect(steps(use(playing: [zoom]), onCall, message, message) == [nil, nil, nil, nil])
    }
    @Test func recordingAndPlayingInDifferentProcessesIsOneApp() {
        var u = SoundUse()
        u.add(.init("Chrome"), records: true, plays: false)
        u.add(.init("Chrome"), records: false, plays: true)
        #expect(steps(u, u) == [nil, .offer(.init("Chrome"))])
    }
    @Test func dictationIsNoCall() {
        let d = use(recording: [dictation], playing: [dictation])
        #expect(steps(d, d, d) == [nil, nil, nil])
    }
    @Test func waitsForTheOthersToJoin() {
        #expect(steps(use(recording: [zoom]), use(recording: [zoom]), onCall, onCall) == [nil, nil, nil, .offer(zoom)])
    }
    @Test func notWhileOrAfterTakingNotes() {
        #expect(steps(onCall, onCall, onCall, onCall, takingNotes: [0, 1]) == [nil, nil, nil, nil])
        #expect(steps(onCall, onCall, onCall, onCall, takingNotes: [2]) == [nil, .offer(zoom), .withdraw, nil])
    }
    @Test func silenceDuringACallDoesNotWithdrawIt() {
        #expect(steps(onCall, onCall, use(recording: [zoom]), onCall, onCall) == [nil, .offer(zoom), nil, nil, nil])
    }
}
