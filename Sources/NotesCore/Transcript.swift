import Foundation

/// One recognized word, in seconds from the start of the recording.
public struct Word: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(_ text: String, _ start: Double, _ end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
    public var mid: Double { (start + end) / 2 }

    /// The recognizer often delivers the full stop late, with the next phrase. Moves punctuation standing on its own to
    /// the word before it; what belongs to the previous phrase is returned separately.
    public static func attachPunctuation(_ words: [Word]) -> (leading: String, words: [Word]) {
        var leading = "", out: [Word] = [], space = false
        for var w in words {
            let s = w.text.trimmingCharacters(in: .whitespaces)
            if s.contains(where: { $0.isLetter || $0.isNumber || $0.isSymbol }) {
                // ", " came on its own and took the space along.
                if space || (out.isEmpty && !leading.isEmpty && TurnBuilder.needsSpace("a", w.text)), w.text.first?.isWhitespace == false { w.text = " " + w.text }
                space = false
                out.append(w)
                continue
            }
            space = space || w.text.last?.isWhitespace == true
            if out.isEmpty { leading += s } else { out[out.count - 1].addPunctuation(s) }
        }
        return (leading, out)
    }
    public mutating func addPunctuation(_ s: String) {
        guard !s.isEmpty, let last = text.last(where: { !$0.isWhitespace }), !last.isPunctuation else { return }
        while text.last?.isWhitespace == true { text.removeLast() }
        text += s
    }

    /// Splits one timed piece of recognizer output into words, sharing its time out by length. Spacing is kept on
    /// the words, so stringing them together gives the original text back.
    public static func split(_ text: String, _ start: Double, _ end: Double) -> [Word] {
        var parts: [String] = []
        for c in text {
            if parts.isEmpty || (c.isWhitespace && !parts[parts.count - 1].allSatisfy(\.isWhitespace)) { parts.append("") }
            parts[parts.count - 1].append(c)
        }
        if parts.count > 1, parts.last!.allSatisfy(\.isWhitespace) { parts[parts.count - 2] += parts.removeLast() }
        let total = Double(max(1, text.count))
        var t = start
        return parts.map { p in
            let e = t + (end - start) * Double(p.count) / total
            defer { t = e }
            return Word(p, t, e)
        }
    }
}

/// Where a word was heard.
public enum Track: String, Codable, Sendable {
    case mic      // your microphone
    case system   // what the Mac is playing: everybody else on the call
}

public struct Speaker: Codable, Identifiable, Equatable, Sendable {
    /// "me", or "s1", "s2", … in order of first appearance.
    public var id: String
    public var name: String
    /// Average voice fingerprint in this recording. Lets a name given once be recognized next time.
    public var voice: [Float]?
    /// Seconds of speech behind `voice`.
    public var voiceSeconds: Double
    /// True when a person chose the name, false for "Speaker 2" and for automatic recognition.
    public var isConfirmed: Bool

    public init(id: String, name: String, voice: [Float]? = nil, voiceSeconds: Double = 0, isConfirmed: Bool = false) {
        self.id = id
        self.name = name
        self.voice = voice
        self.voiceSeconds = voiceSeconds
        self.isConfirmed = isConfirmed
    }
    public static let meID = "me"
    public var isMe: Bool { id == Speaker.meID }
    /// Still called "Speaker 2".
    public var isGeneric: Bool { name.range(of: #"^Speaker \d+$"#, options: .regularExpression) != nil }
}

public struct Line: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var speaker: String
    public var start: Double
    public var end: Double
    public var text: String
    public init(id: UUID = UUID(), speaker: String, start: Double, end: Double, text: String) {
        self.id = id
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct Transcript: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var startedAt: Date
    public var duration: Double
    public var app: String?
    public var locale: String
    public var speakers: [Speaker]
    public var lines: [Line]
    /// False while recording. A transcript found in this state at launch was cut off by a crash.
    public var isFinished: Bool
    /// The title follows the app and the people until someone types their own.
    public var hasCustomTitle = false
    /// Name of the exported Markdown file, once written.
    public var exportedFile: String?
    /// The report another program wrote about this transcript, and the name of its Markdown file.
    public var report: String?
    public var reportFile: String?
    /// Nil while there are none, so that notes from before there were jottings still load.
    private var jotted: [Jotting]?
    /// What the note taker typed, in order of time.
    public var jottings: [Jotting] {
        get { jotted ?? [] }
        set { jotted = newValue.isEmpty ? nil : newValue.sorted { $0.at < $1.at } }
    }

    public init(id: UUID = UUID(), title: String, startedAt: Date, app: String? = nil, locale: String) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.duration = 0
        self.app = app
        self.locale = locale
        self.speakers = []
        self.lines = []
        self.isFinished = false
    }

    /// Nothing was said and nothing typed.
    public var isEmpty: Bool { lines.isEmpty && jottings.isEmpty }
    public func speaker(_ id: String) -> Speaker? { speakers.first { $0.id == id } }
    public func name(of id: String) -> String { speaker(id)?.name ?? "Unknown" }

    /// Speakers who actually said something, in order of first appearance.
    public var activeSpeakers: [Speaker] {
        var seen = Set<String>(), out: [Speaker] = []
        for l in lines where seen.insert(l.speaker).inserted {
            if let s = speaker(l.speaker) { out.append(s) }
        }
        return out
    }

    /// Give a speaker a name. If another speaker in this transcript already has that name, they were the
    /// same person split in two, so merge them.
    public mutating func rename(_ id: String, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = speakers.firstIndex(where: { $0.id == id }) else { return }
        if let other = speakers.first(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            merge(id, into: other.id)
            if let j = speakers.firstIndex(where: { $0.id == other.id }) { speakers[j].isConfirmed = true }
            return
        }
        speakers[i].name = name
        speakers[i].isConfirmed = true
    }

    public mutating func merge(_ from: String, into to: String) {
        guard from != to, let a = speaker(from), let j = speakers.firstIndex(where: { $0.id == to }) else { return }
        if let va = a.voice {
            if let vb = speakers[j].voice {
                speakers[j].voice = Vec.weightedMean([(va, a.voiceSeconds), (vb, speakers[j].voiceSeconds)])
            } else {
                speakers[j].voice = va
            }
            speakers[j].voiceSeconds += a.voiceSeconds
        }
        for i in lines.indices where lines[i].speaker == from { lines[i].speaker = to }
        speakers.removeAll { $0.id == from }
        joinNeighbours()
    }

    /// Move a single line to somebody else; `nil` creates a new speaker.
    @discardableResult
    public mutating func reassign(line id: UUID, to speakerID: String?) -> String? {
        guard let i = lines.firstIndex(where: { $0.id == id }) else { return nil }
        let target = speakerID ?? addSpeaker()
        lines[i].speaker = target
        let used = Set(lines.map(\.speaker))
        speakers.removeAll { !used.contains($0.id) }
        joinNeighbours()
        return target
    }

    private mutating func addSpeaker() -> String {
        var n = 1
        while speakers.contains(where: { $0.id == "s\(n)" || $0.name == "Speaker \(n)" }) { n += 1 }
        speakers.append(Speaker(id: "s\(n)", name: "Speaker \(n)"))
        return "s\(n)"
    }

    private mutating func joinNeighbours() {
        var out: [Line] = []
        for l in lines {
            if let last = out.last, last.speaker == l.speaker, l.start - last.end < TurnBuilder.joinGap {
                out[out.count - 1].text = TurnBuilder.join([last.text, l.text])
                out[out.count - 1].end = max(last.end, l.end)
            } else {
                out.append(l)
            }
        }
        lines = out
    }

    // MARK: Title

    /// "Zoom with Anna and Ben", as far as the people are known.
    public mutating func refreshTitle() {
        guard !hasCustomTitle else { return }
        let names = activeSpeakers.filter { !$0.isMe && !$0.isGeneric && $0.id != "mac" }.map(\.name)
        let people: String
        switch names.count {
        case 0: people = ""
        case 1: people = names[0]
        case 2: people = "\(names[0]) and \(names[1])"
        default: people = names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
        }
        switch (app, people.isEmpty) {
        case (let app?, true): title = "\(app) call"
        case (let app?, false): title = "\(app) with \(people)"
        case (nil, true): title = activeSpeakers.count > 1 ? "Conversation" : "Note"
        case (nil, false): title = "Conversation with \(people)"
        }
    }

    // MARK: Text

    /// What "Copy" puts on the clipboard.
    public var plainText: String {
        entries.map {
            switch $0 {
            case .line(let l): "\(name(of: l.speaker)) (\(Transcript.clock(l.start))): \(l.text)"
            case .jotting(let j): "[\(Jotting.label), \(Transcript.clock(j.at))] \(j.text)"
            }
        }.joined(separator: "\n\n")
    }

    /// The Markdown file. What was typed is quoted. A line that happens to begin with ">" is escaped, so nothing that
    /// was said can look like it. With `onlySpeech` it's just what was said, as it was recognized.
    public func markdown(timeZone: TimeZone = .current, onlySpeech: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var meta = ["\(f.string(from: startedAt))", Transcript.clock(duration)]
        if let app { meta.append(app) }
        let people = activeSpeakers.map(\.name)
        if !people.isEmpty { meta.append(people.joined(separator: ", ")) }
        var s = "# \(title)\n\n\(meta.joined(separator: " · "))\n"
        for e in entries {
            switch e {
            case .line(let l):
                let text = onlySpeech ? l.text : l.text.replacingOccurrences(of: "(?m)^(\\s*)>", with: "$1\\\\>", options: .regularExpression)
                s += "\n**\(name(of: l.speaker))** \(Transcript.clock(l.start))  \n\(text)\n"
            case .jotting(let j) where !onlySpeech:
                let text = j.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: "\n> ")
                s += "\n> **\(Jotting.label)** \(Transcript.clock(j.at))  \n> \(text)\n"
            case .jotting: break
            }
        }
        return s
    }

    public static func clock(_ t: Double) -> String {
        let s = max(0, Int(t))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
