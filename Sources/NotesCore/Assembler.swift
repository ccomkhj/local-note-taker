import Foundation

/// Puts the finished transcript together from both tracks.
public enum Assembler {
    public struct Input {
        public var mic: [Word]
        public var system: [Word]
        public var micSeparator: SpeakerSeparator?
        public var systemSeparator: SpeakerSeparator?
        public init(mic: [Word], system: [Word], micSeparator: SpeakerSeparator?, systemSeparator: SpeakerSeparator?) {
            self.mic = mic
            self.system = system
            self.micSeparator = micSeparator
            self.systemSeparator = systemSeparator
        }
    }

    /// Nothing much came out of the loudspeakers, so whoever was talking was in the room.
    public static func isInPerson(mic: [Word], system: [Word]) -> Bool {
        !mic.isEmpty && (system.isEmpty || Double(system.count) < 0.02 * Double(mic.count))
    }

    /// Whether the microphone heard several people: you're not the only one in the room, though somebody or something can
    /// also be heard from the Mac. A second voice has to say a good deal and be clearly different from the main one.
    /// On test recordings this takes one person for several in 1 % of cases and notices 84 % of groups.
    static func isShared(_ voices: [SpeakerSeparator.Voice], seconds: [Double], others: [SpeakerSeparator.Voice]) -> Bool {
        guard let top = seconds.indices.max(by: { seconds[$0] < seconds[$1] }) else { return false }
        let all = seconds.reduce(0, +)
        return voices.indices.contains { i in
            i != top && SpeakerSeparator.Voice.isSomebodyElse(voices[i].voice, seconds[i], main: voices[top].voice, of: all) && echo(of: voices[i], in: others) == nil
        }
    }

    public static func isRoom(_ mic: [SpeakerSeparator.Voice], with system: [SpeakerSeparator.Voice]) -> Bool {
        isShared(mic, seconds: mic.map(\.seconds), others: system)
    }

    /// The voice on the Mac's side that this microphone voice is, heard through the loudspeakers.
    private static func echo(of v: SpeakerSeparator.Voice, in others: [SpeakerSeparator.Voice]) -> Int? {
        others.indices.filter { !others[$0].voice.isEmpty && !v.voice.isEmpty }.map { ($0, Vec.dot(others[$0].voice, v.voice)) }
            .filter { $0.1 >= VoiceBook.threshold }.max { $0.1 < $1.1 }?.0
    }

    /// People in the room next to people on the Mac. Returns everybody, and the speaker of each microphone voice.
    /// Nobody in the room is you until your voice is known.
    private static func room(_ voices: [SpeakerSeparator.Voice], with others: [Speaker], _ otherVoices: [SpeakerSeparator.Voice], book: VoiceBook, myName: String) -> ([Speaker], [String]) {
        var all = others, ids: [String] = [], (named, _) = name(voices, book: book, includeMe: true, myName: myName)
        for i in named.indices {
            if let k = echo(of: voices[i], in: otherVoices), others.indices.contains(k) { ids.append(others[k].id); continue }
            if !named[i].isMe {
                if !named[i].isGeneric, let same = others.first(where: { $0.name == named[i].name }) { ids.append(same.id); continue }
                named[i].id = "r\(i + 1)"
                if named[i].isGeneric { named[i].name = "Speaker \(all.filter(\.isGeneric).count + 1)" }
            }
            all.append(named[i])
            ids.append(named[i].id)
        }
        return (all, ids)
    }

    /// Fills in speakers and lines. Returns your own voice when this recording gave a clean sample of it.
    @discardableResult
    public static func assemble(_ t: inout Transcript, _ x: Input, voices book: VoiceBook, myName: String) -> Speaker? {
        let mic = EchoFilter.clean(mic: x.mic, system: x.system)
        let me = Speaker(id: Speaker.meID, name: myName, isConfirmed: true)

        if isInPerson(mic: mic, system: x.system) {
            let r = x.micSeparator?.finish(words: mic)
            let voices = r?.voices ?? []
            // A stray word from the Mac itself, say a notification, is kept but isn't one of the people.
            let stray = x.system.map { TurnBuilder.Tagged($0, "mac") }
            defer { if !stray.isEmpty { t.speakers.append(Speaker(id: "mac", name: "Mac audio", isConfirmed: true)) } }
            if voices.count <= 1 {
                var s = me
                s.voice = voices.first?.voice
                s.voiceSeconds = voices.first?.seconds ?? 0
                t.speakers = [s]
                t.lines = TurnBuilder.lines([mic.map { .init($0, s.id) }, stray])
                t.refreshTitle()
                // A single voice near the microphone may be anybody's, so don't learn from it.
                return nil
            }
            let (speakers, ids) = name(voices, book: book, includeMe: true, myName: myName)
            t.speakers = speakers
            t.lines = TurnBuilder.lines([zip(mic, r!.assignment).map { .init($0, ids[$1]) }, stray])
            t.refreshTitle()
            return nil
        }

        let r = x.systemSeparator?.finish(words: x.system)
        let assignment = r?.assignment ?? [Int](repeating: 0, count: x.system.count)
        let found = (r?.voices).flatMap { $0.isEmpty ? nil : $0 } ?? [.init(voice: [], seconds: 0)]
        let (others, ids) = name(found, book: book, includeMe: false, myName: myName)
        var mine = me
        if !mic.isEmpty, let own = x.micSeparator?.finish(words: mic), !own.voices.isEmpty {
            var talked = [Double](repeating: 0, count: own.voices.count)
            for (w, k) in zip(mic, own.assignment) { talked[k] += w.end - w.start }
            if isShared(own.voices, seconds: talked, others: found) {
                let (everybody, who) = room(own.voices, with: others, found, book: book, myName: myName)
                t.speakers = everybody
                t.lines = TurnBuilder.lines([zip(mic, own.assignment).map { .init($0, who[$1]) }, zip(x.system, assignment).map { .init($0, ids[$1]) }])
                t.refreshTitle()
                return nil // which of them is you can't be told from here
            }
            // The microphone may also have picked up the others through the loudspeakers, so your voice is the one
            // behind most of your words, and must not sound like anybody on the other side.
            let k = talked.indices.max { talked[$0] < talked[$1] }!
            let v = own.voices[k].voice
            if !v.isEmpty, found.allSatisfy({ $0.voice.isEmpty || Vec.dot($0.voice, v) < VoiceBook.threshold }) {
                mine.voice = v
                mine.voiceSeconds = min(talked[k], own.voices[k].seconds)
            }
        }
        t.speakers = [mine] + others
        t.lines = TurnBuilder.lines([mic.map { .init($0, mine.id) }, zip(x.system, assignment).map { .init($0, ids[$1]) }])
        t.refreshTitle()
        return mine.voice == nil ? nil : mine
    }

    /// Known voices get their name, the rest are numbered.
    static func name(_ voices: [SpeakerSeparator.Voice], book: VoiceBook, includeMe: Bool, myName: String) -> ([Speaker], [String]) {
        let known = book.recognize(voices.enumerated().map { ("\($0.offset)", $0.element.voice, $0.element.seconds) }, includeMe: includeMe)
        var n = 0
        var out: [Speaker] = []
        for (i, v) in voices.enumerated() {
            let p = known["\(i)"]
            if p == nil { n += 1 }
            let id = p?.isMe == true ? Speaker.meID : "s\(i + 1)"
            out.append(Speaker(id: id, name: p.map { $0.isMe ? myName : $0.name } ?? "Speaker \(n)",
                               voice: v.voice.isEmpty ? nil : v.voice, voiceSeconds: v.seconds))
        }
        return (out, out.map(\.id))
    }

    /// The running view while recording: provisional speakers, refined by `assemble` at the end.
    public static func live(_ t: inout Transcript, mic: [TurnBuilder.Tagged], micVoices: [SpeakerSeparator.Voice],
                            system: [TurnBuilder.Tagged], systemVoices: [SpeakerSeparator.Voice], book: VoiceBook, myName: String) {
        let me = Speaker(id: Speaker.meID, name: myName, isConfirmed: true)
        func who(_ w: TurnBuilder.Tagged, _ ids: [String]) -> TurnBuilder.Tagged {
            .init(w.word, Int(w.speaker.dropFirst()).flatMap { ids.indices.contains($0 - 1) ? ids[$0 - 1] : nil } ?? w.speaker)
        }
        // Nobody on the Mac but several voices in the room.
        if isInPerson(mic: mic.map(\.word), system: system.map(\.word)), micVoices.filter({ $0.seconds >= VoiceBook.minSeconds }).count > 1 {
            let (speakers, ids) = name(micVoices, book: book, includeMe: true, myName: myName)
            t.speakers = speakers + (system.isEmpty ? [] : [Speaker(id: "mac", name: "Mac audio", isConfirmed: true)])
            t.lines = TurnBuilder.lines([mic.map { who($0, ids) }, system.map { .init($0.word, "mac") }])
            t.refreshTitle()
            return
        }
        let mine = EchoFilter.clean(mic: mic.map(\.word), system: system.map(\.word))
        let voices = systemVoices.isEmpty ? [.init(voice: [], seconds: 0)] : systemVoices
        let (others, theirs) = name(voices, book: book, includeMe: false, myName: myName)
        if isShared(micVoices, seconds: micVoices.map(\.seconds), others: voices) {
            let (everybody, ids) = room(micVoices, with: others, voices, book: book, myName: myName)
            // The echo filter gives back the words that stay, in the same order.
            var left = mine[...], kept: [TurnBuilder.Tagged] = []
            for w in mic where w.word.start == left.first?.start { left.removeFirst(); kept.append(who(w, ids)) }
            t.speakers = everybody
            t.lines = TurnBuilder.lines([kept, system.map { who($0, theirs) }])
            t.refreshTitle()
            return
        }
        t.speakers = [me] + others
        t.lines = TurnBuilder.lines([mine.map { .init($0, Speaker.meID) }, system.map { who($0, theirs) }])
        t.refreshTitle()
    }
}
