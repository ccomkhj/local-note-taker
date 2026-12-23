import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// A small neural network that turns a second or two of speech into a voice fingerprint: a unit vector that
/// points in a similar direction whenever the same person speaks. It knows nothing about words.
/// It was trained for this app (see docs/voice-model.md) and ships inside it, so nothing is downloaded.
public final class VoiceModel: @unchecked Sendable {
    public static let dimension = 192

    private struct Conv { var w: [Float]; var b: [Float]; var inC: Int; var outC: Int; var k: Int; var dil: Int; var stride: Int }
    private let first: Conv
    private let blocks: [Conv]
    private let top: Conv
    private let attW: [Float], attB: Float
    private let fcW: [Float], fcB: [Float]

    public enum LoadError: Error { case badFile }

    public convenience init(url: URL) throws { try self.init(data: Data(contentsOf: url)) }

    /// File layout: "LNV1", tensor count, then per tensor: rank, dims (UInt32 LE), values (Float16 LE).
    public init(data: Data) throws {
        let d = [UInt8](data)
        var p = 4
        guard d.count > 8, Array(d[0..<4]) == Array("LNV1".utf8) else { throw LoadError.badFile }
        func u32() throws -> Int {
            guard p + 4 <= d.count else { throw LoadError.badFile }
            defer { p += 4 }
            return Int(d[p]) | Int(d[p + 1]) << 8 | Int(d[p + 2]) << 16 | Int(d[p + 3]) << 24
        }
        var tensors: [([Int], [Float])] = []
        for _ in 0..<(try u32()) {
            let dims = try (0..<(try u32())).map { _ in try u32() }
            let n = dims.reduce(1, *)
            guard n >= 0, p + 2 * n <= d.count else { throw LoadError.badFile }
            tensors.append((dims, (0..<n).map { VoiceModel.half(UInt16(d[p + 2 * $0]) | UInt16(d[p + 2 * $0 + 1]) << 8) }))
            p += 2 * n
        }
        // For each convolution its weights, bias and [dilation, stride]; then attention w,b, fc w,b
        guard tensors.count >= 13, (tensors.count - 4) % 3 == 0 else { throw LoadError.badFile }
        func conv(_ i: Int) -> Conv {
            let (s, w) = tensors[i]
            return Conv(w: w, b: tensors[i + 1].1, inC: s[1], outC: s[0], k: s[2], dil: Int(tensors[i + 2].1[0]), stride: Int(tensors[i + 2].1[1]))
        }
        let n = (tensors.count - 4) / 3
        first = conv(0)
        blocks = (1..<(n - 1)).map { conv($0 * 3) }
        top = conv((n - 1) * 3)
        let r = n * 3
        attW = tensors[r].1; attB = tensors[r + 1].1[0]
        fcW = tensors[r + 2].1; fcB = tensors[r + 3].1
    }

    static func half(_ h: UInt16) -> Float {
        let s: UInt32 = UInt32(h & 0x8000) << 16, e = UInt32(h >> 10 & 0x1F), m = UInt32(h & 0x3FF)
        if e == 0 { return (s != 0 ? -1 : 1) * Float(m) * 0x1p-24 }
        return Float(bitPattern: s | (e == 31 ? 0xFF : e + 112) << 23 | m << 13)
    }

    /// `mel` is `[frames × 64]` from `VoiceFeatures`. Returns a unit vector.
    public func embed(mel: ArraySlice<Float>) -> [Float] {
        let B = VoiceFeatures.bands
        var T = mel.count / B
        // To [bands × frames], subtracting each band's mean over the window.
        var x = [Float](repeating: 0, count: mel.count)
        let base = mel.startIndex
        for b in 0..<B {
            var m: Float = 0
            for t in 0..<T { m += mel[base + t * B + b] }
            m /= Float(T)
            for t in 0..<T { x[b * T + t] = mel[base + t * B + b] - m }
        }
        x = run(first, x, T)
        T = x.count / first.outC
        for c in blocks {
            let y = run(c, x, T)
            for i in x.indices { x[i] += y[i] }
        }
        x = run(top, x, T)
        let P = top.outC
        // Attention-weighted mean and deviation over time.
        var att = [Float](repeating: attB, count: T)
        for c in 0..<P { let w = attW[c]; for t in 0..<T { att[t] += w * x[c * T + t] } }
        let mx = att.max() ?? 0
        var sum: Float = 0
        for t in 0..<T { att[t] = exp(att[t] - mx); sum += att[t] }
        var s = [Float](repeating: 0, count: 2 * P)
        for c in 0..<P {
            var a: Float = 0, q: Float = 0
            for t in 0..<T { let v = x[c * T + t], w = att[t] / sum; a += w * v; q += w * v * v }
            s[c] = a
            s[P + c] = max(q - a * a, 1e-5).squareRoot()
        }
        return Vec.normalized(VoiceModel.matmul(fcW, s, VoiceModel.dimension, 2 * P, 1, bias: fcB, relu: false))
    }

    private func run(_ c: Conv, _ x: [Float], _ T: Int) -> [Float] {
        if c.k == 1 { return VoiceModel.matmul(c.w, x, c.outC, c.inC, T, bias: c.b, relu: true) }
        // Lay the k shifted copies of the input out as rows, so the convolution is one matrix product.
        let n = (T + c.stride - 1) / c.stride
        var u = [Float](repeating: 0, count: c.inC * c.k * n)
        for i in 0..<c.inC {
            for k in 0..<c.k {
                let shift = (k - c.k / 2) * c.dil, row = (i * c.k + k) * n
                for t in 0..<n {
                    let s = t * c.stride + shift
                    if s >= 0 && s < T { u[row + t] = x[i * T + s] }
                }
            }
        }
        return VoiceModel.matmul(c.w, u, c.outC, c.inC * c.k, n, bias: c.b, relu: true)
    }

    /// `[m×k] · [k×n] + bias`, optionally clamped at zero.
    private static func matmul(_ a: [Float], _ b: [Float], _ m: Int, _ k: Int, _ n: Int, bias: [Float], relu: Bool) -> [Float] {
        var r = [Float](repeating: 0, count: m * n)
        #if canImport(Accelerate)
        vDSP_mmul(a, 1, b, 1, &r, 1, vDSP_Length(m), vDSP_Length(n), vDSP_Length(k))
        #else
        a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in r.withUnsafeMutableBufferPointer { r in
            for i in 0..<m { for j in 0..<k {
                let v = a[i * k + j]
                for t in 0..<n { r[i * n + t] += v * b[j * n + t] }
            } }
        } } }
        #endif
        for i in 0..<m {
            let o = bias[i]
            for t in 0..<n { let v = r[i * n + t] + o; r[i * n + t] = relu && v < 0 ? 0 : v }
        }
        return r
    }
}
