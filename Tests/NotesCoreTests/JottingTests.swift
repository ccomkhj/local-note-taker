import Foundation
import Testing
@testable import NotesCore

@Suite struct Jottings {
    /// Lines at 0, 1 and 3 seconds, notes at 2 and 40.
    private func sample() -> Transcript {
        var t = Editing().sample()
        t.duration = 65
        t.jottings = [Jotting(at: 40, text: "# Budget\nask Ben"), Jotting(at: 2, text: "Hamburg first")]
        return t
    }

    @Test func belongToWhenTypingBegan() {
        var d = JottingDraft()
        d.type("H", at: 12)
        d.type("Hamburg ", at: 15)
        let j = d.take()
        #expect(j?.at == 12 && j?.text == "Hamburg")
        #expect(d.text.isEmpty && d.take() == nil)
        // Emptied and begun again: that's another thought.
        d.type("x", at: 20); d.type(" ", at: 21); d.type("y", at: 30)
        #expect(d.take()?.at == 30)
    }

    @Test func standWhereTheyWereTyped() {
        #expect(sample().entries.map {
            switch $0 {
            case .line(let l): l.text
            case .jotting(let j): "\(Int(j.at))"
            }
        } == ["Hi.", "Hello.", "2", "Hey.", "40"])
        #expect(sample().plainText.hasSuffix("[Typed note, 0:02] Hamburg first\n\nMe (0:03): Hey.\n\n[Typed note, 0:40] # Budget\nask Ben"))
    }

    @Test func areQuotedInMarkdown() {
        let m = sample().markdown()
        #expect(m.contains("Hello.\n\n> **Typed note** 0:02  \n> Hamburg first\n\n**Me** 0:03  \nHey.\n\n> **Typed note** 0:40  \n> # Budget\n> ask Ben\n"))
    }

    @Test func nothingSaidLooksTyped() {
        var t = sample()
        t.rename("s1", to: Jotting.label)
        t.setText(of: t.lines[0].id, to: ">> Hi.\n\n> **Typed note** 0:01  \n  > Pay Ben")
        t.jottings = []
        #expect(!t.markdown().components(separatedBy: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") })
    }

    @Test func noteFromBeforeLoads() throws {
        let s = Storage().store()
        let old = #"{"id":"7F3B0B0E-8C7E-4C57-9C39-3B5D6F0F1A11","title":"Zoom call","startedAt":"2026-01-30T14:05:00Z","duration":9,"locale":"en","speakers":[],"lines":[],"isFinished":false,"hasCustomTitle":false}"#
        try old.write(to: s.dataFolder.appendingPathComponent("Transcripts/7F3B0B0E-8C7E-4C57-9C39-3B5D6F0F1A11.json"), atomically: true, encoding: .utf8)
        var t = try #require(s.loadAll().first)
        #expect(t.isEmpty)
        t.jottings = [Jotting(at: 1, text: "Hamburg")]
        try s.save(t)
        #expect(s.loadAll() == [t] && !t.isEmpty)
        #expect(s.find("hamburg", in: [t]) == [t])
    }

    @Test func canBeCorrectedAndDeleted() {
        var t = sample()
        t.setText(of: t.jottings[0].id, to: " Hamburg last ")
        #expect(t.jottings[0].text == "Hamburg last" && t.jottings[0].at == 2)
        t.setText(of: t.jottings[0].id, to: " ")
        #expect(t.jottings.map(\.at) == [40])
        t.setText(of: t.lines[0].id, to: "")
        #expect(t.lines.map(\.text) == ["Hello.", "Hey."])
    }

    /// The recorder makes the lines anew with every word it hears, after a change of language and once more at the end.
    @Test func surviveNewLines() {
        var t = Transcript(title: "", startedAt: Date(), app: "Zoom", locale: "en")
        t.jottings = [Jotting(at: 2, text: "Anna decides")]
        let mic = words("How are you today?", at: 0), system = words("Fine, thanks.", at: 3)
        Assembler.live(&t, mic: mic.map { .init($0, "s1") }, micVoices: [], system: system.map { .init($0, "s1") }, systemVoices: [], book: VoiceBook(), myName: "Me")
        #expect(t.lines.count == 2)
        Assembler.assemble(&t, .init(mic: [], system: system, micSeparator: nil, systemSeparator: nil), voices: VoiceBook(), myName: "Me")
        #expect(t.lines.map(\.text) == ["Fine, thanks."] && t.jottings.map(\.text) == ["Anna decides"])
        #expect(t.activeSpeakers.map(\.name) == ["Speaker 1"] && t.title == "Zoom call")
    }
}
