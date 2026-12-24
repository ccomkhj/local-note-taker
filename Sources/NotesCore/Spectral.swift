import Foundation

/// Groups voice fingerprints by who sounds like whom, and finds out how many people there are.
///
/// Every fingerprint is linked to the ones most like it. People then show up as parts of that network with many links
/// inside and few between, however far away from the microphone they sit; a fixed threshold for "the same voice" can't
/// do that. (Normalized-maximum-eigengap spectral clustering, Park et al. 2019.)
enum Spectral {
    static let most = 10

    /// A group number per vector. `x` are unit vectors.
    static func groups(_ x: [[Float]]) -> [Int] {
        let n = x.count
        guard n > 3, let d = x.first?.count else { return [Int](repeating: 0, count: n) }
        let flat = x.flatMap { $0 }
        // For every vector the others from most to least similar, as far as needed.
        let widest = min(n - 1, max(3, n / 5))
        var near = [Int32](repeating: 0, count: n * widest)
        flat.withUnsafeBufferPointer { p in
            var row = [Float](repeating: 0, count: n)
            for i in 0..<n {
                for j in 0..<n {
                    var s: Float = 0
                    let a = i * d, b = j * d
                    for k in 0..<d { s += p[a + k] * p[b + k] }
                    row[j] = s
                }
                row[i] = 2 // itself first
                let order = (0..<n).sorted { row[$0] != row[$1] ? row[$0] > row[$1] : $0 < $1 }
                for k in 0..<widest { near[i * widest + k] = Int32(order[k]) }
            }
        }
        // How many links each gets matters; the number that makes the groups stand out most clearly wins.
        var best: (score: Double, k: Int, vectors: [[Double]])?, tried = Set<Int>()
        for f in [0.01, 0.02, 0.03, 0.05, 0.08, 0.12, 0.2] {
            let p = min(max(3, Int(Double(n) * f)), widest)
            guard tried.insert(p).inserted else { continue }
            let (values, vectors) = lowest(near, n: n, stride: widest, links: p, count: min(most + 1, n))
            var k = 1, gap = -1.0
            for i in 1..<values.count where values[i] - values[i - 1] > gap { gap = values[i] - values[i - 1]; k = i }
            let score = Double(p) / Double(n) / (gap / (values.last! + 1e-9) + 1e-9)
            if best == nil || score < best!.score { best = (score, k, vectors) }
        }
        guard let best, best.k > 1 else { return [Int](repeating: 0, count: n) }
        let rows = (0..<n).map { i -> [Double] in
            let v = (0..<best.k).map { best.vectors[$0][i] }, l = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return l > 1e-12 ? v.map { $0 / l } : v
        }
        return kMeans(rows, best.k)
    }

    /// The smallest eigenvalues, with their vectors, of the network's normalized Laplacian. Block Krylov iteration: also
    /// right when the network falls apart into separate pieces, which is what clearly different voices do.
    private static func lowest(_ near: [Int32], n: Int, stride: Int, links p: Int, count: Int) -> ([Double], [[Double]]) {
        var degree = [Double](repeating: Double(p) / 2, count: n)
        for i in 0..<n { for k in 0..<p { degree[Int(near[i * stride + k])] += 0.5 } }
        let scale = degree.map { 1 / $0.squareRoot() }
        /// (I + D^-½ B D^-½) v: its largest eigenvalues are the Laplacian's smallest.
        func apply(_ v: [Double]) -> [Double] {
            var s = [Double](repeating: 0, count: n), o = s
            for i in 0..<n { s[i] = v[i] * scale[i] }
            near.withUnsafeBufferPointer { near in
                for i in 0..<n {
                    var a = 0.0
                    let half = s[i] * 0.5, base = i * stride
                    for k in 0..<p { let j = Int(near[base + k]); a += s[j]; o[j] += half }
                    o[i] += a * 0.5
                }
            }
            for i in 0..<n { o[i] = v[i] + o[i] * scale[i] }
            return o
        }
        var random = Random(seed: 7), basis: [[Double]] = [], images: [[Double]] = []
        func add(_ v: [Double]) -> Bool {
            var v = v
            let before = dot(v, v).squareRoot()
            for _ in 0..<2 { for b in basis { let c = dot(b, v); for i in 0..<n { v[i] -= c * b[i] } } }
            let l = dot(v, v).squareRoot()
            guard l > 1e-8 * max(before, 1e-300) else { return false }
            basis.append(v.map { $0 / l })
            return true
        }
        let block = min(count + 2, n), limit = min(n, block * 12)
        for _ in 0..<block { _ = add((0..<n).map { _ in random.next() - 0.5 }) }
        var done = 0
        while done < basis.count {
            images.append(apply(basis[done]))
            if basis.count < limit { _ = add(images[done]) }
            done += 1
        }
        let m = basis.count
        var h = [[Double]](repeating: [Double](repeating: 0, count: m), count: m)
        for i in 0..<m { for j in 0...i { let v = dot(basis[i], images[j]); h[i][j] = v; h[j][i] = v } }
        let (values, vectors) = eigen(h)
        let order = values.indices.sorted { values[$0] > values[$1] }.prefix(count)
        return (order.map { max(0, 2 - values[$0]) }, order.map { k in
            var v = [Double](repeating: 0, count: n)
            for j in 0..<m { let c = vectors[j][k]; for i in 0..<n { v[i] += c * basis[j][i] } }
            return v
        })
    }

    /// Eigenvalues and eigenvectors (as columns) of a small symmetric matrix, by Jacobi rotations.
    private static func eigen(_ input: [[Double]]) -> ([Double], [[Double]]) {
        let n = input.count
        var a = input, v = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0 } }
        for _ in 0..<30 {
            var off = 0.0
            for i in 0..<n { for j in 0..<i { off += a[i][j] * a[i][j] } }
            if off < 1e-18 { break }
            for p in 0..<n { for q in (p + 1)..<max(n, p + 1) where abs(a[p][q]) > 1e-14 {
                let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                let t = (theta < 0 ? -1.0 : 1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                // Rows, then the mirrored columns; `v` is kept transposed so that this stays in memory order.
                for k in 0..<n { let x = a[p][k], y = a[q][k]; a[p][k] = c * x - s * y; a[q][k] = s * x + c * y }
                for k in 0..<n { let x = a[k][p], y = a[k][q]; a[k][p] = c * x - s * y; a[k][q] = s * x + c * y }
                for k in 0..<n { let x = v[p][k], y = v[q][k]; v[p][k] = c * x - s * y; v[q][k] = s * x + c * y }
            } }
        }
        return ((0..<n).map { a[$0][$0] }, (0..<n).map { i in (0..<n).map { v[$0][i] } })
    }

    private static func kMeans(_ x: [[Double]], _ k: Int) -> [Int] {
        var random = Random(seed: 11), best: (cost: Double, of: [Int])?
        func distance(_ a: [Double], _ b: [Double]) -> Double { var s = 0.0; for i in a.indices { s += (a[i] - b[i]) * (a[i] - b[i]) }; return s }
        for _ in 0..<8 {
            var centers = [x[min(x.count - 1, Int(random.next() * Double(x.count)))]]
            var gap = x.map { distance($0, centers[0]) }
            while centers.count < k { // the next one far from those there are
                var r = random.next() * gap.reduce(0, +), i = 0
                while i < x.count - 1, r > gap[i] { r -= gap[i]; i += 1 }
                centers.append(x[i])
                for j in x.indices { gap[j] = min(gap[j], distance(x[j], x[i])) }
            }
            var of = [Int](repeating: -1, count: x.count), cost = 0.0
            for _ in 0..<50 {
                var changed = false
                cost = 0
                for i in x.indices {
                    var b = 0, s = Double.infinity
                    for c in 0..<k { let e = distance(x[i], centers[c]); if e < s { s = e; b = c } }
                    if of[i] != b { of[i] = b; changed = true }
                    cost += s
                }
                if !changed { break }
                var sum = [[Double]](repeating: [Double](repeating: 0, count: k), count: k), size = [Double](repeating: 0, count: k)
                for i in x.indices { size[of[i]] += 1; for j in 0..<k { sum[of[i]][j] += x[i][j] } }
                for c in 0..<k where size[c] > 0 { centers[c] = sum[c].map { $0 / size[c] } }
            }
            if best == nil || cost < best!.cost - 1e-12 { best = (cost, of) }
        }
        return best!.of
    }

    private static func dot(_ a: [Double], _ b: [Double]) -> Double {
        var s = 0.0
        a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in for i in 0..<a.count { s += a[i] * b[i] } } }
        return s
    }

    /// The same numbers every time, so that the same recording always gives the same speakers.
    private struct Random {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
