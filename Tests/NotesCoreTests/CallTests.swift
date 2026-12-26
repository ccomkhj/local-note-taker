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
