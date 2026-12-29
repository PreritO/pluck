import PluckCore
import RealityKit
import UIKit

/// Everything drawn in the room: the practice orb and the photo hologram.
@MainActor
final class Visuals {
    let root = AnchorEntity(world: matrix_identity_float4x4)
    private let orb = Entity()
    private let glow = ModelEntity()
    private let halo = ModelEntity()
    private let hologram = Entity()
    private let panel = ModelEntity()
    private let frame = ModelEntity()
    private let sparks = Entity()
    private var size = SIMD2<Float>(0.3, 0.2)
    private var showsPhoto = false
    private var heldness: Float = 0
    private var flash: Float = 0

    /// How wide the photo is in your hand, in metres.
    private let heldWidth: Float = 0.10

    init() {
        let core = ModelEntity(mesh: .generateSphere(radius: 0.007), materials: [UnlitMaterial(color: .white, applyPostProcessToneMap: false)])
        glow.components.set(BillboardComponent())
        halo.components.set(BillboardComponent())
        orb.addChild(core)
        orb.addChild(glow)
        orb.addChild(halo)

        hologram.addChild(frame)
        hologram.addChild(panel)
        hologram.isEnabled = false

        var p = ParticleEmitterComponent()
        p.emitterShape = .sphere
        p.emitterShapeSize = SIMD3(repeating: 0.02)
        p.speed = 0.05
        p.mainEmitter.birthRate = 45
        p.mainEmitter.lifeSpan = 0.7
        p.mainEmitter.size = 0.0022
        p.mainEmitter.blendMode = .additive
        p.mainEmitter.color = .evolving(start: .single(.white), end: .single(.systemCyan))
        p.mainEmitter.opacityCurve = .quickFadeInOut
        p.mainEmitter.acceleration = SIMD3(0, 0.04, 0)
        p.burstCount = 90
        sparks.components.set(p)

        root.addChild(orb)
        root.addChild(hologram)
        root.addChild(sparks)
    }

    private var additive: UnlitMaterial.Program?

    /// Loads the glowing material. Call before showing anything.
    func prepare() async {
        var d = UnlitMaterial.Program.Descriptor()
        d.blendMode = .add
        d.applyPostProcessToneMap = false
        additive = await UnlitMaterial.Program(descriptor: d)
        light(glow, Self.radial([(0, .white, 0.95), (0.18, .cyan, 0.75), (0.5, .systemBlue, 0.22), (1, .black, 0)]), width: 0.09)
        light(halo, Self.radial([(0, .black, 0), (0.55, .black, 0), (0.68, .systemPurple, 0.5), (0.78, .cyan, 0.25), (1, .black, 0)]), width: 0.085)
    }

    func burst() {
        flash = 1
        guard var p = sparks.components[ParticleEmitterComponent.self] else { return }
        p.burst()
        sparks.components.set(p)
    }

    func showOrb() { showsPhoto = false }

    func showPhoto(_ image: CGImage, size: SIMD2<Float>) {
        self.size = size
        showsPhoto = true
        panel.model = ModelComponent(mesh: .generatePlane(width: size.x, height: size.y, cornerRadius: size.x * 0.02),
                                     materials: [material(image, glows: false)])
        let margin = size.x * 0.24
        let outer = SIMD2(size.x + margin, size.y + margin)
        frame.model = ModelComponent(mesh: .generatePlane(width: outer.x, height: outer.y),
                                     materials: [material(Self.border(outer: outer, inner: size), glows: true)])
        frame.position.z = -0.001
    }

    func update(stage: Stage, camera: simd_float4x4, now: Double, dt: Float) {
        let held = stage.place == .held
        heldness += ((held ? 1 : 0) - heldness) * (1 - exp(-dt / 0.06))
        flash *= exp(-dt / 0.18)
        let breathe = 1 + 0.05 * Float(sin(now * 2.4))

        orb.isEnabled = !showsPhoto
        orb.position = stage.position
        orb.scale = SIMD3(repeating: (1 - 0.18 * heldness) * breathe)
        glow.scale = SIMD3(repeating: 1 + 0.35 * heldness + 0.9 * flash)
        halo.scale = SIMD3(repeating: 1 + 0.12 * Float(sin(now * 1.7)) + 1.6 * flash)

        let visible = showsPhoto && stage.place != .onScreen
        hologram.isEnabled = visible
        sparks.isEnabled = !showsPhoto || visible
        sparks.position = stage.position
        guard visible else { return }

        let lift = stage.lifted
        let eye = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        let toEye = simd_normalize(eye - stage.position)
        var turn = Self.facing(toEye)
        if let screen = stage.screen {
            // Peels off at the laptop's angle, then turns to face you.
            turn = simd_slerp(Self.orientation(of: screen), turn, lift)
        }
        let sway = simd_quatf(angle: 0.07 * Float(sin(now * 1.9)) * lift, axis: SIMD3(0, 1, 0))
        hologram.orientation = turn * sway
        hologram.scale = SIMD3(repeating: 1 + (heldWidth / size.x - 1) * lift)
        // Hang the photo just above the fingers so they don't cover it.
        let raise = heldWidth * size.y / size.x * 0.45 * lift
        hologram.position = stage.position + turn.act(SIMD3(0, raise, 0))
        panel.components.set(OpacityComponent(opacity: 1 - 0.14 * lift))
        frame.components.set(OpacityComponent(opacity: min(1, lift * (0.75 + 0.15 * breathe) + flash)))
    }

    // MARK: Helpers

    private static func orientation(of s: ScreenPose) -> simd_quatf {
        func axis(_ c: SIMD4<Float>) -> SIMD3<Float> { simd_normalize(SIMD3(c.x, c.y, c.z)) }
        // Image anchors lie flat (y is out). Our planes stand up (z is out).
        return simd_quatf(simd_float3x3(axis(s.transform.columns.0), -axis(s.transform.columns.2), axis(s.transform.columns.1)))
    }

    private static func facing(_ z: SIMD3<Float>) -> simd_quatf {
        let up = abs(z.y) > 0.97 ? SIMD3<Float>(0, 0, -1) : SIMD3<Float>(0, 1, 0)
        let x = simd_normalize(simd_cross(up, z))
        return simd_quatf(simd_float3x3(x, simd_cross(z, x), z))
    }

    private func light(_ entity: ModelEntity, _ image: CGImage, width: Float) {
        entity.model = ModelComponent(mesh: .generatePlane(width: width, height: width), materials: [material(image, glows: true)])
    }

    private func material(_ image: CGImage, glows: Bool) -> UnlitMaterial {
        // Keep the photo's own colours: tone mapping would dull them.
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        if glows, let additive {
            m = UnlitMaterial(program: additive)
            m.writesDepth = false
        }
        if let t = try? TextureResource(image: image, options: .init(semantic: .color)) {
            m.color = .init(tint: .white, texture: .init(t))
        }
        m.faceCulling = .none
        m.blending = .transparent(opacity: 1.0)
        return m
    }

    private static func radial(_ stops: [(CGFloat, UIColor, CGFloat)]) -> CGImage {
        let side = 256
        return draw(side, side) { c in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: stops.map { $0.1.withAlphaComponent($0.2).cgColor } as CFArray,
                               locations: stops.map { $0.0 })!
            let mid = CGPoint(x: side / 2, y: side / 2)
            c.drawRadialGradient(g, startCenter: mid, startRadius: 0, endCenter: mid, endRadius: CGFloat(side / 2), options: [])
        }
    }

    /// A soft glowing outline around the photo.
    private static func border(outer: SIMD2<Float>, inner: SIMD2<Float>) -> CGImage {
        let w = 512, h = max(64, Int(512 * outer.y / outer.x)), k = CGFloat(w) / CGFloat(outer.x)
        return draw(w, h) { c in
            let r = CGRect(x: CGFloat(outer.x - inner.x) / 2 * k, y: CGFloat(outer.y - inner.y) / 2 * k,
                           width: CGFloat(inner.x) * k, height: CGFloat(inner.y) * k)
            let path = CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil)
            for (blur, line) in [(CGFloat(38), CGFloat(6)), (18, 4), (6, 3)] {
                c.setShadow(offset: .zero, blur: blur, color: UIColor.cyan.cgColor)
                c.setStrokeColor(UIColor(red: 0.6, green: 0.95, blue: 1, alpha: 0.9).cgColor)
                c.setLineWidth(line)
                c.addPath(path)
                c.strokePath()
            }
        }
    }

    private static func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        body(c)
        return c.makeImage()!
    }
}
