import PluckCore
import RealityKit
import UIKit

/// Plays the trick with a scripted hand where there is no camera (the simulator). Checks the look and
/// the Mac link. Says nothing about hand tracking.
/// Launch with `--demo`, plus `--pair <code>` to connect to the Mac app.
@MainActor
final class Demo {
    private unowned let session: Session
    private let view: CameraView
    private var start: Double?
    private var pinched = false
    private var lastLook = 0.0

    init(session: Session, view arView: ARView) {
        self.session = session
        view = CameraView(transform: matrix_identity_float4x4, focal: SIMD2(1450, 1450), center: SIMD2(960, 720))
        arView.environment.background = .color(UIColor(white: 0.07, alpha: 1))
        let camera = PerspectiveCamera()
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(camera)
        arView.scene.addAnchor(anchor)
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--pair"), args.count > i + 1, let code = PairingCode(text: args[i + 1]) {
            session.pair(with: code)
        }
    }

    /// Seven second loop: reach, pinch, carry, throw, rest.
    func tick(now: Double) {
        if session.stage.place == .onScreen, session.stage.screen == nil {
            let lean = simd_float4x4(simd_quatf(angle: 1.32, axis: SIMD3(1, 0, 0)))
            var t = lean
            t.columns.3 = SIMD4(0, 0.02, -0.6, 1)
            session.foundScreen(t)
            start = nil
        }
        let began = start ?? now
        start = began
        guard now - lastLook > 1.0 / 30 else { return }
        lastLook = now
        let t = (now - began).truncatingRemainder(dividingBy: 7)
        let home = session.stage.screen == nil ? SIMD3<Float>(0, 0, -0.4) : SIMD3<Float>(0, 0.01, -0.45)
        let near = SIMD3<Float>(-0.03, -0.03, -0.3)
        let p: SIMD3<Float>
        switch t {
        case ..<1.5: p = home
        case ..<2.3: p = simd_mix(home, near, SIMD3(repeating: smooth((t - 1.5) / 0.8)))
        case ..<5: p = near + SIMD3(0.04 * Float(sin((t - 2.3) * 2.3)), 0.02 * Float(sin((t - 2.3) * 3.1)), 0)
        case ..<5.2: p = simd_mix(near, home, SIMD3(repeating: Float((t - 5) / 0.2)))
        default: p = home
        }
        let closed = t > 1.2 && t < 5.12
        let hand = HandPoint(pixel: view.center + SIMD2(p.x, -p.y) / -p.z * view.focal, world: p)
        session.took(.init(time: now, ratio: closed ? 0.1 : 0.9, hand: hand, view: view, usedLidar: false))
    }

    private func smooth(_ x: Double) -> Float { let t = Float(min(max(x, 0), 1)); return t * t * (3 - 2 * t) }
}
