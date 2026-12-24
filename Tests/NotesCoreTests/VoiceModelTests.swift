import Foundation
import Testing
@testable import NotesCore

/// The network that ships with the app must compute what it computed in training: features, weights and arithmetic.
@Suite struct ShippedVoiceModel {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/VoiceModel.bin")

    static func buzz(_ pitch: Double) -> [Float] {
        (0..<24000).map { i -> Float in
            let t = Double(i) / 16000
            let phase: Double = 2 * Double.pi * pitch * t * (1 + 0.05 * t)
            var sum = 0.0
            for h in 1...20 { sum += sin(Double(h) * phase) / Double(h) }
            return Float(sum * 0.1)
        }
    }

    /// Reference values from `training/reference.py`.
    @Test(arguments: [
        (110.0, [-0.0224, -0.0069, 0.0101, -0.101, 0.0062, -0.125, -0.0624, 0.1122]),
        (210.0, [0.0699, 0.0764, -0.0327, 0.0348, -0.0786, -0.0762, 0.0597, 0.0259])
    ])
    func sameResultAsInTraining(pitch: Double, expected: [Float]) throws {
        let model = try VoiceModel(url: Self.file)
        let v = model.embed(mel: VoiceFeatures.logMel(Self.buzz(pitch)[...])[...])
        #expect(v.count == VoiceModel.dimension)
        for (a, b) in zip(v, expected) { #expect(abs(a - b) < 0.003) }
    }
}
