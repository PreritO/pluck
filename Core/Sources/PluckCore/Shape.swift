import CoreGraphics
import Foundation
import simd

/// A solid made from a cut-out picture by a small 3D model on the Mac. It wears that picture where the camera saw it, and what
/// the picture shows it's made of everywhere else. Better all round than a `Puff`, not as good as what Claude builds.
/// Measured like a `Puff`: one unit is the picture's side, and it stands on 0.
public struct Shape: Sendable {
    public var mesh: Mesh
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>
    public var skin: CGImage

    /// Reads what `fast3d/serve.py` writes: how many points and triangles and how long the skin is, points, where each sits on
    /// the skin, triangles, and the skin as a JPEG.
    /// It comes over the network, so anything odd is turned away.
    public init?(_ data: Data) {
        guard data.count >= 12 else { return nil }
        func words(_ from: Int, _ n: Int) -> [UInt32] {
            data.withUnsafeBytes { d in (0..<n).map { UInt32(littleEndian: d.loadUnaligned(fromByteOffset: from + $0 * 4, as: UInt32.self)) } }
        }
        let counts = words(0, 3).map(Int.init), n = counts[0], t = counts[1]
        guard (3...200_000).contains(n), (1...400_000).contains(t), (1...8_000_000).contains(counts[2]), data.count == 12 + n * 20 + t * 12 + counts[2],
              let skin = Canvas.jpeg(data.suffix(counts[2])) else { return nil }
        let numbers = words(12, n * 5).map(Float.init(bitPattern:))
        guard numbers.allSatisfy({ $0.isFinite && abs($0) < 10 }) else { return nil }
        var m = Mesh()
        m.positions = (0..<n).map { SIMD3(numbers[$0 * 3], numbers[$0 * 3 + 1], numbers[$0 * 3 + 2]) }
        m.uvs = (0..<n).map { SIMD2(numbers[n * 3 + $0 * 2], numbers[n * 3 + $0 * 2 + 1]) }
        m.indices = words(12 + n * 20, t * 3)
        guard m.indices.allSatisfy({ $0 < n }) else { return nil }
        // Every point faces the average way of the triangles around it, so the surface looks smooth. Where the skin has a seam
        // there are two points in one place, which have to agree or the seam would show.
        var places: [SIMD3<Float>: Int] = [:]
        let place = m.positions.indices.map { i in places[m.positions[i], default: i] == i ? { places[m.positions[i]] = i; return i }() : places[m.positions[i]]! }
        var out = [SIMD3<Float>](repeating: .zero, count: n)
        for i in stride(from: 0, to: t * 3, by: 3) {
            let a = Int(m.indices[i]), b = Int(m.indices[i + 1]), c = Int(m.indices[i + 2])
            let way = simd_cross(m.positions[b] - m.positions[a], m.positions[c] - m.positions[a])
            for p in [a, b, c] { out[place[p]] += way }
        }
        m.normals = place.map { simd_length(out[$0]) > 1e-12 ? simd_normalize(out[$0]) : SIMD3(0, 1, 0) }
        low = m.positions.reduce(m.positions[0], simd_min)
        high = m.positions.reduce(m.positions[0], simd_max)
        guard high.y - low.y > 0.01 else { return nil }
        mesh = m
        self.skin = skin
    }
}
