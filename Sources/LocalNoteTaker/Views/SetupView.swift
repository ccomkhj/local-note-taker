import NotesCore
import SwiftUI

/// Shown once: two permissions, the language, the shortcut. Then it's out of the way.
struct SetupView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    var done: () -> Void
    @State private var mic = Permissions.microphone
    @State private var system = Permissions.systemAudio
    @State private var installed: Bool?
    @State private var progress: Double?
    @State private var problem: String?
    @State private var opensAtLogin = true
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ready in a minute").font(.system(size: 24, weight: .bold))
                Text("Everything happens on this Mac. No audio is stored or sent anywhere.").foregroundStyle(.secondary)
            }
            GroupBox {
                VStack(spacing: 0) {
                    row("mic", "Microphone", "To hear you.") {
                        permission(mic, systemAudio: false) { _ = await Permissions.requestMicrophone(); refresh() }
                    }
                    Divider()
                    row("speaker.wave.2", "System audio", "To hear the others, in any app.") {
                        permission(system, systemAudio: true) { system = await Permissions.requestSystemAudio() ? .granted : .denied }
                    }
                    Divider()
                    row("character.bubble", "Languages", "All you use in calls. Downloaded once, from Apple.") {
                        HStack {
                            LanguagesMenu(model: model, settings: settings).frame(maxWidth: 190)
                            language
                        }
                    }
                    Divider()
                    row("keyboard", "Shortcut", "Starts and stops the notes, from any app.") {
                        ShortcutField(shortcut: $settings.shortcut) { model.applyShortcut($0 ? nil : settings.shortcut) }
                    }
                    Divider()
                    row("power", "Open at login", "So the shortcut always works.") {
                        Toggle("", isOn: $opensAtLogin).toggleStyle(.switch).labelsHidden()
                            .accessibilityLabel("Open at login")
                    }
                }
            }
            if let p = problem ?? (model.shortcutTaken ? "Another app already uses that shortcut. Pick a different one." : nil) { Text(p).foregroundStyle(.red).font(.callout) }
            HStack {
                Text("Let people know you're taking notes. In some countries it's the law.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    if settings.opensAtLogin != opensAtLogin { settings.opensAtLogin = opensAtLogin }
                    done()
                }.keyboardShortcut(.defaultAction).controlSize(.large).disabled(mic != .granted)
            }
        }
        .padding(24).frame(width: 600)
        .onReceive(poll) { _ in refresh() }
        .task(id: settings.languages) { await checkLanguage() }
    }

    private func row<C: View>(_ icon: String, _ title: String, _ text: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Color.accentColor).frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            control()
        }
        .padding(.vertical, 10).padding(.horizontal, 6)
    }

    @ViewBuilder private func permission(_ p: Permission, systemAudio: Bool, _ ask: @escaping () async -> Void) -> some View {
        switch p {
        case .granted: check("Allowed")
        case .unknown: Button("Allow…") { Task { await ask() } }
        case .denied: Button("Open Settings…") { Permissions.openSettings(systemAudio: systemAudio) }
        }
    }

    @ViewBuilder private var language: some View {
        if let progress { ProgressView(value: progress).frame(width: 70) } else if installed == true { check("Ready") } else if installed == false {
            Button("Download") { Task { await download() } }
        } else { ProgressView().controlSize(.small) }
    }

    private func check(_ s: String) -> some View {
        Label(s, systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon).font(.callout)
    }

    private func refresh() {
        mic = Permissions.microphone
        system = Permissions.systemAudio
    }
    private func checkLanguage() async {
        installed = nil
        var all = true
        for l in settings.languages where await !Transcriber.isInstalled(Locale(identifier: l)) { all = false }
        installed = all
    }
    private func download() async {
        progress = 0
        problem = nil
        do {
            let all = settings.languages.map(Locale.init(identifier:))
            for (i, l) in all.enumerated() where await !Transcriber.isInstalled(l) {
                try await Transcriber.install(l, keeping: all) { progress = (Double(i) + $0) / Double(all.count) }
            }
        } catch { problem = "The language couldn't be downloaded. \(error.localizedDescription)" }
        progress = nil
        await checkLanguage()
    }
}
