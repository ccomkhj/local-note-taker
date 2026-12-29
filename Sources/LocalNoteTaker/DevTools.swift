import AppKit
import AVFoundation
import CoreAudio
import NotesCore
import os
import SwiftUI

/// Command-line helpers for testing the app without clicking through it:
///
///     LocalNoteTaker --transcribe mic.wav others.wav [language,…]   print the finished note ("-" for no file)
///     LocalNoteTaker --which-language file.wav en-US de-DE …      how sure each language's recognizer is
///     LocalNoteTaker --dictate language < files.txt               one line of text for each sound file
///     LocalNoteTaker --capture-test [seconds]                     check that both tracks deliver audio
///     LocalNoteTaker --screenshots folder                         draw the app's windows with sample notes
///
/// `--take-note seconds` is different: it runs the real app, which takes one note of what the Mac hears and quits.
@MainActor
enum DevTools {
    nonisolated static func handles(_ s: String) -> Bool { ["--transcribe", "--dictate", "--which-language", "--capture-test", "--screenshots"].contains(s) }

    static var noteSeconds: Double? {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--take-note").flatMap { a.indices.contains($0 + 1) ? Double(a[$0 + 1]) : nil }
    }

    static func run(_ a: [String]) async -> Int32 {
        switch a[0] {
        case "--transcribe": await transcribe(a)
        case "--dictate": await dictate(a.count > 1 ? a[1] : "en-US")
        case "--which-language": await whichLanguage(a)
        case "--capture-test": await captureTest(a.count > 1 ? Double(a[1]) ?? 5 : 5)
        default: await screenshots(URL(fileURLWithPath: a.count > 1 ? a[1] : "."))
        }
    }

    private static func scratchModel() -> AppModel {
        let d = UserDefaults(suiteName: "com.localnotetaker.devtools")!
        d.removePersistentDomain(forName: "com.localnotetaker.devtools")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lnt-\(UUID().uuidString)")
        let s = Settings(d)
        s.folder = tmp.appendingPathComponent("Notes")
        s.myName = "Me"
        return AppModel(settings: s, dataFolder: tmp.appendingPathComponent("Data"))
    }

    private static func transcribe(_ a: [String]) async -> Int32 {
        let m = scratchModel()
        if a.count > 3 { m.settings.languages = a[3].split(separator: ",").map(String.init) }
        var files: [Track: URL] = [:]
        print("model:", Transcriber.modelName(Locale(identifier: m.settings.languages[0])))
        for (t, i) in [(Track.mic, 1), (.system, 2)] where a.count > i && a[i] != "-" { files[t] = URL(fileURLWithPath: a[i]) }
        await m.recorder.start(fileSources: files)
        guard m.recorder.state == .recording else {
            print("failed: \(String(describing: m.recorder.notice))")
            return 1
        }
        await m.recorder.waitForFiles()
        await m.recorder.stop()
        guard let t = m.notes.first else { print("nothing recognized"); return 2 }
        print(t.markdown())
        return 0
    }

    private static func dictate(_ language: String) async -> Int32 {
        let l = Locale(identifier: language)
        do {
            try await Transcriber.install(l) { _ in }
            setvbuf(stdout, nil, _IOLBF, 0)
            while let path = readLine() {
                let words = OSAllocatedUnfairLock(initialState: [Word]())
                let r = try await Transcriber.recognizer(l, vocabulary: [], onWords: { w in words.withLock { $0 += w } }, onPartial: { _ in }, onProgress: {}, onFailure: {})
                try await FilePlayer.read(URL(fileURLWithPath: path)) { r.feed($0) }
                guard await r.finish() else { print("failed: \(path)"); return 1 }
                print(words.withLock { $0.map(\.text).joined() }.trimmingCharacters(in: .whitespaces))
            }
        } catch { print("failed: \(error.localizedDescription)"); return 1 }
        return 0
    }

    private static func whichLanguage(_ a: [String]) async -> Int32 {
        guard a.count > 2, let f = try? AVAudioFile(forReading: URL(fileURLWithPath: a[1])), let r = Resampler(from: f.processingFormat.sampleRate),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { return 1 }
        let x = r.convert(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))))
        do {
            for id in a.dropFirst(2) { try await Transcriber.install(Locale(identifier: id)) { _ in } }
            let t = HostClock.now, scores = try await Transcriber.confidence(x, among: Array(a.dropFirst(2)))
            for s in scores { print(String(format: "  %@ %.3f", s.language, s.confidence)) }
            print(String(format: "  (%.1f s)", HostClock.now - t))
        } catch { print("  failed: \(error.localizedDescription)"); return 1 }
        return 0
    }

    private static func captureTest(_ seconds: Double) async -> Int32 {
        final class Stats: @unchecked Sendable { var n = 0, peak: Float = 0, first = 0.0, last = 0.0, gaps = 0.0 }
        var ok = true
        print("system audio permission:", Permissions.systemAudio, " microphone:", Permissions.microphone)
        let use = CallApps.look()
        print("call app:", use.call?.name ?? "none", " playing:", use.isAnythingPlaying)
        for (name, source) in [("mic", AudioCapture.Source.microphone(uid: nil)), ("system", .system)] {
            let s = Stats()
            let c = AudioCapture(source) { x, t in
                if s.n == 0 { s.first = t }
                s.n += x.count
                s.last = t + Double(x.count) / 16000
                s.gaps = max(s.gaps, abs((s.last - s.first) - Double(s.n) / 16000))
                for v in x { s.peak = max(s.peak, abs(v)) }
            }
            do { try await c.start() } catch { print("\(name): \(error.localizedDescription)"); ok = false; continue }
            try? await Task.sleep(for: .seconds(seconds))
            await c.stop()
            print(String(format: "%@: %.2f s of audio in %.2f s, peak %.4f, clock drift %.3f s", name, Double(s.n) / 16000, s.last - s.first, s.peak, s.gaps))
            if s.n == 0 { ok = false }
        }
        return ok ? 0 : 1
    }

    // MARK: Screenshots

    private static func screenshots(_ folder: URL) async -> Int32 {
        NSApp.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let m = scratchModel()
        for t in Samples.notes() { m.addSample(t) }
        m.selection = m.notes.first?.id
        let plain = m.notes.last?.id
        m.recorder.showSample(Samples.live())
        let tasks = scratchModel()
        for t in Samples.notes() { tasks.addSample(t) }
        tasks.page = .tasks
        let views: [(String, NSSize, AnyView)] = [
            ("library", NSSize(width: 980, height: 680), AnyView(LibraryView(model: m, recorder: m.recorder, settings: m.settings))),
            ("note", NSSize(width: 980, height: 680), AnyView(NoteView(model: m, note: m.note(plain)!, delete: {}))),
            ("tasks", NSSize(width: 980, height: 680), AnyView(LibraryView(model: tasks, recorder: tasks.recorder, settings: tasks.settings))),
            ("no-tasks", NSSize(width: 640, height: 400), AnyView(TasksView(model: scratchModel()))),
            ("offer", NSSize(width: 390, height: 66), AnyView(OfferView(app: "Zoom", shortcut: m.settings.shortcut.display, take: {}, dismiss: {}))),
            ("countdown", NSSize(width: 390, height: 66), AnyView(CountdownView(recorder: m.recorder))),
            ("finishing", NSSize(width: 390, height: 66), AnyView(FinishingView(quit: {}))),
            ("template", NSSize(width: 640, height: 560), AnyView(TemplateEditor(model: m) {})),
            ("live", NSSize(width: 370, height: 340), AnyView(LivePanel(model: m, recorder: m.recorder, settings: m.settings))),
            ("setup", NSSize(width: 600, height: 560), AnyView(SetupView(model: m, settings: m.settings) {})),
            ("settings", NSSize(width: 520, height: 900), AnyView(SettingsView(model: m, settings: m.settings, height: 900))),
        ]
        for dark in [false, true] {
            for (name, size, view) in views {
                m.recorder.showSample(Samples.live(), notice: name == "live" ? .unheardOthers : nil)
                let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: 80, y: 80), size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
                w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                w.isReleasedWhenClosed = false
                w.contentViewController = NSHostingController(rootView: view)
                w.setContentSize(size)
                w.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(1.5))
                if let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                }
                // A real capture too, where allowed: it includes materials and toolbars.
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(w.windowNumber)", folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light")-window.png").path]
                try? p.run()
                p.waitUntilExit()
                w.orderOut(nil)
            }
        }
        return 0
    }
}

/// Stands in for speech recognition where the models don't fit (small test machines), so that everything around
/// it can be tested: `--scripted-speech`. "Recognizes" the next line of a script for every two seconds of sound.
final class ScriptedRecognizer: Recognizer, @unchecked Sendable {
    static let isOn = CommandLine.arguments.contains("--scripted-speech")
    private static let script = ["This is a test.", "Every line stands for two seconds of sound.", "Nothing here was really recognized.", "The timing is real, though."]
    /// Recognizes one more line at the end, some seconds after having been asked to finish, and then takes this many more.
    private static let late = ProcessInfo.processInfo.environment["LNT_LATE"].flatMap(Double.init)
    private let queue = DispatchQueue(label: "scripted")
    private let onWords: OnWords, onPartial: OnPartial
    private var fed = 0, start = 0, loud = 0, line = 0
    private var last: Task<Void, Never>?

    init(onWords: @escaping OnWords, onPartial: @escaping OnPartial) {
        self.onWords = onWords
        self.onPartial = onPartial
    }
    func feed(_ x: [Float]) {
        queue.async { [self] in
            fed += x.count
            if x.contains(where: { abs($0) > 0.003 }) { if loud == 0 { start = fed - x.count }; loud += x.count }
            if loud >= 32000 { emit() } else if loud > 8000 { onPartial(String(Self.script[line % 4].prefix(loud / 1200))) }
        }
    }
    private func emit() {
        guard loud > 0 else { return }
        let w = Word.split(" " + Self.script[line % 4], Double(start) / 16000, Double(fed) / 16000), before = last, deliver = onWords
        last = Task { await before?.value; await deliver(w) }
        line += 1
        loud = 0
    }
    func finish() async -> Bool {
        let t = await withCheckedContinuation { c in queue.async { [self] in emit(); c.resume(returning: last) } }
        await t?.value
        if let late = Self.late {
            try? await Task.sleep(for: .seconds(2))
            let end = queue.sync { Double(fed) / 16000 }
            await onWords(Word.split(" These words came late.", max(0, end - 1), end))
            try? await Task.sleep(for: .seconds(late))
        }
        return true
    }
    func cancel() async {}
}

enum Samples {
    static func notes() -> [Transcript] {
        let day = 86400.0
        var a = Transcript(title: "", startedAt: Date().addingTimeInterval(-1800), app: "Zoom", locale: "en-US")
        a.speakers = [Speaker(id: "me", name: "Me", isConfirmed: true), Speaker(id: "s1", name: "Anna", isConfirmed: true), Speaker(id: "s2", name: "Speaker 2")]
        a.duration = 1512
        a.lines = [
            Line(speaker: "s1", start: 2, end: 9, text: "Morning! Shall we start with the release? I think we're nearly there, but the import is still slow for large files."),
            Line(speaker: "me", start: 10, end: 15, text: "Yes. I looked at it yesterday. It reads the whole file twice, so that's an easy win."),
            Line(speaker: "s2", start: 16, end: 24, text: "Can we get that in before Thursday? The customer in Hamburg asked again."),
            Line(speaker: "me", start: 25, end: 29, text: "Thursday works. I'll open the pull request this afternoon and ask Anna for a review."),
            Line(speaker: "s1", start: 31, end: 40, text: "Perfect. Then the only open point is the documentation. I can take that, but I need the final list of settings from one of you."),
            Line(speaker: "s2", start: 41, end: 44, text: "I'll send it right after this call."),
        ]
        a.jottings = [Jotting(at: 27, text: "Hamburg needs the faster import on Thursday"), Jotting(at: 46, text: "Ask Anna who approves the documentation")]
        a.title = "Release on Thursday, once the import is faster"
        a.hasCustomTitle = true
        a.report = """
        # Release on Thursday, once the import is faster

        The release is nearly ready. The slow import of large files gets fixed first, and the documentation is the only other open point.

        ## Decisions
        - The faster import goes into Thursday's release, because the customer in Hamburg asked for it again.

        ## To do
        - [ ] **Me**: open the pull request this afternoon and ask Anna for a review.
        - [ ] **Anna**: write the documentation.
        - [ ] **Speaker 2**: send Anna the final list of settings, right after the call.

        ## What was discussed
        **Slow import**
        - It reads the whole file twice, which should be easy to fix (0:10).
        """
        var b = Transcript(title: "Interview prep", startedAt: Date().addingTimeInterval(-day), app: "Slack", locale: "en-US")
        b.hasCustomTitle = true
        b.speakers = [Speaker(id: "me", name: "Me"), Speaker(id: "s1", name: "Ben")]
        b.duration = 734
        b.lines = [Line(speaker: "s1", start: 1, end: 5, text: "Let's split the questions between us."), Line(speaker: "me", start: 6, end: 8, text: "I'll take the technical part.")]
        b.report = """
        # Interview prep

        ## To do
        - [ ] **Me**: write the technical questions, short enough for half an hour, and send them to **Ben** by Friday so that he can put both halves in order.
        - [x] **Ben**: invite the candidate.
        - [ ] **Nobody yet**: book a room.
        - [ ] Find out whether the candidate can bring a laptop.
        """
        var c = Transcript(title: "", startedAt: Date().addingTimeInterval(-6 * day), locale: "de-DE")
        c.speakers = [Speaker(id: "s1", name: "Speaker 1"), Speaker(id: "s2", name: "Speaker 2")]
        c.duration = 2411
        c.lines = [Line(speaker: "s1", start: 1, end: 5, text: "Schön, dass es heute geklappt hat."), Line(speaker: "s2", start: 6, end: 8, text: "Ja, danke für die Einladung.")]
        c.jottings = [Jotting(at: 7, text: "Honorar klären, bevor der Vertrag rausgeht")]
        c.refreshTitle()
        return [a, b, c]
    }
    static func live() -> Transcript { notes()[0] }
}
