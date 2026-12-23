import Foundation

/// A global keyboard shortcut: modifiers plus one key, or two keys pressed one after the other with the
/// modifiers held (⌃⌥K T).
public struct Shortcut: Codable, Equatable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        // Carbon's values, which RegisterEventHotKey wants.
        public static let command = Modifiers(rawValue: 0x0100)
        public static let shift = Modifiers(rawValue: 0x0200)
        public static let option = Modifiers(rawValue: 0x0800)
        public static let control = Modifiers(rawValue: 0x1000)
    }
    public var modifiers: Modifiers
    /// Virtual key codes, one or two.
    public var keys: [UInt32]
    /// What's printed on those keys, for display.
    public var labels: [String]

    public init(modifiers: Modifiers, keys: [UInt32], labels: [String]) {
        self.modifiers = modifiers
        self.keys = keys
        self.labels = labels
    }

    /// Control-Option-K, then T.
    public static let standard = Shortcut(modifiers: [.control, .option], keys: [40, 17], labels: ["K", "T"])

    public var symbols: [String] {
        var s: [String] = []
        if modifiers.contains(.control) { s.append("⌃") }
        if modifiers.contains(.option) { s.append("⌥") }
        if modifiers.contains(.shift) { s.append("⇧") }
        if modifiers.contains(.command) { s.append("⌘") }
        return s + labels
    }
    public var display: String {
        let m = symbols.dropLast(labels.count).joined()
        return m + labels.joined(separator: " ")
    }
    /// Without ⌃, ⌥ or ⌘ a shortcut would swallow ordinary typing.
    public var isUsable: Bool {
        !keys.isEmpty && !modifiers.intersection([.control, .option, .command]).isEmpty
    }
}

/// Follows a two-key shortcut: the first key arms it, the second fires it if it comes soon enough.
public struct ShortcutSequence: Sendable {
    public enum Action: Equatable, Sendable { case none, arm, fire }
    public static let timeout = 1.5
    private let count: Int
    private var armedAt: Double?
    public init(keyCount: Int) { count = keyCount }

    public mutating func press(index: Int, at time: Double) -> Action {
        if count <= 1 { return .fire }
        if index == 1, let t = armedAt, time - t <= ShortcutSequence.timeout {
            armedAt = nil
            return .fire
        }
        if index == 0 {
            armedAt = time
            return .arm
        }
        return .none
    }
}
