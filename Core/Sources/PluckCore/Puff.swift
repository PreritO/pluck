import CoreGraphics
import Foundation
import simd

/// Turns a cut-out picture into something with a body straight away, by blowing it up like a balloon. Wide parts
/// get deep and thin parts stay thin, so a lamp comes out round. The back is the front again, mirrored.
public struct Puff: Sendable {
    /// One unit across. `uvs` run 0 to 1 over the picture, from the bottom left.
    public var mesh: Mesh
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>

    /// `picture` is square with a clear background. `feet` is how far up it the object stands, 0 to 1.
    public init?(_ picture: CGImage, feet: Float, grid n: Int = 160) {
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = px.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .high
            c.draw(picture, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return nil }
        // Row 0 is the top of the picture.
        let solid = (0..<n * n).map { i in px[i * 4 + 3] > 90 && i % n > 0 && i % n < n - 1 && i / n > 0 && i / n < n - 1 }
        guard solid.contains(true) else { return nil }
        // The shape a stretched skin takes under even pressure. For a disc, its square root is exactly a ball.
        let step = 1 / Float(n - 1), push = 4 * step * step
        var h = [Float](repeating: 0, count: n * n)
        for _ in 0..<230 {
            for odd in 0..<2 {
                for y in 1..<n - 1 {
                    for x in stride(from: 1 + (y + odd) % 2, to: n - 1, by: 2) where solid[y * n + x] {
                        let i = y * n + x
                        h[i] += 1.95 * ((h[i - 1] + h[i + 1] + h[i - n] + h[i + n] + push) / 4 - h[i])
                    }
                }
            }
        }
        // A long bar would come out half as deep again as it is wide, so ease off.
        let k: Float = 0.8
        // Points just outside move in to where the picture really ends, so front and back meet in one clean line.
        var spot = (0..<n * n).map { SIMD2(Float($0 % n), Float($0 / n)) }
        for y in 0..<n {
            for x in 0..<n where !solid[y * n + x] {
                var sum = SIMD2<Float>.zero, count: Float = 0
                for v in max(y - 1, 0)...min(y + 1, n - 1) {
                    for u in max(x - 1, 0)...min(x + 1, n - 1) where solid[v * n + u] {
                        let inside = Float(px[(v * n + u) * 4 + 3]), outside = Float(px[(y * n + x) * 4 + 3])
                        let t = ((inside - 90) / max(inside - outside, 1)).clamped(0.05, 1)
                        sum += SIMD2(Float(u), Float(v)) + SIMD2(Float(x - u), Float(y - v)) * t
                        count += 1
                    }
                }
                if count > 0 { spot[y * n + x] = sum / count }
            }
        }
        var m = Mesh()
        low = SIMD3(repeating: .infinity)
        high = -low
        for side in [Float(1), -1] {
            for y in 0..<n {
                for x in 0..<n {
                    let i = y * n + x, z = k * max(h[i], 0).squareRoot(), u = spot[i].x * step, v = 1 - spot[i].y * step
                    let p = SIMD3(u - 0.5, v - feet, z * side)
                    let dx = h[y * n + min(x + 1, n - 1)] - h[y * n + max(x - 1, 0)], dy = h[max(y - 1, 0) * n + x] - h[min(y + 1, n - 1) * n + x]
                    let out = SIMD3(-dx / (2 * step) * k * k, -dy / (2 * step) * k * k, 2 * z * side)
                    m.positions.append(p)
                    m.normals.append(simd_length(out) > 1e-5 ? simd_normalize(out) : SIMD3(0, 0, side))
                    m.uvs.append(SIMD2(u, v))
                    if solid[i] { low = simd_min(low, p); high = simd_max(high, p) }
                }
            }
        }
        for y in 0..<n - 1 {
            for x in 0..<n - 1 {
                let a = y * n + x, b = a + 1, c = a + n, d = c + 1
                for t in [[a, c, b], [b, c, d]] where t.contains(where: { solid[$0] }) {
                    m.indices += t.map(UInt32.init)
                    m.indices += [t[0], t[2], t[1]].map { UInt32($0 + n * n) }
                }
            }
        }
        mesh = m
    }
}
