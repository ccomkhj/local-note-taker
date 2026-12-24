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

@Suite struct SpeechFinding {
    @Test func findsLongerStretchesOnly() {
        var f = SpeechFinder(), x: [Float] = []
        // Three seconds of quiet, two of talk, one of quiet, a cough, two of quiet.
        for (seconds, level) in [(3.0, 0.001), (2, 0.05), (1, 0.001), (0.2, 0.05), (2, 0.001)] as [(Double, Float)] {
            x += (0..<Int(seconds * 16000)).map { _ in Float.random(in: -level...level) }
        }
        for i in stride(from: 0, to: x.count, by: 700) { f.process(Array(x[i..<min(i + 700, x.count)])) } // in odd pieces
        let r = f.speech(from: 0, to: 9, atLeast: 1)
        #expect(r.count == 1)
        #expect(abs(r[0].lowerBound - 3) < 0.1 && abs(r[0].upperBound - 5) < 0.1)
        #expect(f.speech(from: 3.5, to: 4, atLeast: 1).isEmpty)
    }
}
