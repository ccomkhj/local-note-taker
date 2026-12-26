import Foundation

/// How a large download goes on after the connection, the server or the file let it down.
/// Only decides; `ModelStore` does the loading and the writing.
public struct Download: Sendable {
    public let size: Int64
    /// So many bytes are on the disk, from the start of the file.
    public private(set) var received: Int64
    /// The most there has been. A server that always sends everything from the start doesn't count as getting on.
    private var furthest: Int64
    private var failures = 0, wasDamaged = false
    /// Seconds to wait before each new attempt.
    static let pauses: [Double] = [2, 5, 15, 30]
    private static let gettingOn: Int64 = 1 << 20

    /// `received`: what an earlier attempt left behind.
    public init(size: Int64, received: Int64) {
        self.size = size
        self.received = received
        furthest = received
    }

    public var isComplete: Bool { received >= size }
    /// The `Range` to ask the server for; nil for the whole file.
    public var range: String? { received > 0 ? "bytes=\(received)-" : nil }

    public enum Answer: Sendable, Equatable {
        /// The bytes that follow belong after those already here.
        case goesOn
        /// The bytes that follow are the file from its start: `startOver` first.
        case fromTheStart
        /// The server can't continue this file: `startOver`, then ask again.
        case doesNotFit
        /// Nothing useful this time, perhaps later.
        case notNow
        case never
    }
    /// `length` and `range`: the headers `Content-Length` and `Content-Range`.
    public func answer(status: Int, length: Int64?, range: String?) -> Answer {
        switch status {
        // Some networks answer with a page of their own. That's no reason to throw away what's here.
        case 200: length == nil || length == size ? .fromTheStart : .notNow
        case 206: range == "bytes \(received)-\(size - 1)/\(size)" ? .goesOn : .doesNotFit
        case 416: .doesNotFit
        case 408, 425, 429, 500...599: .notNow
        default: .never
        }
    }

    public mutating func add(_ bytes: Int) {
        received += Int64(bytes)
        if received - furthest >= Self.gettingOn { furthest = received; failures = 0 }
    }
    public mutating func startOver() { received = 0 }

    /// An attempt failed for a reason that may pass. How long to wait before the next one; nil when it's time to give up.
    public mutating func pause() -> Double? {
        guard failures < Self.pauses.count else { return nil }
        defer { failures += 1 }
        return Self.pauses[failures]
    }
    /// All bytes are here, but they aren't the right ones. Once that's worth starting over, twice it isn't bad luck.
    public mutating func startOverDamaged() -> Bool {
        defer { wasDamaged = true; startOver() }
        return !wasDamaged
    }
}
