import Foundation
import simd

/// Where the camera was and how it sees, for one frame.
public struct CameraView: Sendable {
    public var transform: simd_float4x4
    public var focal: SIMD2<Float>
    public var center: SIMD2<Float>
    public init(transform: simd_float4x4, focal: SIMD2<Float>, center: SIMD2<Float>) {
        self.transform = transform
        self.focal = focal
        self.center = center
    }

    /// Pixel plus distance to a point in the room. Camera looks down -z with y up.
    public func world(pixel: SIMD2<Float>, depth: Float) -> SIMD3<Float> {
        let p = (pixel - center) / focal * depth
        let w = transform * SIMD4(p.x, -p.y, -depth, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    public func local(_ world: SIMD3<Float>) -> SIMD3<Float> {
        let c = transform.inverse * SIMD4(world, 1)
        return SIMD3(c.x, c.y, c.z)
    }

    /// Hand distance judged from how big it looks.
    public func depth(pixelsPerMetre: Float) -> Float { (focal.x / pixelsPerMetre).clamped(0.12, 1.2) }

    /// How far a finger is from an object as seen on screen, in metres at the object's distance.
    /// Ignores depth on purpose: people judge a grab by what they see on the phone.
    public func apparentGap(pixel: SIMD2<Float>, to object: SIMD3<Float>) -> Float? {
        let o = local(object)
        guard o.z < -0.05 else { return nil }
        let finger = (pixel - center) / focal * -o.z
        return simd_distance(SIMD2(finger.x, -finger.y), SIMD2(o.x, o.y))
    }
}

/// How far away the hand is. Prefers LiDAR on the fingers, falls back to how big the hand looks, and
/// doesn't let one bad reading throw the photo across the room.
public struct HandDepth: Sendable {
    private var value: Float?
    private var time = 0.0
    private var surprises = 0
    public private(set) var usedLidar = false
    public init() {}

    public mutating func update(lidar: [Float], looks: Float?, time now: Double) -> Float? {
        var reading = looks
        usedLidar = false
        // Readings that slip past a finger land on the background, so trust the nearest group.
        if let near = lidar.min() {
            let group = lidar.filter { $0 < near + 0.05 }
            let mean = group.reduce(0, +) / Float(group.count)
            if looks == nil || mean < looks! * 1.8 { reading = mean; usedLidar = true }
        }
        guard let reading else { return now - time < 0.3 ? value : nil }
        guard let old = value, now - time < 0.3 else {
            value = reading; time = now; surprises = 0
            return reading
        }
        // Hands don't teleport. Believe a jump only once it has lasted.
        if abs(reading - old) > 0.07, surprises < 5 { surprises += 1; return old }
        surprises = 0
        let dt = Float(max(now - time, 0))
        value = old + (reading - old) * (1 - exp(-dt / 0.03))
        time = now
        return value
    }
}

extension Float {
    public func clamped(_ low: Float, _ high: Float) -> Float { Swift.min(Swift.max(self, low), high) }
}
