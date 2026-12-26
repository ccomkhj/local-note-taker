import Testing
@testable import NotesCore

@Suite struct Downloads {
    let mb: Int64 = 1 << 20
    func answer(_ d: Download, _ status: Int, _ length: Int64? = nil, _ range: String? = nil) -> Download.Answer { d.answer(status: status, length: length, range: range) }

    @Test func asksOnlyForWhatIsMissing() {
        #expect(Download(size: 1000, received: 0).range == nil)
        #expect(Download(size: 1000, received: 400).range == "bytes=400-")
        #expect(!Download(size: 1000, received: 999).isComplete)
        #expect(Download(size: 1000, received: 1000).isComplete)
    }
    @Test func continuesOnlyWithTheRightBytes() {
        let d = Download(size: 1000, received: 400)
        #expect(answer(d, 206, 600, "bytes 400-999/1000") == .goesOn)
        #expect(answer(d, 206, 700, "bytes 300-999/1000") == .doesNotFit)
        #expect(answer(d, 206, 600, "bytes 400-999/2000") == .doesNotFit)
        #expect(answer(d, 206, 600) == .doesNotFit)
        #expect(answer(d, 416) == .doesNotFit)
    }
    @Test func aServerWithoutRangesStartsFromTheBeginning() {
        let d = Download(size: 1000, received: 400)
        #expect(answer(d, 200, 1000) == .fromTheStart)
        #expect(answer(d, 200) == .fromTheStart)
        #expect(answer(d, 200, 5) == .notNow) // somebody else's page
    }
    @Test func onlyPassingTroubleIsTriedAgain() {
        let d = Download(size: 1000, received: 0)
        for s in [408, 429, 500, 503] { #expect(answer(d, s) == .notNow) }
        for s in [401, 403, 404, 410] { #expect(answer(d, s) == .never) }
    }
    @Test func waitsLongerEachTimeAndGivesUp() {
        var d = Download(size: 100 * mb, received: 0)
        let p = (0..<5).map { _ in d.pause() }
        #expect(p.last! == nil)
        let waits = p.compactMap { $0 }
        #expect(waits.count == 4 && zip(waits, waits.dropFirst()).allSatisfy(<))
    }
    @Test func aDownloadThatGetsOnIsNotGivenUp() {
        var d = Download(size: 100 * mb, received: 0)
        let first = d.pause()
        for _ in 0..<20 {
            d.add(Int(3 * mb))
            let next = d.pause()
            #expect(next == first)
        }
    }
    @Test func theSameBytesAgainAreNotGettingOn() {
        var d = Download(size: 100 * mb, received: 0), pauses = 0
        while pauses < 50 {
            d.startOver()
            d.add(Int(8 * mb))
            guard d.pause() != nil else { break }
            pauses += 1
        }
        #expect(pauses == 4)
    }
    @Test func damageIsForgivenOnce() {
        var d = Download(size: 1000, received: 1000)
        let first = d.startOverDamaged()
        #expect(first)
        #expect(d.received == 0 && d.range == nil)
        d.add(1000)
        let second = d.startOverDamaged()
        #expect(!second)
    }
}
