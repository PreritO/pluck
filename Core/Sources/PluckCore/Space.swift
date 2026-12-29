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

    /// Hand distance judged from how big the palm looks.
    public func depth(palmPixels: Float) -> Float {
        (focal.x * HandSample.palmMetres / palmPixels).clamped(0.12, 1.2)
    }

    /// How far a finger is from an object as seen on screen, in metres at the object's distance.
    /// Ignores depth on purpose: people judge a grab by what they see on the phone.
    public func apparentGap(pixel: SIMD2<Float>, to object: SIMD3<Float>) -> Float? {
        let o = local(object)
        guard o.z < -0.05 else { return nil }
        let finger = (pixel - center) / focal * -o.z
        return simd_distance(SIMD2(finger.x, -finger.y), SIMD2(o.x, o.y))
    }
}

/// Uses the LiDAR reading only when it roughly agrees with palm size. Thin fingers often make LiDAR
/// return the wall behind them.
public func fuseDepth(lidar: Float?, palm: Float) -> Float {
    guard let lidar, lidar > palm * 0.65, lidar < palm * 1.5 else { return palm }
    return lidar
}

extension Float {
    public func clamped(_ low: Float, _ high: Float) -> Float { Swift.min(Swift.max(self, low), high) }
}
