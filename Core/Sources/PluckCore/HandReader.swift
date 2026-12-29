import CoreVideo
import ImageIO
import Vision
import simd

/// Finds one hand in a camera frame with Apple's Vision. Not thread safe: use from one queue.
public final class HandReader {
    private let request: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 1
        return r
    }()
    private static let names: [Joint: VNHumanHandPoseObservation.JointName] = [
        .thumbTip: .thumbTip, .indexTip: .indexTip, .wrist: .wrist,
        .indexKnuckle: .indexMCP, .middleKnuckle: .middleMCP, .littleKnuckle: .littleMCP,
        .thumbJoint: .thumbIP, .indexTopJoint: .indexDIP, .indexMiddleJoint: .indexPIP,
    ]

    public init() {}

    /// `sideways` is true for iPhone camera frames, which arrive rotated when the phone is upright.
    public func read(_ buffer: CVPixelBuffer, time: Double, sideways: Bool = true) throws -> HandSample? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: sideways ? .right : .up)
        try handler.perform([request])
        guard let hand = request.results?.first else { return nil }
        let size = SIMD2(Float(CVPixelBufferGetWidth(buffer)), Float(CVPixelBufferGetHeight(buffer)))
        let found = try hand.recognizedPoints(.all)
        var joints: [Joint: JointPoint] = [:]
        for (joint, name) in Self.names {
            guard let p = found[name] else { continue }
            joints[joint] = JointPoint(
                Self.pixel(SIMD2(Float(p.location.x), Float(p.location.y)), size: size, sideways: sideways),
                confidence: p.confidence)
        }
        return HandSample(time: time, joints: joints, imageSize: size)
    }

    /// Vision answers in the upright picture, 0 to 1 from the bottom left. We need camera pixels.
    static func pixel(_ p: SIMD2<Float>, size: SIMD2<Float>, sideways: Bool) -> SIMD2<Float> {
        sideways ? SIMD2((1 - p.y) * size.x, (1 - p.x) * size.y) : SIMD2(p.x * size.x, (1 - p.y) * size.y)
    }
}
