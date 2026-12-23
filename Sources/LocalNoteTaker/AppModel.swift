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
    @Published var selection: UUID?
    @Published private(set) var languages: [Locale] = []
    @Published var shortcutTaken = false
    @Published var error: String?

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
                let all = l.map(Locale.init(identifier:))
                for x in all where await !Transcriber.isInstalled(x) { try? await Transcriber.install(x, keeping: all) { _ in } }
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
        guard !t.lines.isEmpty else {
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
        if settings.copyWhenDone { copy(saved) }
        if settings.openWhenDone { showNote(saved.id) }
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
            if notes[i].lines.isEmpty {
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
        edit(id) { $0.rename(speaker, to: name); $0.refreshTitle() }
        guard let t = note(id) else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        voices.forget(transcript: id, speaker: speaker)
        if let s = t.speakers.first(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
            voices.learn(name: s.name, isMe: s.isMe, speaker: s, transcript: id)
        }
        saveVoices()
    }

    func markAsMe(_ speaker: String, in id: UUID) {
        guard speaker != Speaker.meID else { return }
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

    func editText(_ line: UUID, in id: UUID, to text: String) {
        edit(id) { t in
            guard let i = t.lines.firstIndex(where: { $0.id == line }) else { return }
            let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { t.lines.remove(at: i) } else { t.lines[i].text = s }
        }
    }

    func delete(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        let t = notes.remove(at: i)
        if let file = store.delete(t) { NSWorkspace.shared.recycle([file]) }
        if selection == id { selection = notes.indices.contains(i) ? notes[i].id : notes.last?.id }
    }

    func copy(_ t: Transcript) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t.plainText, forType: .string)
    }

    func revealInFinder(_ t: Transcript) {
        if let u = store.exportURL(t), FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else {
            let saved = persist(t)
            if let i = notes.firstIndex(where: { $0.id == t.id }) { notes[i] = saved }
            if let u = store.exportURL(saved) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }

    func addSample(_ t: Transcript) { notes.append(persist(t)) }

    // MARK: Voices

    func forgetVoice(_ id: String) {
        voices.forget(person: id)
        saveVoices()
    }
    private func saveVoices() { try? store.save(voices) }

    var knownNames: [String] { voices.people.filter { !$0.isMe }.map(\.name).sorted() }
}
