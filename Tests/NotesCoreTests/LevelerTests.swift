import Foundation
import Testing
@testable import NotesCore

@Suite struct LevelerTests {
    private func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot() }
    /// Half a second of tone, half a second of faint noise, and so on, like words and pauses.
    private func talk(_ level: Float, seconds: Int) -> [Float] {
        (0..<seconds * 16000).map { (i: Int) -> Float in
            let noise = Float.random(in: -0.0003...0.0003)
            guard i / 8000 % 2 == 1 else { return noise }
            return noise + level * Float(1.414) * sin(Float(i) * 0.09)
        }
    }

    @Test func distantVoiceComesUp() {
        var l = Leveler()
        let y = l.process(talk(0.004, seconds: 10))
        #expect(abs(rms(y[(9 * 16000 + 9000)..<(10 * 16000 - 500)]) - 0.2) < 0.05)
    }
    @Test func normalVoiceStays() {
        var l = Leveler(.near)
        let x = talk(0.1, seconds: 5)
        #expect(zip(x, l.process(x)).allSatisfy { abs($0 - $1) < 0.01 })
    }
    @Test func loudVoiceAfterQuietOneIsNotCutOff() {
        var l = Leveler()
        let y = l.process(talk(0.004, seconds: 10) + talk(0.2, seconds: 5))
        #expect(y.allSatisfy { abs($0) < 1 })
        #expect(rms(y[(14 * 16000 + 9000)..<(15 * 16000 - 500)]) < 0.5)
    }
    @Test func theNextDeskStaysQuietInACall() {
        var l = Leveler(.near)
        let y = l.process(talk(0.002, seconds: 10))
        #expect(rms(y[(9 * 16000 + 9000)..<(10 * 16000 - 500)]) < 0.01)
    }
    @Test func silenceStaysSilent() {
        var l = Leveler()
        #expect(l.process([Float](repeating: 0, count: 16000)).allSatisfy { $0 == 0 })
    }
}
