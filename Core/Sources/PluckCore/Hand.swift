import simd

public enum Joint: String, CaseIterable, Sendable {
    case thumbTip, indexTip, wrist, indexKnuckle, middleKnuckle, littleKnuckle
    case thumbJoint, indexTopJoint, indexMiddleJoint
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
    /// Size of the camera picture. Lets us ignore joints Vision guessed at its edge.
    public var imageSize: SIMD2<Float>?
    public init(time: Double, joints: [Joint: JointPoint], imageSize: SIMD2<Float>? = nil) {
        self.imageSize = imageSize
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

    /// Like `point`, but nil near the picture's edge: when the palm is out of view, Vision piles its
    /// joints up there.
    private func inView(_ joint: Joint) -> SIMD2<Float>? {
        guard let p = point(joint) else { return nil }
        if let size = imageSize {
            let margin = size.min() * 0.06
            guard p.min() > margin, p.x < size.x - margin, p.y < size.y - margin else { return nil }
        }
        return p
    }

    /// Palm length in pixels. A tilted palm looks short, so take the longer of two measurements.
    /// Often nil: close up, only the fingers fit in the picture.
    public var palmPixels: Float? {
        var best: Float = 0
        if let a = inView(.wrist), let b = inView(.middleKnuckle) { best = simd_distance(a, b) }
        if let a = inView(.indexKnuckle), let b = inView(.littleKnuckle) {
            best = max(best, simd_distance(a, b) * 1.45)
        }
        return best > 8 ? best : nil
    }

    /// How big the hand looks. Falls back to finger bones when the palm is out of view.
    public var pixelsPerMetre: Float? {
        if let palm = palmPixels { return palm / Self.palmMetres }
        var best: Float = 0
        if let a = point(.thumbTip), let b = point(.thumbJoint) { best = simd_distance(a, b) / 0.030 }
        if let a = point(.indexTip), let b = point(.indexMiddleJoint) { best = max(best, simd_distance(a, b) / 0.044) }
        return best > 80 ? best : nil
    }

    /// Gap between thumb and index tips, as a fraction of palm length. Works at any distance.
    public var pinchRatio: Float? { pixelsPerMetre.flatMap(pinchRatio(pixelsPerMetre:)) }

    public func pinchRatio(pixelsPerMetre: Float) -> Float? {
        guard let t = point(.thumbTip), let i = point(.indexTip) else { return nil }
        return simd_distance(t, i) / pixelsPerMetre / Self.palmMetres
    }

    /// Where to measure distance: on the fingers, never the gap between them, which shows the background.
    public var fingerPixels: [SIMD2<Float>] {
        [.thumbTip, .thumbJoint, .indexTip, .indexTopJoint].compactMap(point)
    }

    public var pinchPixel: SIMD2<Float>? {
        guard let t = point(.thumbTip), let i = point(.indexTip) else { return nil }
        return (t + i) / 2
    }
}
