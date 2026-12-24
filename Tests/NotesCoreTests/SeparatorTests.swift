import Foundation
import Testing
@testable import NotesCore

@Suite struct Separation {
    /// A made-up voice: a fixed direction plus noise, in enough dimensions for strangers to be unrelated.
    struct Voice {
        let base: [Float]
        init(_ g: inout SplitMix) { base = Vec.normalized((0..<64).map { _ in g.gauss() }) }
        func sample(_ g: inout SplitMix, noise: Float = 0.09) -> [Float] { Vec.normalized(base.map { $0 + noise * g.gauss() }) }
    }
    struct SplitMix {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
        mutating func gauss() -> Float { Float((-2 * log(uniform() + 1e-12)).squareRoot() * cos(2 * .pi * uniform())) }
    }

    /// Turns of the given speakers and lengths, one word every 0.3 s.
    func talk(_ turns: [(who: Int, seconds: Double)], people: Int, seed: UInt64 = 1) -> (SpeakerSeparator, [Word], [Int]) {
        var g = SplitMix(s: seed)
        let voices = (0..<people).map { _ in Voice(&g) }
        let sep = SpeakerSeparator(model: nil)
        var words: [Word] = [], truth: [Int] = [], t = 0.0
        for turn in turns {
            let end = t + turn.seconds
            var a = t
            while a + 0.75 <= end { sep.addWindow(start: a, end: min(a + 1.5, end), voice: voices[turn.who].sample(&g)); a += 0.75 }
            var w = t
            while w < end - 0.2 { words.append(Word(" w", w, w + 0.25)); truth.append(turn.who); w += 0.3 }
            t = end + 0.4
        }
        return (sep, words, truth)
    }

    @Test func tellsThreePeopleApart() {
        let (s, w, truth) = talk([(0, 12), (1, 9), (0, 4), (2, 15), (1, 6), (2, 3), (0, 10)], people: 3)
        let r = s.finish(words: w)
        #expect(r.voices.count == 3)
        #expect(r.assignment == truth) // numbered by first appearance, like the truth
    }
    @Test func onePersonStaysOne() {
        let (s, w, _) = talk([(0, 40), (0, 30)], people: 1)
        #expect(s.finish(words: w).voices.count == 1)
    }
    @Test func oneChangeableVoiceStaysOne() {
        var g = SplitMix(s: 3)
        let voice = Voice(&g), s = SpeakerSeparator(model: nil)
        var w: [Word] = []
        for i in 0..<200 { s.addWindow(start: Double(i) * 0.75, end: Double(i) * 0.75 + 1.5, voice: voice.sample(&g, noise: 0.14)); w.append(Word(" w", Double(i) * 0.75, Double(i) * 0.75 + 0.3)) }
        #expect(s.finish(words: w).voices.count == 1)
    }
    @Test func aCoughIsNotAPerson() {
        let (s, w, _) = talk([(0, 60), (1, 1.6), (0, 60)], people: 2)
        #expect(s.finish(words: w).voices.count == 1)
    }
    @Test func veryLongMeetingsFinishQuickly() {
        var g = SplitMix(s: 5)
        let turns = (0..<700).map { _ in (who: Int(g.next() % 5), seconds: 3 + 6 * g.uniform()) } // more than an hour
        let (s, w, truth) = talk(turns, people: 5)
        let t = Date()
        let r = s.finish(words: w)
        #expect(Date().timeIntervalSince(t) < 60) // debug build; a second or so in the app
        #expect(r.voices.count == 5)
        #expect(Set(zip(truth, r.assignment).map { $0 * 10 + $1 }).count == 5)
    }
    @Test func regroupsNowAndThenWhileRecording() {
        let (s, w, truth) = talk([(0, 12), (1, 9), (2, 15), (0, 10)], people: 3)
        #expect(s.refine(words: w) == truth)
        #expect(s.liveVoices.count == 3)
        #expect(s.refine(words: w) == nil) // nothing new since
    }
    @Test func nothingSaid() {
        #expect(SpeakerSeparator(model: nil).finish(words: []).voices.isEmpty)
    }
}

@Suite struct Assembly {
    @Test func liveViewTellsPeopleInTheRoomApart() {
        let mic = words("shall we start", at: 0).map { TurnBuilder.Tagged($0, "s1") } + words("yes let us", at: 3).map { TurnBuilder.Tagged($0, "s2") }
        func live(_ seconds: Double, _ system: [TurnBuilder.Tagged]) -> Transcript {
            var t = Transcript(title: "", startedAt: Date(), locale: "en")
            Assembler.live(&t, mic: mic, micVoices: [.init(voice: [1, 0], seconds: 20), .init(voice: [0, 1], seconds: seconds)], system: system,
                           systemVoices: [], book: VoiceBook(), myName: "Kim")
            return t
        }
        #expect(live(20, []).lines.map(\.speaker) == ["s1", "s2"])
        #expect(live(3, []).lines.allSatisfy { $0.speaker == Speaker.meID }) // too little to be sure it's somebody else
        // With somebody on the Mac as well, everybody keeps their own name.
        let hello = words("hello", at: 6).map { TurnBuilder.Tagged($0, "s1") }
        #expect(live(20, hello).lines.map(\.speaker) == ["r1", "r2", "s1"])
        #expect(live(20, hello).speakers.map(\.name) == ["Speaker 1", "Speaker 2", "Speaker 3"])
        #expect(live(3, hello).lines.map(\.speaker) == [Speaker.meID, "s1"])
    }
    /// Three people around a laptop, and one who has joined by video or is heard in a clip.
    @Test func roomWithSomebodyOnTheMac() {
        let all = Separation().talk([(0, 30), (1, 25), (3, 20), (2, 25), (0, 20)], people: 4)
        // The same voices on two tracks: 3 is on the Mac, the others in the room.
        func track(_ keep: (Int) -> Bool) -> (SpeakerSeparator, [Word]) {
            let s = Separation().talk([(0, 30), (1, 25), (3, 20), (2, 25), (0, 20)], people: 4).0
            let w = zip(all.1, all.2).filter { keep($0.1) }.map(\.0)
            s.keepWindows { a, b in w.contains { $0.start < b && $0.end > a } }
            return (s, w)
        }
        let (rs, rw) = track { $0 != 3 }, (ms, mw) = track { $0 == 3 }
        var t = empty(), book = VoiceBook()
        #expect(Assembler.assemble(&t, .init(mic: rw, system: mw, micSeparator: rs, systemSeparator: ms), voices: book, myName: "Kim") == nil) // nobody's voice is learned as yours
        #expect(t.lines.map(\.speaker) == ["r1", "r2", "s1", "r3", "r1"])
        #expect(Set(t.speakers.map(\.name)) == ["Speaker 1", "Speaker 2", "Speaker 3", "Speaker 4"])
        // Once your voice is known, you are you.
        book.learn(name: "Kim", isMe: true, speaker: t.speaker("r2")!, transcript: t.id)
        var u = empty()
        Assembler.assemble(&u, .init(mic: rw, system: mw, micSeparator: rs, systemSeparator: ms), voices: book, myName: "Kim")
        #expect(u.lines.map(\.speaker) == ["r1", Speaker.meID, "s1", "r3", "r1"])
        // Alone at the microphone, nothing changes.
        let (os, ow) = track { $0 == 0 }
        var v = empty()
        #expect(Assembler.assemble(&v, .init(mic: ow, system: mw, micSeparator: os, systemSeparator: ms), voices: VoiceBook(), myName: "Kim")?.isMe == true)
        #expect(v.lines.map { v.name(of: $0.speaker) } == ["Kim", "Speaker 1", "Kim"])
    }
    func empty() -> Transcript { Transcript(title: "", startedAt: Date(), app: "Zoom", locale: "en") }

    @Test func callHasMeOnOneSide() {
        var t = empty()
        Assembler.assemble(&t, .init(mic: words("Hello Anna, can you hear me?", at: 0), system: words("Yes, loud and clear.", at: 3), micSeparator: nil, systemSeparator: nil), voices: VoiceBook(), myName: "Kim")
        #expect(t.lines.map { t.name(of: $0.speaker) } == ["Kim", "Speaker 1"])
        #expect(t.title == "Zoom call")
    }
    @Test func roomIsSeparatedToo() {
        var (s, w, _) = Separation().talk([(0, 20), (1, 20), (0, 20)], people: 2)
        w[w.count - 1].text = " end."
        var t = empty()
        t.app = nil
        Assembler.assemble(&t, .init(mic: w, system: [], micSeparator: s, systemSeparator: nil), voices: VoiceBook(), myName: "Kim")
        #expect(t.lines.map(\.speaker) == ["s1", "s2", "s1"])
        #expect(t.title == "Conversation")
        s = SpeakerSeparator(model: nil)
    }
    @Test func nothingHeardIsDropped() {
        let mic = words(String(repeating: "word ", count: 200), at: 0)
        var t = empty()
        Assembler.assemble(&t, .init(mic: mic, system: words("Ping!", at: 90), micSeparator: nil, systemSeparator: nil), voices: VoiceBook(), myName: "Kim")
        #expect(t.lines.contains { $0.text == "Ping!" && t.name(of: $0.speaker) == "Mac audio" })
        #expect(t.lines.first?.speaker == "me")
    }
    @Test func rememberedVoicesGetTheirName() {
        let turns: [(who: Int, seconds: Double)] = [(0, 20), (1, 20)]
        let (s, w, _) = Separation().talk(turns, people: 2)
        var first = empty()
        let mic = words("Hi.", at: 60)
        Assembler.assemble(&first, .init(mic: mic, system: w, micSeparator: nil, systemSeparator: s), voices: VoiceBook(), myName: "Kim")
        var book = VoiceBook()
        book.learn(name: "Anna", speaker: first.speaker("s1")!, transcript: first.id)
        var second = empty()
        Assembler.assemble(&second, .init(mic: mic, system: w, micSeparator: nil, systemSeparator: s), voices: book, myName: "Kim")
        #expect(second.speakers.map(\.name) == ["Kim", "Anna", "Speaker 1"])
        #expect(second.title == "Zoom with Anna")
    }
}
