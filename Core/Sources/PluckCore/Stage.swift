import Foundation
import simd

/// The board on the laptop, as a rectangle in the room.
public struct ScreenPose: Sendable {
    /// Matches ARKit image anchors: x points right, y out of the screen, z down.
    public var transform: simd_float4x4
    public var size: SIMD2<Float>
    public init(transform: simd_float4x4, size: SIMD2<Float>) { self.transform = transform; self.size = size }

    public var center: SIMD3<Float> { SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z) }

    /// Turns something that stands up facing +z so it lies in the screen, facing out.
    public var orientation: simd_quatf {
        func axis(_ c: SIMD4<Float>) -> SIMD3<Float> { simd_normalize(SIMD3(c.x, c.y, c.z)) }
        return simd_quatf(simd_float3x3(axis(transform.columns.0), -axis(transform.columns.2), axis(transform.columns.1)))
    }

    /// `uv` runs 0 to 1 from the board's top left.
    public func world(_ uv: SIMD2<Float>) -> SIMD3<Float> {
        let p = (uv - 0.5) * size
        let w = transform * SIMD4(p.x, 0, p.y, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    /// The same glass, showing a picture of another size with its middle this far right and down.
    public func moved(by d: SIMD2<Float>, size: SIMD2<Float>) -> ScreenPose {
        var t = transform
        t.columns.3 += t.columns.0 * d.x + t.columns.2 * d.y
        return ScreenPose(transform: t, size: size)
    }

    /// Where a straight line meets the screen's surface. May fall outside 0 to 1.
    public func hit(_ ray: Ray) -> SIMD2<Float>? {
        let inverse = transform.inverse
        let o = inverse * SIMD4(ray.origin, 1), d = inverse * SIMD4(ray.direction, 0)
        guard o.y > 0, d.y < -1e-4 else { return nil }
        let t = -o.y / d.y
        return SIMD2(o.x + d.x * t, o.z + d.z * t) / size + 0.5
    }

    public func distance(_ p: SIMD3<Float>) -> Float { (transform.inverse * SIMD4(p, 1)).y }
}

/// From the phone's camera through the thumb.
public struct Ray: Sendable {
    public var origin: SIMD3<Float>
    public var direction: SIMD3<Float>
    public init(origin: SIMD3<Float>, direction: SIMD3<Float>) { self.origin = origin; self.direction = simd_normalize(direction) }
    public func at(_ d: Float) -> SIMD3<Float> { origin + direction * d }
}

/// One thing that can be pulled out.
public struct Thing: Sendable {
    public enum Place: Equatable, Sendable { case onScreen, gripped, held, sliding, turning, floating, placed, flying }
    public let id: UUID
    /// Where its picture is on the board: left, top, width, height, each 0 to 1.
    public var rect: SIMD4<Float>
    /// Half its real length corner to corner, and its real middle above its feet, in metres.
    public var reach: Float = 0.15
    public var middle = SIMD3<Float>.zero
    /// Which way its picture was taken from, in radians.
    public var yaw: Float = 0
    public var pitch: Float = 0

    public internal(set) var place = Place.onScreen
    /// Its middle in the room.
    public internal(set) var center = SIMD3<Float>.zero
    public internal(set) var orientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    public internal(set) var scale: Float = 0
    /// 0 is a flat picture on the laptop, 1 a solid thing.
    public internal(set) var lift: Float = 0
    /// 0 when it starts landing in the room, 1 once it's fully built there.
    public internal(set) var built: Float = 0

    var turn: Float = 0, spot = SIMD3<Float>.zero, facing: Float = 0
    var hold: Float = 0.4, offset = SIMD3<Float>.zero
    /// While sliding: turns the thumb's direction into the direction of its feet.
    var toFeet = SIMD2<Float>.zero
    /// Whether pointing at the laptop now means "send it home". Not when it was standing in front of it.
    var mayGoHome = true
    var flight: (from: SIMD3<Float>, scale: Float, orientation: simd_quatf, start: Double, length: Double)?

    public init(id: UUID, rect: SIMD4<Float>) { self.id = id; self.rect = rect }
    public var home: SIMD2<Float> { SIMD2(rect.x + rect.z / 2, rect.y + rect.w / 2) }
    /// Still only a picture, so it always faces you.
    public internal(set) var flat = false
    /// The ring on the floor that turns it: its radius, wide enough to clear the thing and to hit with a thumb.
    public var ring: Float { max(foot * 1.12, foot + 0.05, 0.14) }
    /// Where it stands, and how far it has been turned.
    public var stands: (at: SIMD3<Float>, turn: Float) { (spot, facing + turn) }
    var foot: Float = 0.2
    /// While turning: where the thumb last was around the ring.
    var thumbAngle: Float = 0
    public var isOut: Bool { place != .onScreen && place != .gripped }

    /// Our pictures frame a thing so its side is 2.1 times `reach`.
    func screenScale(_ s: ScreenPose) -> Float { min(rect.z * s.size.x, rect.w * s.size.y) / (2.1 * reach) }
    var handScale: Float { min(1, Stage.handSize / (2 * reach)) }
    var pictureTilt: simd_quatf { simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -yaw, axis: SIMD3(0, 1, 0)) }
    func upright(_ facing: Float) -> simd_quatf { simd_quatf(angle: facing + turn - yaw, axis: SIMD3(0, 1, 0)) }
}

/// The rules: thumb on it, pull the phone back, it comes out. Lift the thumb and it lands where you
/// point: on the floor at its real size, or back in the laptop.
public struct Stage: Sendable {
    public enum Effect: Equatable, Sendable {
        case gripped(UUID), letGo(UUID)
        case plucked(UUID)
        case pickedUp(UUID), placed(UUID), built(UUID), dropped(UUID)
        /// Will hit the laptop after this many seconds.
        case threw(UUID, after: Double)
        case landed(UUID)
    }

    /// How far the phone has to pull before a thing comes loose.
    public static let pullLength: Float = 0.045
    /// How big things look while carried.
    static let handSize: Float = 0.19
    static let buildTime: Float = 1.5

    public private(set) var things: [UUID: Thing] = [:]
    public var screen: ScreenPose?
    public private(set) var active: UUID?
    private var last: UUID?
    /// What two fingers act on.
    public var recent: UUID? { (active ?? last).flatMap { things[$0]?.isOut == true ? $0 : nil } }
    /// 0 to 1 while a gripped thing is being stretched.
    public private(set) var tension: Float = 0
    /// The furthest in the phone has pushed since the grip, 0 or below. The pull counts from there.
    private var deepest: Float = 0
    /// True when the phone is moving toward the laptop, the wrong way.
    public var pushedIn: Bool { deepest < -0.015 && tension < 0.2 }

    public init() {}

    private var listed: Set<UUID> = []
    /// Something removed from the page while it was in the room has nowhere to go back to, so it just goes.
    private mutating func settle(_ id: UUID) { if !listed.contains(id) { things[id] = nil; if active == id { active = nil } } }

    /// Matches the laptop's current board. Things already in the room stay there.
    public mutating func setBoard(_ board: [(id: UUID, rect: SIMD4<Float>)]) {
        let ids = Set(board.map(\.id))
        listed = ids
        for (id, t) in things where !ids.contains(id) && !t.isOut { things[id] = nil; if active == id { active = nil } }
        for b in board { things[b.id, default: Thing(id: b.id, rect: b.rect)].rect = b.rect }
        screen = nil
    }

    /// Something new on the board, found under a thumb.
    /// When it isn't `kept`, it's gone for good once it's back in the screen.
    public mutating func add(_ id: UUID, rect: SIMD4<Float>, kept: Bool = true) {
        guard things[id] == nil else { return }
        if kept { listed.insert(id) }
        things[id] = Thing(id: id, rect: rect)
    }

    /// Until its solid version arrives, an item is a standing picture: `side` metres across, its feet this far up.
    /// With a `foot`, it has been puffed up and stands like a solid thing, taking up this much room.
    public mutating func setPicture(_ id: UUID, side: Float, feet: Float, foot: Float? = nil) {
        // Our pictures are 2.1 times `reach` across.
        let half = side / 2.1 / Float(2).squareRoot(), middle = side * (0.5 - feet)
        setShape(id, low: SIMD3(-half, middle - half, 0), high: SIMD3(half, middle + half, 0), yaw: 0, pitch: 0)
        things[id]?.flat = foot == nil
        if let foot { things[id]?.foot = max(foot, 0.05) }
    }

    /// Its solid version just arrived: comes together again where it stands.
    public mutating func rebuild(_ id: UUID) { if things[id]?.place == .placed { things[id]!.built = 0 } }

    public mutating func setShape(_ id: UUID, low: SIMD3<Float>, high: SIMD3<Float>, yaw: Float, pitch: Float) {
        guard var t = things[id] else { return }
        let old = t.reach
        t.reach = max(simd_length(high - low) / 2, 0.01)
        t.middle = (low + high) / 2
        t.foot = max(simd_length(simd_max(simd_abs(SIMD2(low.x, low.z)), simd_abs(SIMD2(high.x, high.z)))), 0.05)
        t.yaw = yaw; t.pitch = pitch
        t.flat = false
        if t.place == .placed { t.center = t.spot + t.upright(t.facing).act(t.middle) } else { t.scale *= old / t.reach }
        things[id] = t
    }

    // MARK: Thumb

    public mutating func press(_ ray: Ray) -> Effect? {
        guard active == nil else { return nil }
        // Things in the room are in front of the laptop's glass, so they win.
        let near = things.values.compactMap { t -> (Thing, Float)? in
            guard t.place == .placed || t.place == .floating else { return nil }
            let along = simd_dot(t.center - ray.origin, ray.direction)
            let miss = simd_distance(ray.at(along), t.center)
            return along > 0 && miss < max(t.reach * t.scale * 0.75, 0.05) ? (t, along) : nil
        }.min { $0.1 < $1.1 }
        if var t = ringed, let p = floorPoint(ray, t.spot.y) {
            // The near side of the ring always turns. Behind the thing, the thing itself is in the way.
            let out = simd_length(p - t.spot), front = simd_distance(p, ray.origin) < simd_distance(t.spot, ray.origin)
            if out > t.ring * 0.84, out < t.ring * 1.3 + 0.03, front || near == nil {
                t.thumbAngle = Self.bearing(from: t.spot, to: p)
                t.place = .turning
                return take(t, .pickedUp(t.id))
            }
        }
        if var t = near?.0 {
            t.hold = min(simd_dot(t.center - ray.origin, ray.direction), 0.45)
            t.mayGoHome = true
            if t.place == .placed {
                t.toFeet = Self.angles(t.spot - ray.origin) - Self.angles(ray.direction)
                t.mayGoHome = !aimsHome(ray)
                t.place = .sliding
            } else { t.offset = .zero; t.place = .held }
            return take(t, .pickedUp(t.id))
        }
        guard let screen, let uv = screen.hit(ray), let t = item(at: uv) else { return nil }
        return grip(t.id, ray)
    }

    /// Takes hold of something still on the laptop.
    public mutating func grip(_ id: UUID, _ ray: Ray) -> Effect? {
        guard active == nil, let screen, let uv = screen.hit(ray), var t = things[id], t.place == .onScreen else { return nil }
        t.hold = simd_distance(ray.origin, screen.world(uv))
        t.offset = screen.world(t.home) - screen.world(uv)
        t.turn = 0
        t.place = .gripped
        t.mayGoHome = true
        tension = 0
        deepest = 0
        return take(t, .gripped(t.id))
    }

    /// The line to look along for a place to stand. When something is dragged by its top, this points at its
    /// feet, so it neither jumps nor needs any floor behind the thumb.
    public func aim(_ ray: Ray) -> Ray {
        guard let t = active.flatMap({ things[$0] }), t.place == .sliding else { return ray }
        let a = Self.angles(ray.direction) + t.toFeet, pitch = a.y.clamped(-1.5, -0.03)
        return Ray(origin: ray.origin, direction: SIMD3(sin(a.x) * cos(pitch), sin(pitch), cos(a.x) * cos(pitch)))
    }

    /// The thing whose ring is showing: the last one touched, once it stands finished on the floor.
    public var ringed: Thing? {
        guard let last, let t = things[last], !t.flat else { return nil }
        if t.place == .turning { return t }
        return t.place == .placed && t.built >= 1 ? t : nil
    }

    private func floorPoint(_ ray: Ray, _ y: Float) -> SIMD3<Float>? {
        guard ray.direction.y < -0.02, ray.origin.y > y else { return nil }
        return ray.at((y - ray.origin.y) / ray.direction.y)
    }

    /// Compass direction and tilt, in radians.
    private static func angles(_ v: SIMD3<Float>) -> SIMD2<Float> { SIMD2(atan2(v.x, v.z), atan2(v.y, simd_length(SIMD2(v.x, v.z)))) }

    private mutating func take(_ t: Thing, _ e: Effect) -> Effect {
        things[t.id] = t
        active = t.id
        last = t.id
        return e
    }

    /// The item whose picture is under this spot, forgiving a near miss.
    public func item(at uv: SIMD2<Float>) -> Thing? {
        things.values.filter { t in
            t.place == .onScreen && uv.x > t.rect.x - 0.03 && uv.x < t.rect.x + t.rect.z + 0.03
                && uv.y > t.rect.y - 0.04 && uv.y < t.rect.y + t.rect.w + 0.04
        }.min { simd_distance($0.home, uv) < simd_distance($1.home, uv) }
    }

    /// `flick` is true when the thumb left moving fast toward the top of the phone.
    public mutating func lift(_ ray: Ray, surface: SIMD3<Float>?, flick: Bool, time: Double) -> Effect? {
        guard let id = active, var t = things[id] else { return nil }
        active = nil
        tension = 0
        defer { things[id] = t }
        if t.place == .gripped {
            t.flight = (t.center, t.scale, t.orientation, time, 0.18)
            t.place = .flying
            return .letGo(id)
        }
        if t.place == .turning { t.place = .placed; return .dropped(id) }
        if let screen, t.mayGoHome || flick, aims(at: screen, ray, flick: flick) {
            let length = Double((simd_distance(t.center, screen.world(t.home)) / 2.2).clamped(0.22, 0.5))
            t.flight = (t.center, t.scale, t.orientation, time, length)
            t.place = .flying
            return .threw(id, after: length)
        }
        if t.place == .sliding { t.place = .placed; return .dropped(id) }
        guard let surface else { t.place = .floating; return .dropped(id) }
        t.spot = surface
        t.facing = Self.bearing(from: surface, to: ray.origin)
        t.built = 0
        t.place = .placed
        return .placed(id)
    }

    /// Something took the touch away, such as a phone call.
    public mutating func cancel(time: Double) -> Effect? {
        guard let id = active, var t = things[id] else { return nil }
        if t.place == .gripped { return lift(Ray(origin: .zero, direction: SIMD3(0, 0, -1)), surface: nil, flick: false, time: time) }
        active = nil
        t.place = t.place == .sliding || t.place == .turning ? .placed : .floating
        things[id] = t
        return .dropped(id)
    }

    /// Two fingers turning, in radians.
    public mutating func twist(_ angle: Float) {
        guard let id = recent else { return }
        things[id]!.turn -= angle
    }

    public mutating func sendHome(_ id: UUID, time: Double) -> Effect? {
        guard var t = things[id], t.isOut, t.place != .flying, active != id else { return nil }
        guard let screen else { t.place = .onScreen; t.lift = 0; things[id] = t; settle(id); return .landed(id) }
        let length = Double((simd_distance(t.center, screen.world(t.home)) / 2.2).clamped(0.22, 0.5))
        t.flight = (t.center, t.scale, t.orientation, time, length)
        t.place = .flying
        things[id] = t
        return .threw(id, after: length)
    }

    /// True when letting go now would send it back to the laptop.
    public func aimsHome(_ ray: Ray) -> Bool { screen.map { aims(at: $0, ray, flick: false) } ?? false }

    /// From across the room the laptop is a small target and the thing you carry hides it, so anything
    /// within 10 degrees counts. A flick counts from further off.
    private func aims(at s: ScreenPose, _ ray: Ray, flick: Bool) -> Bool {
        if let uv = s.hit(ray), uv.min() > -0.12, uv.max() < 1.12 { return true }
        return simd_dot(simd_normalize(s.center - ray.origin), ray.direction) > (flick ? 0.8 : 0.985)
    }

    // MARK: Every drawn frame

    public mutating func step(ray: Ray?, surface: SIMD3<Float>?, eye: SIMD3<Float>, floor: Float? = nil, now: Double, dt: Float) -> [Effect] {
        var effects: [Effect] = []
        func ease(_ time: Float) -> Float { 1 - exp(-dt / time) }
        for (id, old) in things {
            var t = old
            let face = Self.bearing(from: t.center, to: eye)
            switch t.place {
            case .onScreen:
                guard let screen else { continue }
                rest(&t, on: screen)
            case .gripped:
                guard let screen, let ray, id == active else { break }
                var target = ray.at(t.hold) + t.offset
                // Pushing in first doesn't have to be undone: the pull starts wherever you turn round.
                let out = screen.distance(target)
                deepest = min(deepest, out)
                tension = ((out - deepest) / Self.pullLength).clamped(0, 1)
                target -= simd_normalize(SIMD3(screen.transform.columns.1.x, screen.transform.columns.1.y, screen.transform.columns.1.z)) * deepest
                rest(&t, on: screen)
                // It resists: moves less than the phone, and starts to swell.
                t.center += (target - t.center) * tension * 0.45
                t.lift = tension * 0.35
                if tension >= 1 {
                    t.place = .held
                    tension = 0
                    effects.append(.plucked(id))
                }
            case .held:
                guard let ray, id == active else { break }
                t.hold += (min(t.hold, 0.42) - t.hold) * ease(0.35)
                t.offset *= 1 - ease(0.12)
                t.center += (ray.at(t.hold) + t.offset - t.center) * ease(0.03)
                t.lift += (1 - t.lift) * ease(0.16)
                t.built += (0 - t.built) * ease(0.1)
                t.scale += (t.handScale - t.scale) * ease(0.16)
                t.orientation = simd_slerp(t.orientation, t.upright(face), ease(0.14))
            case .sliding:
                guard let ray, id == active else { break }
                let home = aimsHome(ray)
                if !home { t.mayGoHome = true }
                if home, t.mayGoHome {
                    // Pointing at the laptop: shrink into the hand, ready to go home.
                    t.hold = 0.42
                    t.offset = .zero
                    t.place = .held
                } else {
                    // Nothing measured there: keep sliding at the height it stands on.
                    let line = aim(ray), down = (t.spot.y - line.origin.y) / line.direction.y
                    if let spot = surface ?? (down > 0 && down < 7 ? line.at(down) : nil) { t.spot += (spot - t.spot) * ease(0.05) }
                    stand(&t, ease(0.06))
                }
            case .turning:
                if let ray, id == active, let p = floorPoint(ray, t.spot.y), simd_distance(p, t.spot) > t.ring * 0.15 {
                    let a = Self.bearing(from: t.spot, to: p), d = a - t.thumbAngle
                    t.turn += atan2(sin(d), cos(d))
                    t.thumbAngle = a
                }
                stand(&t, ease(0.04))
            case .floating:
                if let floor, floor < eye.y - 0.1 {
                    // It was waiting for the phone to see the floor. Land under itself, but not on your toes.
                    let away = SIMD3(t.center.x - eye.x, 0, t.center.z - eye.z), d = simd_length(away)
                    let feet = eye + (d > 1e-3 ? away / d : SIMD3(0, 0, -1)) * max(d, 0.5 + t.reach * 0.7)
                    t.spot = SIMD3(feet.x, floor, feet.z)
                    t.facing = Self.bearing(from: t.spot, to: eye)
                    t.built = 0
                    t.place = .placed
                    effects.append(.placed(id))
                    break
                }
                t.orientation = simd_slerp(t.orientation, t.upright(face), ease(0.3))
                t.lift += (1 - t.lift) * ease(0.16)
                t.scale += (t.handScale - t.scale) * ease(0.16)
            case .placed:
                let before = t.built
                t.built = min(1, t.built + dt / Self.buildTime)
                if before < 1, t.built >= 1 { effects.append(.built(id)) }
                if t.flat { t.facing = Self.bearing(from: t.spot, to: eye) - t.turn }
                stand(&t, ease(0.13))
            case .flying:
                guard let screen, let f = t.flight else { t.place = .onScreen; t.lift = 0; break }
                let p = Float((now - f.start) / f.length).clamped(0, 1), s = p * p * (3 - 2 * p)
                var goal = t
                rest(&goal, on: screen)
                t.center = simd_mix(f.from, goal.center, SIMD3(repeating: s))
                t.scale = f.scale + (goal.scale - f.scale) * s
                t.orientation = simd_slerp(f.orientation, goal.orientation, s)
                t.lift = min(t.lift, 1 - p * p)
                t.built = 0
                if p >= 1 { rest(&t, on: screen); t.place = .onScreen; t.flight = nil; effects.append(.landed(id)) }
            }
            things[id] = t
            if t.place == .onScreen { settle(id) }
        }
        return effects
    }

    private func rest(_ t: inout Thing, on s: ScreenPose) {
        t.center = s.world(t.home)
        t.scale = t.screenScale(s)
        t.orientation = s.orientation * t.pictureTilt
        t.lift = 0
        t.built = 0
    }

    private func stand(_ t: inout Thing, _ k: Float) {
        t.lift += (1 - t.lift) * k
        t.scale += (1 - t.scale) * k
        t.orientation = simd_slerp(t.orientation, t.upright(t.facing), k)
        t.center += (t.spot + t.orientation.act(t.middle) * t.scale - t.center) * k
    }

    private static func bearing(from a: SIMD3<Float>, to b: SIMD3<Float>) -> Float { atan2(b.x - a.x, b.z - a.z) }
}

extension Comparable {
    public func clamped(_ low: Self, _ high: Self) -> Self { min(max(self, low), high) }
}
