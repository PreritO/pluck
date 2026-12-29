import Foundation
import simd

/// The best version of a thing: built by Claude in Blender, with its surfaces baked into pictures. See `workshop/`.
/// Parts are at real size, front facing +z, standing on 0. It's only points and JPEGs, so there's nothing in it that can run.
public struct Craft: Sendable {
    public struct Part: Sendable {
        public var name: String
        public var mesh: Mesh
        /// Under 1 for glass.
        public var opacity: Float
        /// Above 0 for lamps and screens that are on.
        public var glow: Float
    }
    /// What each picture says about the surface.
    public enum Kind: String, Codable, Sendable { case color, rough, metal, normal, occlusion }

    public var name: String
    public var camera: Model.Camera
    public var parts: [Part]
    public var pictures: [Kind: Data]
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>

    private struct Head: Decodable {
        struct Part: Decodable { var name: String; var points: Int; var triangles: Int; var opacity: Float; var glow: Float }
        struct Picture: Decodable { var kind: Kind; var bytes: Int }
        var name: String
        var camera: Model.Camera
        var parts: [Part]
        var images: [Picture]
    }

    /// Reads what `workshop/bench.py` writes: "PLK1", how long the description is, the description, points, ways they face, places on
    /// the pictures and triangles for each part, then the pictures. Made by a script nobody has checked, so anything odd is turned away.
    public init?(_ data: Data) {
        let data = data.startIndex == 0 ? data : Data(data)
        func words(_ from: Int, _ n: Int) -> [UInt32] {
            data.withUnsafeBytes { d in (0..<n).map { UInt32(littleEndian: d.loadUnaligned(fromByteOffset: from + $0 * 4, as: UInt32.self)) } }
        }
        guard data.count > 8, data.count < 22_000_000, data.starts(with: Data("PLK1".utf8)) else { return nil }
        let long = Int(words(4, 1)[0])
        guard long < 1_000_000, 8 + long <= data.count, let head = try? JSONDecoder().decode(Head.self, from: data[8..<(8 + long)]),
              (1...1000).contains(head.parts.count), head.images.count <= 5, head.name.count <= 60, head.camera.yaw.isFinite, head.camera.pitch.isFinite,
              head.parts.allSatisfy({ (3...1_500_000).contains($0.points) && (1...500_000).contains($0.triangles) && $0.name.count <= 60 && (0...1).contains($0.opacity) && (0...10).contains($0.glow) }),
              head.images.allSatisfy({ (1...30_000_000).contains($0.bytes) }),
              head.parts.reduce(0, { $0 + $1.triangles }) <= 500_000,
              8 + long + head.parts.reduce(0, { $0 + $1.points * 32 + $1.triangles * 12 }) + head.images.reduce(0, { $0 + $1.bytes }) == data.count else { return nil }
        var at = 8 + long, parts: [Part] = []
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for p in head.parts {
            let n = words(at, p.points * 8).map(Float.init(bitPattern:)), t = words(at + p.points * 32, p.triangles * 3)
            guard n.allSatisfy({ $0.isFinite && abs($0) < 50 }), t.allSatisfy({ $0 < p.points }) else { return nil }
            at += p.points * 32 + p.triangles * 12
            var m = Mesh()
            m.positions = (0..<p.points).map { SIMD3(n[$0 * 3], n[$0 * 3 + 1], n[$0 * 3 + 2]) }
            m.normals = (0..<p.points).map { i in let k = (p.points + i) * 3; return SIMD3(n[k], n[k + 1], n[k + 2]) }
            m.uvs = (0..<p.points).map { i in let k = p.points * 6 + i * 2; return SIMD2(n[k], n[k + 1]) }
            m.indices = t
            low = m.positions.reduce(low, simd_min)
            high = m.positions.reduce(high, simd_max)
            parts.append(Part(name: p.name, mesh: m, opacity: p.opacity, glow: p.glow))
        }
        var pictures: [Kind: Data] = [:]
        for i in head.images {
            pictures[i.kind] = data[at..<(at + i.bytes)]
            at += i.bytes
        }
        guard pictures[.color] != nil, (high - low).max() > 0.004 else { return nil }
        (name, camera, self.parts, self.pictures, self.low, self.high) = (head.name, head.camera, parts, pictures, low, high)
    }

    public var size: SIMD3<Float> { high - low }
}
