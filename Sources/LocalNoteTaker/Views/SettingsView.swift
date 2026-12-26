import AppKit
import CoreAudio
import NotesCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    var height: CGFloat = 640
    @State private var mics: [(uid: String, name: String)] = []
    @State private var editingTemplate = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Shortcut") { ShortcutField(shortcut: $settings.shortcut) { model.applyShortcut($0 ? nil : settings.shortcut) } }
                if model.shortcutTaken { Text("Another app already uses that shortcut. Pick a different one.").foregroundStyle(.red).font(.callout) }
                LabeledContent {
                    LanguagesMenu(model: model, settings: settings).fixedSize()
                } label: {
                    Text("Languages")
                    Text("Tick all you use in calls. The app finds out which one is spoken.")
                }
                Picker("Microphone", selection: $settings.microphone) {
                    Text("Same as the system").tag(String?.none)
                    ForEach(mics, id: \.uid) { Text($0.name).tag(String?.some($0.uid)) }
                }
                Toggle("Offer to take notes when a call starts", isOn: $settings.offerOnCall)
                Toggle("Open at login", isOn: .init(get: { settings.opensAtLogin }, set: { settings.opensAtLogin = $0 }))
            }
            Section("While taking notes") {
                Toggle("Show the live transcript", isOn: $settings.showPanel)
                Toggle("Play a sound at start and stop", isOn: $settings.playSounds)
                Toggle("Stop when the call ends, or after 20 minutes of silence", isOn: $settings.stopWhenCallEnds)
            }
            Section("Finished notes") {
                LabeledContent("Folder") {
                    HStack {
                        Text(settings.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Change…", action: chooseFolder)
                    }
                }
                Toggle("Open the note when done", isOn: $settings.openWhenDone)
                Toggle("Copy the transcript when done", isOn: $settings.copyWhenDone)
            }
            Section {
                Toggle("Write one after every recording", isOn: $settings.reportWhenDone)
                LabeledContent("Template") { Button("Edit…") { editingTemplate = true } }
                TextField("Command", text: $settings.reportCommand, prompt: Text(Report.standardCommand), axis: .vertical).lineLimit(1...3)
                    .onSubmit { if settings.reportCommand.trimmingCharacters(in: .whitespaces).isEmpty { settings.reportCommand = Report.standardCommand } }
            } header: { Text("Reports by Claude") } footer: {
                Text("Claude Code on this Mac gets the template, your names and jargon, the transcript and the notes you typed, never audio, and writes the report with your own account. All of that leaves this Mac. With the standard command Claude can't use any tools or see your files.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                TextField("Your name", text: $settings.myName)
                TextField("Names and jargon", text: $settings.vocabulary, prompt: Text("Kubernetes, Huijbregts, OKR"), axis: .vertical).lineLimit(1...4)
            } footer: {
                Text("Unusual words to expect, separated by commas. They help recognize English, and help reports in any language with the spelling.").font(.callout).foregroundStyle(.secondary)
            }
            Section {
                if model.voices.people.isEmpty { Text("Nobody yet").foregroundStyle(.secondary) }
                ForEach(model.voices.people) { p in
                    HStack {
                        Text(p.isMe ? "\(p.name) (you)" : p.name)
                        Spacer()
                        Text("\(p.samples.count) \(p.samples.count == 1 ? "recording" : "recordings")").foregroundStyle(.secondary).font(.callout)
                        Button("Forget") { model.forgetVoice(p.id) }.controlSize(.small)
                    }
                }
            } header: { Text("Voices this Mac recognizes") } footer: {
                Text("A voice is kept as 192 numbers that can't be played back. It never leaves this Mac.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: height)
        .onAppear { mics = AudioObjectID.inputs }
        .sheet(isPresented: $editingTemplate) { TemplateEditor(model: model) { editingTemplate = false } }
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Use This Folder"
        if p.runModal() == .OK, let u = p.url { settings.folder = u }
    }
}
