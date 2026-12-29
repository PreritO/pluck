import Foundation
import simd

/// The photo on the laptop, as a rectangle in the room.
public struct ScreenPose: Sendable {
    /// Matches ARKit image anchors: x points right, y out of the screen, z down.
    public var transform: simd_float4x4
    public var size: SIMD2<Float>
    public init(transform: simd_float4x4, size: SIMD2<Float>) {
        self.transform = transform
        self.size = size
    }

    public var center: SIMD3<Float> { SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z) }

    /// `uv` runs 0 to 1 from the photo's top left.
    public func world(_ uv: SIMD2<Float>) -> SIMD3<Float> {
        let p = (uv - 0.5) * size
        let w = transform * SIMD4(p.x, 0, p.y, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    /// Where a straight line meets the screen's surface. May fall outside 0 to 1.
    public func hit(from origin: SIMD3<Float>, toward direction: SIMD3<Float>) -> SIMD2<Float>? {
        let inverse = transform.inverse
        let o = inverse * SIMD4(origin, 1), d = inverse * SIMD4(direction, 0)
        guard o.y > 0, d.y < -1e-4 else { return nil }
        let t = -o.y / d.y
        return SIMD2(o.x + d.x * t, o.z + d.z * t) / size + 0.5
    }

    public func distance(_ p: SIMD3<Float>) -> Float { (transform.inverse * SIMD4(p, 1)).y }
}

/// Where the fingers are in one camera frame.
public struct HandPoint: Sendable {
    public var pixel: SIMD2<Float>
    public var world: SIMD3<Float>
    public init(pixel: SIMD2<Float>, world: SIMD3<Float>) { self.pixel = pixel; self.world = world }
}

/// The whole trick as rules: on the screen, in your hand, floating, or flying back.
public struct Stage: Sendable {
    public enum Place: Equatable, Sendable { case onScreen, held, floating, flying }
    public enum Effect: Equatable, Sendable {
        /// Pulled out of the laptop at this spot.
        case plucked(SIMD2<Float>)
        case pickedUp, dropped
        /// Will hit the laptop at this spot after this many seconds.
        case threw(SIMD2<Float>, after: Double)
        case landed
    }

    public private(set) var place: Place
    public private(set) var orb: Orb
    public var screen: ScreenPose?
    /// 0 looks like the photo on the laptop (its size and angle), 1 like the one in your hand.
    public private(set) var lifted: Float

    private var flight: (from: SIMD3<Float>, to: SIMD2<Float>, start: Double, length: Double, lifted: Float)?

    /// Starts as a loose orb to practise with.
    public init(floatingAt position: SIMD3<Float>) {
        place = .floating
        orb = Orb(position: position)
        lifted = 1
    }

    /// Starts as a photo on the laptop.
    public init() {
        place = .onScreen
        orb = Orb(position: .zero)
        lifted = 0
    }

    public var position: SIMD3<Float> { orb.position }

    public mutating func pinch(_ event: PinchDetector.Event, hand: HandPoint?, view: CameraView, time: Double) -> Effect? {
        switch (event, place) {
        case (.began, .onScreen):
            guard let hand, let screen, let uv = pointed(at: screen, hand: hand, view: view, margin: 0.06) else { return nil }
            orb = Orb(position: screen.world(uv))
            orb.grab(at: hand.world, time: time)
            place = .held
            return .plucked(uv)
        case (.began, .floating):
            guard let hand, let gap = view.apparentGap(pixel: hand.pixel, to: orb.position), gap < Orb.grabRadius else { return nil }
            orb.grab(at: hand.world, time: time)
            place = .held
            return .pickedUp
        case (.released, .held):
            if let screen, let uv = aim(at: screen, hand: hand, view: view) {
                let distance = simd_distance(orb.position, screen.world(uv))
                let speed = max(simd_length(orb.throwVelocity), 1.4)
                let length = Double((distance / speed).clamped(0.16, 0.45))
                flight = (orb.position, uv, time, length, lifted)
                orb.release()
                place = .flying
                return .threw(uv, after: length)
            }
            orb.release()
            place = .floating
            return .dropped
        case (.lost, .held):
            orb.release(withMomentum: false)
            place = .floating
            return .dropped
        default:
            return nil
        }
    }

    public mutating func moveHand(to hand: HandPoint, time: Double) {
        if place == .held { orb.moveHand(to: hand.world, time: time) }
    }

    /// Call once per drawn frame.
    public mutating func step(now: Double, dt: Float) -> Effect? {
        guard place == .flying, let flight, let screen else {
            if place == .flying { place = .floating }
            guard place != .onScreen else { return nil }
            orb.step(now: now, dt: dt)
            lifted += (1 - lifted) * (1 - exp(-dt / 0.11))
            return nil
        }
        let t = Float(((now - flight.start) / flight.length)).clamped(0, 1)
        orb = Orb(position: simd_mix(flight.from, screen.world(flight.to), SIMD3(repeating: t * t * 0.4 + t * 0.6)))
        lifted = flight.lifted * (1 - t * t)
        guard t >= 1 else { return nil }
        self.flight = nil
        place = .onScreen
        lifted = 0
        return .landed
    }

    private func pointed(at screen: ScreenPose, hand: HandPoint, view: CameraView, margin: Float) -> SIMD2<Float>? {
        let eye = view.world(pixel: view.center, depth: 0)
        let ray = view.world(pixel: hand.pixel, depth: 1) - eye
        guard let uv = screen.hit(from: eye, toward: ray),
              uv.min() > -margin, uv.max() < 1 + margin else { return nil }
        return simd_clamp(uv, SIMD2(repeating: 0), SIMD2(repeating: 1))
    }

    /// Forgiving on purpose: a flick roughly toward the laptop counts, and so does placing the photo on it.
    private func aim(at screen: ScreenPose, hand: HandPoint?, view: CameraView) -> SIMD2<Float>? {
        let v = orb.throwVelocity
        let speed = simd_length(v)
        let there = simd_normalize(screen.center - orb.position)
        if speed > 0.45, simd_dot(v / speed, there) > 0.72 {
            let uv = screen.hit(from: orb.position, toward: v) ?? SIMD2(0.5, 0.5)
            return simd_clamp(uv, SIMD2(repeating: 0.12), SIMD2(repeating: 0.88))
        }
        if let hand, abs(screen.distance(orb.position)) < 0.14 {
            return pointed(at: screen, hand: hand, view: view, margin: 0.05)
        }
        return nil
    }
}
