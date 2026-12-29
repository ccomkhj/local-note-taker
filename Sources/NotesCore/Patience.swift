import Foundation

/// Waits for work that may never end, for as long as something shows that it's getting on. However long that takes: slow
/// isn't stuck.
public enum Patience {
    /// What `work` comes to, or nil after `limit` seconds without a sign of life. `lastSign` and `now` tell the time on the
    /// same clock. Nobody can stop the work from here; it's left behind, and what it still comes to is ignored.
    public static func wait<T: Sendable>(_ limit: Double, now: @escaping @Sendable () -> Double, lastSign: @escaping @Sendable () -> Double,
                                         for work: @escaping @Sendable () async -> T) async -> T? {
        precondition(limit > 0)
        let answer = Answer<T>(), began = now()
        Task { await answer.give(await work()) }
        while true {
            if let a = await answer.value { return a }
            if now() - max(began, lastSign()) > limit { return nil }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private actor Answer<T: Sendable> {
        private(set) var value: T?
        func give(_ x: T) { value = x }
    }
}
