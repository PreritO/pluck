import PluckCore
import RealityKit
import UIKit

/// Everything drawn in the room.
@MainActor
final class Visuals {
    let root = AnchorEntity(world: matrix_identity_float4x4)
    private(set) var solids: [UUID: Solid] = [:]
    private var outlines: [UUID: ModelEntity] = [:]
    /// What the screen looks like where something was lifted off it, when there's no Mac to clear the real one.
    private var gap: (id: UUID, entity: ModelEntity)?
    private let ring = ModelEntity()
    private let sparks = Entity()
    private var ringShown: Float = 0
    /// For filming: the turning ring only shows while you use it.
    var hideHandle = false
    private var additive: UnlitMaterial.Program?

    init() {
        var p = ParticleEmitterComponent()
        p.emitterShape = .sphere
        p.emitterShapeSize = SIMD3(repeating: 0.05)
        p.speed = 0.22
        p.mainEmitter.birthRate = 0
        p.mainEmitter.lifeSpan = 0.7
        p.mainEmitter.size = 0.003
        p.mainEmitter.blendMode = .additive
        p.mainEmitter.color = .evolving(start: .single(.white), end: .single(UIColor(red: 1, green: 0.7, blue: 0.4, alpha: 1)))
        p.mainEmitter.opacityCurve = .quickFadeInOut
        p.burstCount = 140
        sparks.components.set(p)
        ring.isEnabled = false
        root.addChild(ring)
        root.addChild(sparks)
    }

    /// Loads the glowing material. Call before showing anything.
    func prepare() async {
        var d = UnlitMaterial.Program.Descriptor()
        d.blendMode = .add
        d.applyPostProcessToneMap = false
        additive = await UnlitMaterial.Program(descriptor: d)
        ring.model = ModelComponent(mesh: .generatePlane(width: 2.5, depth: 2.5), materials: [glowing(Self.circle())])
    }

    func burst(at p: SIMD3<Float>) {
        sparks.position = p
        guard var e = sparks.components[ParticleEmitterComponent.self] else { return }
        e.burst()
        sparks.components.set(e)
    }

    /// `items` are the pictures on the laptop right now. Anything already in the room is kept.
    func setBoard(_ board: CGImage, size: SIMD2<Float>, items: [LinkMessage.Item], keep: (UUID) -> Bool) {
        for o in outlines.values { o.removeFromParent() }
        outlines = [:]
        for (id, s) in solids where !items.contains(where: { $0.id == id }) && !keep(id) { s.root.removeFromParent(); solids[id] = nil }
        for item in items { add(item, on: size, board) }
    }

    /// One more thing on the board, found under a thumb.
    func add(_ item: LinkMessage.Item, on size: SIMD2<Float>, _ board: CGImage? = nil) {
        do {
            let r = item.rect.map(CGFloat.init), w = CGFloat(board?.width ?? 0), h = CGFloat(board?.height ?? 0)
            let cutout = item.cutout.flatMap { UIImage(data: $0)?.cgImage }
            if solids[item.id] == nil, let picture = cutout ?? board?.cropping(to: CGRect(x: r[0] * w, y: r[1] * h, width: r[2] * w, height: r[3] * h)) {
                let s = Solid(picture: picture)
                solids[item.id] = s
                root.addChild(s.root)
            }
            outline(item.id, SIMD2(item.rect[2], item.rect[3]) * size)
        }
    }

    /// Something found by the phone alone. `size` is how big it looks where it was found.
    func add(_ id: UUID, _ picture: CGImage, gap image: CGImage?, size: SIMD2<Float>) {
        for (old, o) in outlines where solids[old] == nil { o.removeFromParent(); outlines[old] = nil }
        let s = Solid(picture: picture)
        solids[id] = s
        root.addChild(s.root)
        outline(id, size)
        gap?.entity.removeFromParent()
        gap = nil
        guard let image, let t = try? TextureResource(image: image, options: .init(semantic: .color)) else { return }
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        m.color = .init(tint: .white, texture: .init(t))
        m.blending = .transparent(opacity: 1.0)
        let e = ModelEntity(mesh: .generatePlane(width: size.x, height: size.y), materials: [m])
        e.isEnabled = false
        root.addChild(e)
        gap = (id, e)
    }

    private func outline(_ id: UUID, _ inner: SIMD2<Float>) {
        let outer = inner * 1.3
        let o = ModelEntity(mesh: .generatePlane(width: outer.x, height: outer.y), materials: [glowing(Self.outline(outer: outer, inner: inner))])
        o.isEnabled = false
        outlines[id] = o
        root.addChild(o)
    }

    func update(_ stage: Stage, target: SIMD3<Float>?, now: Double, dt: Float) {
        for (id, s) in solids where stage.things[id] == nil { s.root.removeFromParent(); solids[id] = nil }
        for (id, t) in stage.things { solids[id]?.update(t, screen: stage.screen) }
        let breathe = 0.5 + 0.5 * Float(sin(now * 2.6))
        for (id, o) in outlines {
            guard let s = stage.screen, let t = stage.things[id], !t.isOut else { o.isEnabled = false; continue }
            o.isEnabled = true
            o.position = s.world(t.home)
            o.orientation = s.orientation
            o.components.set(OpacityComponent(opacity: t.place == .gripped ? 1 : 0.18 + 0.27 * breathe))
        }
        if let gap {
            let away = stage.things[gap.id].map { $0.isOut || $0.place == .gripped } ?? false
            gap.entity.isEnabled = away && stage.screen != nil
            if let s = stage.screen {
                let out = SIMD3(s.transform.columns.1.x, s.transform.columns.1.y, s.transform.columns.1.z)
                gap.entity.position = s.center - out * 0.002
                gap.entity.orientation = s.orientation
            }
        }
        let held = stage.active.flatMap { stage.things[$0] }.flatMap { $0.place == .held ? $0 : nil }
        // The same ring shows where a carried thing will land, and turns the one that's standing.
        let handle = held == nil && stage.active.map({ stage.things[$0]?.place == .turning }) != false ? stage.ringed.flatMap { hideHandle && $0.place != .turning ? nil : $0 } : nil
        let bright: Float = held != nil && target != nil ? 1 : handle.map { $0.place == .turning ? 1 : 0.45 } ?? 0
        ringShown += (bright - ringShown) * (1 - exp(-dt / 0.08))
        ring.isEnabled = ringShown > 0.02
        if let handle {
            ring.position = handle.stands.at + SIMD3(0, 0.004, 0)
            ring.scale = SIMD3(repeating: handle.ring)
            ring.orientation = simd_quatf(angle: handle.stands.turn, axis: SIMD3(0, 1, 0))
        }
        if let held, let target, let solid = solids[held.id] {
            ring.position = target + SIMD3(0, 0.004, 0)
            ring.orientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
            ring.scale = SIMD3(repeating: solid.footprint * (1 + 0.04 * breathe))
        }
        ring.components.set(OpacityComponent(opacity: ringShown))
    }

    // MARK: Pictures

    private func glowing(_ image: CGImage) -> UnlitMaterial {
        var m = additive.map { UnlitMaterial(program: $0) } ?? UnlitMaterial(applyPostProcessToneMap: false)
        m.writesDepth = false
        if let t = try? TextureResource(image: image, options: .init(semantic: .color)) { m.color = .init(tint: .white, texture: .init(t)) }
        m.faceCulling = .none
        m.blending = .transparent(opacity: 1.0)
        return m
    }

    private static func outline(outer: SIMD2<Float>, inner: SIMD2<Float>) -> CGImage {
        let w = 512, h = max(64, Int(512 * outer.y / outer.x)), k = CGFloat(w) / CGFloat(outer.x)
        let r = CGRect(x: CGFloat(outer.x - inner.x) / 2 * k, y: CGFloat(outer.y - inner.y) / 2 * k, width: CGFloat(inner.x) * k, height: CGFloat(inner.y) * k)
        return glow(w, h, CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil), dash: nil)
    }

    private static func circle() -> CGImage {
        // The plane is 2.5 across, so this draws a circle of radius 1.
        glow(768, 768, CGPath(ellipseIn: CGRect(x: 384 - 307, y: 384 - 307, width: 614, height: 614), transform: nil), dash: [40, 24.3])
    }

    private static func glow(_ w: Int, _ h: Int, _ path: CGPath, dash: [CGFloat]?) -> CGImage {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if let dash { c.setLineDash(phase: 0, lengths: dash) }
        c.setLineCap(.round)
        for (blur, line) in [(CGFloat(36), CGFloat(5)), (14, 4)] {
            c.setShadow(offset: .zero, blur: blur, color: UIColor(red: 1, green: 0.72, blue: 0.4, alpha: 1).cgColor)
            c.setStrokeColor(UIColor(red: 1, green: 0.95, blue: 0.88, alpha: 0.95).cgColor)
            c.setLineWidth(line)
            c.addPath(path)
            c.strokePath()
        }
        return c.makeImage()!
    }
}
