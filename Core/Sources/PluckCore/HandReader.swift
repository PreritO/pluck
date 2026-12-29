import CoreImage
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

    /// How much border to add on the second try, as a share of the picture.
    static let border: Float = 0.25
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var bordered: CVPixelBuffer?
    private var borderWorkedLast = false

    /// `sideways` is true for iPhone camera frames, which arrive rotated when the phone is upright.
    ///
    /// Vision often misses a hand that is cut off by the picture's edge, which is how people hold their
    /// hand up close. Adding a plain border around the picture brings many of those back (58% to 77% of
    /// frames on the first carry clip), so try both, starting with whichever worked last.
    public func read(_ buffer: CVPixelBuffer, time: Double, sideways: Bool = true) throws -> HandSample? {
        var fallback: HandSample?
        for withBorder in [borderWorkedLast, !borderWorkedLast] {
            guard let sample = try look(buffer, time: time, sideways: sideways, withBorder: withBorder) else { continue }
            if sample.pinchPixel != nil {
                borderWorkedLast = withBorder
                return sample
            }
            fallback = fallback ?? sample
        }
        return fallback
    }

    private func look(_ buffer: CVPixelBuffer, time: Double, sideways: Bool, withBorder: Bool) throws -> HandSample? {
        guard let image = withBorder ? addBorder(buffer) : buffer else { return nil }
        let handler = VNImageRequestHandler(cvPixelBuffer: image, orientation: sideways ? .right : .up)
        try handler.perform([request])
        guard let hand = request.results?.first else { return nil }
        let size = SIMD2(Float(CVPixelBufferGetWidth(buffer)), Float(CVPixelBufferGetHeight(buffer)))
        let found = try hand.recognizedPoints(.all)
        var joints: [Joint: JointPoint] = [:]
        for (joint, name) in Self.names {
            guard let p = found[name] else { continue }
            var at = SIMD2(Float(p.location.x), Float(p.location.y))
            if withBorder { at = Self.removeBorder(at) }
            joints[joint] = JointPoint(Self.pixel(at, size: size, sideways: sideways), confidence: p.confidence)
        }
        return HandSample(time: time, joints: joints, imageSize: size)
    }

    static func removeBorder(_ p: SIMD2<Float>) -> SIMD2<Float> { p * (1 + 2 * border) - border }

    /// A half-size copy with a grey frame around it.
    private func addBorder(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let k = 960 / (CGFloat(w) * CGFloat(1 + 2 * Self.border))
        let W = 960, H = Int((CGFloat(h) * CGFloat(1 + 2 * Self.border) * k).rounded())
        if bordered.map({ CVPixelBufferGetWidth($0) != W || CVPixelBufferGetHeight($0) != H }) ?? true {
            bordered = nil
            CVPixelBufferCreate(nil, W, H, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &bordered)
        }
        guard let bordered else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
            .transformed(by: CGAffineTransform(translationX: CGFloat(w) * CGFloat(Self.border), y: CGFloat(h) * CGFloat(Self.border))
                .concatenating(.init(scaleX: k, y: k)))
            .composited(over: CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)))
        context.render(image, to: bordered)
        return bordered
    }

    /// Vision answers in the upright picture, 0 to 1 from the bottom left. We need camera pixels.
    static func pixel(_ p: SIMD2<Float>, size: SIMD2<Float>, sideways: Bool) -> SIMD2<Float> {
        sideways ? SIMD2((1 - p.y) * size.x, (1 - p.x) * size.y) : SIMD2(p.x * size.x, (1 - p.y) * size.y)
    }
}
