import AppKit
import Combine
import NotesCore

/// The app's shared state: notes, voices, settings and the recorder.
@MainActor
final class AppModel: ObservableObject {
    let settings: Settings
    let store: NoteStore
    let recorder: Recorder
    let hotKeys = HotKeys()

    @Published private(set) var notes: [Transcript] = []
    @Published private(set) var voices: VoiceBook
    /// What the notes window shows: a note, or the open tasks of all of them.
    enum Page: Hashable { case note(UUID), tasks }
    @Published var page: Page?
    var selection: UUID? {
        get { if case .note(let id)? = page { id } else { nil } }
        set { page = newValue.map(Page.note) }
    }
    @Published private(set) var languages: [Locale] = []
    @Published var shortcutTaken = false
    @Published var error: String?
    /// Notes whose report is being written.
    @Published private(set) var writing: [UUID: Task<Void, Never>] = [:]
    private var shellEnvironment: [String: String]?

    var showNote: (UUID?) -> Void = { _ in }
    private var watching: Set<AnyCancellable> = []

    init(settings given: Settings? = nil, dataFolder: URL? = nil) {
        let settings = given ?? Settings()
        self.settings = settings
        let data = dataFolder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Local Note Taker", isDirectory: true)
        store = NoteStore(dataFolder: data, exportFolder: settings.folder)
        voices = store.loadVoices()
        recorder = Recorder(settings: settings, store: store, model: AppModel.loadVoiceModel())
        recorder.voices = { [weak self] in self?.voices ?? VoiceBook() }
        recorder.onFinished = { [weak self] in self?.finished($0, me: $1) }
        notes = store.loadAll()
        recoverInterrupted()
        settings.$folder.sink { [store] in store.exportFolder = $0 }.store(in: &watching)
        settings.$shortcut.dropFirst().sink { [weak self] s in self?.applyShortcut(s) }.store(in: &watching)
        // A language added later is fetched right away, so that it's there for the next call.
        settings.$languages.dropFirst().sink { l in
            guard settings.didSetUp else { return }
            Task {
                for x in l.map(Locale.init(identifier:)) where await !Transcriber.isInstalled(x) { try? await Transcriber.install(x) { _ in } }
            }
        }.store(in: &watching)
        hotKeys.onFire = { [weak self] in self?.recorder.toggle() }
        Task { languages = await Transcriber.languages() }
    }

    private static func loadVoiceModel() -> VoiceModel? {
        let url = Bundle.main.url(forResource: "VoiceModel", withExtension: "bin")
            ?? ProcessInfo.processInfo.environment["VOICE_MODEL"].map { URL(fileURLWithPath: $0) }
        guard let url, let m = try? VoiceModel(url: url) else {
            log.error("voice model missing: speakers on the call won't be told apart")
            return nil
        }
        return m
    }

    func applyShortcut(_ s: Shortcut?) { shortcutTaken = !hotKeys.set(s) }

    // MARK: Notes

    private func finished(_ t: Transcript, me: Speaker?) {
        guard !t.isEmpty else {
            _ = store.delete(t)
            // Pressed by accident: no fuss. After a real recording, an empty result needs explaining.
            if t.duration > 10 {
                error = "No speech was heard, so there's no note to keep. If somebody did talk, check the microphone and the language in Settings."
                showNote(nil)
            }
            return
        }
        if let me {
            voices.learn(name: settings.displayName, isMe: true, speaker: me, transcript: t.id)
            saveVoices()
        }
        let saved = persist(t)
        notes.insert(saved, at: 0)
        selection = saved.id
        if t.lines.isEmpty, t.duration > 10 {
            error = "No speech was heard, so the note only has what you typed. If somebody did talk, check the microphone and the language in Settings."
            showNote(saved.id)
        }
        if settings.copyWhenDone { copy(saved) }
        if settings.openWhenDone { showNote(saved.id) }
        // A few words by accident aren't worth a report.
        if settings.reportWhenDone, saved.lines.reduce(0, { $0 + $1.text.count }) > 200 { writeReport(saved.id) }
    }

    private func persist(_ t: Transcript) -> Transcript {
        do { return try store.export(t) } catch {
            try? store.save(t)
            self.error = "The note is safe in the app, but couldn't be written to \(settings.folder.path). \(error.localizedDescription)"
            return t
        }
    }

    /// If the app was quit or crashed while recording, keep what it had.
    private func recoverInterrupted() {
        for i in notes.indices.reversed() where !notes[i].isFinished {
            if notes[i].isEmpty {
                _ = store.delete(notes.remove(at: i))
            } else {
                notes[i].isFinished = true
                notes[i] = persist(notes[i])
            }
        }
    }

    func note(_ id: UUID?) -> Transcript? { id.flatMap { id in notes.first { $0.id == id } } }

    func edit(_ id: UUID, _ change: (inout Transcript) -> Void) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        var t = notes[i]
        change(&t)
        guard t != notes[i] else { return }
        notes[i] = persist(t)
    }

    func setTitle(_ id: UUID, _ title: String) {
        let s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        edit(id) { t in
            guard s != t.title else { return }
            t.hasCustomTitle = !s.isEmpty
            if s.isEmpty { t.refreshTitle() } else { t.title = s }
        }
    }

    /// Naming a speaker also teaches the app their voice.
    func rename(_ speaker: String, in id: UUID, to name: String) {
        let before = note(id)?.speaker(speaker)
        edit(id) { $0.rename(speaker, to: name); $0.refreshTitle() }
        guard let t = note(id) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        renameInReport(before, to: clean, id)
        voices.forget(transcript: id, speaker: speaker)
        if let s = t.speakers.first(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
            voices.learn(name: s.name, isMe: s.isMe, speaker: s, transcript: id)
        }
        saveVoices()
    }

    func markAsMe(_ speaker: String, in id: UUID) {
        guard speaker != Speaker.meID else { return }
        renameInReport(note(id)?.speaker(speaker), to: settings.displayName, id)
        edit(id) { t in
            if t.speaker(Speaker.meID) != nil { t.merge(speaker, into: Speaker.meID) } else if let i = t.speakers.firstIndex(where: { $0.id == speaker }) {
                t.speakers[i].id = Speaker.meID
                t.speakers[i].name = settings.displayName
                t.speakers[i].isConfirmed = true
                for j in t.lines.indices where t.lines[j].speaker == speaker { t.lines[j].speaker = Speaker.meID }
            }
            t.refreshTitle()
        }
        voices.forget(transcript: id, speaker: speaker)
        if let me = note(id)?.speaker(Speaker.meID) { voices.learn(name: settings.displayName, isMe: true, speaker: me, transcript: id) }
        saveVoices()
    }

    func reassign(_ line: UUID, in id: UUID, to speaker: String?) {
        edit(id) { $0.reassign(line: line, to: speaker); $0.refreshTitle() }
    }

    /// Corrects a line or a typed note; without text it goes away.
    func editText(_ entry: UUID, in id: UUID, to text: String) { edit(id) { $0.setText(of: entry, to: text) } }

    func delete(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        writing[id]?.cancel()
        let files = store.delete(notes.remove(at: i))
        if !files.isEmpty { NSWorkspace.shared.recycle(files) }
        if selection == id { selection = notes.indices.contains(i) ? notes[i].id : notes.last?.id }
    }

    func copy(_ t: Transcript, report: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report ?? t.plainText, forType: .string)
    }

    func revealInFinder(_ t: Transcript, report: Bool = false) {
        if report, let u = store.reportURL(t), FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else if let u = store.exportURL(t), FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else {
            let saved = persist(t)
            if let i = notes.firstIndex(where: { $0.id == t.id }) { notes[i] = saved }
            if let u = store.exportURL(saved) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }

    func addSample(_ t: Transcript) {
        notes.append(persist(t))
        if let r = t.report { keep(r, t) }
    }

    // MARK: Reports

    static let standardTemplate = Bundle.main.url(forResource: "Report template", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        ?? "Write a short report of this conversation in its own language: what it was about, decisions, tasks with names and dates, open questions. Only what was said."

    var template: String {
        get { (try? store.template(standard: AppModel.standardTemplate)) ?? AppModel.standardTemplate }
        set {
            do { try newValue.write(to: store.templateFile, atomically: true, encoding: .utf8) } catch { self.error = "Couldn't save the template. \(error.localizedDescription)" }
        }
    }

    /// Gives template and transcript to `claude -p` (or whatever the settings say) and keeps the answer with the note.
    func writeReport(_ id: UUID) {
        guard writing[id] == nil, let t = note(id), !t.lines.isEmpty else { return }
        let prompt = Report.prompt(template: template, words: settings.words, transcript: t), command = settings.reportCommand, names = t.speakers
        writing[id] = Task {
            defer { writing[id] = nil }
            do {
                if shellEnvironment == nil { shellEnvironment = await Shell.environment() }
                try? FileManager.default.createDirectory(at: settings.folder, withIntermediateDirectories: true)
                let answer = try await Shell.run(command, input: prompt, in: settings.folder, environment: shellEnvironment ?? [:])
                guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Shell.Failure(reason: .exit(0), output: "") }
                guard var now = note(id) else { return } // moved to the Trash meanwhile
                var report = Report.clean(answer)
                // Somebody may have been named while Claude was writing.
                for s in names where s.isGeneric { if let new = now.speaker(s.id)?.name, new != s.name { report = Report.rename(s.name, to: new, in: report) } }
                if !now.hasCustomTitle, let title = Report.title(of: report) { setTitle(id, title); now = note(id) ?? now }
                keep(report, now)
            } catch is CancellationError {} catch {
                shellEnvironment = nil // it may be different next time: Claude installed, or logged in
                self.error = AppModel.explain(error)
                showNote(id)
            }
        }
    }

    private static func explain(_ e: Error) -> String {
        guard let f = e as? Shell.Failure else { return "The report couldn't be written. \(e.localizedDescription)" }
        switch f.reason {
        case .notFound: return "The report needs Claude Code, and this Mac doesn't seem to have it. Install it from claude.com/claude-code, run “claude” once in the Terminal to log in, and try again. The note itself is safe."
        case .timedOut: return "Claude didn't answer within ten minutes. The note itself is safe; try the report again later."
        case .exit: return "Claude couldn't write the report" + (f.output.isEmpty ? "." : ":\n\n\(f.output)\n") + "\nIf it's about logging in, run “claude” once in the Terminal. The note itself is safe."
        }
    }

    private func keep(_ report: String, _ t: Transcript) {
        guard let i = notes.firstIndex(where: { $0.id == t.id }) else { return }
        do { notes[i] = try store.export(report: report, for: notes[i]) } catch {
            notes[i].report = report
            self.error = "The report is safe in the app, but couldn't be written to \(settings.folder.path). \(error.localizedDescription)"
        }
    }

    func set(_ task: ReportTask.ID, done: Bool, in id: UUID) {
        guard let t = note(id) else { return }
        do { try store.set(task, done: done, in: t) } catch { self.error = "The report couldn't be changed. \(error.localizedDescription)" }
    }

    /// Names given after the report was written find their way into it.
    private func renameInReport(_ s: Speaker?, to name: String, _ id: UUID) {
        guard let s, s.isGeneric, let t = note(id), let r = store.report(of: t) else { return }
        let new = Report.rename(s.name, to: name, in: r)
        if new != r { keep(new, t) }
    }

    // MARK: Voices

    func forgetVoice(_ id: String) {
        voices.forget(person: id)
        saveVoices()
    }
    private func saveVoices() { try? store.save(voices) }

    var knownNames: [String] { voices.people.filter { !$0.isMe }.map(\.name).sorted() }
}
