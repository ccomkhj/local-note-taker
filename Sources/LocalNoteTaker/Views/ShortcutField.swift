import AppKit
import Carbon.HIToolbox
import NotesCore
import SwiftUI

/// Click, then press the shortcut you want: hold the modifiers and press one key, or two in a row. Letting go of the
/// modifiers sets it.
struct ShortcutField: View {
    @Binding var shortcut: Shortcut
    /// While true the app must not react to its own shortcut.
    var onRecording: (Bool) -> Void
    @StateObject private var recorder = Recording()

    var body: some View {
        Button { recorder.isOn ? stop() : start() } label: {
            Group {
                if recorder.isOn {
                    if recorder.keys.isEmpty { Text("Press keys…").foregroundStyle(.secondary) } else { ShortcutKeys(symbols: recorder.preview.symbols) }
                } else {
                    ShortcutKeys(symbols: shortcut.symbols)
                }
            }
            .frame(minWidth: 120, minHeight: 24)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(recorder.isOn ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Shortcut \(shortcut.display). Click to change.")
        .help("Click, then hold the modifier keys and press one or two keys")
        .onDisappear { if recorder.isOn { stop() } }
    }

    private func start() {
        onRecording(true)
        recorder.start { new in
            if let new { shortcut = new }
            onRecording(false)
        }
    }
    private func stop() {
        recorder.stop()
        onRecording(false)
    }

    @MainActor
    final class Recording: ObservableObject {
        @Published var isOn = false
        @Published var keys: [(UInt32, String)] = []
        private var modifiers: Shortcut.Modifiers = []
        private var monitor: Any?
        private var done: (Shortcut?) -> Void = { _ in }

        var preview: Shortcut { Shortcut(modifiers: modifiers, keys: keys.map(\.0), labels: keys.map(\.1)) }

        func start(_ done: @escaping (Shortcut?) -> Void) {
            self.done = done
            keys = []
            isOn = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
                MainActor.assumeIsolated { self?.handle(e) }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            isOn = false
        }

        private func handle(_ e: NSEvent) {
            let m = Shortcut.Modifiers(e.modifierFlags)
            if e.type == .keyDown {
                if e.keyCode == UInt16(kVK_Escape), m.isEmpty { finish(nil); return }
                guard !m.intersection([.control, .option, .command]).isEmpty else { NSSound.beep(); return }
                modifiers = m
                if !e.isARepeat { keys.append((UInt32(e.keyCode), Self.label(e))) }
                if keys.count == 2 { finish(preview) }
            } else if !keys.isEmpty, m.intersection([.control, .option, .command]).isEmpty {
                finish(preview)
            }
        }

        private func finish(_ s: Shortcut?) {
            stop()
            done(s)
        }

        private static func label(_ e: NSEvent) -> String {
            let special: [Int: String] = [
                kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
                kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            ]
            return special[Int(e.keyCode)] ?? e.characters(byApplyingModifiers: [])?.uppercased() ?? "?"
        }
    }
}

extension Shortcut.Modifiers {
    init(_ f: NSEvent.ModifierFlags) {
        self = []
        if f.contains(.control) { insert(.control) }
        if f.contains(.option) { insert(.option) }
        if f.contains(.shift) { insert(.shift) }
        if f.contains(.command) { insert(.command) }
    }
}

struct ShortcutKeys: View {
    var symbols: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { _, s in
                Text(s)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 12)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.background))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(symbols.joined(separator: " "))
    }
}
