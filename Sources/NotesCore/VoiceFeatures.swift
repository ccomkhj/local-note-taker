import Foundation

/// 64-band log-mel spectrogram at 100 frames per second from 16 kHz audio. Must match how the voice model was trained.
public enum VoiceFeatures {
    public static let sampleRate = 16000
    static let window = 400, hop = 160, fft = 512, bands = 64

    private static let hann: [Float] = (0..<window).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(window - 1))) }

    /// Triangular filters: first FFT bin and weights of each band.
    private static let filters: [(Int, [Float])] = {
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func hz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }
        let lo = mel(60), hi = mel(7600)
        let p = (0..<(bands + 2)).map { hz(lo + (hi - lo) * Double($0) / Double(bands + 1)) }
        return (0..<bands).map { i in
            let (a, b, c) = (p[i], p[i + 1], p[i + 2])
            let w = (0...(fft / 2)).map { k -> Float in
                let f = Double(k * sampleRate) / Double(fft)
                return Float(max(0, min((f - a) / (b - a), (c - f) / (c - b))))
            }
            let first = w.firstIndex { $0 > 0 } ?? 0
            let last = w.lastIndex { $0 > 0 } ?? 0
            return (first, Array(w[first...last]))
        }
    }()

    private static let bitrev: [Int] = (0..<fft).map { i in
        var r = 0, x = i, n = fft
        while n > 1 { r = r << 1 | x & 1; x >>= 1; n >>= 1 }
        return r
    }
    private static let twiddle: [(Float, Float)] = (0..<(fft / 2)).map {
        let a = -2 * Double.pi * Double($0) / Double(fft)
        return (Float(cos(a)), Float(sin(a)))
    }

    /// Column-major [frames][bands], flattened: `out[t * bands + b]`.
    public static func logMel(_ x: ArraySlice<Float>) -> [Float] {
        let n = x.count
        guard n >= window else { return [] }
        let frames = (n - window) / hop + 1
        var out = [Float](repeating: 0, count: frames * bands)
        var re = [Float](repeating: 0, count: fft), im = re
        var pow = [Float](repeating: 0, count: fft / 2 + 1)
        let base = x.startIndex
        for t in 0..<frames {
            for i in 0..<fft {
                let s = bitrev[i]
                re[i] = s < window ? x[base + t * hop + s] * hann[s] : 0
                im[i] = 0
            }
            var len = 2
            while len <= fft {
                let half = len / 2, step = fft / len
                var i = 0
                while i < fft {
                    for k in 0..<half {
                        let (wr, wi) = twiddle[k * step]
                        let a = i + k, b = a + half
                        let tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr
                        re[b] = re[a] - tr; im[b] = im[a] - ti
                        re[a] += tr; im[a] += ti
                    }
                    i += len
                }
                len <<= 1
            }
            for k in 0...(fft / 2) { pow[k] = re[k] * re[k] + im[k] * im[k] }
            for (b, (first, w)) in filters.enumerated() {
                var s: Float = 0
                for (j, v) in w.enumerated() { s += pow[first + j] * v }
                out[t * bands + b] = log(s + 1e-6)
            }
        }
        return out
    }
}
