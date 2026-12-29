import PluckCore
import RealityKit
import UIKit

/// Plays the whole trick with a scripted camera and thumb where there is no real camera (the simulator).
/// Checks the look, the rules and the Mac link. Says nothing about finding a real screen.
/// Launch with `--demo --pair <code>`.
@MainActor
final class Demo {
    private unowned let session: Session
    private weak var view: ARView?
    private let camera = PerspectiveCamera()
    private let world = AnchorEntity(world: .zero)
    private let laptop = ModelEntity()
    private var start: Double?
    private var round = 0
    private var turned = 0
    /// Where to put the thumb on a live screen: `--reach 0.5,0.5`.
    private let reach: SIMD2<Float>? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--reach"), args.count > i + 1 else { return nil }
        let p = args[i + 1].split(separator: ",").compactMap { Float($0) }
        return p.count == 2 ? SIMD2(p[0], p[1]) : nil
    }()
    private var pressed = false
    private var item: UUID?
    private let screenAt = SIMD3<Float>(0, 0, -0.5)
    private let floorY: Float = -0.75
    private let spot = SIMD3<Float>(1.5, -0.75, -0.9)

    init(session: Session, view: ARView) {
        self.session = session
        self.view = view
        view.environment.background = .color(UIColor(red: 0.55, green: 0.53, blue: 0.5, alpha: 1))
        camera.camera.fieldOfViewInDegrees = 62
        world.addChild(camera)
        let floor = ModelEntity(mesh: .generatePlane(width: 12, depth: 12), materials: [SimpleMaterial(color: UIColor(red: 0.5, green: 0.42, blue: 0.33, alpha: 1), roughness: 0.8, isMetallic: false)])
        floor.position.y = floorY
        floor.components.set(GroundingShadowComponent(castsShadow: false, receivesShadow: true))
        world.addChild(floor)
        world.addChild(laptop)
        let sun = DirectionalLight()
        sun.light.intensity = 2500
        sun.shadow = .init()
        sun.look(at: .zero, from: SIMD3(-1.5, 3, 2), relativeTo: nil)
        world.addChild(sun)
        view.scene.addAnchor(world)
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--pair"), args.count > i + 1, let code = PairingCode(text: args[i + 1]) { session.pair(with: code) }
    }

    func show(board: CGImage, size: SIMD2<Float>) {
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        if let t = try? TextureResource(image: board, options: .init(semantic: .color)) { m.color = .init(texture: .init(t)) }
        laptop.model = ModelComponent(mesh: .generatePlane(width: size.x, height: size.y), materials: [m])
        laptop.position = screenAt - SIMD3(0, 0, 0.002)
        start = nil
    }

    func floor(under ray: Ray) -> SIMD3<Float>? {
        guard ray.direction.y < -0.05 else { return nil }
        let p = ray.at((floorY - ray.origin.y) / ray.direction.y)
        return simd_length(p) < 6 ? p : nil
    }

    func tick(now: Double) {
        guard laptop.model != nil else { return }
        if session.stage.screen == nil {
            var t = simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 0, 0, 1))
            t.columns.3 = SIMD4(screenAt, 1)
            session.foundScreen(t)
            start = nil
        }
        // Give the 3D versions a moment to arrive.
        let began = start ?? now + 3
        start = began
        let t = now - began
        // From the second round on, swipe to the next page first.
        if round > 0, turned < round, t > -2, let view {
            let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            if pressed { session.release(middle, upward: 0, sideways: -900); pressed = false; turned = round; item = nil }
            else { session.press(middle); pressed = true }
            return
        }
        let order = session.stage.things.values.sorted { ($0.rect.y, $0.rect.x) < ($1.rect.y, $1.rect.x) }.map(\.id)
        if reach != nil { item = order.first } else {
            guard !order.isEmpty else { return }
            if item == nil || !order.contains(item!) { item = order[round % order.count] }
        }
        // On a live screen there's nothing to hold until the thumb asks for it.
        guard let screen = session.stage.screen, let thing = item.flatMap({ session.stage.things[$0] }) ?? reach.map({ Thing(id: UUID(), rect: SIMD4($0.x, $0.y, 0, 0)) }) else { return }

        let home = screen.world(thing.home)
        let near = SIMD3<Float>(0, 0.02, -0.08), back = SIMD3<Float>(0.1, 0.1, 0.35), stand = SIMD3<Float>(0.5, 0.55, 1.2)
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ x: Double) -> SIMD3<Float> {
            let s = Float(min(max(x, 0), 1)); return simd_mix(a, b, SIMD3(repeating: s * s * (3 - 2 * s)))
        }
        var eye = mix(near, back, (t - 1.2) / 1.2), look = home
        if t > 2.6 { eye = mix(back, stand, (t - 2.6) / 1.2); look = mix(home, spot, (t - 2.6) / 1.2) }
        if t > 4.6 {
            // Walk round it.
            let a = Float(min((t - 4.6) / 5, 1)) * 1.3, from = stand - spot
            eye = spot + simd_quatf(angle: a, axis: SIMD3(0, 1, 0)).act(from) * (1 - 0.1 * a)
            look = mix(spot, thing.center, (t - 4.6) / 1.5)
        }
        // Turn it by the ring, then on to sending it home.
        let ring = thing.stands.at, turning = t > 7.2 && t < 9.2
        if t > 6.6, t < 9.6 {
            let toMe = atan2(eye.x - ring.x, eye.z - ring.z), a = toMe + Float(min(max((t - 7.4) / 1.6, 0), 1)) * 1.4
            look = mix(look, ring + SIMD3(sin(a), 0, cos(a)) * thing.ring, t < 9.2 ? (t - 6.6) / 0.5 : 1 - (t - 9.2) / 0.4)
        }
        if t > 10, reach == nil { let e = eye; eye = mix(e, stand, (t - 10) / 1); look = t < 11.4 ? mix(look, thing.center, (t - 10) / 1) : mix(thing.center, screenAt, (t - 11.4) / 0.8) }
        camera.look(at: look, from: eye, relativeTo: nil)

        guard let view else { return }
        let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let down = (t > 1 && t < 4.4) || turning || (reach == nil && t > 11.1 && t < 12.6)
        if down, !pressed { pressed = true; session.press(middle) }
        if !down, pressed { pressed = false; session.release(middle, upward: 0) }
        if reach != nil, t > 11 { return }
        if t > 14 { round += 1; self.item = nil; start = now + 3 }
    }
}
