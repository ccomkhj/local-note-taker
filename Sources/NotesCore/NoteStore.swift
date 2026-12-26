import Foundation

/// Transcripts on disk: one JSON file each in Application Support (what the app reads), and one Markdown file each
/// in a folder of your choice (what you read). Everything stays on this Mac.
public final class NoteStore {
    public let dataFolder: URL
    public var exportFolder: URL
    private var transcriptsFolder: URL { dataFolder.appendingPathComponent("Transcripts", isDirectory: true) }
    private var voicesFile: URL { dataFolder.appendingPathComponent("voices.json") }

    public init(dataFolder: URL, exportFolder: URL) {
        self.dataFolder = dataFolder
        self.exportFolder = exportFolder
        // The folder holds conversations and voice fingerprints: readable by this user only.
        try? FileManager.default.createDirectory(at: transcriptsFolder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    private func file(_ id: UUID) -> URL { transcriptsFolder.appendingPathComponent("\(id.uuidString).json") }

    public func loadAll() -> [Transcript] {
        let files = (try? FileManager.default.contentsOfDirectory(at: transcriptsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? NoteStore.decoder.decode(Transcript.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func save(_ t: Transcript) throws {
        try NoteStore.encoder.encode(t).write(to: file(t.id), options: .atomic)
    }

    /// Writes the Markdown file, renaming it when the title changed. Returns the transcript with its file name set.
    public func export(_ t: Transcript) throws -> Transcript {
        var t = t
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        let wanted = NoteStore.fileName(for: t)
        let old = t.exportedFile
        if old == nil || NoteStore.stem(old!) != NoteStore.stem(wanted) {
            t.exportedFile = freeName(wanted)
        }
        try Data(t.markdown().utf8).write(to: exportFolder.appendingPathComponent(t.exportedFile!), options: .atomic)
        if let old, old != t.exportedFile {
            try? FileManager.default.removeItem(at: exportFolder.appendingPathComponent(old))
            // The report keeps the note's name. It's moved and not written again: people work on in that file.
            if let r = t.reportFile {
                let name = freeName(NoteStore.reportName(t.exportedFile!))
                if (try? FileManager.default.moveItem(at: exportFolder.appendingPathComponent(r), to: exportFolder.appendingPathComponent(name))) != nil { t.reportFile = name }
            }
        }
        try save(t)
        return t
    }

    /// Writes the report next to the note, over the previous one.
    public func export(report: String, for t: Transcript) throws -> Transcript {
        var t = t
        t.report = report
        try save(t) // safe in the app first
        if t.exportedFile == nil { t = try export(t) }
        let name = t.reportFile ?? freeName(NoteStore.reportName(t.exportedFile!))
        try Data(report.utf8).write(to: exportFolder.appendingPathComponent(name), options: .atomic)
        t.reportFile = name
        try save(t)
        return t
    }

    /// The report as it is now, including changes made to the file with another app.
    public func report(of t: Transcript) -> String? { reportFile(of: t) ?? t.report }

    /// Reads a file again only when it has changed, so that a search can ask for every report at every keystroke.
    private func reportFile(of t: Transcript) -> String? {
        guard let url = reportURL(t), let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        let version = FileVersion(modified: v.contentModificationDate, size: v.fileSize)
        if let r = reports[url], r.version == version { return r.text }
        let text = try? String(contentsOf: url, encoding: .utf8)
        reports[url] = text.map { (version, $0) }
        return text
    }
    private struct FileVersion: Equatable { var modified: Date?, size: Int? }
    private var reports: [URL: (version: FileVersion, text: String)] = [:]

    /// The notes that have these words in the title, a name, the transcript, what was typed or the report.
    public func find(_ words: String, in notes: [Transcript]) -> [Transcript] {
        let q = words.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return notes }
        return notes.filter { t in
            t.title.localizedStandardContains(q) || t.speakers.contains { $0.name.localizedStandardContains(q) }
                || t.lines.contains { $0.text.localizedStandardContains(q) }
                || t.jottings.contains { $0.text.localizedStandardContains(q) } || report(of: t)?.localizedStandardContains(q) == true
        }
    }

    /// The tasks in the report's file. Without the file there are none: that's the only place to tick them off.
    public func tasks(of t: Transcript) -> [ReportTask] { reportFile(of: t).map(ReportTask.all) ?? [] }

    /// Ticks a task off in the report's file, or brings it back. Looks for it in the file as it is now, and changes that
    /// one character in place; if the task isn't there any more, nothing.
    public func set(_ task: ReportTask.ID, done: Bool, in t: Transcript) throws {
        guard let url = reportURL(t) else { return }
        let f = try FileHandle(forUpdating: url)
        defer { try? f.close() }
        guard let change = ReportTask.change(task, done: done, in: try f.readToEnd() ?? Data()) else { return }
        try f.seek(toOffset: UInt64(change.at))
        try f.write(contentsOf: Data([change.to]))
    }

    /// Removes the app's copy and returns the Markdown files there are, for the caller to move to the Trash.
    public func delete(_ t: Transcript) -> [URL] {
        try? FileManager.default.removeItem(at: file(t.id))
        return [exportURL(t), reportURL(t)].compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func exportURL(_ t: Transcript) -> URL? { t.exportedFile.map { exportFolder.appendingPathComponent($0) } }
    public func reportURL(_ t: Transcript) -> URL? { t.reportFile.map { exportFolder.appendingPathComponent($0) } }
    private static func reportName(_ note: String) -> String { note.dropLast(3) + " - Report.md" }

    // MARK: The report's template

    public var templateFile: URL { dataFolder.appendingPathComponent("Report template.md") }

    /// The person's own template; made from the standard one the first time.
    public func template(standard: String) throws -> String {
        if let s = try? String(contentsOf: templateFile, encoding: .utf8), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s }
        try standard.write(to: templateFile, atomically: true, encoding: .utf8)
        return standard
    }

    static func fileName(for t: Transcript) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm"
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines).union(.controlCharacters)
        let title = t.title.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return "\(f.string(from: t.startedAt)) \(title.prefix(80)).md"
    }

    /// "Call (2).md" → "Call"
    private static func stem(_ s: String) -> String {
        s.replacingOccurrences(of: #"( \(\d+\))?\.md$"#, with: "", options: .regularExpression)
    }

    private func freeName(_ name: String) -> String {
        let base = String(name.dropLast(3))
        var n = 1, candidate = name
        while FileManager.default.fileExists(atPath: exportFolder.appendingPathComponent(candidate).path) {
            n += 1
            candidate = "\(base) (\(n)).md"
        }
        return candidate
    }

    public func loadVoices() -> VoiceBook {
        (try? NoteStore.decoder.decode(VoiceBook.self, from: Data(contentsOf: voicesFile))) ?? VoiceBook()
    }
    public func save(_ v: VoiceBook) throws {
        try NoteStore.encoder.encode(v).write(to: voicesFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: voicesFile.path)
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
