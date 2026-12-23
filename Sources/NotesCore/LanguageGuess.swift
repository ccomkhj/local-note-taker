import Foundation

/// Picks the language of a recording from how sure each language's recognizer was about the same piece of sound.
public enum LanguageGuess {
    /// Seconds of speech to go by.
    public static let enough = 8.0
    /// The wrong language typically scores under half of the right one; anything closer stays with `current`.
    public static func choose(current: String, scores: [(language: String, confidence: Double)]) -> String {
        let now = scores.first { $0.language == current }?.confidence ?? 0
        guard let best = scores.max(by: { $0.confidence < $1.confidence }), best.confidence >= 0.35, best.confidence > now + 0.12 else { return current }
        return best.language
    }
}
