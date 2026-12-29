import Foundation
import simd

/// One Euro filter: steady when the hand is still, quick when it moves fast.
public struct OneEuro: Sendable {
    public var minCutoff: Float
    public var beta: Float
    private var value: SIMD3<Float>?
    public private(set) var velocity = SIMD3<Float>.zero
    private var time = 0.0

    public init(minCutoff: Float = 1.8, beta: Float = 9) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    public mutating func reset() { value = nil; velocity = .zero }

    public mutating func update(_ x: SIMD3<Float>, time now: Double) -> SIMD3<Float> {
        guard let old = value, now > time else {
            if value == nil { value = x; time = now }
            return value ?? x
        }
        let dt = Float(now - time)
        velocity += ((x - old) / dt - velocity) * Self.alpha(cutoff: 4, dt)
        let new = old + (x - old) * Self.alpha(cutoff: minCutoff + beta * simd_length(velocity), dt)
        value = new
        time = now
        return new
    }

    private static func alpha(cutoff: Float, _ dt: Float) -> Float {
        let r = 2 * Float.pi * cutoff * dt
        return r / (r + 1)
    }
}

/// The orb: sticks to the fingers when held, drifts to a stop when let go.
public struct Orb: Sendable {
    public private(set) var position: SIMD3<Float>
    public private(set) var isHeld = false
    private var velocity = SIMD3<Float>.zero
    private var filter = OneEuro()
    private var target: (position: SIMD3<Float>, time: Double)?
    private var recent: [(velocity: SIMD3<Float>, time: Double)] = []

    /// How close, as seen on screen, a pinch must be to pick the orb up. Metres.
    public static let grabRadius: Float = 0.08
    /// Never guess further ahead than this, or the orb overshoots when the hand stops.
    static let maxLookAhead = 0.06

    public init(position: SIMD3<Float>) { self.position = position }

    public mutating func grab(at hand: SIMD3<Float>, time: Double) {
        isHeld = true
        recent = []
        filter.reset()
        moveHand(to: hand, time: time)
    }

    public mutating func moveHand(to hand: SIMD3<Float>, time: Double) {
        guard isHeld else { return }
        target = (filter.update(hand, time: time), time)
        recent.append((filter.velocity, time))
        recent.removeAll { time - $0.time > 0.18 }
    }

    /// The fastest the hand moved just before now. Hands slow down as fingers open, so the speed at
    /// the exact moment of release undersells the throw.
    public var throwVelocity: SIMD3<Float> {
        recent.max { simd_length($0.velocity) < simd_length($1.velocity) }?.velocity ?? .zero
    }

    /// Pass false when we merely lost sight of the hand, so the orb stays put.
    public mutating func release(withMomentum: Bool = true) {
        guard isHeld else { return }
        isHeld = false
        velocity = withMomentum ? filter.velocity : .zero
        let speed = simd_length(velocity)
        if speed > 1.5 { velocity *= 1.5 / speed }
        target = nil
    }

    static let followTime: Float = 0.028

    /// Call once per drawn frame. `now` is when the camera took the picture being shown, so the orb
    /// matches the hand you see rather than where the real one has got to since.
    public mutating func step(now: Double, dt: Float) {
        if isHeld, let target {
            let ahead = Float(min(max(now - target.time, 0), Self.maxLookAhead))
            let aim = target.position + filter.velocity * ahead
            position += (aim - position) * (1 - exp(-dt / Self.followTime))
        } else {
            position += velocity * dt
            velocity *= exp(-dt * 5)
        }
    }
}
