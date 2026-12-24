import Foundation
import Testing
@testable import NotesCore

/// "hello there. bye" → words of 0.3 s with 0.05 s between them, starting at `start`.
func words(_ s: String, at start: Double) -> [Word] {
    s.split(separator: " ").enumerated().map { Word(" " + $1, start + Double($0) * 0.35, start + Double($0) * 0.35 + 0.3) }
}
func text(_ w: [Word]) -> String { w.map(\.text).joined().trimmingCharacters(in: .whitespaces) }

@Suite struct WordSplitting {
    @Test func keepsSpacingAndSharesTime() {
        let w = Word.split(" hello big world", 1, 2)
        #expect(w.map(\.text) == [" hello", " big", " world"])
        #expect(w.map(\.text).joined() == " hello big world")
        #expect(w.first!.start == 1 && abs(w.last!.end - 2) < 1e-9)
        #expect(Word.split("Hallo ", 0, 1).map(\.text) == ["Hallo "])
        #expect(Word.split("こんにちは", 0, 1).count == 1)
    }
}

@Suite struct Punctuation {
    @Test func lateFullStopGoesBack() {
        let (lead, w) = Word.attachPunctuation([Word(".", 5, 5.1), Word(" Can", 5.1, 5.3), Word(" we", 5.3, 5.5), Word("?", 5.5, 5.6)])
        #expect(lead == "." && w.map(\.text) == [" Can", " we?"])
        var last = Word(" files", 4, 5)
        last.addPunctuation(lead)
        #expect(last.text == " files.")
        last.addPunctuation(".")
        #expect(last.text == " files.")
        #expect(Word.attachPunctuation([Word(" €", 0, 1)]).words.count == 1)
    }
    @Test func keepsTheSpaceAfterAComma() {
        let w = [Word("Guten", 0, 1), Word(" Morgen", 1, 2), Word(", ", 2, 2.1), Word("zusammen", 2.1, 3), Word(",", 3, 3.1), Word(" fangen", 3.1, 4)]
        #expect(text(Word.attachPunctuation(w).words) == "Guten Morgen, zusammen, fangen")
        #expect(text(Word.attachPunctuation([Word("你好", 0, 1), Word("，", 1, 1.1), Word("世界", 1.1, 2)]).words) == "你好，世界")
        #expect(Word.attachPunctuation([Word(".", 0, 0.1), Word("Then", 0.1, 1)]).words.map(\.text) == [" Then"])
    }
}

@Suite struct Turns {
    @Test func interleavesSpeakersByTime() {
        let me = words("How are you today?", at: 0).map { TurnBuilder.Tagged($0, "me") }
        let anna = words("Fine, thanks.", at: 2).map { TurnBuilder.Tagged($0, "s1") }
        let me2 = words("Good.", at: 4).map { TurnBuilder.Tagged($0, "me") }
        let lines = TurnBuilder.lines([me + me2, anna])
        #expect(lines.map(\.speaker) == ["me", "s1", "me"])
        #expect(lines.map(\.text) == ["How are you today?", "Fine, thanks.", "Good."])
    }

    @Test func shortInterjectionDoesNotCutASentence() {
        // "mm-hm" lands in the middle of a sentence spoken without a pause: it goes after it, not inside it.
        let long = words("So the plan is that we ship it on Monday.", at: 0).map { TurnBuilder.Tagged($0, "s1") }
        let mm = words("Mm-hm.", at: 1).map { TurnBuilder.Tagged($0, "me") }
        let lines = TurnBuilder.lines([mm, long])
        #expect(lines.map(\.text) == ["So the plan is that we ship it on Monday.", "Mm-hm."])
    }

    @Test func joinsSameSpeakerAcrossShortPauses() {
        let a = (words("One.", at: 0) + words("Two.", at: 3) + words("Three.", at: 60)).map { TurnBuilder.Tagged($0, "s1") }
        #expect(TurnBuilder.lines([a]).map(\.text) == ["One. Two.", "Three."])
    }

    @Test func spacingFollowsTheLanguage() {
        #expect(TurnBuilder.join(["안녕하세요.", "반갑습니다."]) == "안녕하세요. 반갑습니다.")
        #expect(TurnBuilder.join(["今日は。", "元気です。"]) == "今日は。元気です。")
        #expect(TurnBuilder.join(["Ja.", "Gut."]) == "Ja. Gut.")
        // Pieces of one word stay together.
        let w = [Word("don", 0, 0.1), Word("'t", 0.1, 0.2), Word(" go", 0.2, 0.4)].map { TurnBuilder.Tagged($0, "me") }
        #expect(TurnBuilder.lines([w])[0].text == "don't go")
    }
}

@Suite struct Echo {
    let other = words("we should move the meeting to Thursday because Anna is away.", at: 10)

    @Test func dropsLoudspeakerEcho() {
        let echo = words("we should move the meeting to Thursday because Anna is away.", at: 10.2)
        #expect(EchoFilter.clean(mic: echo, system: other).isEmpty)
    }
    @Test func dropsMisheardEcho() {
        let echo = words("we should move a meaning to thirsty because Anna is a way.", at: 10.15)
        #expect(EchoFilter.clean(mic: echo, system: other).isEmpty)
    }
    @Test func keepsMyOwnWords() {
        let mine = words("I can also do Friday if that is easier for everybody.", at: 14.5)
        #expect(EchoFilter.clean(mic: mine, system: other) == mine)
    }
    @Test func keepsMeTalkingOverThem() {
        let mine = words("wait hold on what about the customer in Hamburg?", at: 10.4)
        #expect(EchoFilter.clean(mic: mine, system: other) == mine)
    }
    @Test func keepsShortAnswers() {
        #expect(text(EchoFilter.clean(mic: words("Yes.", at: 14.2), system: other)) == "Yes.")
        // Same word, a while later: an answer, not an echo.
        #expect(text(EchoFilter.clean(mic: words("Thursday.", at: 15), system: other)) == "Thursday.")
    }
    @Test func cutsEchoOffMyReply() {
        // No pause between the end of the echo and the reply, and no full stop recognized.
        let mic = words("we should move the meeting to Thursday because Anna is away okay but then I need the room until five and also a projector", at: 10.2)
        let kept = text(EchoFilter.clean(mic: mic, system: other))
        #expect(kept.hasSuffix("then I need the room until five and also a projector"))
        #expect(!kept.contains("Thursday"))
    }
    @Test func keepsMyShortReplyRightAfterLongEcho() {
        // Seen with Apple's recognizer: the echo has no full stop and I answer 0.3 s after it.
        let sys = words("the customer in Hamburg asked again this morning", at: 10)
        let echo = words("the customer in Hamburg asked again this morning", at: 10.2)
        let reply = words("Thursday works for me.", at: echo.last!.end + 0.3)
        #expect(text(EchoFilter.clean(mic: echo + reply, system: sys)) == "Thursday works for me.")
        let before = words("so what do you think", at: 8.1)
        #expect(text(EchoFilter.clean(mic: before + echo, system: sys)) == "so what do you think")
    }
    @Test func sortsOutRealRecognizerOutput() {
        // Word times as Apple's recognizer gave them: "Thursday" seems to start before "morning" on the other track.
        func timed(_ s: String) -> [Word] {
            let p = s.split(separator: " ").map { $0.split(separator: ":") }
            return p.indices.map { i in
                let t = Double(p[i][0])!
                return Word(" " + p[i][1], t, i + 1 < p.count ? min(Double(p[i + 1][0])!, t + 0.6) : t + 0.4)
            }
        }
        let sys = timed("13.6:The 13.8:customer 14.5:in 14.6:Hamburg 15.2:asked 15.4:to 15.5:gain 15.9:this 16.0:morning 21.1:perfect 21.9:then")
        let mic = timed("13.8:The 14.0:customer 14.6:in 14.7:Hamburg 15.0:and 15.2:asked 15.2:again 15.4:this 15.5:morning 15.7:Thursday 16.4:works 16.6:for 16.7:me. 18.8:I 18.9:will 21.8:Perfect 22.1:then")
        #expect(text(EchoFilter.clean(mic: mic, system: sys)) == "Thursday works for me. I will")
        // The first word of the reply right after the echo, then a gap in the recognizer's word times.
        let gap = [Word("Thursday", 16.5, 16.9)] + timed("17.6:works 17.7:for 18.3:me.")
        let echo = timed("13.8:The 14.0:customer 14.7:in 15.1:Hamburg 15.4:and 15.5:asked 15.6:again 16.0:this 16.2:morning")
        #expect(text(EchoFilter.clean(mic: echo.dropLast() + [Word("morning", 16.2, 16.5)] + gap, system: sys)) == "Thursday works for me.")
        #expect(EchoFilter.clean(mic: echo + [Word("thing", 16.5, 16.9)], system: sys).isEmpty)
    }
    @Test func leavesEverythingAloneWithHeadphones() {
        let mine = words("I think so too.", at: 3)
        #expect(EchoFilter.clean(mic: mine, system: []) == mine)
    }
}

@Suite struct Editing {
    func sample() -> Transcript {
        var t = Transcript(title: "", startedAt: Date(timeIntervalSince1970: 0), app: "Zoom", locale: "en")
        t.speakers = [Speaker(id: "me", name: "Me"), Speaker(id: "s1", name: "Speaker 1", voice: [1, 0], voiceSeconds: 10),
                      Speaker(id: "s2", name: "Speaker 2", voice: [0, 1], voiceSeconds: 10)]
        t.lines = [Line(speaker: "s1", start: 0, end: 1, text: "Hi."), Line(speaker: "s2", start: 1, end: 2, text: "Hello."), Line(speaker: "me", start: 3, end: 4, text: "Hey.")]
        t.refreshTitle()
        return t
    }
    @Test func titleFollowsNames() {
        var t = sample()
        #expect(t.title == "Zoom call")
        t.rename("s1", to: " Anna "); t.refreshTitle()
        #expect(t.title == "Zoom with Anna")
        t.rename("s2", to: "Ben"); t.refreshTitle()
        #expect(t.title == "Zoom with Anna and Ben")
        t.hasCustomTitle = true; t.title = "Kickoff"; t.refreshTitle()
        #expect(t.title == "Kickoff")
    }
    @Test func sameNameMergesSpeakers() {
        var t = sample()
        t.rename("s1", to: "Anna")
        t.rename("s2", to: "anna")
        #expect(t.speakers.map(\.name) == ["Me", "Anna"])
        #expect(t.lines.map(\.text) == ["Hi. Hello.", "Hey."])
        #expect(t.speaker("s1")!.voiceSeconds == 20)
    }
    @Test func movesALineToSomeoneNew() {
        var t = sample()
        let id = t.reassign(line: t.lines[0].id, to: nil)
        #expect(t.name(of: id!) == "Speaker 3")
        #expect(t.speaker("s1") == nil) // nobody left there
    }
    @Test func markdown() {
        var t = sample()
        t.duration = 65
        #expect(t.markdown(timeZone: TimeZone(identifier: "UTC")!) == """
        # Zoom call

        1970-01-01 00:00 · 1:05 · Zoom · Speaker 1, Speaker 2, Me

        **Speaker 1** 0:00\("  ")
        Hi.

        **Speaker 2** 0:01\("  ")
        Hello.

        **Me** 0:03\("  ")
        Hey.

        """)
    }
}

@Suite struct Timekeeping {
    @Test func fillsHolesButNotJitter() {
        var t = Timeline()
        #expect(t.silenceBefore(bufferAt: 0.0, count: 16000) == 0)
        #expect(t.silenceBefore(bufferAt: 1.1, count: 16000) == 0)      // jitter
        #expect(t.silenceBefore(bufferAt: 5.0, count: 16000) == 48000)  // device was gone for 3 s
        #expect(abs(t.seconds - 6) < 1e-9)
        #expect(t.silenceBefore(bufferAt: 5.9, count: 160) == 0)        // never rewinds
    }
    @Test func historyKeepsTheRecentPast() {
        var h = AudioHistory(seconds: 2)
        for s in 0..<10 { h.append([Float](repeating: Float(s), count: 16000)) }
        let x = h.slice(from: 8.5, to: 9.5)
        #expect(x.start == 8.5 && x.audio.count == 16000 && x.audio.first == 8 && x.audio.last == 9)
        #expect(h.slice(from: 0, to: 1).audio.isEmpty)
    }
    @Test func historyWaitsForALateRecognizer() {
        var h = AudioHistory(seconds: 2, backlog: 8)
        for s in 0..<7 { h.append([Float](repeating: Float(s), count: 16000)) }
        #expect(h.slice(from: 0, to: 1).audio.first == 0) // nothing recognized yet, nothing thrown away
        for s in 7..<20 { h.append([Float](repeating: Float(s), count: 16000)) }
        #expect(h.slice(from: 0, to: 20).audio.count <= 9 * 16000) // within reason
        h.pendingFrom = 19
        h.append([Float](repeating: 20, count: 16000))
        #expect(h.slice(from: 0, to: 21).start == 19)
    }
}

@Suite struct Languages {
    @Test func choosesTheClearWinner() {
        // Measured with Apple's recognizers on the same sentence in English, German and Korean.
        #expect(LanguageGuess.choose(current: "en-US", scores: [("en-US", 0.113), ("de-DE", 0.984), ("ko-KR", 0.154)]) == "de-DE")
        #expect(LanguageGuess.choose(current: "en-US", scores: [("en-US", 0.971), ("de-DE", 0.453), ("ko-KR", 0.275)]) == "en-US")
        #expect(LanguageGuess.choose(current: "en-US", scores: [("en-US", 0.043), ("de-DE", 0.189), ("ko-KR", 0.853)]) == "ko-KR")
    }
    @Test func staysWithTheUsualOneWhenUnsure() {
        #expect(LanguageGuess.choose(current: "en-US", scores: [("en-US", 0.70), ("en-GB", 0.75)]) == "en-US")
        #expect(LanguageGuess.choose(current: "en-US", scores: [("en-US", 0.05), ("de-DE", 0.2)]) == "en-US") // music, noise
        #expect(LanguageGuess.choose(current: "en-US", scores: []) == "en-US")
    }
}

@Suite struct Shortcuts {
    @Test func twoKeys() {
        var s = ShortcutSequence(keyCount: 2)
        #expect(s.press(index: 0, at: 0) == .arm)
        #expect(s.press(index: 1, at: 0.5) == .fire)
        #expect(s.press(index: 1, at: 0.6) == .none)
        #expect(s.press(index: 0, at: 1) == .arm)
        #expect(s.press(index: 1, at: 5) == .none) // too late
    }
    @Test func oneKey() {
        var s = ShortcutSequence(keyCount: 1)
        #expect(s.press(index: 0, at: 0) == .fire)
        #expect(Shortcut.standard.display == "⌃⌥K T")
        #expect(!Shortcut(modifiers: .shift, keys: [40], labels: ["K"]).isUsable)
    }
}

@Suite struct Storage {
    func store() -> NoteStore {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return NoteStore(dataFolder: d.appendingPathComponent("data"), exportFolder: d.appendingPathComponent("notes"))
    }
    func files(_ s: NoteStore) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: s.exportFolder.path)) ?? []).sorted() }

    @Test func roundTripAndRename() throws {
        let s = store()
        var t = Editing().sample()
        t = try s.export(t)
        #expect(s.loadAll() == [t])
        #expect(files(s).count == 1 && files(s)[0].hasSuffix("Zoom call.md"))
        t.title = "Plan: Q1/Q2"
        t = try s.export(t)
        #expect(files(s).count == 1 && files(s)[0].hasSuffix("Plan- Q1-Q2.md"))
        // Same minute, same title: neither overwrites the other, and saving again doesn't multiply files.
        var u = t
        u.id = UUID(); u.exportedFile = nil
        u = try s.export(u); u = try s.export(u); t = try s.export(t)
        #expect(files(s).count == 2)
        #expect(s.delete(u).count == 1)
        #expect(s.loadAll().map(\.id) == [t.id])
    }
}

@Suite struct Voices {
    let anna: [Float] = [1, 0, 0], ben: [Float] = [0, 1, 0]
    func speaker(_ id: String, _ v: [Float], _ s: Double = 30) -> Speaker { Speaker(id: id, name: id, voice: v, voiceSeconds: s) }

    @Test func recognizesOnlyWhenSure() {
        var b = VoiceBook()
        let t = UUID()
        b.learn(name: "Anna", speaker: speaker("s1", anna), transcript: t)
        b.learn(name: "Ben", speaker: speaker("s2", ben), transcript: t)
        let r = b.recognize([("a", Vec.normalized([0.9, 0.2, 0.3]), 20), ("b", [0, 0, 1], 20), ("c", ben, 2)], includeMe: false)
        #expect(r.mapValues(\.name) == ["a": "Anna"]) // b is a stranger, c spoke too briefly
        #expect(b.recognize([("x", Vec.normalized([1, 0.97, 0]), 20)], includeMe: false).isEmpty) // could be either
    }
    @Test func aCorrectionMovesTheSample() {
        var b = VoiceBook()
        let t = UUID()
        b.learn(name: "Ben", speaker: speaker("s1", anna), transcript: t)
        b.learn(name: "Anna", speaker: speaker("s1", anna), transcript: t)
        #expect(b.people.map(\.name) == ["Anna"])
    }
    @Test func onePersonOneSpeaker() {
        var b = VoiceBook()
        b.learn(name: "Anna", speaker: speaker("s1", anna), transcript: UUID())
        let r = b.recognize([("x", Vec.normalized([0.8, 0, 0.6]), 20), ("y", anna, 20)], includeMe: false)
        #expect(r.keys.sorted() == ["y"])
    }
}
