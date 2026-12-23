import Foundation

/// Remembers the voices you have put a name to, so the next recording can name them by itself.
/// Every sample keeps the recording it came from: correct a name later and the wrong sample moves with it.
public struct VoiceBook: Codable, Sendable, Equatable {
    public struct Sample: Codable, Sendable, Equatable {
        public var transcript: UUID
        public var speaker: String
        public var voice: [Float]
        public var seconds: Double
        public var date: Date
    }
    public struct Person: Codable, Identifiable, Sendable, Equatable {
        public var id: String { isMe ? Speaker.meID : name.lowercased() }
        public var name: String
        public var isMe: Bool
        public var samples: [Sample]
    }

    public private(set) var people: [Person] = []

    /// Similarity needed to put a name on a voice unasked, and the lead it needs over the runner-up.
    public static let threshold: Float = 0.6
    public static let margin: Float = 0.08
    static let minSeconds = 8.0
    static let samplesPerPerson = 8

    public init() {}

    public mutating func learn(name: String, isMe: Bool = false, speaker: Speaker, transcript: UUID, date: Date = Date()) {
        forget(transcript: transcript, speaker: speaker.id)
        guard let v = speaker.voice, !v.isEmpty, speaker.voiceSeconds >= VoiceBook.minSeconds else { return }
        let s = Sample(transcript: transcript, speaker: speaker.id, voice: v, seconds: speaker.voiceSeconds, date: date)
        let key = isMe ? Speaker.meID : name.lowercased()
        if let i = people.firstIndex(where: { $0.id == key }) {
            people[i].name = name
            people[i].samples.append(s)
            people[i].samples = Array(people[i].samples.sorted { $0.date < $1.date }.suffix(VoiceBook.samplesPerPerson))
        } else {
            people.append(Person(name: name, isMe: isMe, samples: [s]))
        }
    }

    public mutating func forget(transcript: UUID, speaker: String) {
        for i in people.indices { people[i].samples.removeAll { $0.transcript == transcript && $0.speaker == speaker } }
        people.removeAll { $0.samples.isEmpty }
    }

    public mutating func forget(person id: String) { people.removeAll { $0.id == id } }

    static func similarity(_ p: Person, _ v: [Float]) -> Float {
        Vec.dot(Vec.weightedMean(p.samples.map { ($0.voice, min($0.seconds, 120)) }), v)
    }

    /// Match the voices of one recording to known people. Each person is used at most once, best match first.
    public func recognize(_ voices: [(id: String, voice: [Float], seconds: Double)], includeMe: Bool) -> [String: Person] {
        let known = people.filter { includeMe || !$0.isMe }
        var pairs: [(Float, String, Person)] = []
        for v in voices where v.seconds >= VoiceBook.minSeconds {
            let s = known.map { (VoiceBook.similarity($0, v.voice), $0) }.sorted { $0.0 > $1.0 }
            guard let best = s.first, best.0 >= VoiceBook.threshold else { continue }
            if s.count > 1, best.0 - s[1].0 < VoiceBook.margin { continue }
            pairs.append((best.0, v.id, best.1))
        }
        var out: [String: Person] = [:], used = Set<String>()
        for (_, id, p) in pairs.sorted(by: { $0.0 > $1.0 }) where used.insert(p.id).inserted { out[id] = p }
        return out
    }
}
