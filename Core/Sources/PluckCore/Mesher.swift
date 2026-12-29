import Foundation
import simd

public struct Mesh: Sendable {
    public var positions: [SIMD3<Float>] = []
    public var normals: [SIMD3<Float>] = []
    /// Metres across the surface, so patterns are the same size on every part.
    public var uvs: [SIMD2<Float>] = []
    public var indices: [UInt32] = []
}

/// Turns parts into triangles. Anything malformed is skipped or clamped, never trusted.
public enum Mesher {
    public struct Piece: Sendable { public var name: String; public var material: String; public var mesh: Mesh }

    static let maxTriangles = 300_000

    /// One piece per part, copies included, already in place.
    public static func build(_ model: Model) -> [Piece] {
        var left = maxTriangles
        return model.parts.prefix(300).compactMap { part in
            guard left > 0, var soup = surface(part), !soup.isEmpty else { return nil }
            let place = placement(part)
            soup = soup.map { t in Tri(place(t.a), place(t.b), place(t.c)) }
            var all = soup
            let axes = part.mirror ?? ""
            if axes.contains("x") { all += all.map { $0.flipped(SIMD3(-1, 1, 1)) } }
            if axes.contains("z") { all += all.map { $0.flipped(SIMD3(1, 1, -1)) } }
            all = all.filter { $0.isSane }
            // A few numbers can describe millions of triangles, so the whole object has a budget.
            guard all.count <= left else { left = 0; return nil }
            left -= all.count
            return all.isEmpty ? nil : Piece(name: part.name, material: part.material, mesh: finish(all))
        }
    }

    public static func bounds(_ pieces: [Piece]) -> (low: SIMD3<Float>, high: SIMD3<Float>)? {
        let all = pieces.flatMap(\.mesh.positions)
        guard let first = all.first else { return nil }
        return all.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }

    // MARK: Shapes

    struct Tri {
        var a, b, c: SIMD3<Float>
        init(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) { self.a = a; self.b = b; self.c = c }
        func flipped(_ s: SIMD3<Float>) -> Tri { Tri(a * s, c * s, b * s) }
        var isSane: Bool {
            let m = simd_max(simd_abs(a), simd_max(simd_abs(b), simd_abs(c)))
            return m.x < 20 && m.y < 20 && m.z < 20 && simd_length_squared(simd_cross(b - a, c - a)) > 1e-14
        }
    }

    private static func placement(_ p: Model.Part) -> (SIMD3<Float>) -> SIMD3<Float> {
        let at = vec(p.position) ?? .zero, r = (vec(p.rotation) ?? .zero) * .pi / 180
        let q = simd_quatf(angle: r.z, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: r.y, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: r.x, axis: SIMD3(1, 0, 0))
        return { q.act($0) + at }
    }

    private static func vec(_ v: [Float]?) -> SIMD3<Float>? {
        guard let v, v.count >= 3, v.allSatisfy(\.isFinite) else { return nil }
        return SIMD3(v[0], v[1], v[2])
    }

    private static func surface(_ p: Model.Part) -> [Tri]? {
        switch p.shape {
        case .box:
            guard let s = vec(p.size), s.min() > 0 else { return nil }
            return box(s, radius: p.radius ?? 0, puff: (p.puff ?? 0).clamped(0, 1))
        case .ellipsoid:
            guard let s = vec(p.size), s.min() > 0 else { return nil }
            return grid(rows: 25, cols: 41) { i, j in
                let v = Float(i) / 24 * .pi, u = Float(j) / 40 * 2 * .pi
                return SIMD3(sin(v) * cos(u), cos(v), sin(v) * sin(u)) * s / 2
            }
        case .cylinder:
            guard let h = p.height, h > 0, let r = p.radius, r > 0 else { return nil }
            let top = max(p.topRadius ?? r, 0), e = min(0.004, r * 0.3, h * 0.3)
            return lathe([[0, -h / 2], [max(r - e, 0), -h / 2], [r, -h / 2 + e], [top, h / 2 - e], [max(top - e, 0), h / 2], [0, h / 2]])
        case .lathe:
            guard var pts = p.points?.prefix(400).filter({ $0.count >= 2 && $0.allSatisfy(\.isFinite) }), pts.count > 1 else { return nil }
            if p.smooth ?? true { pts = curve(pts.map { SIMD3($0[0], $0[1], 0) }, closed: false, steps: 8).map { [max($0.x, 0), $0.y] } }
            return lathe(pts)
        case .tube:
            let raw = p.points?.prefix(400).compactMap(vec) ?? []
            guard raw.count > 1, let r = p.radius, r > 0 else { return nil }
            let closed = p.closed ?? false
            return tube(p.smooth ?? true ? curve(raw, closed: closed, steps: 10) : raw, radius: r, flat: p.flat, closed: closed)
        case .extrude:
            guard let raw = p.points?.prefix(400).filter({ $0.count >= 2 && $0.allSatisfy(\.isFinite) }), raw.count > 2, let d = p.depth, d > 0 else { return nil }
            var o = raw.map { SIMD2($0[0], $0[1]) }
            if p.smooth ?? false { o = curve(o.map { SIMD3($0, 0) }, closed: true, steps: 8).map { SIMD2($0.x, $0.y) } }
            return extrude(o, depth: d)
        case .sheet:
            guard let rows = p.rows?.prefix(24).map({ $0.prefix(24).compactMap(vec) }), rows.count > 1, let n = rows.first?.count, n > 1,
                  rows.allSatisfy({ $0.count == n }) else { return nil }
            return sheet(rows, thickness: max(p.thickness ?? 0.01, 0.001))
        }
    }

    private static func grid(rows: Int, cols: Int, _ f: (Int, Int) -> SIMD3<Float>) -> [Tri] {
        let p = (0..<rows).map { i in (0..<cols).map { f(i, $0) } }
        return (0..<rows - 1).flatMap { i in (0..<cols - 1).flatMap { j in
            [Tri(p[i][j], p[i][j + 1], p[i + 1][j]), Tri(p[i][j + 1], p[i + 1][j + 1], p[i + 1][j])]
        } }
    }

    private static func box(_ size: SIMD3<Float>, radius: Float, puff: Float) -> [Tri] {
        let half = size / 2, r = radius.clamped(0, half.min())
        // Dense near the edges, where the rounding is.
        func stops(_ h: Float) -> [Float] {
            let edge: [Float] = r > 0.0005 ? (0...5).map { r * (1 - cos(Float($0) / 5 * .pi / 2)) } : [0]
            let inner = max(h - r, 0), mid = puff > 0 ? 10 : 2
            let low = edge.map { -h + $0 }
            let middle = (1..<mid).map { -inner + 2 * inner * Float($0) / Float(mid) }
            return low + middle + low.reversed().map { -$0 }
        }
        func shape(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let core = simd_clamp(p, -(half - r), half - r)
            let away = p - core
            var q = r > 0.0005 && simd_length(away) > 1e-7 ? core + simd_normalize(away) * r : p
            if puff > 0 {
                let u = p / half, w = 1 - u * u
                q.y += u.y * w.x.squareRoot() * w.z.squareRoot() * puff * half.y * 0.7
                q.x += u.x * w.y * w.z.squareRoot() * puff * half.y * 0.25
                q.z += u.z * w.y * w.x.squareRoot() * puff * half.y * 0.25
            }
            return q
        }
        var out: [Tri] = []
        for axis in 0..<3 {
            let a = (axis + 1) % 3, b = (axis + 2) % 3, sa = stops(half[a]), sb = stops(half[b])
            for side: Float in [-1, 1] {
                let face = grid(rows: sa.count, cols: sb.count) { i, j in
                    var p = SIMD3<Float>.zero
                    p[axis] = side * half[axis]; p[a] = sa[i]; p[b] = sb[j]
                    return shape(p)
                }
                out += side > 0 ? face.map { Tri($0.a, $0.c, $0.b) } : face
            }
        }
        return out
    }

    private static func lathe(_ profile: [[Float]]) -> [Tri] {
        let n = 48
        // Work bottom to top so the outside faces out, whichever way it was drawn.
        let up = (profile.last?[1] ?? 0) >= (profile.first?[1] ?? 0)
        let p = up ? profile : profile.reversed()
        return grid(rows: p.count, cols: n + 1) { i, j in
            let a = Float(j % n) / Float(n) * 2 * .pi
            return SIMD3(p[i][0] * sin(a), p[i][1], p[i][0] * cos(a))
        }
    }

    private static func tube(_ path: [SIMD3<Float>], radius: Float, flat: Float?, closed: Bool) -> [Tri] {
        let n = flat == nil ? 14 : 8, count = path.count
        var up = SIMD3<Float>(0, 1, 0), rings: [[SIMD3<Float>]] = []
        for i in 0..<count {
            let before = path[closed ? (i + count - 1) % count : max(i - 1, 0)], after = path[closed ? (i + 1) % count : min(i + 1, count - 1)]
            let along = simd_length(after - before) > 1e-6 ? simd_normalize(after - before) : SIMD3(0, 1, 0)
            // Carry the frame along the path so the tube doesn't twist.
            var side = simd_cross(up, along)
            if simd_length(side) < 0.05 { side = simd_cross(abs(along.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 0, 1), along) }
            side = simd_normalize(side)
            up = simd_normalize(simd_cross(along, side))
            let w = (flat ?? 0) / 2
            rings.append(flat == nil
                ? (0..<n).map { let a = Float($0) / Float(n) * 2 * .pi; return path[i] + (side * cos(a) + up * sin(a)) * radius }
                : [(1, -0.6), (1, 0.6), (0.94, 1), (-0.94, 1), (-1, 0.6), (-1, -0.6), (-0.94, -1), (0.94, -1)]
                    .map { path[i] + side * Float($0.0) * w + up * Float($0.1) * radius })
        }
        if closed, let first = rings.first { rings.append(first) }
        var out = grid(rows: rings.count, cols: n + 1) { rings[$0][$1 % n] }.map { Tri($0.a, $0.b, $0.c) }
        if !closed, let a = rings.first, let b = rings.last {
            for k in 0..<n {
                out.append(Tri(path[0], a[(k + 1) % n], a[k]))
                out.append(Tri(path[count - 1], b[k], b[(k + 1) % n]))
            }
        }
        return out
    }

    private static func extrude(_ outline: [SIMD2<Float>], depth: Float) -> [Tri] {
        var o = outline
        let area = o.indices.reduce(Float(0)) { let a = o[$1], b = o[($1 + 1) % o.count]; return $0 + a.x * b.y - b.x * a.y }
        if area < 0 { o.reverse() }
        let z = depth / 2
        var out = ears(o).flatMap { t in
            [Tri(SIMD3(o[t.0], z), SIMD3(o[t.1], z), SIMD3(o[t.2], z)), Tri(SIMD3(o[t.0], -z), SIMD3(o[t.2], -z), SIMD3(o[t.1], -z))]
        }
        for i in o.indices {
            let a = o[i], b = o[(i + 1) % o.count]
            out.append(Tri(SIMD3(a, -z), SIMD3(b, -z), SIMD3(b, z)))
            out.append(Tri(SIMD3(a, -z), SIMD3(b, z), SIMD3(a, z)))
        }
        return out
    }

    /// Cuts an anticlockwise outline into triangles.
    private static func ears(_ p: [SIMD2<Float>]) -> [(Int, Int, Int)] {
        func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        var left = Array(p.indices.prefix(600)), out: [(Int, Int, Int)] = []
        while left.count > 3 {
            let found = left.indices.first { k in
                let a = left[(k + left.count - 1) % left.count], b = left[k], c = left[(k + 1) % left.count]
                guard cross(p[a], p[b], p[c]) > 0 else { return false }
                return !left.contains { $0 != a && $0 != b && $0 != c && cross(p[a], p[b], p[$0]) >= 0 && cross(p[b], p[c], p[$0]) >= 0 && cross(p[c], p[a], p[$0]) >= 0 }
            } ?? 0
            out.append((left[(found + left.count - 1) % left.count], left[found], left[(found + 1) % left.count]))
            left.remove(at: found)
        }
        if left.count == 3 { out.append((left[0], left[1], left[2])) }
        return out
    }

    private static func sheet(_ rows: [[SIMD3<Float>]], thickness: Float) -> [Tri] {
        let across = rows.map { curve($0, closed: false, steps: 6) }
        let cols = across[0].count
        let lines = (0..<cols).map { j in curve(across.map { $0[j] }, closed: false, steps: 6) }
        let n = lines[0].count
        func at(_ i: Int, _ j: Int) -> SIMD3<Float> { lines[j][i] }
        func normal(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let v = simd_cross(at(i, min(j + 1, cols - 1)) - at(i, max(j - 1, 0)), at(min(i + 1, n - 1), j) - at(max(i - 1, 0), j))
            return simd_length(v) > 1e-9 ? simd_normalize(v) : SIMD3(0, 1, 0)
        }
        let t = thickness / 2
        let front = grid(rows: n, cols: cols) { at($0, $1) + normal($0, $1) * t }
        let back = grid(rows: n, cols: cols) { at($0, $1) - normal($0, $1) * t }.map { Tri($0.a, $0.c, $0.b) }
        let rim = (0..<cols).map { (0, $0) } + (1..<n).map { ($0, cols - 1) } + (0..<cols - 1).reversed().map { (n - 1, $0) } + (0..<n - 1).reversed().map { ($0, 0) }
        let edge = grid(rows: 2, cols: rim.count) { k, m in at(rim[m].0, rim[m].1) + normal(rim[m].0, rim[m].1) * (k == 0 ? -t : t) }
        return front + back + edge
    }

    /// A smooth curve through every point.
    private static func curve(_ p: [SIMD3<Float>], closed: Bool, steps: Int) -> [SIMD3<Float>] {
        guard p.count > 2 else { return p }
        let n = p.count
        func at(_ i: Int) -> SIMD3<Float> {
            if closed { return p[(i % n + n) % n] }
            if i < 0 { return p[0] * 2 - p[1] }
            return i >= n ? p[n - 1] * 2 - p[n - 2] : p[i]
        }
        var out: [SIMD3<Float>] = []
        for i in 0..<(closed ? n : n - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            for s in 0..<steps {
                let t = Float(s) / Float(steps), t2 = t * t, t3 = t2 * t
                let k0 = b * 2 + (c - a) * t, k1 = (a * 2 - b * 5 + c * 4 - d) * t2, k2 = (b * 3 - a - c * 3 + d) * t3
                out.append((k0 + k1 + k2) * 0.5)
            }
        }
        if !closed { out.append(p[n - 1]) }
        return out
    }

    // MARK: Finish

    /// Smooths shading across gentle bends, keeps real corners crisp, and lays out the pattern.
    private static func finish(_ soup: [Tri]) -> Mesh {
        struct Key: Hashable { var x, y, z: Int32 }
        func key(_ p: SIMD3<Float>) -> Key { let q = (p * 20_000).rounded(.toNearestOrEven); return Key(x: Int32(q.x), y: Int32(q.y), z: Int32(q.z)) }
        let faces = soup.map { simd_cross($0.b - $0.a, $0.c - $0.a) }
        var around: [Key: [Int]] = [:]
        for (i, t) in soup.enumerated() { for p in [t.a, t.b, t.c] { around[key(p), default: []].append(i) } }
        var m = Mesh()
        m.positions.reserveCapacity(soup.count * 3)
        for (i, t) in soup.enumerated() {
            let own = simd_normalize(faces[i])
            for p in [t.a, t.b, t.c] {
                var n = SIMD3<Float>.zero
                for j in around[key(p)]!.prefix(160) where simd_dot(simd_normalize(faces[j]), own) > 0.76 { n += faces[j] }
                m.positions.append(p)
                m.normals.append(simd_length(n) > 0 ? simd_normalize(n) : own)
                let a = simd_abs(own)
                m.uvs.append(a.x > a.y && a.x > a.z ? SIMD2(p.z, p.y) : a.y > a.z ? SIMD2(p.x, p.z) : SIMD2(p.x, p.y))
                m.indices.append(UInt32(m.indices.count))
            }
        }
        return m
    }
}
