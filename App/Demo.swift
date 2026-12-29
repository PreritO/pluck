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
    /// Plays without a Mac: `--look <picture>` puts a photo of a screen in front of the camera.
    private var alone: CGImage?
    /// The simulator can't cut things out, so `--cut <picture> <x,y,width,height>` brings what the Mac's finder cut out of it.
    let cut: Finder.Found? = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--cut"), args.count > i + 2, let object = UIImage(contentsOfFile: args[i + 1])?.cgImage else { return nil }
        let r = args[i + 2].split(separator: ",").compactMap { Double($0) }
        return r.count == 4 ? Finder.Found(object: object, rect: CGRect(x: r[0], y: r[1], width: r[2], height: r[3])) : nil
    }()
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
        if let i = args.firstIndex(of: "--look"), args.count > i + 1, let picture = UIImage(contentsOfFile: args[i + 1])?.cgImage {
            alone = picture
            show(board: picture, size: SIMD2(0.3 * Float(picture.width) / Float(picture.height), 0.3))
        }
    }

    func show(board: CGImage, size: SIMD2<Float>) {
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        if let t = try? TextureResource(image: board, options: .init(semantic: .color)) { m.color = .init(texture: .init(t)) }
        laptop.model = ModelComponent(mesh: .generatePlane(width: size.x, height: size.y), materials: [m])
        laptop.position = screenAt - SIMD3(0, 0, 0.002)
        start = nil
    }

    /// The stand-in screen as the camera sees it.
    func shot() -> (shot: Shot, point: SIMD3<Float>, picture: CGImage)? {
        guard let alone else { return nil }
        // A camera square on to the middle of the screen, on its side like the real one.
        let w = Float(alone.width), h = Float(alone.height), away = simd_distance(camera.position, screenAt), f = h * away / 0.3
        var t = simd_float4x4(SIMD4(0, -1, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1))
        t.columns.3 = SIMD4(screenAt + SIMD3(0, 0, away), 1)
        return (Shot(camera: t, focal: SIMD2(f, f), middle: SIMD2(h / 2, w / 2), size: SIMD2(w, h)), screenAt, alone)
    }

    func floor(under ray: Ray) -> SIMD3<Float>? {
        guard ray.direction.y < -0.05 else { return nil }
        let p = ray.at((floorY - ray.origin.y) / ray.direction.y)
        return simd_length(p) < 6 ? p : nil
    }

    private var glass: simd_float4x4 { simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(screenAt, 1)) }

    func tick(now: Double) {
        guard laptop.model != nil else { return }
        if alone == nil, session.stage.screen == nil {
            session.foundScreen(glass)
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
        guard let screen = alone == nil ? session.stage.screen : ScreenPose(transform: glass, size: SIMD2(laptop.model!.mesh.bounds.extents.x, 0.3)), let thing = item.flatMap({ session.stage.things[$0] }) ?? reach.map({ Thing(id: UUID(), rect: SIMD4($0.x, $0.y, 0, 0)) }) else { return }

        let home = screen.world(alone == nil ? thing.home : reach ?? SIMD2(0.5, 0.5))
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
