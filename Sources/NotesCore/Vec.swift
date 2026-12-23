import Foundation

public enum Vec {
    public static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in
            for i in 0..<min(a.count, b.count) { s += a[i] * b[i] }
        } }
        return s
    }
    public static func normalized(_ a: [Float]) -> [Float] {
        let n = dot(a, a).squareRoot()
        return n > 1e-9 ? a.map { $0 / n } : a
    }
    /// Unit-length weighted mean of unit vectors.
    public static func weightedMean(_ v: [([Float], Double)]) -> [Float] {
        guard let d = v.first?.0.count else { return [] }
        var m = [Float](repeating: 0, count: d)
        for (x, w) in v where x.count == d {
            for i in 0..<d { m[i] += x[i] * Float(w) }
        }
        return normalized(m)
    }
}
