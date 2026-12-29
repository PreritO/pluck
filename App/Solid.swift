import PluckCore
import RealityKit
import UIKit

/// One thing as drawn in the room: its flat picture, and the 3D parts that picture turns into.
@MainActor
final class Solid {
    let root = Entity()
    private let turn = Entity()
    private let body = Entity()
    private let card = ModelEntity()
    private var parts: [(entity: Entity, away: SIMD3<Float>)] = []
    private let picture: CGImage
    /// What it's made of so far. It only ever gets better, whatever order things arrive in.
    private enum Made: Int { case nothing, puff, shape, model }
    private var made = Made.nothing
    private var hasModel: Bool { made != .nothing }
    private var shaded = false
    /// Radius of the space it takes up on the floor, in metres.
    private(set) var footprint: Float = 0.2

    init(picture: CGImage) {
        self.picture = picture
        root.addChild(turn)
        turn.addChild(body)
        turn.addChild(card)
        // One unit wide on its shorter side, scaled to match the thing each frame.
        let w = Float(picture.width), h = Float(picture.height), k = 1 / min(w, h)
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        if let t = try? TextureResource(image: picture, options: .init(semantic: .color)) { m.color = .init(tint: .white, texture: .init(t)) }
        m.faceCulling = .none
        m.blending = .transparent(opacity: 1.0)
        card.model = ModelComponent(mesh: .generatePlane(width: w * k, height: h * k, cornerRadius: 0.04), materials: [m])
        root.isEnabled = false
    }

    /// Gives the picture a body of its own at once, until something better arrives. `side` is the picture's real size in metres.
    /// Returns how much room it takes up.
    func inflate(feet: Float, side: Float) async -> Float? {
        guard let puff = await Task.detached(priority: .userInitiated, operation: { [picture] in Puff(picture, feet: feet) }).value else { return nil }
        return await dress(puff.mesh, puff.low, puff.high, as: .puff, side: side)
    }
    /// The same, with a proper shape under the picture.
    func wear(_ shape: Shape, side: Float) async -> Float? { await dress(shape.mesh, shape.low, shape.high, as: .shape, side: side) }

    private func dress(_ form: Mesh, _ low: SIMD3<Float>, _ high: SIMD3<Float>, as kind: Made, side: Float) async -> Float? {
        var d = MeshDescriptor(name: "\(kind)")
        d.positions = .init(form.positions)
        d.normals = .init(form.normals)
        d.textureCoordinates = .init(form.uvs)
        d.primitives = .triangles(form.indices)
        guard let mesh = try? await MeshResource(from: [d]), let skin = Canvas.filled(picture), let t = try? await TextureResource(image: skin, options: .init(semantic: .color)), kind.rawValue > made.rawValue else { return nil }
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: UIColor(white: 0.7, alpha: 1), texture: .init(t))
        // The picture already has light and shade in it, so only some of the room's is added.
        m.emissiveColor = .init(texture: .init(t))
        m.emissiveIntensity = 0.35
        m.roughness = 0.75
        m.metallic = 0.0
        let e = ModelEntity(mesh: mesh, materials: [m])
        puffed = max(simd_length(SIMD2(high.x - low.x, high.z - low.z)) / 2, 0.02)
        for p in parts { p.entity.removeFromParent() }
        parts = [(entity: e, away: .zero)]
        body.addChild(e)
        made = kind
        shaded = false
        resize(side)
        return puffed
    }
    /// Room a puffed up picture takes on the floor when it's a metre across.
    private var puffed: Float?
    func resize(_ side: Float) {
        guard let puffed else { return }
        for p in parts { p.entity.scale = SIMD3(repeating: side) }
        footprint = max(puffed * side, 0.05)
    }

    /// Builds the 3D version. Slow work happens off the main thread. Returns its real bounds.
    func load(_ model: Model) async -> (low: SIMD3<Float>, high: SIMD3<Float>)? {
        let pieces = await Task.detached(priority: .userInitiated) { Mesher.build(model) }.value
        guard let box = Mesher.bounds(pieces) else { return nil }
        let pictures = await Task.detached(priority: .userInitiated) { model.materials.compactMapValues { Patterns.image($0) } }.value
        var materials: [String: PhysicallyBasedMaterial] = [:]
        for (name, spec) in model.materials {
            var m = PhysicallyBasedMaterial()
            let (r, g, b) = Patterns.rgb(spec.color)
            m.baseColor = .init(tint: UIColor(red: r, green: g, blue: b, alpha: 1))
            if let picture = pictures[name], let t = try? await TextureResource(image: picture, options: .init(semantic: .color)) {
                m.baseColor = .init(tint: .white, texture: .init(t))
            }
            m.roughness = .init(floatLiteral: (spec.roughness ?? 0.6).clamped(0.05, 1))
            m.metallic = .init(floatLiteral: (spec.metallic ?? 0).clamped(0, 1))
            materials[name] = m
        }
        let middle = (box.low + box.high) / 2, reach = simd_length(box.high - box.low) / 2
        var pieced: [(Entity, SIMD3<Float>)] = []
        for piece in pieces {
            var d = MeshDescriptor(name: piece.name)
            d.positions = .init(piece.mesh.positions)
            d.normals = .init(piece.mesh.normals)
            d.textureCoordinates = .init(piece.mesh.uvs.map { $0 / Patterns.metres })
            d.primitives = .triangles(piece.mesh.indices)
            guard let mesh = try? await MeshResource(from: [d]) else { continue }
            let e = ModelEntity(mesh: mesh, materials: [materials[piece.material] ?? PhysicallyBasedMaterial()])
            let at = mesh.bounds.center - middle
            // Parts in the very middle have nowhere to go but up.
            pieced.append((e, simd_length(at) > 0.01 ? at * 0.75 : SIMD3(0, reach * 0.3, 0)))
        }
        guard !pieced.isEmpty else { return nil }
        for p in parts { p.entity.removeFromParent() }
        parts = pieced.map { (entity: $0.0, away: $0.1) }
        for p in parts { body.addChild(p.entity) }
        puffed = nil
        made = .model
        shaded = false
        footprint = max(simd_length(SIMD2(box.high.x - box.low.x, box.high.z - box.low.z)) / 2, 0.05)
        return box
    }

    func update(_ t: Thing, screen: ScreenPose?) {
        root.isEnabled = t.place != .onScreen && t.scale > 0
        guard root.isEnabled else { return }
        func smooth(_ x: Float) -> Float { let c = x.clamped(0, 1); return c * c * (3 - 2 * c) }
        // Swells out of the glass: squashed flat against the screen at first, full depth once lifted.
        let out = screen?.orientation ?? t.orientation
        root.position = t.center
        root.orientation = out
        root.scale = SIMD3(1, 1, hasModel ? max(0.02, smooth(t.lift / 0.6)) : 1)
        turn.orientation = out.inverse * t.orientation
        turn.scale = SIMD3(repeating: t.scale)
        body.position = -t.middle

        let solid = hasModel ? smooth((t.lift - 0.05) / 0.3) : 0
        body.isEnabled = solid > 0.01
        solid < 0.99 ? body.components.set(OpacityComponent(opacity: solid)) : { body.components.remove(OpacityComponent.self) }()
        card.isEnabled = solid < 0.99
        card.components.set(OpacityComponent(opacity: 1 - solid))
        card.orientation = (simd_quatf(angle: t.pitch, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -t.yaw, axis: SIMD3(0, 1, 0))).inverse
        card.scale = SIMD3(repeating: 2.1 * t.reach)

        let standing = t.place == .placed || t.place == .sliding
        if hasModel, standing != shaded {
            shaded = standing
            for p in parts { p.entity.components.set(GroundingShadowComponent(castsShadow: standing, receivesShadow: standing)) }
        }
        // Landing: bursts into its parts, which snap together from the floor up.
        let b = t.place == .placed ? t.built : 1, burst = smooth(b / 0.22), n = Float(max(parts.count, 1))
        for (i, p) in parts.enumerated() {
            let home = smooth((b - 0.3 - 0.5 * Float(i) / n) / 0.2)
            p.entity.position = b >= 1 ? .zero : p.away * burst * (1 - home)
        }
    }
}
