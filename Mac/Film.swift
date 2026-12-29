#if DEBUG
import AppKit
import PluckCore
import SceneKit

/// Renders the demo film: a room, a laptop running the real page and effects, and a phone that is the
/// only place the pulled-out things exist. The pull and landing follow the same `Stage` rules as the app.
/// `PluckMac --film <folder> <from> <to>` saves the frames between two times. `bin/film` makes the video.
@MainActor
final class Film {
    static let length = 23.5, rate = 60, size = CGSize(width: 1080, height: 1350)
    private typealias V = SIMD3<Float>
    private typealias Spot = PageSurface.Painter.Spot

    // MARK: Script

    /// A smooth path through timed points.
    private struct Track {
        let keys: [(t: Double, v: V)]
        init(_ keys: [(Double, V)]) { self.keys = keys.map { (t: $0.0, v: $0.1) } }
        init(_ keys: [(Double, Float)]) { self.keys = keys.map { (t: $0.0, v: V(repeating: $0.1)) } }
        func at(_ t: Double) -> V {
            guard t > keys[0].t else { return keys[0].v }
            guard let i = keys.lastIndex(where: { $0.t <= t }), i + 1 < keys.count else { return keys.last!.v }
            let a = keys[i], b = keys[i + 1], h = b.t - a.t, s = Float((t - a.t) / h)
            func slope(_ j: Int) -> V {
                guard j > 0, j + 1 < keys.count else { return .zero }
                let before = (keys[j].v - keys[j - 1].v) / Float(keys[j].t - keys[j - 1].t), after = (keys[j + 1].v - keys[j].v) / Float(keys[j + 1].t - keys[j].t)
                // Flat where the path turns back, so it never overshoots.
                var m = (before + after) / 2
                for k in 0..<3 { m[k] = before[k] * after[k] <= 0 ? 0 : (abs(m[k]) > 3 * min(abs(before[k]), abs(after[k])) ? 3 * min(abs(before[k]), abs(after[k])) * (m[k] < 0 ? -1 : 1) : m[k]) }
                return m
            }
            let m0 = slope(i) * Float(h), m1 = slope(i + 1) * Float(h), s2 = s * s, s3 = s2 * s
            return (2 * s3 - 3 * s2 + 1) * a.v + (s3 - 2 * s2 + s) * m0 + (3 * s2 - 2 * s3) * b.v + (s3 - s2) * m1
        }
        func one(_ t: Double) -> Float { at(t).x }
    }

    private static let laptop = V(-0.9, 0.75, -0.8)
    private static let spots: [V] = [V(0.62, 0, -0.2), V(-0.12, 0, -0.72), V(1.12, 0, -0.86), V(1.60, 0, -0.22)]
    private static let press = 3.5, release = 7.3, dive = 9.3, surface = 16.6
    private static let arrive = [0, 11.2, 11.8, 12.4], leave = [18.38, 18.68, 18.98, 19.28]
    private let phoneAt: Track, phoneLook: Track, worldAt: Track, worldLook: Track
    private let follow = Track([(5.0, 0), (6.4, 1), (19.4, 1), (20.6, 0)])
    private let back = Track([(5.0, 0.34), (7.7, 0.32), (Film.dive, 0.1195), (Film.surface, 0.1195), (18.0, 0.33)])
    private let lens = Track([(Film.dive, 38.2), (11.4, 46), (13.4, 50), (15.4, 50), (Film.surface, 38.2)])
    private let captions: [(String, Double, Double)] = [
        ("Your screen is flat.", 0.5, 2.7), ("Your room isn’t.", 3.0, 5.0), ("Pull things out.", 5.3, 7.4),
        ("Real size.", 8.9, 11.0), ("Fill the room.", 11.3, 13.3), ("Add your own photo.\nClaude builds it in 3D.", 13.6, 16.5), ("Then put it all back.", 17.4, 20.2),
    ]

    // MARK: Set

    private final class Prop {
        let id: UUID, node = SCNNode(), turn = SCNNode(), body = SCNNode(), card = SCNNode()
        var parts: [(node: SCNNode, away: V)] = []
        var low = V.zero, high = V.zero, yaw: Float = 0, pitch: Float = 0
        var middle: V { (low + high) / 2 }
        var reach: Float { simd_length(high - low) / 2 }
        init(id: UUID) { self.id = id }
    }
    private let scene = SCNScene(), world = SCNRenderer(device: MTLCreateSystemDefaultDevice()), glass = SCNRenderer(device: MTLCreateSystemDefaultDevice())
    private let worldEye = SCNNode(), phoneEye = SCNNode(), phone = SCNNode(), phoneScreen = SCNNode(), thumb = SCNNode(), ring = SCNNode(), laptopScreen = SCNNode()
    private var props: [Prop] = []
    private let page: Page, painter: PageSurface.Painter, screen: ScreenPose
    private var stage = Stage()

    init?(_ cards: [Card], shelves: [String], _ painter: PageSurface.Painter) {
        let cards = Array(cards.filter { $0.folder == nil }.prefix(4))
        guard cards.count == 4, let page = Page.draw(cards, shelves: shelves, active: 0, size: CGSize(width: 1360, height: 850)) else { return nil }
        self.page = page
        self.painter = painter

        // The lid leans back, so the screen's own axes lean with it.
        let lean = simd_quatf(angle: -0.26, axis: V(1, 0, 0)), size = SIMD2<Float>(0.304, 0.19)
        let middle = Self.laptop + V(0, 0.012, -0.1) + lean.act(V(0, size.y / 2 + 0.008, 0.004))
        let x = lean.act(V(1, 0, 0)), out = lean.act(V(0, 0, 1)), down = lean.act(V(0, -1, 0))
        screen = ScreenPose(transform: simd_float4x4(SIMD4(x, 0), SIMD4(out, 0), SIMD4(down, 0), SIMD4(middle, 1)), size: size)

        let rects = cards.map { page.rects[$0.id]! }, home = screen.world(SIMD2(Float(rects[0].midX), Float(rects[0].midY)))
        let near = home + out * 0.27, pulled = home + out * 0.40 + V(0.01, 0.02, 0), stand = V(-0.45, 1.32, 1.45), first = Self.spots[0]
        let heart = V(0.62, 0.52, -0.2)
        func orbit(_ degrees: Float, _ r: Float, _ h: Float) -> V { let a = degrees * .pi / 180; return V(0.62 + sin(a) * r, h, -0.2 + cos(a) * r) }
        phoneAt = Track([(1.8, near + V(0.05, -0.45, 0.25)), (3.0, near), (3.9, near), (4.7, pulled), (5.2, pulled + V(0.03, 0.03, 0.05)), (6.9, stand), (7.8, stand),
                         (Self.dive, orbit(-24, 1.9, 1.15)), (11.2, orbit(22, 1.75, 0.95)), (13.4, orbit(10, 3.7, 1.35)), (15.4, orbit(-8, 3.9, 1.4)), (Self.surface, orbit(-15, 3.2, 1.35)),
                         (18.2, V(-0.3, 1.3, 1.25)), (19.8, V(-0.62, 1.15, 0.35)), (21.0, V(-0.6, 0.45, 0.4))])
        phoneLook = Track([(1.8, home), (4.7, home), (5.2, home + V(0.05, 0, 0)), (6.9, first + V(0, 0.12, 0)), (7.6, first + V(0, 0.3, 0)), (Self.dive, heart), (11.2, heart),
                           (13.4, V(0.80, 1.02, -0.3)), (15.4, V(0.78, 1.04, -0.3)), (Self.surface, V(0.6, 0.8, -0.3)), (18.2, V(-0.1, 0.72, -0.5)), (19.6, home), (21, home)])
        worldAt = Track([(0, V(0.25, 1.62, 1.75)), (2.6, V(-0.66, 1.16, 0.2)), (3.6, V(-0.74, 1.07, -0.06)), (4.6, V(-0.74, 1.09, 0.02)), (5.4, V(-0.66, 1.16, 0.3)), (19.4, V(-0.55, 1.2, 0.5)), (20.8, V(-0.86, 1.02, 0.0)), (23, V(-0.88, 0.98, -0.12))])
        worldLook = Track([(0, V(-0.35, 0.72, -0.8)), (2.6, middle), (3.6, home + V(-0.01, 0, 0)), (4.6, home + V(0, 0.02, 0)), (5.4, home + V(0.03, 0.03, 0)), (19.4, middle), (23, middle)])

        build(cards)
        stage.setBoard(cards.map { c in let r = page.rects[c.id]!; return (c.id, SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height))) })
        stage.screen = screen
        for p in props { stage.setShape(p.id, low: p.low, high: p.high, yaw: p.yaw, pitch: p.pitch) }
    }

    private func matter(_ color: SIMD3<Double>, _ rough: Double = 0.7, metal: Double = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(srgbRed: color.x, green: color.y, blue: color.z, alpha: 1)
        m.roughness.contents = rough; m.metalness.contents = metal
        return m
    }
    @discardableResult private func put(_ g: SCNGeometry, _ m: SCNMaterial, _ at: V, in parent: SCNNode? = nil) -> SCNNode {
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.simdPosition = at
        (parent ?? scene.rootNode).addChildNode(n)
        return n
    }
    private func box(_ w: CGFloat, _ h: CGFloat, _ d: CGFloat, _ r: CGFloat = 0) -> SCNBox { let b = SCNBox(width: w, height: h, length: d, chamferRadius: r); b.chamferSegmentCount = 6; return b }
    private func flat(_ image: Any?) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = image
        m.diffuse.mipFilter = .linear; m.diffuse.maxAnisotropy = 8
        return m
    }

    private static func wood(_ color: String) -> Model.Material { Model.Material(color: color, pattern: .wood) }

    private func build(_ cards: [Card]) {
        let wall = matter(V3(0.86, 0.80, 0.71), 0.95), floor = matter(V3(1, 1, 1), 0.55)
        if let wood = Patterns.image(Self.wood("#b98a5c")) {
            floor.diffuse.contents = wood
            floor.diffuse.wrapS = .repeat; floor.diffuse.wrapT = .repeat
            floor.diffuse.contentsTransform = SCNMatrix4Mult(SCNMatrix4MakeRotation(.pi / 2, 0, 0, 1), SCNMatrix4MakeScale(6, 21, 1))
        }
        put(box(12, 0.02, 12), floor, V(0, -0.01, 3))
        for i in -14..<15 { put(box(0.004, 0.0012, 12), matter(V3(0.33, 0.22, 0.13)), V(Float(i) * 0.19, 0, 3)) }
        put(box(12, 4, 0.05), wall, V(0, 2, -1.3))
        put(box(12, 0.11, 0.02, 0.004), matter(V3(0.94, 0.91, 0.86), 0.6), V(0, 0.055, -1.265))
        let rug = SCNCylinder(radius: 1.12, height: 0.012); rug.radialSegmentCount = 96
        put(rug, matter(V3(0.90, 0.85, 0.76), 1), V(0.72, 0.006, -0.12))
        let band = SCNTube(innerRadius: 0.98, outerRadius: 1.01, height: 0.0135); band.radialSegmentCount = 96
        put(band, matter(V3(0.86, 0.42, 0.25), 1), V(0.72, 0.007, -0.12))
        // Window bars, out of sight by the sun, so the light on the wall has a shape.
        for i in -2..<4 {
            let bar = matter(V3(1, 1, 1))
            bar.colorBufferWriteMask = []; bar.writesToDepthBuffer = false
            put(box(0.05, 0.05, 6), bar, V(-1.55 + Float(i) * 0.62, 3.05, 1.5))
        }
        // Desk.
        let oak = matter(V3(1, 1, 1), 0.5)
        oak.diffuse.contents = Patterns.image(Self.wood("#8a5a36"))
        put(box(1.35, 0.035, 0.62, 0.006), oak, V(-1.0, 0.7325, -0.93))
        for x in [-1.6, -0.4] as [Float] { for z in [-1.18, -0.68] as [Float] {
            let leg = SCNCone(topRadius: 0.02, bottomRadius: 0.012, height: 0.715); put(leg, oak, V(x, 0.3575, z))
        } }
        let cup = SCNCylinder(radius: 0.04, height: 0.085); cup.radialSegmentCount = 48
        put(cup, matter(V3(0.93, 0.45, 0.25), 0.35), V(-1.27, 0.7925, -0.78))
        let pot = SCNCone(topRadius: 0.075, bottomRadius: 0.055, height: 0.13)
        put(pot, matter(V3(0.93, 0.9, 0.84), 0.8), V(-1.5, 0.815, -1.05))
        for i in 0..<16 {
            let a = Float(i) * 2.4, tall = 0.16 + 0.10 * Float((i * 7) % 5) / 5, leaf = SCNSphere(radius: 0.5)
            let n = put(leaf, matter(V3(0.20 + 0.03 * Double(i % 3), 0.36, 0.22), 0.6), V(-1.5 + sin(a) * 0.055, 0.88 + tall / 2, -1.05 + cos(a) * 0.055))
            n.simdScale = V(0.045, tall, 0.010)
            n.simdOrientation = simd_quatf(angle: a, axis: V(0, 1, 0)) * simd_quatf(angle: 0.42, axis: V(1, 0, 0))
        }
        // Laptop.
        let metal = matter(V3(0.70, 0.71, 0.73), 0.35, metal: 1), keys = matter(V3(0.06, 0.06, 0.07), 0.6)
        put(box(0.318, 0.011, 0.222, 0.005), metal, Self.laptop + V(0, 0.0065, 0.01))
        put(box(0.268, 0.0012, 0.098, 0.0005), keys, Self.laptop + V(0, 0.0122, -0.028))
        put(box(0.12, 0.0006, 0.072, 0.0003), matter(V3(0.62, 0.63, 0.65), 0.3, metal: 1), Self.laptop + V(0, 0.0122, 0.072))
        let lid = SCNNode()
        lid.simdPosition = screen.center
        lid.simdOrientation = screen.orientation
        scene.rootNode.addChildNode(lid)
        put(box(0.318, 0.206, 0.005, 0.0024), metal, V(0, 0, -0.0045), in: lid)
        put(box(0.314, 0.202, 0.001, 0.0004), matter(V3(0.01, 0.01, 0.01), 0.2), V(0, 0, -0.0015), in: lid)
        laptopScreen.geometry = SCNPlane(width: CGFloat(screen.size.x), height: CGFloat(screen.size.y))
        laptopScreen.geometry!.materials = [flat(nil)]
        lid.addChildNode(laptopScreen)

        // Phone. It looks along its own -z, and its glass faces back.
        let outline = NSBezierPath(roundedRect: NSRect(x: -36.75, y: -75.75, width: 73.5, height: 151.5), xRadius: 12.5, yRadius: 12.5)
        outline.flatness = 0.05
        // Drawn in millimetres: curves this small come out jagged in metres.
        put(SCNShape(path: outline, extrusionDepth: 8), matter(V3(0.30, 0.29, 0.28), 0.3, metal: 1), V(0, 0, -0.0045), in: phone).simdScale = V(repeating: 0.001)
        let edge = SCNPlane(width: 0.0715, height: 0.1495); edge.cornerRadius = 0.0115; edge.cornerSegmentCount = 16
        put(edge, flat(NSColor.black), V(0, 0, -0.0003), in: phone)
        let face = SCNPlane(width: 0.066, height: 0.143); face.cornerRadius = 0.0095; face.cornerSegmentCount = 16
        phoneScreen.geometry = face
        face.materials = [flat(nil)]
        phone.addChildNode(phoneScreen)
        let island = SCNPlane(width: 0.019, height: 0.0055); island.cornerRadius = 0.00275
        put(island, flat(NSColor.black), V(0, 0.0655, 0.0002), in: phone)
        let dot = SCNPlane(width: 0.013, height: 0.013); dot.cornerRadius = 0.0065; dot.cornerSegmentCount = 24
        thumb.geometry = dot
        dot.materials = [flat(NSColor(white: 1, alpha: 1))]
        thumb.simdPosition.z = 0.0004
        phone.addChildNode(thumb)
        scene.rootNode.addChildNode(phone)

        let loop = SCNTorus(ringRadius: 1, pipeRadius: 0.012); loop.ringSegmentCount = 96
        ring.geometry = loop
        loop.materials = [flat(NSColor(srgbRed: 1, green: 0.86, blue: 0.64, alpha: 1))]
        ring.castsShadow = false
        scene.rootNode.addChildNode(ring)

        for c in cards {
            guard let m = c.model else { continue }
            let p = Prop(id: c.id), pieces = Mesher.build(m)
            if let b = Mesher.bounds(pieces) { p.low = b.low; p.high = b.high }
            p.yaw = (m.camera?.yaw ?? 0) * .pi / 180; p.pitch = (m.camera?.pitch ?? 0) * .pi / 180
            for n in Studio.scene(m).rootNode.childNodes.first?.childNodes ?? [] {
                let b = n.boundingBox, mid = (V(b.min) + V(b.max)) / 2 - p.middle
                p.parts.append((n, simd_length(mid) > 0.01 ? mid * 0.75 : V(0, p.reach * 0.3, 0)))
                p.body.addChildNode(n)
            }
            let picture = SCNPlane(width: 1, height: 1); picture.materials = [flat(c.cutout.object)]
            picture.materials[0].isDoubleSided = true
            p.card.geometry = picture
            p.card.castsShadow = false
            p.turn.addChildNode(p.body); p.turn.addChildNode(p.card); p.node.addChildNode(p.turn)
            p.node.isHidden = true
            scene.rootNode.addChildNode(p.node)
            props.append(p)
        }

        scene.lightingEnvironment.contents = Studio.sky()
        scene.lightingEnvironment.intensity = 0.85
        scene.background.contents = NSColor(srgbRed: 0.86, green: 0.80, blue: 0.71, alpha: 1)
        let sun = SCNNode(), light = SCNLight()
        light.type = .directional
        light.intensity = 780
        light.color = NSColor(srgbRed: 1, green: 0.92, blue: 0.80, alpha: 1)
        light.castsShadow = true
        light.shadowMapSize = CGSize(width: 4096, height: 4096)
        light.shadowSampleCount = 32
        light.shadowRadius = 5
        light.shadowColor = NSColor(srgbRed: 0.12, green: 0.05, blue: 0.02, alpha: 0.5)
        light.automaticallyAdjustsShadowProjection = false
        light.orthographicScale = 2.6
        light.zNear = 0.5; light.zFar = 12
        light.shadowBias = 3
        sun.light = light
        sun.simdPosition = V(-2.6, 4.4, 3.4)
        sun.simdLook(at: V(0.2, 0.4, -0.4))
        scene.rootNode.addChildNode(sun)
        for eye in [worldEye, phoneEye] {
            let c = SCNCamera()
            c.zNear = 0.02; c.zFar = 30
            c.fieldOfView = eye === phoneEye ? 62 : 38.2
            c.projectionDirection = .vertical
            c.screenSpaceAmbientOcclusionIntensity = 0.7
            c.screenSpaceAmbientOcclusionRadius = 0.05
            c.screenSpaceAmbientOcclusionDepthThreshold = 0.1
            eye.camera = c
            scene.rootNode.addChildNode(eye)
        }
        world.scene = scene; world.pointOfView = worldEye
        glass.scene = scene; glass.pointOfView = phoneEye
    }

    // MARK: Shoot

    /// What each thing looks like this frame. The same moves as `Solid` in the phone app.
    private func pose(_ p: Prop, center: V, turn: simd_quatf, scale: Float, lift: Float, built: Float, apart: Float = 0) {
        func smooth(_ x: Float) -> Float { let c = x.clamped(0, 1); return c * c * (3 - 2 * c) }
        p.node.isHidden = scale <= 0
        let out = screen.orientation
        p.node.simdPosition = center
        p.node.simdOrientation = out
        p.node.simdScale = V(1, 1, max(0.02, smooth(lift / 0.6)))
        p.turn.simdOrientation = out.inverse * turn
        p.turn.simdScale = V(repeating: max(scale, 1e-4))
        p.body.simdPosition = -p.middle
        let solid = smooth((lift - 0.05) / 0.3)
        p.body.opacity = CGFloat(solid); p.body.isHidden = solid < 0.01
        p.card.opacity = CGFloat(1 - solid); p.card.isHidden = solid > 0.99
        p.card.simdOrientation = (simd_quatf(angle: p.pitch, axis: V(1, 0, 0)) * simd_quatf(angle: -p.yaw, axis: V(0, 1, 0))).inverse
        p.card.simdScale = V(repeating: 2.1 * p.reach)
        let burst = smooth(built / 0.22), n = Float(max(p.parts.count, 1))
        for (i, part) in p.parts.enumerated() {
            let home = smooth((built - 0.3 - 0.5 * Float(i) / n) / 0.2)
            part.node.simdPosition = part.away * (built >= 1 ? apart : burst * (1 - home))
        }
    }

    private static func look(_ from: V, _ to: V) -> simd_quatf {
        let z = simd_normalize(from - to), x = simd_normalize(simd_cross(V(0, 1, 0), z))
        return simd_quatf(simd_float3x3(x, simd_cross(z, x), z))
    }

    func shoot(into folder: URL, from: Double, to: Double) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dt = 1.0 / Double(Self.rate), chair = props[0].id
        var pulledAt: Double?, down = false, raise: Float = 0, events: [String] = []
        var kept: [UUID: (center: V, turn: simd_quatf, scale: Float)] = [:]
        for f in 0..<Int(Self.length * Double(Self.rate)) {
            let t = Double(f) * dt
            autoreleasepool {
                // The real rules move the chair, from a scripted phone and thumb.
                let eye = phoneAt.at(t), q = Self.look(eye, phoneLook.at(t))
                let held = stage.things[chair]?.place == .held
                raise += ((held ? 0.13 : 0) - raise) * Float(1 - exp(-dt / 0.15))
                let ray = Ray(origin: eye, direction: q.act(V(0, raise, -1)))
                if t >= Self.press, !down, pulledAt == nil { down = true; if stage.press(ray) != nil { events.append("grip \(t)") } }
                let floor = ray.direction.y < -0.02 ? ray.at(-eye.y / ray.direction.y) : nil
                if t >= Self.release, down { down = false; if case .placed? = stage.lift(ray, surface: Self.spots[0], flick: false, time: t) { events.append("place \(t)") } }
                for e in stage.step(ray: down ? ray : nil, surface: floor, eye: eye, now: t, dt: Float(dt)) {
                    if case .plucked = e { pulledAt = t; events.append("pluck \(t)") }
                    if case .built = e { events.append("built \(t)") }
                }
                guard t >= from, t < to else { return }

                var spots: [Spot] = []
                for (i, p) in props.enumerated() {
                    var spot = Spot(rect: PageSurface.Painter.vector(page.rects[p.id]!), used: 1)
                    let home = screen.world(SIMD2(spot.rect.x + spot.rect.z / 2, spot.rect.y + spot.rect.w / 2)), gone = Self.leave[i]
                    let tilt = simd_quatf(angle: p.pitch, axis: V(1, 0, 0)) * simd_quatf(angle: -p.yaw, axis: V(0, 1, 0))
                    let small = min(spot.rect.z * screen.size.x, spot.rect.w * screen.size.y) / (2.1 * p.reach)
                    let place = Self.spots[i], facing = atan2(-0.1 - place.x, 2.2 - place.z) - p.yaw + [0, 0.35, 0, -0.38][i], upright = simd_quatf(angle: facing, axis: V(0, 1, 0))
                    // Mid-film, the parts of everything drift apart and back, to show what they're made of.
                    let apart = Float(max(0, sin(((t - 13.7) / 2.3).clamped(0, 1) * .pi))) * (i == 3 ? 0.55 : i == 0 ? 0.4 : 0.3)
                    let came = i == 0 ? pulledAt : Self.arrive[i]
                    if t > gone {
                        // Home, in an arc.
                        let s = Float(((t - gone) / 0.65).clamped(0, 1)), e = s * s * (3 - 2 * s)
                        let start = kept[p.id] ?? (place + upright.act(p.middle), upright, 1)
                        let at = simd_mix(start.center, home, V(repeating: e)) + V(0, sin(e * .pi) * 0.25, 0)
                        pose(p, center: at, turn: simd_slerp(start.turn, screen.orientation * tilt, e), scale: s >= 1 ? 0 : start.scale + (small - start.scale) * (1 - pow(1 - e, 2.2)), lift: 1 - s * s * s, built: 1)
                        spot.out = 1 - Float(((t - gone - 0.6) / 0.18).clamped(0, 1))
                        if t > gone + 0.62 { spot.ring = Float(t - gone - 0.62) }
                    } else if i == 0, let c = stage.things[p.id] {
                        pose(p, center: c.center, turn: c.orientation, scale: c.place == .onScreen ? 0 : c.scale, lift: c.lift, built: c.place == .placed ? c.built : 1, apart: apart)
                        kept[p.id] = (c.center, c.orientation, c.scale)
                        spot.pull = stage.tension
                        if let came { spot.out = Float(((t - came) / 0.18).clamped(0, 1)); spot.ring = Float(t - came) }
                    } else if let came, t > came {
                        pose(p, center: place + upright.act(p.middle), turn: upright, scale: Float(((t - came) / 0.2).clamped(0.01, 1)), lift: 1, built: Float(((t - came) / 1.3).clamped(0, 1)), apart: apart)
                        spot.out = 1
                    } else { pose(p, center: home, turn: tilt, scale: 0, lift: 0, built: 0) }
                    if spot.ring > 2 { spot.ring = -1 }
                    spots.append(spot)
                }
                laptopScreen.geometry!.firstMaterial!.diffuse.contents = painter.picture(page, spots, width: 1700, height: 1062)
                ring.isHidden = !(held && t > 6.1)
                if let floor { ring.simdPosition = floor + V(0, 0.014, 0); ring.simdScale = V(0.62, 0.25, 0.62) }

                phoneEye.simdPosition = eye; phoneEye.simdOrientation = q
                let inside = t >= Self.dive && t < Self.surface
                var picture: CGImage?
                if inside {
                    phone.isHidden = true
                    let lensNow = phoneEye.camera!.fieldOfView
                    phoneEye.camera!.fieldOfView = CGFloat(lens.one(t))
                    picture = shot(glass, Self.size)
                    phoneEye.camera!.fieldOfView = lensNow
                } else {
                    let b = back.one(t), k = follow.one(t)
                    phone.isHidden = true
                    let close = b < 0.28 && k > 0.5
                    phoneScreen.geometry!.firstMaterial!.diffuse.contents = shot(glass, close ? CGSize(width: 1386, height: 3003) : CGSize(width: 832, height: 1802))
                    phone.isHidden = t < 1.8 || t > 21
                    phone.simdPosition = eye; phone.simdOrientation = q
                    thumb.isHidden = !down
                    thumb.simdPosition.y = -raise / tan(31 * .pi / 180) * 0.0715 * 0.3
                    thumb.opacity = 0.75
                    // Out here, with your own eyes, the room is empty.
                    let shown = props.filter { !$0.node.isHidden }, ringShown = !ring.isHidden
                    shown.forEach { $0.node.isHidden = true }; ring.isHidden = true
                    let side = Float(max(0, (Double(b) - 0.1195) / 0.2)).clamped(0, 1), behind = eye + q.act(V(0.035 * side, 0.02 * side, b))
                    let away = worldAt.at(t), sight = Self.look(away, worldLook.at(t))
                    worldEye.simdPosition = simd_mix(away, behind, V(repeating: k))
                    worldEye.simdOrientation = simd_slerp(sight, side > 0 ? Self.look(behind, eye + q.act(V(0, 0, -0.6))) : q, k)
                    picture = shot(world, Self.size)
                    shown.forEach { $0.node.isHidden = false }; ring.isHidden = !ringShown
                }
                if let picture, let done = title(picture, t) { save(done, folder.appending(path: String(format: "f%05d.jpg", f))) }
            }
            if t >= to { return }
        }
        try? events.joined(separator: "\n").write(to: folder.appending(path: "events.txt"), atomically: true, encoding: .utf8)
    }

    private func shot(_ r: SCNRenderer, _ size: CGSize) -> CGImage? {
        r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func save(_ image: CGImage, _ url: URL) {
        try? NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.95])?.write(to: url)
    }

    /// Adds the words, and the closing card.
    private func title(_ image: CGImage, _ t: Double) -> CGImage? {
        let w = Self.size.width, h = Self.size.height, ink = NSColor(srgbRed: 0.12, green: 0.10, blue: 0.09, alpha: 1)
        return Cutout.canvas(Int(w), Int(h)) { c in
            c.draw(image, in: CGRect(origin: .zero, size: Self.size))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            defer { NSGraphicsContext.restoreGraphicsState() }
            func write(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, top: CGFloat, alpha: Double, color: NSColor, halo: Bool = false, left: CGFloat = 64) {
                let p = NSMutableParagraphStyle(); p.lineHeightMultiple = 0.88
                var a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color.withAlphaComponent(alpha), .kern: -size * 0.03, .paragraphStyle: p]
                if halo { let g = NSShadow(); g.shadowBlurRadius = 40; g.shadowColor = NSColor(srgbRed: 0.93, green: 0.88, blue: 0.8, alpha: 0.9 * alpha); a[.shadow] = g }
                NSAttributedString(string: s, attributes: a).draw(with: CGRect(x: left, y: 0, width: w - left * 2, height: h - top), options: [.usesLineFragmentOrigin])
            }
            for (s, a, b) in captions where t > a && t < b {
                let k = min((t - a) / 0.25, (b - t) / 0.2, 1), ease = k * k * (3 - 2 * k)
                write(s, 84, .black, top: 64 + 18 * (1 - ease), alpha: ease, color: ink, halo: true)
            }
            let end = ((t - 20.9) / 0.6).clamped(0, 1)
            guard end > 0 else { return }
            // The orange circle grows until it's the background of the closing card.
            let e = 1 - pow(1 - end, 3), r = e * 1800
            c.setFillColor(CGColor(srgbRed: 0.93, green: 0.45, blue: 0.25, alpha: 1))
            c.fillEllipse(in: CGRect(x: w * 0.32 - r, y: h * 0.2 - r, width: r * 2, height: r * 2))
            let k = ((t - 21.25) / 0.4).clamped(0, 1), pop = 1 - pow(1 - k, 3)
            guard k > 0 else { return }
            c.setFillColor(ink.cgColor)
            let d = 300 * pop
            c.fillEllipse(in: CGRect(x: 790 - d / 2, y: 960 - d / 2, width: d, height: d))
            write("Pluck", 250, .black, top: 560 + 30 * (1 - pop), alpha: pop, color: ink, left: 56)
            write("Pull things out of your screen.", 50, .bold, top: 850, alpha: pop, color: ink, left: 70)
            write("iPhone + Mac. Rendered with the app’s own\nmodels, page effects and pull rules.", 32, .semibold, top: 1190, alpha: pop * 0.75, color: ink, left: 70)
        }
    }
}

private typealias V3 = SIMD3<Double>
#endif
