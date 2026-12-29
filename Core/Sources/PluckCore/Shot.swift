import CoreGraphics
import simd

/// One upright camera picture and where the phone was when it was taken, so a spot in it can be found in the room.
public struct Shot: Sendable {
    var camera: simd_float4x4
    var focal: SIMD2<Float>
    var middle: SIMD2<Float>
    /// Width and height of the upright picture, in pixels.
    public var size: SIMD2<Float>

    /// `focal` and `middle` are the camera's own, for its picture lying on its side as the sensor sees it.
    public init(camera: simd_float4x4, focal: SIMD2<Float>, middle: SIMD2<Float>, size: SIMD2<Float>) {
        self.camera = camera; self.focal = focal; self.middle = middle; self.size = size
    }

    private var back: SIMD3<Float> { simd_normalize(SIMD3(camera.columns.2.x, camera.columns.2.y, camera.columns.2.z)) }

    /// `p` is in pixels from the top left of the upright picture.
    public func ray(_ p: SIMD2<Float>) -> Ray {
        // Upright is the sensor's picture turned a quarter clockwise.
        let u = p.y, v = size.x - p.x
        let d = camera * SIMD4((u - middle.x) / focal.x, -(v - middle.y) / focal.y, -1, 0), o = camera.columns.3
        return Ray(origin: SIMD3(o.x, o.y, o.z), direction: SIMD3(d.x, d.y, d.z))
    }

    /// Where a direction in the room falls in the picture. Nil behind the phone.
    public func pixel(_ direction: SIMD3<Float>) -> SIMD2<Float>? {
        let d = camera.inverse * SIMD4(direction, 0)
        guard d.z < -1e-4 else { return nil }
        let u = middle.x + focal.x * d.x / -d.z, v = middle.y - focal.y * d.y / -d.z
        return SIMD2(size.x - v, u)
    }

    /// Part of the picture as a surface in the room, square to the phone, passing through `point`.
    public func pose(of r: CGRect, through point: SIMD3<Float>) -> ScreenPose {
        func at(_ x: CGFloat, _ y: CGFloat) -> SIMD3<Float> {
            let line = ray(SIMD2(Float(x), Float(y)))
            return line.at(simd_dot(point - line.origin, back) / simd_dot(line.direction, back))
        }
        let across = at(r.maxX, r.midY) - at(r.minX, r.midY), down = at(r.midX, r.maxY) - at(r.midX, r.minY)
        let x = simd_normalize(across), z = simd_cross(x, back)
        return ScreenPose(transform: simd_float4x4(SIMD4(x, 0), SIMD4(back, 0), SIMD4(z, 0), SIMD4(at(r.midX, r.midY), 1)), size: SIMD2(simd_length(across), simd_length(down)))
    }
}
