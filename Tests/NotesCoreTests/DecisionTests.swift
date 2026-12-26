import Testing
@testable import NotesCore

@Suite struct Voting {
    func words(_ s: String) -> [Word] { s.split(separator: " ").enumerated().map { Word(" " + $1, Double($0), Double($0) + 0.8) } }
    func text(_ w: [Word]) -> String { w.map(\.text).joined().trimmingCharacters(in: .whitespaces) }
    func decide(_ lead: String, _ others: String..., terms: [String] = []) -> String { text(WordVote.decide(words(lead), others, terms: terms)) }

    @Test func aMajorityOverrulesTheLead() {
        #expect(decide("We gasped the answer.", "we guessed the answer", "We guessed the answer.") == "We guessed the answer.")
        #expect(decide("Gasped it, right?", "guessed it right", "guessed it right") == "Guessed it, right?")
    }
    @Test func oneAloneDoesNot() {
        #expect(decide("We guessed it.", "we gasped it", "we guessed it") == "We guessed it.")
        #expect(decide("We guessed it.", "we gasped it", "we tasted it") == "We guessed it.")
        #expect(decide("We guessed it.", "we gasped it") == "We guessed it.")
    }
    @Test func addsWordsButRemovesNone() {
        #expect(decide("I will do now.", "i will do it now", "I will do it now.") == "I will do it now.")
        #expect(decide("That is the the end. Bye.", "that is the end bye", "That is the end. Bye.") == "That is the the end. Bye.")
        #expect(decide("You can have, or not.", "you can have it or not", "You can have it, or not.") == "You can have it, or not.")
    }
    @Test func whoLeftOutALotHasNoSay() {
        #expect(decide("Yeah so we gasped the answer.", "we guessed the answer", "we guessed the answer") == "Yeah so we gasped the answer.")
    }
    @Test func keepsTimesInOrder() {
        let w = WordVote.decide(words("I will do now."), ["so i will do it now then", "so i will do it now then"])
        #expect(text(w) == "so I will do it now. then")
        #expect(zip(w, w.dropFirst()).allSatisfy { $0.start <= $1.start && $0.end >= $0.start })
    }
    @Test func writingIsNotHearing() {
        #expect(decide("Mr. Smith paid 20 euros, okay?", "mister smith paid twenty euros ok", "mister smith paid twenty euros ok") == "Mr. Smith paid 20 euros, okay?")
        #expect(decide("It's John's.", "it's john's", "Its Johns") == "It's John's.")
    }
    @Test func expectedNamesNeedOneVoiceOnly() {
        #expect(decide("Ask cube control.", "ask kubectl control", "ask cube control", terms: ["kubectl"]) == "Ask kubectl control.")
    }
    @Test func aNameOfSeveralWordsNeedsOneVoiceOnly() {
        let t = ["Huijo Kim"]
        #expect(decide("Ask Hugo Gim, please.", "ask hugo gim please", "ask huijo kim please", terms: t) == "Ask Huijo Kim, please.")
        #expect(decide("Ask huijo kim about it.", "ask hugo gim about it", "", terms: t) == "Ask Huijo Kim about it.")
        // The lead has one word for both, whether one or both of the others know better.
        #expect(decide("Then Hyokim, said so.", "then hyokim said so", "then Huijo Kim said so", terms: t) == "Then Huijo Kim, said so.")
        #expect(decide("Then Hyokim said so.", "then huijo kim said so", "then Huijo Kim said so", terms: t) == "Then Huijo Kim said so.")
        #expect(decide("Kim said so.", "kim said so", "huijo kim said so", terms: ["Kim"] + t) == "Huijo Kim said so.")
        // Written as one word.
        #expect(decide("Look at Datadog.", "look at datadog", "look at datadog", terms: ["Data Dog"]) == "Look at Data Dog.")
    }
    @Test func aPartOfANameIsNoName() {
        let t = ["Huijo Kim", "Will Smith"]
        for s in ["Tim said it will rain.", "Him and Tim will go, right?"] {
            #expect(decide(s, s.replacingOccurrences(of: "Tim", with: "kim"), s, terms: t) == s)
            #expect(decide(s, s.replacingOccurrences(of: "Tim", with: "huijo"), s, terms: t) == s)
        }
        // Both parts, but not next to each other.
        #expect(decide("You go and Tim stays.", "huijo and kim stays now", "you go and tim stays", terms: t) == "You go and Tim stays.")
        // A name takes no more words than it has itself, and no figures.
        #expect(decide("Hugh Joe Kim is here.", "huijo kim is here now", "hugh joe kim is here", terms: t) == "Hugh Huijo Kim is here.")
        #expect(decide("Give 20 him.", "give huijo kim", "give 20 him", terms: t) == "Give 20 him.")
        // Heard where the lead has nothing: one alone doesn't add words.
        #expect(decide("So we all go now then, right, okay, let us go now.", "so we all go now then right okay let us go now huijo kim", "", terms: t) == "So we all go now then, right, okay, let us go now.")
    }
    @Test func aNameSharesTheTimeOfWhatItReplaces() {
        let w = WordVote.decide(words("Then Hyokim said so."), ["then huijo kim said so", "then hyokim said so"], terms: ["Huijo Kim"])
        #expect(w.map(\.text) == [" Then", " Huijo", " Kim", " said", " so."])
        #expect(w[1].start == 1 && abs(w[2].end - 1.8) < 0.001 && w[3].start == 2)
        #expect(w.allSatisfy { $0.end > $0.start } && zip(w, w.dropFirst()).allSatisfy { $0.end <= $1.start })
    }
    @Test func copesWithNothing() {
        #expect(decide("", "a b", "a b") == "")
        #expect(decide("Still here.", "", "") == "Still here.")
    }
}

@Suite struct WhoSaidIt {
    func say(_ s: String, from: Double, every: Double = 0.4) -> [Word] {
        s.split(separator: " ").enumerated().map { Word(" " + $1, from + Double($0) * every, from + Double($0) * every + every * 0.8) }
    }
    @Test func followsTheTurns() {
        let w = say("How are you today?", from: 0) + say("Fine, thank you.", from: 2)
        #expect(SpeakerTurns([.init(1, 0, 1.7), .init(4, 1.9, 3.3)]).assign(w) == [1, 1, 1, 1, 4, 4, 4])
    }
    @Test func aYeahInBetweenTakesNoWords() {
        // Somebody agrees while the other goes on talking, louder in one place than the sentence itself.
        let w = say("so we ship it on Thursday and tell the customer", from: 0)
        #expect(Set(SpeakerTurns([.init(1, 0, 1.55), .init(2, 1.6, 2.0), .init(1, 1.9, 4)]).assign(w)) == [1])
    }
    @Test func somebodyElseMayFinishTheSentence() {
        let w = say("and the release is", from: 0) + say("on Thursday, I think, not on Friday", from: 1.6)
        #expect(SpeakerTurns([.init(1, 0, 1.55), .init(2, 1.6, 4.4)]).assign(w) == [1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2])
    }
    @Test func wordsWithoutTurns() {
        #expect(SpeakerTurns([]).assign(say("a b", from: 0)) == [0, 0])
        #expect(SpeakerTurns([.init(3, 0, 1)]).assign(say("much later", from: 60)) == [3, 3])
    }
    @Test func separatorNumbersPeopleAsTheyAppear() {
        let s = SpeakerSeparator(model: nil)
        s.addWindow(start: 0, end: 1.5, voice: [1, 0]); s.addWindow(start: 2, end: 3.5, voice: [0, 1])
        s.addWindow(start: 1.4, end: 2.9, voice: [0.7, 0.7]) // both at once: nobody's voice
        s.turns = [.init(5, 0, 1.7), .init(2, 1.9, 4)]
        let r = s.finish(words: say("How are you today?", from: 0) + say("Fine, thank you.", from: 2))
        #expect(r.assignment == [0, 0, 0, 0, 1, 1, 1])
        #expect(r.voices.map(\.voice) == [[1, 0], [0, 1]])
    }
}

@Suite struct Chunks {
    /// Loud for these seconds, then quiet for those, and so on.
    func sound(_ parts: Double...) -> [Float] {
        parts.enumerated().flatMap { i, s in (0..<Int(s * 16000)).map { Float($0 % 2 == 0 ? 1 : -1) * (i % 2 == 0 ? 0.2 : 0.0005) } }
    }
    @Test func waitsForEnough() { #expect(Chunker().cut(sound(3, 1, 3)) == nil) }
    @Test func cutsInAPause() {
        let n = Chunker().cut(sound(14, 1, 2))!
        #expect((14.0...15.0).contains(Double(n) / 16000))
    }
    @Test func cutsSomewhereQuietIfNobodyStops() {
        #expect(Chunker().cut(sound(28)) == nil)
        let n = Chunker().cut(sound(26, 0.2, 5))!
        #expect((25.9...26.3).contains(Double(n) / 16000))
    }
}
