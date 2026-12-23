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
        !mic.isEmpty && (system.count < 5 || Double(system.count) < 0.02 * Double(mic.count))
    }

    /// Fills in speakers and lines. Returns your own voice when this recording gave a clean sample of it.
    @discardableResult
    public static func assemble(_ t: inout Transcript, _ x: Input, voices book: VoiceBook, myName: String) -> Speaker? {
        let mic = EchoFilter.clean(mic: x.mic, system: x.system)
        let me = Speaker(id: Speaker.meID, name: myName, isConfirmed: true)

        if isInPerson(mic: mic, system: x.system) {
            let r = x.micSeparator?.finish(words: mic)
            let voices = r?.voices ?? []
            if voices.count <= 1 {
                var s = me
                s.voice = voices.first?.voice
                s.voiceSeconds = voices.first?.seconds ?? 0
                t.speakers = [s]
                t.lines = TurnBuilder.lines([mic.map { .init($0, s.id) }])
                t.refreshTitle()
                // A single voice near the microphone may be anybody's, so don't learn from it.
                return nil
            }
            let (speakers, ids) = name(voices, book: book, includeMe: true, myName: myName)
            t.speakers = speakers
            t.lines = TurnBuilder.lines([zip(mic, r!.assignment).map { .init($0, ids[$1]) }])
            t.refreshTitle()
            return nil
        }

        let r = x.systemSeparator?.finish(words: x.system)
        let assignment = r?.assignment ?? [Int](repeating: 0, count: x.system.count)
        let found = (r?.voices).flatMap { $0.isEmpty ? nil : $0 } ?? [.init(voice: [], seconds: 0)]
        let (others, ids) = name(found, book: book, includeMe: false, myName: myName)
        var mine = me
        if !mic.isEmpty, let v = x.micSeparator?.finish(words: mic).voices.max(by: { $0.seconds < $1.seconds }) {
            mine.voice = v.voice
            mine.voiceSeconds = v.seconds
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
    public static func live(_ t: inout Transcript, mic: [Word], system: [TurnBuilder.Tagged], systemVoices: [SpeakerSeparator.Voice],
                            book: VoiceBook, myName: String) {
        let mine = EchoFilter.clean(mic: mic, system: system.map(\.word))
        let voices = systemVoices.isEmpty ? [.init(voice: [], seconds: 0)] : systemVoices
        t.speakers = [Speaker(id: Speaker.meID, name: myName, isConfirmed: true)]
            + name(voices, book: book, includeMe: false, myName: myName).0
        t.lines = TurnBuilder.lines([mine.map { .init($0, Speaker.meID) }, system])
        t.refreshTitle()
    }
}
