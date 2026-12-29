import Foundation
import Testing
import simd
@testable import PluckCore

private func events(_ ratios: [Float?], fps: Double = 30) -> [PinchDetector.Event] {
    var d = PinchDetector()
    return ratios.enumerated().compactMap { d.update(ratio: $1, time: Double($0) / fps) }
}

@Suite struct PinchTests {
    @Test func cleanPinchAndRelease() {
        #expect(events([0.9, 0.5, 0.25, 0.2, 0.2, 0.6, 0.8, 0.9, 0.9]) == [.began, .released])
    }
    @Test func oneNoisyFrameIsNotAPinch() {
        #expect(events([0.9, 0.9, 0.25, 0.9, 0.9]) == [])
    }
    @Test func oneNoisyFrameIsNotARelease() {
        #expect(events([0.9, 0.1, 0.1, 0.9, 0.1, 0.1]) == [.began])
    }
    @Test func hoveringBetweenThresholdsNeverFlickers() {
        #expect(events([0.1] + (0..<60).map { $0 % 2 == 0 ? 0.3 : 0.42 }) == [.began])
    }
    @Test func shortGapKeepsHoldingLongGapLetsGo() {
        #expect(events([0.1, 0.1] + [Float?](repeating: nil, count: 6) + [0.1, 0.1]) == [.began])
        #expect(events([0.1, 0.1] + [Float?](repeating: nil, count: 15)) == [.began, .lost])
    }
}

@Suite struct SpaceTests {
    let view = CameraView(
        transform: simd_float4x4(simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3(1, 2, 0.5)))),
        focal: SIMD2(1450, 1450), center: SIMD2(960, 720))

    @Test func pixelToRoomAndBack() {
        let p = view.local(view.world(pixel: SIMD2(1200, 300), depth: 0.4))
        #expect(simd_distance(p, SIMD3(240.0 / 1450 * 0.4, 420.0 / 1450 * 0.4, -0.4)) < 1e-4)
    }
    @Test func gapIsZeroWhenFingerCoversObjectAtAnyDepth() {
        let object = view.world(pixel: SIMD2(1200, 300), depth: 0.8)
        #expect(view.apparentGap(pixel: SIMD2(1200, 300), to: object)! < 1e-4)
        #expect(view.apparentGap(pixel: SIMD2(300, 900), to: object)! > Orb.grabRadius)
    }
    @Test func objectBehindCameraCannotBeGrabbed() {
        let behind = view.world(pixel: view.center, depth: -0.5)
        #expect(view.apparentGap(pixel: view.center, to: behind) == nil)
    }
    @Test func lidarThatSlipsPastAFingerIsIgnored() {
        var d = HandDepth()
        #expect(abs(d.update(lidar: [0.30, 0.31, 1.9], looks: 0.35, time: 0)! - 0.305) < 1e-4)
        var wall = HandDepth()
        #expect(wall.update(lidar: [1.9, 2.0], looks: 0.35, time: 0) == 0.35)
    }
    @Test func oneWildDistanceDoesNotMoveTheHandButARealMoveDoes() {
        var d = HandDepth()
        _ = d.update(lidar: [0.3], looks: nil, time: 0)
        #expect(d.update(lidar: [0.47], looks: nil, time: 0.016) == 0.3)
        var last: Float = 0
        for i in 2..<30 { last = d.update(lidar: [0.47], looks: nil, time: Double(i) / 60)! }
        #expect(abs(last - 0.47) < 0.005)
    }
    /// What broke the first session on a real phone: close up, the palm is outside the picture.
    @Test func pinchIsReadWithoutThePalm() {
        let edge = JointPoint(SIMD2(1000, 1415), confidence: 0.6)
        let hand = HandSample(time: 0, joints: [
            .thumbTip: .init(SIMD2(1200, 700), confidence: 0.9), .indexTip: .init(SIMD2(1130, 700), confidence: 0.9),
            .wrist: edge, .indexKnuckle: edge, .middleKnuckle: edge, .littleKnuckle: edge,
        ], imageSize: SIMD2(1920, 1440))
        #expect(hand.palmPixels == nil)
        #expect(hand.pinchRatio(pixelsPerMetre: 1450 / 0.3)! < PinchDetector.Config().beginRatio)
    }
    /// Upright picture corners must land on the right corners of the rotated camera image.
    @Test func visionPointsMapToSensorPixels() {
        let size = SIMD2<Float>(1920, 1440)
        #expect(HandReader.pixel(SIMD2(1, 1), size: size, sideways: true) == SIMD2(0, 0))
        #expect(HandReader.pixel(SIMD2(0, 0), size: size, sideways: true) == SIMD2(1920, 1440))
    }
}

@Suite struct OrbTests {
    /// Hand readings at 30 Hz arriving 40 ms after the picture they belong to, drawing at 60 fps.
    private func follow(_ path: (Double) -> SIMD3<Float>, seconds: Double) -> [Float] {
        var orb = Orb(position: path(0))
        orb.grab(at: path(0), time: 0)
        var errors: [Float] = []
        for i in 0..<Int(seconds * 60) {
            let now = Double(i) / 60
            if i % 2 == 0, now > 0.04 { orb.moveHand(to: path(now - 0.04), time: now - 0.04) }
            orb.step(now: now, dt: 1 / 60)
            if now > 0.3 { errors.append(simd_distance(orb.position, path(now))) }
        }
        return errors
    }

    @Test func staysOnMovingHand() {
        // A brisk 20 cm wide sweep.
        let e = follow({ SIMD3(0.1 * Float(sin($0 * 4)), 0, -0.4) }, seconds: 3)
        #expect(e.max()! < 0.02, "worst slip \(e.max()! * 1000) mm")
    }
    @Test func jitterIsSmoothedWhenStill() {
        var g = SystemRandomNumberGenerator()
        var orb = Orb(position: .zero)
        orb.grab(at: .zero, time: 0)
        var worst: Float = 0
        for i in 1..<180 {
            let t = Double(i) / 60
            if i % 2 == 0 {
                orb.moveHand(to: SIMD3(.random(in: -0.003...0.003, using: &g), 0, 0), time: t)
            }
            orb.step(now: t, dt: 1 / 60)
            worst = max(worst, simd_length(orb.position))
        }
        #expect(worst < 0.003)
    }
    @Test func driftsToAStopAfterRelease() {
        var orb = Orb(position: .zero)
        orb.grab(at: .zero, time: 0)
        for i in 1...10 { orb.moveHand(to: SIMD3(Float(i) * 0.02, 0, 0), time: Double(i) / 30) }
        orb.release()
        for _ in 0..<180 { orb.step(now: 1, dt: 1 / 60) }
        let rest = orb.position
        orb.step(now: 1, dt: 1 / 60)
        #expect(simd_distance(rest, orb.position) < 1e-4)
        #expect(rest.x < 0.5)
    }
}

@Suite struct ScoreTests {
    let script = ClipScript(name: "t", length: 8, pinches: [.init(start: 1, end: 2.5), .init(start: 4, end: 5.5)])
    private func clip(closed: [ClosedRange<Double>]) -> [(time: Double, ratio: Float?)] {
        (0..<240).map { i in
            let t = Double(i) / 30
            return (t, closed.contains { $0.contains(t) } ? 0.22 : 0.9)
        }
    }
    @Test func perfect() {
        let s = ClipScore.score(clip(closed: [1.4...2.6, 4.3...5.6]), script: script)
        #expect(s.passed && s.delays.count == 2 && s.delays.max()! < 0.05)
    }
    @Test func countsEachKindOfMistake() {
        let s = ClipScore.score(clip(closed: [1.2...1.6, 2.0...2.6, 7.2...7.6]), script: script)
        #expect(s.missed == 1 && s.drops == 1 && s.falseGrabs == 1)
    }
}
