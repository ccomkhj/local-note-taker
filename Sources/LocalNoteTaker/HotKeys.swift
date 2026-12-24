import AppKit
import Carbon.HIToolbox
import NotesCore

/// System-wide shortcut. Uses the hot-key API, which needs no permission and never sees other keystrokes.
///
/// For a two-key shortcut like ⌃⌥K T only the first key is reserved; the second is claimed for the moment after it.
@MainActor
final class HotKeys {
    var onFire: () -> Void = {}
    /// The first of two keys was pressed (true), or the wait for the second is over (false).
    var onArm: (Bool) -> Void = { _ in }
    private var shortcut: Shortcut?
    private var sequence = ShortcutSequence(keyCount: 1)
    private var refs: [Int: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var disarm: Task<Void, Never>?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let me = Unmanaged<HotKeys>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { me.pressed(Int(id.id) % 100) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// Returns false if another app already owns the shortcut.
    @discardableResult
    func set(_ s: Shortcut?) -> Bool {
        for i in Array(refs.keys) { unregister(i) }
        disarm?.cancel()
        shortcut = s
        guard let s, s.isUsable else { return s == nil }
        sequence = ShortcutSequence(keyCount: s.keys.count)
        return register(0, s.modifiers.rawValue)
    }

    /// The second key also counts when the modifiers were let go of first, all or some of them; else it would be typed
    /// into whatever you're working on.
    private func registerSecond() {
        guard let s = shortcut else { return }
        let all = s.modifiers.rawValue
        for (n, bits) in (0...all).filter({ $0 & all == $0 }).enumerated() { _ = register(1 + 100 * n, bits) }
    }

    private func register(_ id: Int, _ modifiers: UInt32) -> Bool {
        let i = id % 100
        guard let s = shortcut, s.keys.indices.contains(i), refs[id] == nil else { return refs[id] != nil }
        var ref: EventHotKeyRef?
        let err = RegisterEventHotKey(s.keys[i], modifiers, EventHotKeyID(signature: 0x4C4E_5430, id: UInt32(id)),
                                      GetApplicationEventTarget(), 0, &ref)
        guard err == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    private func unregister(_ i: Int) {
        if let r = refs.removeValue(forKey: i) { UnregisterEventHotKey(r) }
    }

    private func pressed(_ i: Int) {
        // "K K" uses one key for both steps.
        let twice = (shortcut?.keys.count == 2) && shortcut?.keys[0] == shortcut?.keys[1]
        let index = twice && disarm != nil ? 1 : i
        switch sequence.press(index: index, at: ProcessInfo.processInfo.systemUptime) {
        case .fire:
            finish()
            onFire()
        case .arm:
            // "K K": the full combination is taken by the first key already.
            if !twice { registerSecond() }
            onArm(true)
            disarm?.cancel()
            disarm = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ShortcutSequence.timeout))
                if !Task.isCancelled { self?.finish() }
            }
        case .none: break
        }
    }

    private func finish() {
        disarm?.cancel()
        disarm = nil
        for i in Array(refs.keys) where i % 100 == 1 { unregister(i) }
        onArm(false)
    }
}
