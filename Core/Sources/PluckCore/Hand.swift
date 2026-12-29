import simd

public enum Joint: String, CaseIterable, Sendable {
    case thumbTip, indexTip, wrist, indexKnuckle, middleKnuckle, littleKnuckle
}

public struct JointPoint: Sendable {
    /// Pixels in the camera's own landscape image, origin top left.
    public var position: SIMD2<Float>
    public var confidence: Float
    public init(_ position: SIMD2<Float>, confidence: Float) {
        self.position = position
        self.confidence = confidence
    }
}

/// One look at the hand. `time` is when the camera took the frame, not when we finished reading it.
public struct HandSample: Sendable {
    public var time: Double
    public var joints: [Joint: JointPoint]
    public init(time: Double, joints: [Joint: JointPoint]) {
        self.time = time
        self.joints = joints
    }

    static let minConfidence: Float = 0.3
    /// Wrist to middle knuckle on an average adult hand, in metres.
    static let palmMetres: Float = 0.095

    func point(_ joint: Joint) -> SIMD2<Float>? {
        guard let p = joints[joint], p.confidence >= Self.minConfidence else { return nil }
        return p.position
    }

    /// Palm length in pixels. A tilted palm looks short, so take the longer of two measurements.
    public var palmPixels: Float? {
        var best: Float = 0
        if let a = point(.wrist), let b = point(.middleKnuckle) { best = simd_distance(a, b) }
        if let a = point(.indexKnuckle), let b = point(.littleKnuckle) {
            best = max(best, simd_distance(a, b) * 1.45)
        }
        return best > 8 ? best : nil
    }

    /// Gap between thumb and index tips, as a fraction of palm length. Works at any distance.
    public var pinchRatio: Float? {
        guard let t = point(.thumbTip), let i = point(.indexTip), let palm = palmPixels else { return nil }
        return simd_distance(t, i) / palm
    }

    public var pinchPixel: SIMD2<Float>? {
        guard let t = point(.thumbTip), let i = point(.indexTip) else { return nil }
        return (t + i) / 2
    }
}
