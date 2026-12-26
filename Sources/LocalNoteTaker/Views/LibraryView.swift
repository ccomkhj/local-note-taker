import NotesCore
import SwiftUI

/// All notes on the left, the selected one or the open tasks on the right.
struct LibraryView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var recorder: Recorder
    @ObservedObject var settings: Settings
    @State private var search = ""
    @State private var deleting: UUID?

    private var found: [Transcript] { model.store.find(search, in: model.notes) }

    private var days: [(day: Date, notes: [Transcript])] {
        Dictionary(grouping: found) { Calendar.current.startOfDay(for: $0.startedAt) }.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.page) {
                if !model.notes.isEmpty { Label("Open tasks", systemImage: "checklist").tag(AppModel.Page.tasks) }
                ForEach(days, id: \.day) { d in
                    Section(Self.dayName(d.day)) {
                        ForEach(d.notes) { t in
                            NoteRow(note: t).tag(AppModel.Page.note(t.id)).contextMenu {
                                Button("Copy") { model.copy(t) }
                                Button("Show in Finder") { model.revealInFinder(t) }
                                Divider()
                                Button("Move to Trash…", role: .destructive) { deleting = t.id }
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 210, ideal: 250)
            .onDeleteCommand { deleting = model.selection }
            .overlay { if found.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) } }
            .safeAreaInset(edge: .bottom) { recordButton }
        } detail: {
            if model.page == .tasks {
                TasksView(model: model)
            } else if let t = model.note(model.selection) {
                NoteView(model: model, note: t, highlight: search, delete: { deleting = t.id }).id(t.id)
            } else {
                empty
            }
        }
        .confirmationDialog("Move this note to the Trash?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Move to Trash", role: .destructive) { if let d = deleting { model.delete(d) } }
        } message: { Text("The transcript disappears from the app. Its Markdown file goes to the Trash.") }
        .alert("Local Note Taker", isPresented: .init(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }

    private var recordButton: some View {
        Button { recorder.toggle() } label: {
            HStack {
                Image(systemName: recorder.isActive ? "stop.fill" : "record.circle")
                Text(recorder.isActive ? "Stop" : "Take notes")
                Spacer()
                Text(settings.shortcut.display).foregroundStyle(.secondary).font(.callout)
            }
            .padding(.vertical, 3)
        }
        .controlSize(.large)
        .disabled(recorder.state == .finishing)
        .padding(10)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(model.notes.isEmpty ? "No notes yet" : "No note selected", systemImage: "waveform.and.mic")
        } description: {
            if model.notes.isEmpty { Text("Press \(settings.shortcut.display) when your next call starts, and again when it's over.") }
        }
    }

    static func dayName(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        let relative = f.string(from: d)
        if Calendar.current.isDateInToday(d) || Calendar.current.isDateInYesterday(d) { return relative }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide).year(Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) ? .omitted : .defaultDigits))
    }
}

private struct NoteRow: View {
    var note: Transcript
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(note.title).fontWeight(.medium).lineLimit(1)
            Text("\(note.startedAt.formatted(date: .omitted, time: .shortened)) · \(Transcript.clock(note.duration))")
                .font(.caption).foregroundStyle(.secondary)
            if let s = note.lines.first?.text ?? note.jottings.first?.text { Text(s).font(.caption).foregroundStyle(.tertiary).lineLimit(1) }
        }
        .padding(.vertical, 3)
    }
}

struct NoteView: View {
    @ObservedObject var model: AppModel
    var note: Transcript
    var highlight = ""
    var delete: () -> Void
    @State private var title = ""
    @State private var copied = false
    @State private var editing: UUID?
    @State private var showsReport = false
    @State private var report: String?
    @State private var asking = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                header
                if report != nil || isWriting {
                    Picker("", selection: $showsReport) { Text("Report").tag(true); Text("Transcript").tag(false) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if showsReport {
                    if isWriting {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Claude is writing the report…").foregroundStyle(.secondary)
                            Button("Cancel") { model.writing[note.id]?.cancel() }.controlSize(.small)
                        }
                    } else if let report { ReportView(text: report, title: note.title) }
                } else {
                    ForEach(note.entries) { e in
                        EntryView(model: model, note: note, entry: e, highlight: highlight, isEditing: .init(get: { editing == e.id }, set: { editing = $0 ? e.id : nil }))
                    }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .toolbar {
            ToolbarItemGroup {
                Button { if model.settings.agreedToReports, report == nil { write() } else { asking = true } } label: { Label("Write Report", systemImage: "text.badge.star") }
                    .disabled(isWriting || note.lines.isEmpty).keyboardShortcut("r")
                    .help(note.lines.isEmpty ? "Nothing was said that a report could be about" : report == nil ? "Have Claude write a report (⌘R)" : "Write the report again (⌘R)")
                Button { copy() } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .keyboardShortcut("c", modifiers: [.command, .shift]).help(shown == nil ? "Copy the whole transcript (⇧⌘C)" : "Copy the report (⇧⌘C)")
                Button { model.revealInFinder(note, report: shown != nil) } label: { Label("Show in Finder", systemImage: "folder") }.help("Show the Markdown file")
                ShareLink(item: shown ?? note.plainText)
                Button(role: .destructive, action: delete) { Label("Delete", systemImage: "trash") }.help("Move to Trash")
            }
        }
        .onAppear { title = note.title; load(); showsReport = report != nil }
        .onChange(of: note.title) { title = note.title }
        .onChange(of: note.report) { load() }
        .onChange(of: isWriting) { if !isWriting, report == nil { showsReport = false } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in load() } // edited in another app?
        .confirmationDialog(report == nil ? "Let Claude write the report?" : "Write the report again?", isPresented: $asking) {
            Button("Write Report") { model.settings.agreedToReports = true; write() }
        } message: {
            Text(report == nil ? "The transcript, the notes you typed and your names and jargon go to Claude, through Claude Code on this Mac and with your own account. Audio never does. You can change the instructions in Settings."
                 : "The new one replaces the current report, including changes you made to it.")
        }
    }

    private var isWriting: Bool { model.writing[note.id] != nil }
    /// The report, when that's what is on screen.
    private var shown: String? { showsReport ? report : nil }
    private func load() { report = model.store.report(of: note) }
    private func write() {
        showsReport = true
        model.writeReport(note.id)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: $title)
                .textFieldStyle(.plain).font(.system(size: 24, weight: .bold)).focused($titleFocused)
                .onSubmit { titleFocused = false }
                .onChange(of: titleFocused) { if !titleFocused { model.setTitle(note.id, title) } }
            Text(note.startedAt.formatted(date: .long, time: .shortened) + " · " + Transcript.clock(note.duration) + (note.app.map { " · \($0)" } ?? ""))
                .foregroundStyle(.secondary)
            FlowLayout(spacing: 8) {
                ForEach(note.activeSpeakers) { s in SpeakerChip(model: model, note: note, speaker: s) }
            }
            if note.activeSpeakers.contains(where: \.isGeneric) {
                Text("Click a speaker to name them. Their voice is recognized next time.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.bottom, 6)
    }

    private func copy() {
        model.copy(note, report: shown)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }
}

/// A speaker's name; click to change it.
private struct SpeakerChip: View {
    @ObservedObject var model: AppModel
    var note: Transcript
    var speaker: Speaker
    @State private var naming = false
    var body: some View {
        Button { naming = true } label: {
            HStack(spacing: 6) {
                Avatar(name: speaker.name, color: note.color(of: speaker.id), size: 20)
                Text(speaker.name).fontWeight(.medium)
                Text(share).foregroundStyle(.secondary).font(.caption).monospacedDigit()
            }
            .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 4)
            .background(Capsule().fill(.quaternary.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .help("Rename \(speaker.name)")
        .popover(isPresented: $naming) { NameForm(model: model, note: note, speaker: speaker) { naming = false } }
    }
    private var share: String {
        let total = note.lines.reduce(0) { $0 + $1.text.count }, mine = note.lines.reduce(0) { $0 + ($1.speaker == speaker.id ? $1.text.count : 0) }
        return total > 0 ? "\(Int((Double(mine) / Double(total) * 100).rounded())) %" : ""
    }
}

private struct NameForm: View {
    @ObservedObject var model: AppModel
    var note: Transcript
    var speaker: Speaker
    var close: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    private var suggestions: [String] {
        let others = note.speakers.filter { !$0.isMe && !$0.isGeneric && $0.id != speaker.id }.map(\.name)
        let all = others + model.knownNames.filter { !others.contains($0) && $0 != speaker.name }
        return Array(all.filter { name.isEmpty || $0.localizedCaseInsensitiveContains(name) }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who is this?").font(.headline)
            if let l = note.lines.filter({ $0.speaker == speaker.id }).max(by: { $0.text.count < $1.text.count }) {
                Text("“\(l.text.prefix(140))\(l.text.count > 140 ? "…" : "")”").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit { save(name) }
            if !suggestions.isEmpty {
                FlowLayout(spacing: 6) { ForEach(suggestions, id: \.self) { s in Button(s) { save(s) }.controlSize(.small) } }
            }
            HStack {
                if !speaker.isMe { Button("This is me") { model.markAsMe(speaker.id, in: note.id); close() } }
                Spacer()
                Button("Save") { save(name) }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16).frame(width: 290)
        .onAppear { name = speaker.isGeneric ? "" : speaker.name; focused = true }
    }
    private func save(_ s: String) {
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.rename(speaker.id, in: note.id, to: s)
        close()
    }
}

/// Something said, with its speaker, or something typed.
private struct EntryView: View {
    @ObservedObject var model: AppModel
    var note: Transcript
    var entry: Transcript.Entry
    var highlight: String
    @Binding var isEditing: Bool
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        switch entry {
        case .line(let l): row(note.name(of: l.speaker), note.color(of: l.speaker), l.start, l.text) { Avatar(name: note.name(of: l.speaker), color: note.color(of: l.speaker), size: 30) }
        case .jotting(let j): row(Jotting.label, .secondary, j.at, j.text) { Image(systemName: "pencil").foregroundStyle(.secondary).frame(width: 30, height: 20).accessibilityHidden(true) }.jottingBox(padding: 10).padding(.horizontal, -10) // the text stays in line with what was said
        }
    }

    private func row(_ name: String, _ color: Color, _ start: Double, _ text: String, @ViewBuilder badge: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            badge()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name).fontWeight(.semibold).foregroundStyle(color)
                    Text(Transcript.clock(start)).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                    Spacer()
                    Menu { actions(text) } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().opacity(hovering ? 1 : 0)
                        .accessibilityLabel("Actions")
                }
                if isEditing {
                    TextField("", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).focused($focused)
                        .onSubmit(save).onExitCommand { isEditing = false }
                        .onAppear { draft = text; focused = true }
                        .onChange(of: focused) { if !focused { save() } }
                } else {
                    Text(highlighted(text)).textSelection(.enabled).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { actions(text) }
    }

    @ViewBuilder private func actions(_ text: String) -> some View {
        if case .line(let line) = entry {
            Menu("Said by") {
                ForEach(note.speakers) { s in
                    Button { model.reassign(line.id, in: note.id, to: s.id) } label: {
                        if s.id == line.speaker { Label(s.name, systemImage: "checkmark") } else { Text(s.name) }
                    }
                }
                Divider()
                Button("Someone else") { model.reassign(line.id, in: note.id, to: nil) }
            }
        }
        Button("Edit text") { isEditing = true }
        Button("Copy text") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        if case .jotting = entry {
            Divider()
            Button("Delete", role: .destructive) { model.editText(entry.id, in: note.id, to: "") }
        }
    }

    private func save() {
        guard isEditing else { return }
        isEditing = false
        model.editText(entry.id, in: note.id, to: draft)
    }

    private func highlighted(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        let q = highlight.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return a }
        var from = a.startIndex
        while from < a.endIndex, let r = a[from...].range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            a[r].backgroundColor = .yellow.opacity(0.45)
            from = r.upperBound
        }
        return a
    }
}

/// Lays children out left to right, wrapping like text.
struct FlowLayout: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(proposal.width ?? .infinity, subviews).size }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(b.width, subviews).points) { v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
    private func place(_ width: CGFloat, _ views: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, w: CGFloat = 0, pts: [CGPoint] = []
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            w = max(w, x - spacing)
        }
        return (CGSize(width: w, height: y + row), pts)
    }
}
