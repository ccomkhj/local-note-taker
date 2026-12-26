import Foundation
import Testing
@testable import NotesCore

@Suite struct LevelerTests {
    private func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot() }
    /// Half a second of tone, half a second of faint noise, and so on, like words and pauses.
    private func talk(_ level: Float, seconds: Int, noise: Float = 0.0003) -> [Float] {
        (0..<seconds * 16000).map { (i: Int) -> Float in
            let noise = Float.random(in: -noise...noise)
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
    private func decibels(_ d: Float) -> Float { Float(0.04) * pow(10, -d / 20) }
    /// Loudness of the last word, in pieces as small as a device delivers them.
    private func lastWord(_ x: [Float], channels: Int, builtIn: Bool, _ m: inout BareMicrophone) -> Float {
        let y = stride(from: 0, to: x.count, by: 170).flatMap { m.process(Array(x[$0..<min($0 + 170, x.count)]), channels: channels, builtIn: builtIn) }
        #expect(y.allSatisfy { abs($0) < 1 })
        return rms(y[(y.count - 7000)..<(y.count - 500)])
    }
    @Test(arguments: [Float(26), 40, 53]) func bareMicrophoneComesUpToNormal(missing: Float) {
        var m = BareMicrophone()
        let x = talk(decibels(missing), seconds: 10, noise: decibels(missing) / 10)
        let normal = lastWord(x, channels: 3, builtIn: true, &m)
        #expect(normal > 0.025 && normal < 0.06)
        // And in a call taken alone, the recognizer hears it as loud as ever.
        var near = Leveler(.near), again = BareMicrophone()
        #expect(rms(near.process(again.process(x, channels: 3, builtIn: true)).suffix(7000).dropLast(500)) > 0.04)
    }
    @Test func otherMicrophonesAreLeftAlone() {
        var m = BareMicrophone()
        let x = talk(0.002, seconds: 2)
        for (channels, builtIn) in [(1, true), (2, true), (1, false), (3, false), (16, false)] {
            #expect(m.process(x, channels: channels, builtIn: builtIn) == x)
        }
    }
    @Test func microphoneTurnsBareAndBackWhileOpen() {
        var m = BareMicrophone()
        let usual = talk(0.04, seconds: 3), bare = talk(decibels(45), seconds: 6, noise: decibels(45) / 10)
        #expect(m.process(usual, channels: 1, builtIn: true) == usual)
        #expect(lastWord(bare, channels: 3, builtIn: true, &m) > 0.025)
        #expect(m.process(usual, channels: 1, builtIn: true) == usual)
    }
    @Test func bareMicrophoneWithoutTheLossIsNotCutOff() {
        var m = BareMicrophone()
        #expect(lastWord(talk(decibels(45), seconds: 5, noise: decibels(45) / 10) + talk(0.2, seconds: 5), channels: 3, builtIn: true, &m) < 0.25)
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
