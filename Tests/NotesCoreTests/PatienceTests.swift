import Foundation
import Testing
@testable import NotesCore

@Suite struct Waiting {
    private static let start = Date()
    @Sendable private static func now() -> Double { Date().timeIntervalSince(start) }
    @Sendable private static func never() async -> Int { await withUnsafeContinuation { (_: UnsafeContinuation<Int, Never>) in } }

    @Test func bringsTheAnswer() async {
        #expect(await Patience.wait(5, now: Self.now, lastSign: { 0 }, for: { 7 }) == 7)
    }

    @Test func givesUpOnWhatIsStuck() async {
        let t = Self.now()
        #expect(await Patience.wait(0.2, now: Self.now, lastSign: { 0 }, for: Self.never) == nil)
        #expect(Self.now() - t >= 0.2)
    }

    /// Three times as long as the limit, but never without a sign of life for that long.
    @Test func doesNotGiveUpOnWhatIsSlow() async {
        let slow = await Patience.wait(0.5, now: Self.now, lastSign: Self.now) { () -> Int in
            try? await Task.sleep(for: .seconds(1.5))
            return 7
        }
        #expect(slow == 7)
    }

    /// An old sign of life doesn't count against work that has only just begun.
    @Test func countsFromTheBeginning() async {
        let r = await Patience.wait(5, now: Self.now, lastSign: { -1000 }) { () -> Int in
            try? await Task.sleep(for: .milliseconds(100))
            return 7
        }
        #expect(r == 7)
    }
}
