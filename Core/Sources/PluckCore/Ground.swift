import Foundation
import simd

/// Remembers where the floor is, so things always have somewhere to land, even when the phone is
/// pointing at a patch of room it hasn't measured yet.
public struct Ground: Sendable {
    private struct Plane { var height: Float, area: Float, isFloor: Bool }
    private var planes: [UUID: Plane] = [:]
    private var top = -Float.infinity
    /// Height of the floor, once it's been seen.
    public private(set) var floor: Float?
    /// A flat surface this far under the phone's highest point is the floor, not a desk.
    static let drop: Float = 0.9
    /// Furthest a thing lands when the spot is worked out and not measured.
    static let guessReach: Float = 3

    public init() {}

    public mutating func see(_ id: UUID, height: Float, area: Float, isFloor: Bool) {
        planes[id] = Plane(height: height, area: area, isFloor: isFloor)
        settle()
    }
    public mutating func forget(_ id: UUID) { planes[id] = nil; settle() }
    public mutating func look(from height: Float) {
        guard height > top + 0.02 else { return }
        top = height
        settle()
    }

    private mutating func settle() {
        let low = planes.values.filter { $0.height < top - 0.6 }
        let known = low.filter(\.isFloor).max { $0.area < $1.area }
            ?? low.filter { $0.area > 0.25 && $0.height < top - Self.drop }.min { $0.height < $1.height }
        // Keep the last answer if a plane goes away: floors don't.
        if let known { floor = known.height }
    }

    /// Where something let go along `ray` ends up. `hits` are measured flat spots on that line, nearest
    /// first. Big things skip tables. `wall` is how far off the nearest upright surface is.
    public func landing(_ ray: Ray, hits: [SIMD3<Float>], big: Bool, wall: Float? = nil) -> SIMD3<Float>? {
        let hits = hits.filter { $0.y < ray.origin.y - 0.1 && simd_distance($0, ray.origin) < 7 }
        if !big, let first = hits.first { return first }
        guard let floor, floor < ray.origin.y - 0.1 else { return hits.first { $0.y < ray.origin.y - Self.drop } }
        if let onFloor = hits.first(where: { abs($0.y - floor) < 0.15 }) { return onFloor }
        let flat = SIMD3(ray.direction.x, 0, ray.direction.z), across = simd_length(flat)
        let limit = min(Self.guessReach, max((wall ?? .infinity) - 0.4, 0.6))
        guard across > 1e-3 else { return ray.direction.y < 0 ? SIMD3(ray.origin.x, floor, ray.origin.z) : nil }
        let reach = ray.direction.y < -1e-3 ? (ray.origin.y - floor) / -ray.direction.y * across : .infinity
        let p = ray.origin + flat / across * min(reach, limit)
        return SIMD3(p.x, floor, p.z)
    }
}
