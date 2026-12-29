import ARKit
import PluckCore
import Vision

/// Looks for the Mac's pairing code in camera frames, off the main thread.
final class Eyes: @unchecked Sendable {
    let queue = DispatchQueue(label: "pluck.eyes", qos: .userInitiated)
    @MainActor var onPairing: ((PairingCode) -> Void)?
    private let work = DispatchQueue(label: "pluck.codes", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private var pairing = true
    private var frames = 0

    var wantsPairing: Bool {
        get { lock.withLock { pairing } }
        set { lock.withLock { pairing = newValue } }
    }

    func look(at frame: ARFrame) {
        frames += 1
        guard frames % 10 == 0, lock.withLock({ if busy || !pairing { return false }; busy = true; return true }) else { return }
        // Keep the picture, not the frame: ARKit stalls if its frames are held on to.
        let image = frame.capturedImage
        work.async { [self] in
            defer { lock.withLock { busy = false } }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try? VNImageRequestHandler(cvPixelBuffer: image, orientation: .right).perform([request])
            guard let code = request.results?.lazy.compactMap({ $0.payloadStringValue.flatMap(PairingCode.init(text:)) }).first else { return }
            wantsPairing = false
            DispatchQueue.main.async { self.onPairing?(code) }
        }
    }
}
