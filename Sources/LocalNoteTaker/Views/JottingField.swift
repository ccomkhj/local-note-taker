import AppKit
import SwiftUI

/// The window of the live transcript. It floats over the call and leaves the keyboard there. Only a click into its text
/// field takes it, and Return or Escape gives it back.
final class LiveWindow: NSPanel {
    private var isTyping = false
    override var canBecomeKey: Bool { isTyping }

    fileprivate func takeKeyboard() {
        isTyping = true
        makeKey()
    }
    fileprivate func giveKeyboardBack() {
        guard isKeyWindow else { return }
        isTyping = false
        // macOS hands the keyboard on only when the window that has it goes away.
        orderOut(nil)
        orderFrontRegardless()
    }
    override func resignKey() {
        super.resignKey()
        isTyping = false
        makeFirstResponder(nil) // or the next click would reach the text and not the field, and not take the keyboard
    }
}

/// One line to type in. SwiftUI's own text field can't be told apart from everything else that's clicked.
struct JottingField: NSViewRepresentable {
    var text: String
    var placeholder: String
    var onType: (String) -> Void
    var onReturn: () -> Void

    func makeNSView(context: Context) -> Field {
        let f = Field()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 13)
        f.placeholderString = placeholder
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.setAccessibilityLabel(placeholder)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.delegate = context.coordinator
        return f
    }
    func updateNSView(_ f: Field, context: Context) {
        context.coordinator.field = self
        // Never in the middle of a character that takes several keys, as in Korean.
        if f.stringValue != text, (f.currentEditor() as? NSTextView)?.hasMarkedText() != true { f.stringValue = text }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Field: NSTextField {
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) {
            (window as? LiveWindow)?.takeKeyboard()
            super.mouseDown(with: e)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: JottingField
        init(_ f: JottingField) { field = f }

        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { field.onType(f.stringValue) }
        }
        func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            guard s == #selector(NSResponder.insertNewline(_:)) || s == #selector(NSResponder.cancelOperation(_:)) else { return false }
            if s == #selector(NSResponder.insertNewline(_:)) { field.onReturn() }
            (c.window as? LiveWindow)?.giveKeyboardBack()
            return true
        }
    }
}
