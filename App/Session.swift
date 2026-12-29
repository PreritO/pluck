import ARKit
import Combine
import Observation
import PluckCore
import RealityKit
import SwiftUI

/// Ties together the camera, the thumb, the rules in `Stage`, and the Mac.
@MainActor @Observable
final class Session: NSObject {
    var hint: String? = Session.anything
    /// Something is stopping the camera from working well. Shown instead of the hint.
    var trouble: String?
    var stats = ""
    var showStats = false
    /// Hides everything but the room, for filming.
    var filming = false
    var cameraDenied = false
    var anyOut = false
    private static let anything = "Hold your thumb on anything you see on a screen"
    /// First launch shows how it works before asking for the camera.
    var welcoming = !UserDefaults.standard.bool(forKey: "welcomed") && !Session.isDemo || ProcessInfo.processInfo.arguments.contains("--welcome")

    @ObservationIgnored private(set) var stage = Stage()
    @ObservationIgnored let visuals = Visuals()
    @ObservationIgnored weak var view: ARView?
    @ObservationIgnored private var link: PeerLink?
    @ObservationIgnored private var board: (id: UUID, size: SIMD2<Float>, place: [Float], live: Bool)?
    /// Waiting for the Mac to say what's under the thumb.
    @ObservationIgnored private var reaching: UUID?
    /// Where to draw the "pull towards you" arrows, when someone is holding on but not pulling.
    var pullCue: CGPoint?
    @ObservationIgnored private var ground = Ground()
    @ObservationIgnored private var gripStart = 0.0
    @ObservationIgnored private var thumb: CGPoint?
    @ObservationIgnored private var raise: CGFloat = 0
    @ObservationIgnored private var lastPull: Float = -1
    @ObservationIgnored private var lastTap = 0.0
    @ObservationIgnored private var snaps = 0
    @ObservationIgnored private var lastNotch: Int?
    @ObservationIgnored private var lostAt: Double?
    @ObservationIgnored private let log = FlightLog.shared
    @ObservationIgnored private let eyes = Eyes()
    @ObservationIgnored private let thump = UIImpactFeedbackGenerator(style: .rigid)
    @ObservationIgnored private let tap = UIImpactFeedbackGenerator(style: .light)
    @ObservationIgnored private let sounds = Sounds()
    @ObservationIgnored private var demo: Demo?
    static let isDemo = ProcessInfo.processInfo.arguments.contains("--demo") || !ARWorldTrackingConfiguration.isSupported

    // MARK: Start

    func start(in view: ARView) {
        self.view = view
        view.scene.addAnchor(visuals.root)
        Task { await visuals.prepare() }
        UIApplication.shared.isIdleTimerDisabled = true
        if Self.isDemo {
            demo = Demo(session: self, view: view)
            return
        }
        eyes.onPairing = { [weak self] code in self?.pair(with: code) }
        view.session.delegate = self
        view.session.delegateQueue = eyes.queue
        if !welcoming { askForCamera() }
    }

    func welcomed() {
        welcoming = false
        guard !UserDefaults.standard.bool(forKey: "welcomed") else { return }
        UserDefaults.standard.set(true, forKey: "welcomed")
        askForCamera()
    }

    private func askForCamera() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { ok ? self.runCamera() : (self.cameraDenied = true) }
        }
    }

    private func runCamera(looking image: ARReferenceImage? = nil) {
        let c = ARWorldTrackingConfiguration()
        c.planeDetection = [.horizontal]
        // Reflections of the real room on chrome and leather.
        c.environmentTexturing = .automatic
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { c.sceneReconstruction = .mesh }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { c.frameSemantics = .personSegmentationWithDepth }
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
            guard let self else { return }
            log.add("event", CACurrentMediaTime(), ["link": on])
            lostAt = nil
            if on {
                // After a dropped connection, tell the Mac what's still out here.
                for t in stage.things.values where t.isOut && t.place != .flying { self.link?.send(.plucked(item: t.id)) }
                return
            }
            // The link keeps trying by itself. Give it half a minute.
            hint = "Lost your Mac. Trying again"
            lostAt = CACurrentMediaTime()
            let lost = lostAt
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, lostAt == lost else { return }
                forget("Lost your Mac. Point at the code on its screen")
            }
        }
        link.onMessage = { [weak self] in self?.heard($0) }
        link.join()
        // Wrong or stale code: forget it, so pointing at a fresh one works.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self, weak link] in
            guard let self, let link, self.link === link, board == nil else { return }
            forget("Couldn't reach your Mac. Turn on Wi-Fi, and allow Pluck in Settings > Privacy & Security > Local Network")
        }
    }

    private func forget(_ why: String) {
        link?.stop()
        link = nil
        lostAt = nil
        board = nil
        stage.screen = nil
        eyes.wantsPairing = true
        hint = why
    }

    private func heard(_ message: LinkMessage) {
        switch message {
        case .board(let id, let jpeg, let width, let height, let items, let place, let live):
            guard let image = UIImage(data: jpeg)?.cgImage, width > 0.03, height > 0.03, place.count == 3 else { return }
            let items = items.filter { $0.rect.count == 4 && $0.rect.allSatisfy { (0...1).contains($0) } && $0.rect[2] > 0.01 && $0.rect[3] > 0.01 }
            let size = SIMD2(width, height)
            let known = Set(stage.things.keys)
            // Another window on the same display: the laptop is still where it was.
            let sameSpot = board.flatMap { b in
                b.place[2] == place[2] ? stage.screen?.moved(by: SIMD2(place[0] - b.place[0], place[1] - b.place[1]), size: size) : nil
            }
            board = (id, size, place, live)
            reaching = nil
            stage.setBoard(items.map { ($0.id, SIMD4($0.rect[0], $0.rect[1], $0.rect[2], $0.rect[3])) })
            for i in items {
                // Until its 3D version arrives, an item is a standing picture 40 cm tall.
                guard !known.contains(i.id) else { continue }
                let aspect = i.rect[2] * width / (i.rect[3] * height), side = Float(0.4)
                stage.setShape(i.id, low: SIMD3(-side * aspect / 2, 0, 0), high: SIMD3(side * aspect / 2, side, 0), yaw: 0, pitch: 0)
            }
            visuals.setBoard(image, size: size, items: items) { stage.things[$0] != nil }
            demo?.show(board: image, size: size)
            if demo == nil { stage.screen = sameSpot }
            if !anyOut || stage.screen == nil { hint = stage.screen == nil ? "Point your phone at the Mac's screen" : start }
            let reference = ARReferenceImage(image, orientation: .up, physicalWidth: CGFloat(width))
            reference.name = id.uuidString
            reference.validate { [weak self] error in
                DispatchQueue.main.async {
                    self?.log.add("event", CACurrentMediaTime(), ["boardCheck": error.map { "\($0)" } ?? "good for tracking"])
                    if error != nil, !Self.isDemo, self?.stage.screen == nil { self?.hint = live ? "Can't spot this page. Point at Pluck's own page on the Mac first" : "Your phone may struggle to spot this page. Make the Mac window bigger" }
                }
            }
            if demo == nil { runCamera(looking: reference) }
        case .model(let id, let model):
            guard let solid = visuals.solids[id] else { return }
            Task {
                guard let box = await solid.load(model) else { return }
                built(id, box, model.camera)
                log.add("event", CACurrentMediaTime(), ["model": model.name, "parts": model.parts.count])
            }
        case .craft(let id, let data):
            guard let solid = visuals.solids[id] else { return }
            Task {
                let start = CACurrentMediaTime()
                guard let craft = await Task.detached(priority: .userInitiated, operation: { Craft(data) }).value, let box = await solid.load(craft) else { return }
                built(id, box, craft.camera)
                log.add("event", CACurrentMediaTime(), ["craft": craft.name, "parts": craft.parts.count, "kb": data.count / 1000, "took": CACurrentMediaTime() - start])
            }
        case .found(let id, let item):
            guard id == reaching else { return }
            reaching = nil
            guard let item, item.id == id, item.rect.count == 4, item.rect.allSatisfy({ (-1...2).contains($0) }), item.rect[2] > 0.005, item.rect[3] > 0.005 else {
                hint = "Nothing stands out there. Try the middle of a picture"
                return
            }
            let feet = item.feet.map { min(max($0, 0), 0.45) } ?? 0
            stage.add(id, rect: SIMD4(item.rect[0], item.rect[1], item.rect[2], item.rect[3]))
            visuals.add(item, on: size(of: board))
            if let picture = item.cutout.flatMap({ UIImage(data: $0)?.cgImage }) { puff(id, picture, feet: feet) }
            // Still holding on? Then it's in your hand already.
            if thumb != nil, let ray { act(stage.grip(id, ray)) } else { hint = start }
        case .shape(let id, let data):
            Task {
                guard flat[id] != nil, let shape = await Task.detached(operation: { Shape(data) }).value,
                      let foot = await visuals.solids[id]?.wear(shape, side: flat[id]?.side ?? 0.6), flat[id] != nil else { return }
                flat[id]!.foot = foot
                setSide(id, flat[id]!.side, flat[id]!.known)
                log.add("event", CACurrentMediaTime(), ["shape": shape.mesh.indices.count / 3])
            }
        case .sized(let id, let side, let sure):
            log.add("event", CACurrentMediaTime(), ["sized": side * 0.76, "sure": sure])
            setSide(id, side, sure ? .said : .named)
        case .replaced: forget("Another phone took over. Point at the code to take it back")
        case .grip, .plucked, .incoming, .flip, .reach: break
        }
    }

    /// It has a proper 3D version now, or a better one.
    private func built(_ id: UUID, _ box: (low: SIMD3<Float>, high: SIMD3<Float>), _ camera: Model.Camera?) {
        let c = camera ?? .init(yaw: 0, pitch: 0)
        stage.setShape(id, low: box.low, high: box.high, yaw: c.yaw * .pi / 180, pitch: c.pitch * .pi / 180)
        let first = flat.removeValue(forKey: id) != nil
        guard first, let t = stage.things[id], t.isOut else { return }
        stage.rebuild(id)
        snaps = 0
        thump.impactOccurred(intensity: 0.8)
        visuals.burst(at: t.center)
    }

    /// Things made from their picture alone: how far up it their feet are, its real size, how that's known,
    /// and how much floor it covers for its size once it has a body.
    private struct Flat { var feet: Float, side: Float = 0.6, known = Known.nothing, foot: Float? = nil }
    /// Best last: nothing to go on, how it looks, what it's called, what the page says or the user made it.
    private enum Known: Int { case nothing, looks, named, said }
    @ObservationIgnored private var flat: [UUID: Flat] = [:]

    /// Starts something off as its picture, then gives it a body and a likely size a moment later.
    private func puff(_ id: UUID, _ picture: CGImage, feet: Float) {
        flat[id] = Flat(feet: feet)
        setSide(id, 0.6, .nothing)
        Task {
            guard let foot = await visuals.solids[id]?.inflate(feet: feet, side: flat[id]?.side ?? 0.6), flat[id] != nil else { return }
            flat[id]!.foot = foot
            setSide(id, flat[id]!.side, flat[id]!.known)
        }
        Task {
            guard let usual = await Task.detached(operation: { Finder.usualSize(of: picture) }).value else { return }
            log.add("event", CACurrentMediaTime(), ["usualSize": usual])
            setSide(id, usual / 0.76, .looks)
        }
    }

    private func setSide(_ id: UUID, _ side: Float, _ known: Known) {
        // Better knowledge wins, whichever comes first.
        guard var f = flat[id], (0.02...8).contains(side), known.rawValue >= f.known.rawValue else { return }
        f.side = side
        f.known = known
        flat[id] = f
        stage.setPicture(id, side: side, feet: f.feet, foot: f.foot.map { $0 * side })
        visuals.solids[id]?.resize(side)
    }

    // MARK: No Mac

    /// Cuts out whatever the camera sees under the thumb. All of it happens on the phone.
    private func look(along ray: Ray) {
        guard let view else { return }
        let shot: Shot, point: SIMD3<Float>, read: @Sendable () -> CGImage?
        if let demo {
            guard let seen = demo.shot() else { return }
            (shot, point) = (seen.shot, seen.point)
            let picture = seen.picture
            read = { picture }
        } else {
            guard let frame = view.session.currentFrame, case .normal = frame.camera.trackingState else { return hint = "One moment, still finding my feet" }
            // Keep the picture, not the frame: ARKit stalls if its frames are held on to.
            let k = frame.camera.intrinsics, size = frame.camera.imageResolution
            nonisolated(unsafe) let buffer = frame.capturedImage
            shot = Shot(camera: frame.camera.transform, focal: SIMD2(k[0][0], k[1][1]), middle: SIMD2(k[2][0], k[2][1]), size: SIMD2(Float(size.height), Float(size.width)))
            let far = view.session.raycast(ARRaycastQuery(origin: ray.origin, direction: ray.direction, allowing: .estimatedPlane, alignment: .any)).first
                .map { simd_distance(SIMD3($0.worldTransform.columns.3.x, $0.worldTransform.columns.3.y, $0.worldTransform.columns.3.z), ray.origin) }
            point = ray.at(min(max(far ?? 0.45, 0.15), 4))
            read = {
                let upright = CIImage(cvPixelBuffer: buffer).oriented(.right)
                return CIContext().createCGImage(upright, from: upright.extent)
            }
        }
        guard let p = shot.pixel(ray.direction) else { return }
        let spot = p / shot.size
        guard spot.min() > 0, spot.max() < 1 else { return }
        let id = UUID(), began = CACurrentMediaTime(), cut = demo?.cut
        reaching = id
        hint = "Looking at that"
        tap.impactOccurred(intensity: 0.4)
        Task {
            typealias Seen = (picture: CGImage, found: Finder.Found, lifted: Finder.Lifted, gap: CGImage?)
            let seen: Seen? = await Task.detached(priority: .userInitiated) {
                guard let picture = read() else { return nil }
                let found = if let cut { cut } else { await Finder.find(at: SIMD2(Double(spot.x), Double(spot.y)), in: picture) }
                guard let f = found, let l = Finder.lift(f, side: 640) else { return nil }
                return (picture, f, l, Finder.gap(f, l.region, in: picture))
            }.value
            log.add("event", CACurrentMediaTime(), ["looked": CACurrentMediaTime() - began, "found": seen != nil, "distance": simd_distance(point, ray.origin), "spot": [spot.x, spot.y]])
            guard reaching == id else { return }
            reaching = nil
            guard let seen else { return hint = "Nothing stands out there. Try the middle of a picture" }
            guard thumb != nil, link == nil, let now = self.ray else { return hint = "Keep your thumb there until it buzzes, then pull back" }
            let pose = shot.pose(of: seen.lifted.region, through: point)
            stage.add(id, rect: SIMD4(0, 0, 1, 1), kept: false)
            stage.screen = pose
            visuals.add(id, seen.lifted.picture, gap: seen.gap, size: pose.size)
            puff(id, seen.lifted.picture, feet: seen.lifted.feet)
            act(stage.grip(id, now))
            let said = await Task.detached(priority: .userInitiated) { Finder.reading(Finder.words(seen.picture), around: seen.found.rect) }.value
            log.add("event", CACurrentMediaTime(), ["pageSize": said.size?.longest as Any?])
            if let size = said.size { setSide(id, seen.lifted.side(size), .said) } else if let usual = said.usual { setSide(id, usual / 0.76, .named) }
        }
    }

    /// Two fingers apart or together. Without Claude, nobody else can put a wrong size right.
    func pinch(_ k: Float) {
        guard link == nil, let id = stage.recent, let f = flat[id] else { return }
        setSide(id, min(max(f.side * k, 0.03), 8), .said)
    }

    /// A second finger means turning or resizing, not looking for something.
    func stopLooking() { reaching = nil }
    private var start: String { board?.live == true ? "Hold your thumb on anything on the screen" : "Hold your thumb on something, or swipe for more" }
    private func size(of b: (id: UUID, size: SIMD2<Float>, place: [Float], live: Bool)?) -> SIMD2<Float> { b?.size ?? SIMD2(0.3, 0.2) }

    func foundScreen(_ transform: simd_float4x4) {
        guard let board else { return }
        if stage.screen == nil {
            tap.impactOccurred()
            if !anyOut { hint = start }
        }
        log.add("screen", CACurrentMediaTime(), ["at": SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z).list,
                                                 "out": SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z).list])
        stage.screen = ScreenPose(transform: transform, size: board.size)
    }

    // MARK: Thumb

    private var ray: Ray? {
        guard let thumb, let r = view?.ray(through: CGPoint(x: thumb.x, y: thumb.y - raise)) else { return nil }
        return Ray(origin: r.origin, direction: r.direction)
    }

    /// Half a thing's size, past which it belongs on the floor and not on a table.
    private static let bigReach: Float = 0.45
    /// Where the held thing would land. Big things skip tables and go to the floor.
    private func surface(for id: UUID?) -> SIMD3<Float>? {
        guard let thumbRay = ray, let view else { return nil }
        let ray = stage.aim(thumbRay)
        if let demo { return demo.floor(under: ray) }
        func hits(_ target: ARRaycastQuery.Target, _ side: ARRaycastQuery.TargetAlignment) -> [SIMD3<Float>] {
            view.session.raycast(ARRaycastQuery(origin: ray.origin, direction: ray.direction, allowing: target, alignment: side))
                .map { SIMD3($0.worldTransform.columns.3.x, $0.worldTransform.columns.3.y, $0.worldTransform.columns.3.z) }
        }
        let big = id.flatMap { stage.things[$0] }.map { $0.reach > Self.bigReach } ?? false
        let known = hits(.existingPlaneGeometry, .horizontal)
        let wall = hits(.estimatedPlane, .vertical).first.map { simd_length(SIMD2($0.x - ray.origin.x, $0.z - ray.origin.z)) }
        return ground.landing(ray, hits: known + hits(.estimatedPlane, .horizontal), big: big, wall: wall)
    }

    func press(_ p: CGPoint) {
        thumb = p
        raise = 0
        thump.prepare()
        tap.prepare()
        guard let ray else { return }
        let effect = stage.press(ray)
        if effect == nil, board?.live == true, let uv = stage.screen?.hit(ray), uv.min() > 0, uv.max() < 1 {
            let id = UUID()
            reaching = id
            hint = "Looking at that"
            tap.impactOccurred(intensity: 0.4)
            link?.send(.reach(item: id, at: [uv.x, uv.y]))
        } else if effect == nil, link == nil {
            look(along: ray)
        } else if effect == nil {
            log.add("event", CACurrentMediaTime(), ["missed": stage.screen?.hit(ray).map(\.list) as Any?, "hasScreen": stage.screen != nil])
        }
        act(effect)
    }

    func move(_ p: CGPoint) { if thumb != nil { thumb = p } }

    func release(_ p: CGPoint, upward speed: CGFloat, sideways: CGFloat = 0) {
        guard thumb != nil else { return }
        // A quick swipe across the laptop turns the page.
        let holding = stage.active.flatMap { stage.things[$0]?.place }
        if abs(sideways) > 500, abs(sideways) > abs(speed) * 1.5, board?.live != true, holding == nil || holding == .gripped, stage.screen.flatMap({ s in ray.flatMap(s.hit) }) != nil {
            cancelTouch()
            tap.impactOccurred()
            link?.send(.flip(by: sideways < 0 ? 1 : -1))
            return
        }
        thumb = p
        if let ray { act(stage.lift(ray, surface: surface(for: stage.active), flick: speed > 900, time: CACurrentMediaTime())) }
        thumb = nil
    }

    func cancelTouch() {
        act(stage.cancel(time: CACurrentMediaTime()))
        thumb = nil
    }

    func twist(_ angle: Float) { stage.twist(angle) }

    func bringBack() {
        for id in stage.things.keys { act(stage.sendHome(id, time: CACurrentMediaTime())) }
    }

    private func act(_ effect: Stage.Effect?) {
        guard let effect else { return }
        log.add("event", CACurrentMediaTime(), ["effect": "\(effect)", "hasScreen": stage.screen != nil])
        switch effect {
        case .gripped:
            gripStart = CACurrentMediaTime()
            thump.impactOccurred(intensity: 0.6)
            sounds.play(.grip)
            hint = "Keep holding and pull your phone back"
        case .letGo(let id):
            link?.send(.grip(item: id, pull: -1))
            hint = "Hold on, then pull your phone back"
        case .plucked(let id):
            link?.send(.plucked(item: id))
            sounds.play(.pluck)
            thump.impactOccurred(intensity: 1)
            if let t = stage.things[id] { visuals.burst(at: t.center) }
            hint = "Point at the floor or a table and let go"
        case .pickedUp: thump.impactOccurred(intensity: 0.7)
        case .placed:
            thump.impactOccurred(intensity: 0.8)
            snaps = 0
        case .built(let id):
            thump.impactOccurred(intensity: 1)
            sounds.play(.land)
            let waiting = flat[id] != nil && link != nil, alone = link == nil, unsure = flat[id].map { $0.known != .said } ?? false
            hint = waiting && unsure ? "The page didn't give a size, so this one is a guess" : waiting ? "Claude is building the real thing. It'll change right there" : alone ? "Drag to move, drag the ring to turn, pinch to resize" : "Drag it to move, or drag its ring to turn it"
            DispatchQueue.main.asyncAfter(deadline: .now() + (waiting ? 12 : 6)) { [weak self] in
                guard let self, stage.things[id]?.place == .placed, stage.active == nil else { return }
                hint = nil
            }
        case .dropped(let id):
            tap.impactOccurred()
            if stage.things[id]?.place == .floating { hint = "Point your phone at the floor for a moment" }
        case .threw(let id, let after):
            link?.send(.incoming(item: id, after: after))
            sounds.play(.home)
            tap.impactOccurred()
            hint = nil
        case .landed: thump.impactOccurred(intensity: 1)
        }
    }

    // MARK: Every drawn frame

    func tick(dt: Float) {
        let now = CACurrentMediaTime()
        demo?.tick(now: now)
        guard let camera = view?.cameraTransform.matrix else { return }
        let eye = SIMD3(camera.columns.3.x, camera.columns.3.y, camera.columns.3.z)
        let active = stage.active.flatMap { stage.things[$0] }
        // Once it's out, carry it just above the thumb so you can see it.
        raise += ((active?.place == .held ? 95 : 0) - raise) * CGFloat(1 - exp(-dt / 0.15))
        let spot = active.map { $0.place == .held || $0.place == .sliding } == true ? surface(for: active?.id) : nil
        for e in stage.step(ray: ray, surface: spot, eye: eye, floor: demo == nil ? ground.floor : nil, now: now, dt: min(dt, 0.05)) { act(e) }
        ground.look(from: eye.y)
        let gripped = stage.active.flatMap { stage.things[$0] }?.place == .gripped
        let stuck = gripped && now - gripStart > 0.45 && stage.tension < 0.35
        let cue = stuck ? thumb : nil
        if cue != pullCue { pullCue = cue }
        if gripped {
            let ask = stage.pushedIn ? "Other way: pull your phone towards you" : "Keep holding and pull your phone back"
            if hint != ask { hint = ask }
        }
        if let id = stage.active, stage.things[id]?.place == .gripped, abs(stage.tension - lastPull) > 0.02 {
            // Stretching clicks like a ratchet.
            if Int(stage.tension * 6) != Int(lastPull * 6) { tap.impactOccurred(intensity: 0.4 + 0.5 * CGFloat(stage.tension)) }
            lastPull = stage.tension
            link?.send(.grip(item: id, pull: stage.tension))
        }
        if stage.things.values.contains(where: { $0.place == .placed && (0.35...0.95).contains($0.built) }), now - lastTap > 0.075 {
            lastTap = now
            tap.impactOccurred(intensity: 0.5)
            // Rising clicks, so it sounds like it's coming together.
            sounds.play(.snap, rate: 0.8 + 0.06 * Float(snaps))
            snaps += 1
        }
        let out = stage.things.values.contains { $0.isOut }
        if out != anyOut { anyOut = out }
        // The room's shape hides things behind furniture, but it's too rough to use close to the laptop.
        let settled = out && !stage.things.values.contains { [.gripped, .held, .flying].contains($0.place) }
        if demo == nil, let options = view?.environment.sceneUnderstanding.options, options.contains(.occlusion) != settled {
            if settled { view?.environment.sceneUnderstanding.options.insert(.occlusion) } else { view?.environment.sceneUnderstanding.options.remove(.occlusion) }
        }
        var target = spot
        if active?.place == .held {
            let home = ray.map(stage.aimsHome) ?? false
            if home { target = nil }
            // Only offer sending it back once it has properly left.
            let away = stage.screen.map { simd_distance($0.center, eye) > 0.9 } ?? false
            let ask = home && away ? "Let go to send it back" : (active?.reach ?? 0) > Self.bigReach ? "Point at the floor and let go" : "Point at the floor or a table and let go"
            if hint != ask { hint = ask }
        }
        if let t = active, t.place == .turning {
            // A soft click every 15 degrees.
            let notch = Int((t.stands.turn / (.pi / 12)).rounded(.down))
            if let old = lastNotch, old != notch { tap.impactOccurred(intensity: 0.35) }
            lastNotch = notch
        } else { lastNotch = nil }
        visuals.hideHandle = filming
        visuals.update(stage, target: target, now: now, dt: dt)
        if active != nil || showStats {
            log.add("draw", now, ["dt": dt, "eye": eye.list, "place": active.map { "\($0.place)" }, "at": active?.center.list, "scale": active?.scale,
                                  "pull": stage.tension, "spot": spot?.list, "floor": ground.floor, "aim": ray?.direction.list, "heat": ProcessInfo.processInfo.thermalState.rawValue])
        }
        if showStats {
            stats = String(format: "%.0f fps  screen %@  %@", 1 / max(dt, 0.001), stage.screen == nil ? "not found" : "found", active.map { "\($0.place)" } ?? "")
        }
    }
}

extension Session: ARSessionDelegate {
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) { eyes.look(at: frame) }
    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { track(anchors) }
    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { track(anchors) }
    nonisolated func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        let gone = anchors.compactMap { ($0 as? ARPlaneAnchor)?.identifier }
        DispatchQueue.main.async { for id in gone { self.ground.forget(id) } }
    }

    private nonisolated func track(_ anchors: [ARAnchor]) {
        for case let p as ARPlaneAnchor in anchors where p.alignment == .horizontal {
            let id = p.identifier, height = (p.transform * SIMD4(p.center, 1)).y, area = p.planeExtent.width * p.planeExtent.height
            let isFloor = p.classification == .floor
            DispatchQueue.main.async { self.ground.see(id, height: height, area: area, isFloor: isFloor) }
        }
        for case let a as ARImageAnchor in anchors where a.isTracked {
            let transform = a.transform, name = a.referenceImage.name
            DispatchQueue.main.async {
                guard name == self.board?.id.uuidString else { return }
                self.foundScreen(transform)
            }
        }
    }

    nonisolated func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let trouble: String? = switch camera.trackingState {
        case .limited(.insufficientFeatures): "Hard to see here. Turn on a light, or point at something with more detail"
        case .limited(.excessiveMotion): "Move a little slower"
        case .limited(.relocalizing): "Go back to where you were standing"
        default: nil
        }
        DispatchQueue.main.async {
            self.trouble = trouble
            self.log.add("event", CACurrentMediaTime(), ["tracking": trouble ?? "good"])
        }
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        DispatchQueue.main.async { self.trouble = "Camera paused" }
    }

    nonisolated func sessionInterruptionEnded(_ session: ARSession) {
        DispatchQueue.main.async { self.trouble = nil }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.hint = "The camera stopped. Close and reopen Pluck" }
    }
}

/// The camera view, plus raw touches: gestures would add a delay before the grab.
final class TouchView: ARView {
    weak var model: Session?
    private var main: UITouch?
    private var other: UITouch?
    private var angle: CGFloat?
    private var spread: CGFloat?
    private var trail: [(t: Double, p: CGPoint)] = []

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches {
            if main == nil {
                main = t
                trail = [(t.timestamp, t.location(in: self))]
                model?.press(t.location(in: self))
            } else if other == nil { other = t; angle = nil; spread = nil; model?.stopLooking() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let main, touches.contains(main) {
            let p = main.location(in: self)
            trail = (trail + [(main.timestamp, p)]).filter { main.timestamp - $0.t < 0.12 }
            model?.move(p)
        }
        guard let main, let other else { return }
        let a = main.location(in: self), b = other.location(in: self), now = atan2(b.y - a.y, b.x - a.x)
        if let angle { model?.twist(Float(atan2(sin(now - angle), cos(now - angle)))) }
        angle = now
        let apart = max(hypot(b.x - a.x, b.y - a.y), 20)
        if let spread { model?.pinch(Float(apart / spread)) }
        spread = apart
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let other, touches.contains(other) { self.other = nil }
        guard let main, touches.contains(main) else { return }
        let p = main.location(in: self), first = trail.first
        func speed(_ d: (CGPoint) -> CGFloat) -> CGFloat { first.map { d($0.p) / max(main.timestamp - $0.t, 0.02) } ?? 0 }
        self.main = nil
        other = nil
        model?.release(p, upward: speed { $0.y - p.y }, sideways: speed { p.x - $0.x })
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        main = nil
        other = nil
        model?.cancelTouch()
    }
}

struct StageView: UIViewRepresentable {
    let model: Session
    func makeUIView(context: Context) -> ARView {
        let view = TouchView(frame: .zero, cameraMode: Session.isDemo ? .nonAR : .ar, automaticallyConfigureSession: false)
        view.isMultipleTouchEnabled = true
        view.model = model
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableFaceMesh]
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
