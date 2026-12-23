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
        (110.0, [0.0329, 0.0408, 0.0561, -0.0746, 0.0082, -0.0997, -0.0532, -0.0045]),
        (210.0, [0.1147, 0.1313, 0.0687, 0.0942, -0.1252, -0.1285, 0.0351, 0.0833])
    ])
    func sameResultAsInTraining(pitch: Double, expected: [Float]) throws {
        let model = try VoiceModel(url: Self.file)
        let v = model.embed(mel: VoiceFeatures.logMel(Self.buzz(pitch)[...])[...])
        #expect(v.count == VoiceModel.dimension)
        for (a, b) in zip(v, expected) { #expect(abs(a - b) < 0.003) }
    }
}
