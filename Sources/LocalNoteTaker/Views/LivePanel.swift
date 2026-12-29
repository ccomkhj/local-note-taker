import NotesCore
import SwiftUI

/// The small window that floats over the call while notes are being taken.
struct LivePanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var recorder: Recorder
    @ObservedObject var settings: Settings
    var hide: () -> Void = {}
    /// Scrolled up to read something: stay there until scrolled back down.
    @State private var isReadingBack = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let n = recorder.notice { NoticeBar(notice: n, dismiss: recorder.dismissNotice) }
            if let s = recorder.stoppingIn { stopping(s) }
            lines
            Divider()
            field
        }
        .frame(minWidth: 300, idealWidth: 360, minHeight: 180, idealHeight: 340)
        .background(.regularMaterial)
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 10) {
            StatusDot(state: recorder.state)
            Text(Transcript.clock(recorder.elapsed))
                .font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                .accessibilityLabel("Recording time")
            MeterPair(recorder: recorder, meters: recorder.meters)
            Spacer(minLength: 4)
            Menu {
                LanguageList(model: model, chosen: settings.languages) { id, name in
                    Toggle(name, isOn: .init(get: { recorder.language == id }, set: { if $0 { Task { await recorder.use(language: id) } } }))
                }
            } label: {
                Text(Locale(identifier: recorder.language).language.languageCode?.identifier.uppercased() ?? "–").font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Language being spoken")
            .disabled(recorder.state != .recording)
            Button { recorder.toggle() } label: {
                if recorder.state == .finishing {
                    ProgressView().controlSize(.small).frame(width: 44)
                } else {
                    Label("Stop", systemImage: "stop.fill").font(.system(size: 11, weight: .semibold)).labelStyle(.titleAndIcon)
                }
            }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
            .disabled(recorder.state == .finishing)
            .help("Stop and save (\(settings.shortcut.display))")
            Button(action: hide) { Image(systemName: "eye.slash").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Hide this window, for example while you share your screen. The notes go on; the menu bar brings it back.")
                .accessibilityLabel("Hide")
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private func stopping(_ s: Int) -> some View {
        HStack {
            Text("\(recorder.stopReason.text) Stopping in \(s) s.").font(.callout)
            Spacer()
            Button("Keep going") { recorder.keepRecording() }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Color.orange.opacity(0.15))
    }

    private var field: some View {
        HStack(spacing: 7) {
            Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(.secondary).accessibilityHidden(true)
            JottingField(text: recorder.draft.text, placeholder: "Note what matters to you", onType: recorder.type, onReturn: recorder.jot)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .help("Click to type a note. It's kept with the transcript and tells a report what matters to you. Return keeps it and gives the keyboard back to your call.")
    }

    private var lines: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    let t = recorder.transcript
                    ForEach(t?.entries.suffix(80) ?? []) { e in
                        switch e {
                        case .line(let l): LiveLine(name: t!.name(of: l.speaker), color: t!.color(of: l.speaker), text: l.text)
                        case .jotting(let j): LiveJotting(text: j.text)
                        }
                    }
                    ForEach([Track.system, .mic], id: \.self) { track in
                        if let p = recorder.partial[track], !p.isEmpty {
                            LiveLine(name: track == .mic ? settings.displayName : "…", color: .secondary, text: p, isPartial: true)
                        }
                    }
                    if t?.isEmpty ?? true, recorder.partial.values.allSatisfy(\.isEmpty) {
                        Text(recorder.state == .starting ? "Getting ready… you can already talk." : "Listening…")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 36)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(12)
            }
            .defaultScrollAnchor(.bottom)
            .onScrollPhaseChange { old, new, context in
                if new == .interacting { isReadingBack = true }
                if new == .idle, old != .animating {
                    let g = context.geometry
                    isReadingBack = g.contentOffset.y + g.containerSize.height < g.contentSize.height - 30
                }
            }
            .onChange(of: recorder.partial) { if !isReadingBack { scroll.scrollTo("end", anchor: .bottom) } }
            .onChange(of: recorder.transcript?.lines.last?.text) { if !isReadingBack { scroll.scrollTo("end", anchor: .bottom) } }
            .onChange(of: recorder.transcript?.jottings.count) { if !isReadingBack { scroll.scrollTo("end", anchor: .bottom) } }
        }
    }
}

private struct LiveLine: View {
    var name: String
    var color: Color
    var text: String
    var isPartial = false
    var body: some View {
        Text("\(Text(name).fontWeight(.semibold).foregroundStyle(color))  \(Text(text).foregroundStyle(isPartial ? .secondary : .primary))")
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

private struct LiveJotting: View {
    var text: String
    var body: some View {
        Label { Text(text).textSelection(.enabled) } icon: { Image(systemName: "pencil").foregroundStyle(.secondary) }
            .font(.system(size: 13))
            .jottingBox(padding: 7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Jotting.label): \(text)")
    }
}

private struct StatusDot: View {
    var state: Recorder.State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 9))
            .foregroundStyle(state == .recording ? Color.red : .secondary)
            .symbolEffect(.pulse, isActive: state == .recording && !reduceMotion)
            .accessibilityLabel(state == .recording ? "Recording" : "Not recording")
    }
}

private struct MeterPair: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var meters: Recorder.Meters
    var body: some View {
        Button { recorder.isMuted.toggle() } label: {
            if recorder.isMuted {
                HStack(spacing: 4) { Text("You"); Image(systemName: "mic.slash.fill").foregroundStyle(.red) }.font(.system(size: 10)).foregroundStyle(.secondary)
            } else { Meter(label: "You", level: meters.levels[.mic] ?? 0, color: .accentColor) }
        }
        .buttonStyle(.plain)
        .help(recorder.isMuted ? "You're left out of the notes. Click to be heard again." : "Click to leave yourself out of the notes for a while. Muting in the call app doesn't.")
        .accessibilityLabel(recorder.isMuted ? "You: left out of the notes" : "You: \((meters.levels[.mic] ?? 0) > 0.3 ? "heard" : "quiet")")
        Meter(label: "Others", level: meters.levels[.system] ?? 0, color: .orange)
    }
}

/// Shows at a glance that each side is really being heard.
private struct Meter: View {
    var label: String
    var level: Float
    var color: Color
    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            HStack(spacing: 1.5) {
                ForEach(0..<5) { i in
                    Capsule().fill(level > 0.3 + Float(i) * 0.13 ? color : Color.secondary.opacity(0.25)).frame(width: 2.5, height: 10)
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(level > 0.3 ? "heard" : "quiet")")
    }
}

struct NoticeBar: View {
    var notice: Recorder.Notice
    var dismiss: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            switch notice {
            case .noSystemAudio:
                Text("Can't hear the others. Allow **System Audio Recording** for Local Note Taker.")
                Spacer()
                Button("Open Settings") { Permissions.openSettings(systemAudio: true) }.controlSize(.small)
            case .unheardOthers:
                Text("No sound from the others for a while. If they're talking, switch **System Audio Recording** off and on for Local Note Taker.")
                Spacer()
                Button("Open Settings") { Permissions.openSettings(systemAudio: true) }.controlSize(.small)
            case .noMicrophone:
                Text("Can't hear you. Allow the **Microphone** for Local Note Taker, or connect one.")
                Spacer()
                Button("Open Settings") { Permissions.openSettings(systemAudio: false) }.controlSize(.small)
            case .silentMicrophone:
                Text("Your microphone is completely silent. Is it switched off, or is another one chosen?")
                Spacer()
            case .downloading(let p):
                Text("Getting the speech models, once. Nothing you say is lost.")
                Spacer()
                ProgressView(value: p).frame(width: 70)
            case .failed(let s):
                Text(s)
                Spacer()
            }
            if case .downloading = notice {} else {
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Color.yellow.opacity(0.18))
    }
}

extension StopRule.Reason {
    var text: String { self == .callEnded ? "The call seems to be over." : "Nobody has talked for a while." }
}

/// Appears before a recording stops by itself, if the live transcript is hidden.
struct CountdownView: View {
    @ObservedObject var recorder: Recorder
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "stop.circle").font(.system(size: 18)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(recorder.stopReason.text).fontWeight(.semibold)
                Text("Your notes stop in \(recorder.stoppingIn ?? 0) s.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Keep going") { recorder.keepRecording() }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .ignoresSafeArea()
    }
}

/// Appears when the app is asked to quit and the last words are still being recognized.
struct FinishingView: View {
    var quit: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Finishing your note").fontWeight(.semibold)
                Text("Quits by itself when it's done.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Quit Anyway", action: quit).help("Keeps what has been recognized so far. The rest is lost.")
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .ignoresSafeArea()
    }
}

/// Appears when a call starts and nobody is taking notes.
struct OfferView: View {
    var app: String
    var shortcut: String
    var take: () -> Void
    var dismiss: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform").font(.system(size: 18)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(app) is on a call").fontWeight(.semibold)
                Text("Take notes? \(shortcut)").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Not Now", action: dismiss)
            Button("Take Notes", action: take).buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .ignoresSafeArea()
    }
}
