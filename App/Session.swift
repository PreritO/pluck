import ARKit
import Combine
import Observation
import PluckCore
import RealityKit
import SwiftUI

/// Ties together the camera, the hand, the rules in `Stage`, and the Mac.
@MainActor @Observable
final class Session: NSObject {
    var hint: String? = "Hold up your hand"
    var stats = ""
    var showStats = false
    var cameraDenied = false
    let recorder = ClipRecorder()

    @ObservationIgnored private(set) var stage = Stage(floatingAt: SIMD3(0, 0, -0.4))
    @ObservationIgnored private var detector = PinchDetector()
    @ObservationIgnored private var link: PeerLink?
    @ObservationIgnored private var photo: (id: UUID, size: SIMD2<Float>)?
    @ObservationIgnored private var placed = false
    @ObservationIgnored private var lastHand = 0.0
    @ObservationIgnored private var everHeld = false
    @ObservationIgnored private var readTimes: [Double] = []
    @ObservationIgnored private var lag = 0.0
    @ObservationIgnored private var lidarUsed = false
    @ObservationIgnored let visuals = Visuals()
    @ObservationIgnored weak var view: ARView?
    @ObservationIgnored private let log = FlightLog.shared
    @ObservationIgnored private let eyes = Eyes()
    @ObservationIgnored private let haptics = UIImpactFeedbackGenerator(style: .rigid)
    @ObservationIgnored private var demo: Demo?

    // MARK: Start

    func start(in view: ARView) {
        self.view = view
        view.scene.addAnchor(visuals.root)
        Task { await visuals.prepare() }
        haptics.prepare()
        var info = utsname()
        uname(&info)
        log.add("event", CACurrentMediaTime(), [
            "phone": withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) },
            "lidarPhone": ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth),
            "occlusionAndDepth": ARWorldTrackingConfiguration.supportsFrameSemantics([.personSegmentationWithDepth, .sceneDepth]),
        ])
        UIApplication.shared.isIdleTimerDisabled = true
        if ProcessInfo.processInfo.arguments.contains("--demo") || !ARWorldTrackingConfiguration.isSupported {
            demo = Demo(session: self, view: view)
            return
        }
        eyes.onLook = { [weak self] look in self?.took(look) }
        eyes.onPairing = { [weak self] code in self?.pair(with: code) }
        eyes.onFrame = { [recorder] buffer, time in recorder.append(buffer, time: time) }
        view.session.delegate = self
        view.session.delegateQueue = eyes.queue
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { ok ? self.runCamera() : (self.cameraDenied = true) }
        }
    }

    private func runCamera(looking image: ARReferenceImage? = nil) {
        let c = ARWorldTrackingConfiguration()
        c.environmentTexturing = .none
        // The phone hides the photo behind your fingers when they're in front of it.
        let both: ARConfiguration.FrameSemantics = [.personSegmentationWithDepth, .sceneDepth]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(both) { c.frameSemantics = both }
        else if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            c.frameSemantics = .personSegmentationWithDepth
        }
        if let image {
            c.detectionImages = [image]
            c.maximumNumberOfTrackedImages = 1
        }
        view?.session.run(c)
    }

    // MARK: Mac

    func pair(with code: PairingCode) {
        guard link == nil else { return }
        let link = PeerLink(code: code)
        self.link = link
        hint = "Connecting to your Mac"
        link.onConnected = { [weak self] on in
            self?.log.add("event", CACurrentMediaTime(), ["link": on])
            guard let self, !on else { return }
            photo = nil
            stage = Stage(floatingAt: inFront())
            visuals.showOrb()
            eyes.wantsPairing = true
            self.link?.stop()
            self.link = nil
            hint = "Lost your Mac. Point at the code on its screen"
        }
        link.onMessage = { [weak self] in self?.heard($0) }
        link.join()
        // Wrong or stale code: forget it, so pointing at a fresh one works.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak link] in
            guard let self, let link, self.link === link, photo == nil else { return }
            link.stop()
            self.link = nil
            eyes.wantsPairing = true
            hint = "Couldn't reach your Mac. Check Wi-Fi is on, then point at the code again"
        }
    }

    private func heard(_ message: LinkMessage) {
        guard case .photo(let id, let jpeg, let width, let height) = message,
              let image = UIImage(data: jpeg)?.cgImage, width > 0.03, height > 0.03 else { return }
        photo = (id, SIMD2(width, height))
        stage = Stage()
        visuals.showPhoto(image, size: SIMD2(width, height))
        hint = "Point at the photo on your Mac"
        guard demo == nil else { return }
        let reference = ARReferenceImage(image, orientation: .up, physicalWidth: CGFloat(width))
        reference.name = id.uuidString
        reference.validate { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.hint = "This photo is too plain to find. Try one with more detail" }
        }
        runCamera(looking: reference)
    }

    func foundScreen(_ transform: simd_float4x4) {
        guard let photo else { return }
        if stage.screen == nil { hint = "Pinch the photo and pull it out" }
        log.add("screen", CACurrentMediaTime(), ["at": [Double(transform.columns.3.x), Double(transform.columns.3.y), Double(transform.columns.3.z)],
                                                 "out": [Double(transform.columns.1.x), Double(transform.columns.1.y), Double(transform.columns.1.z)]])
        stage.screen = ScreenPose(transform: transform, size: photo.size)
    }

    // MARK: Hand

    func took(_ look: Eyes.Look) {
        let now = CACurrentMediaTime()
        readTimes = (readTimes + [now]).suffix(30)
        lag = lag * 0.9 + (now - look.time) * 0.1
        lidarUsed = look.usedLidar
        if look.hand != nil { lastHand = now }
        var joints: [String: [Double]] = [:]
        for (j, p) in look.sample?.joints ?? [:] { joints[j.rawValue] = p.position.list + [Double(p.confidence)] }
        log.add("look", look.time, [
            "late": now - look.time, "ms": look.readMs, "ratio": look.ratio, "palmPx": look.sample?.palmPixels,
            "lidars": look.lidar.map(Double.init), "looks": look.looksDepth, "depth": look.depth, "focal": look.view.focal.x, "usedLidar": look.usedLidar, "hand": look.hand?.world.list,
            "px": look.hand?.pixel.list, "joints": joints, "place": "\(stage.place)",
        ])
        if let event = detector.update(ratio: look.ratio, time: look.time) {
            let gap = look.hand.flatMap { look.view.apparentGap(pixel: $0.pixel, to: stage.position) }
            let effect = stage.pinch(event, hand: look.hand, view: look.view, time: look.time)
            log.add("event", look.time, ["pinch": "\(event)", "effect": effect.map { "\($0)" } ?? "nothing",
                                         "gap": gap, "hasScreen": stage.screen != nil])
            act(effect)
        }
        if let hand = look.hand { stage.moveHand(to: hand, time: look.time) }
    }

    private func act(_ effect: Stage.Effect?) {
        guard let effect else { return }
        switch effect {
        case .plucked(let uv):
            link?.send(.plucked(u: uv.x, v: uv.y))
            haptics.impactOccurred(intensity: 1)
            visuals.burst()
            hint = "Now throw it back"
        case .pickedUp:
            haptics.impactOccurred(intensity: 0.8)
            visuals.burst()
            hint = nil
            everHeld = true
        case .dropped:
            haptics.impactOccurred(intensity: 0.35)
        case .threw(let uv, let after):
            link?.send(.incoming(u: uv.x, v: uv.y, after: after))
            haptics.impactOccurred(intensity: 0.5)
            hint = nil
        case .landed:
            haptics.impactOccurred(intensity: 1)
        }
    }

    func bringBack() {
        if photo != nil, stage.place == .floating, stage.screen != nil {
            link?.send(.incoming(u: 0.5, v: 0.5, after: 0))
            var fresh = Stage()
            fresh.screen = stage.screen
            stage = fresh
        } else if stage.place != .held, photo == nil {
            stage = Stage(floatingAt: inFront())
        }
    }

    private func inFront() -> SIMD3<Float> {
        guard let camera = view?.session.currentFrame?.camera else { return SIMD3(0, 0, -0.4) }
        let p = camera.transform * SIMD4(0, 0, -0.4, 1)
        return SIMD3(p.x, p.y, p.z)
    }

    // MARK: Every drawn frame

    func tick(dt: Float) {
        let now = CACurrentMediaTime()
        demo?.tick(now: now)
        if !placed, demo == nil, let frame = view?.session.currentFrame, case .normal = frame.camera.trackingState {
            placed = true
            if photo == nil { stage = Stage(floatingAt: inFront()) }
        }
        let frame = view?.session.currentFrame
        let camera = frame?.camera
        // The picture on screen is already about 50 ms old. Match the picture, not the clock.
        act(stage.step(now: demo == nil ? frame?.timestamp ?? now : now, dt: min(dt, 0.05)))
        log.add("draw", now, ["dt": dt, "shown": frame?.timestamp, "place": "\(stage.place)", "at": stage.position.list,
                              "eye": camera.map { SIMD3($0.transform.columns.3.x, $0.transform.columns.3.y, $0.transform.columns.3.z).list },
                              "tracking": camera.map { "\($0.trackingState)" }, "heat": ProcessInfo.processInfo.thermalState.rawValue])
        if let camera = view?.cameraTransform.matrix {
            visuals.update(stage: stage, camera: camera, now: now, dt: dt)
        }
        if photo == nil, link == nil, demo == nil, !everHeld {
            hint = now - lastHand < 0.7 ? "Pinch the orb to pick it up" : "Hold up your hand"
        }
        if showStats, let first = readTimes.first, readTimes.count > 1 {
            let hz = Double(readTimes.count - 1) / max(readTimes.last! - first, 0.001)
            stats = String(format: "hand %.0f/s  delay %.0f ms  draw %.0f fps  %@  %@", hz, lag * 1000,
                           1 / max(dt, 0.001), lidarUsed ? "lidar" : "hand size", "\(stage.place)")
        }
    }
}

extension Session: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) { eyes.look(at: frame) }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { track(anchors) }
    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { track(anchors) }

    private nonisolated func track(_ anchors: [ARAnchor]) {
        for case let a as ARImageAnchor in anchors where a.isTracked {
            let transform = a.transform, name = a.referenceImage.name
            DispatchQueue.main.async {
                guard name == self.photo?.id.uuidString else { return }
                self.foundScreen(transform)
            }
        }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.hint = "The camera stopped. Close and reopen Pluck" }
    }
}

struct StageView: UIViewRepresentable {
    let model: Session
    func makeUIView(context: Context) -> ARView {
        let demo = ProcessInfo.processInfo.arguments.contains("--demo") || !ARWorldTrackingConfiguration.isSupported
        let view = ARView(frame: .zero, cameraMode: demo ? .nonAR : .ar, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableGroundingShadows, .disableFaceMesh]
        model.start(in: view)
        context.coordinator.updates = view.scene.subscribe(to: SceneEvents.Update.self) { event in
            MainActor.assumeIsolated { model.tick(dt: Float(event.deltaTime)) }
        }
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var updates: Cancellable? }
}
