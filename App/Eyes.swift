import ARKit
import PluckCore
import Vision

/// Reads the hand out of camera frames, off the main thread. Skips frames rather than falling behind.
final class Eyes: @unchecked Sendable {
    struct Look: Sendable {
        var time: Double
        var ratio: Float?
        var hand: HandPoint?
        var view: CameraView
        var usedLidar: Bool
        /// Raw readings, for the session log.
        var sample: HandSample?
        var lidar: [Float] = []
        var depth: Float?
        var looksDepth: Float?
        var readMs = 0.0
    }

    let queue = DispatchQueue(label: "pluck.eyes", qos: .userInteractive)
    @MainActor var onLook: ((Look) -> Void)?
    @MainActor var onPairing: ((PairingCode) -> Void)?
    var onFrame: ((CVPixelBuffer, Double) -> Void)?

    private let work = DispatchQueue(label: "pluck.hands", qos: .userInteractive)
    private let lock = NSLock()
    private var busy = false
    private var pairing = true
    private let reader = HandReader()
    private var distance = HandDepth()
    private var frames = 0

    var wantsPairing: Bool {
        get { lock.withLock { pairing } }
        set { lock.withLock { pairing = newValue } }
    }

    func look(at frame: ARFrame) {
        onFrame?(frame.capturedImage, frame.timestamp)
        let free = lock.withLock { () -> Bool in
            if busy { return false }
            busy = true
            return true
        }
        guard free else { return }
        // Keep the picture, not the frame: ARKit stalls if its frames are held on to.
        let image = frame.capturedImage, depth = frame.sceneDepth?.depthMap, time = frame.timestamp
        let k = frame.camera.intrinsics
        let view = CameraView(transform: frame.camera.transform, focal: SIMD2(k[0][0], k[1][1]), center: SIMD2(k[2][0], k[2][1]))
        work.async { [self] in
            defer { lock.withLock { busy = false } }
            frames += 1
            if wantsPairing, frames % 10 == 0, let code = Self.code(in: image) {
                wantsPairing = false
                DispatchQueue.main.async { self.onPairing?(code) }
            }
            let started = CACurrentMediaTime()
            let sample = try? reader.read(image, time: time)
            var look = Look(time: time, ratio: nil, hand: nil, view: view, usedLidar: false)
            look.sample = sample
            look.readMs = (CACurrentMediaTime() - started) * 1000
            if let sample, let pixel = sample.pinchPixel {
                let width = CVPixelBufferGetWidth(image)
                let lidar = depth.map { map in sample.fingerPixels.compactMap { Self.nearest(in: map, at: $0, imageWidth: width) } } ?? []
                look.lidar = lidar
                look.looksDepth = sample.pixelsPerMetre.map(view.depth(pixelsPerMetre:))
                if let distance = distance.update(lidar: lidar, looks: look.looksDepth, time: time) {
                    look.usedLidar = self.distance.usedLidar
                    look.depth = distance
                    look.ratio = sample.pinchRatio(pixelsPerMetre: view.focal.x / distance)
                    look.hand = HandPoint(pixel: pixel, world: view.world(pixel: pixel, depth: distance))
                }
            }
            DispatchQueue.main.async { [look] in self.onLook?(look) }
        }
    }

    private static func code(in image: CVPixelBuffer) -> PairingCode? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cvPixelBuffer: image, orientation: .right).perform([request])
        return request.results?.lazy.compactMap { $0.payloadStringValue.flatMap(PairingCode.init(text:)) }.first
    }

    /// Fingers are thin next to LiDAR's coarse grid, so take a near reading from a small patch.
    private static func nearest(in map: CVPixelBuffer, at pixel: SIMD2<Float>, imageWidth: Int) -> Float? {
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32,
              let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), row = CVPixelBufferGetBytesPerRow(map)
        let scale = Float(w) / Float(imageWidth)
        let cx = Int(pixel.x * scale), cy = Int(pixel.y * scale)
        var found: [Float] = []
        for y in (cy - 2)...(cy + 2) where y >= 0 && y < h {
            for x in (cx - 2)...(cx + 2) where x >= 0 && x < w {
                let d = base.load(fromByteOffset: y * row + x * 4, as: Float.self)
                if d > 0.05, d.isFinite { found.append(d) }
            }
        }
        guard found.count > 5 else { return nil }
        found.sort()
        return found[found.count / 4]
    }
}
