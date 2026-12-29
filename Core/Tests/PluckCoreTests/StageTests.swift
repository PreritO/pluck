import Foundation
import simd
import Testing
@testable import PluckCore

/// A pretend phone in a pretend room: laptop at the origin facing +z on a desk, floor 0.75 m below.
struct Room {
    var stage = Stage()
    let chair = UUID(), lamp = UUID()
    var eye = SIMD3<Float>(0, 0, 0.4), look = SIMD3<Float>(0, 0, -1), now = 0.0
    var effects: [Stage.Effect] = []
    let screen: ScreenPose

    init() {
        // x right, y out of the screen (+z in the room), z down.
        screen = ScreenPose(transform: simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 0, 0, 1)), size: SIMD2(0.3, 0.2))
        stage.setBoard([(chair, SIMD4(0.1, 0.25, 0.3, 0.45)), (lamp, SIMD4(0.6, 0.25, 0.3, 0.45))])
        stage.screen = screen
        stage.setShape(chair, low: SIMD3(-0.4, 0, -0.4), high: SIMD3(0.4, 1, 0.4), yaw: 0.5, pitch: 0.2)
    }
    var ray: Ray { Ray(origin: eye, direction: look) }
    var floor: SIMD3<Float>? {
        guard look.y < -0.05 else { return nil }
        return ray.at((-0.75 - eye.y) / ray.direction.y)
    }
    mutating func aim(_ p: SIMD3<Float>) { look = p - eye }
    mutating func run(_ seconds: Double, move: SIMD3<Float> = .zero) {
        let n = Int(seconds * 60)
        for _ in 0..<n {
            eye += move / Float(n); now += 1.0 / 60
            effects += stage.step(ray: ray, surface: floor, eye: eye, now: now, dt: 1 / 60)
        }
    }
    mutating func press() { if let e = stage.press(ray, surface: floor) { effects.append(e) } }
    mutating func lift(flick: Bool = false) { if let e = stage.lift(ray, surface: floor, flick: flick, time: now) { effects.append(e) } }
    var c: Thing { stage.things[chair]! }
    mutating func pullOut() {
        aim(screen.world(c.home)); run(0.1); press(); run(0.6, move: SIMD3(0, 0, 0.3))
    }
    mutating func placeOnFloor() { pullOut(); aim(SIMD3(1, -0.75, 1.8)); run(0.5); lift(); run(2.5) }
}

@Test func pullingThePhoneBackPullsItOut() {
    var r = Room()
    r.pullOut()
    #expect(r.effects == [.gripped(r.chair), .plucked(r.chair)])
    #expect(r.c.place == .held)
    r.run(1)
    #expect(r.c.lift > 0.95)
    #expect(abs(2 * r.c.reach * r.c.scale - Stage.handSize) < 0.01)
    #expect(simd_distance(r.c.center, r.eye) < 0.45)
}

@Test func shakyThumbWithoutPullingDoesNothing() {
    var r = Room()
    r.aim(r.screen.world(r.c.home)); r.run(0.1); r.press()
    for i in 0..<20 { r.run(0.05, move: SIMD3(i % 2 == 0 ? 0.01 : -0.01, 0, i % 2 == 0 ? 0.02 : -0.02)) }
    #expect(r.c.place == .gripped)
    r.lift(); r.run(0.5)
    #expect(r.effects == [.gripped(r.chair), .letGo(r.chair), .landed(r.chair)])
    #expect(r.c.place == .onScreen && r.c.lift == 0)
}

@Test func grabsTheOneUnderTheThumb() {
    var r = Room()
    r.aim(r.screen.world(SIMD2(0.75, 0.45))); r.press()
    #expect(r.effects == [.gripped(r.lamp)])
    var gap = Room()
    gap.aim(gap.screen.world(SIMD2(0.5, 0.95))); gap.press()
    #expect(gap.effects.isEmpty)
}

@Test func landsOnTheFloorAtRealSizeFacingYou() {
    var r = Room()
    r.placeOnFloor()
    #expect(r.effects.suffix(2) == [.placed(r.chair), .built(r.chair)])
    #expect(abs(r.c.scale - 1) < 0.001)
    let feet = r.c.center - r.c.orientation.act(r.c.middle)
    #expect(simd_distance(feet, SIMD3(1, -0.75, 1.8)) < 0.01)
    // Undo the photo's angle and its front should point at the phone.
    let front = (r.c.orientation * simd_quatf(angle: r.c.yaw, axis: SIMD3(0, 1, 0))).act(SIMD3(0, 0, 1))
    let toEye = simd_normalize(SIMD3(r.eye.x - feet.x, 0, r.eye.z - feet.z))
    #expect(simd_dot(front, toEye) > 0.98)
}

@Test func slidesAcrossTheFloorWithoutJumping() {
    var r = Room()
    r.placeOnFloor()
    let before = r.c.center
    r.aim(r.c.center); r.press(); r.run(0.3)
    #expect(simd_distance(before, r.c.center) < 0.01)
    let spot = r.floor!
    r.aim(spot + SIMD3(0.5, 0, 0)); r.run(0.6)
    #expect(abs(r.c.center.x - before.x - 0.5) < 0.02 && abs(r.c.center.y - before.y) < 0.01)
    r.lift(); r.run(1)
    #expect(r.c.place == .placed && r.c.built == 1)
}

@Test func liftingWhileAimedAtTheLaptopSendsItHome() {
    var r = Room()
    r.pullOut(); r.run(0.5); r.lift(); r.run(1)
    #expect(r.effects.last == .landed(r.chair))
    #expect(r.c.place == .onScreen)
    // From the floor too.
    r = Room()
    r.placeOnFloor(); r.aim(r.c.center); r.press(); r.run(0.2)
    r.aim(.zero); r.run(0.6)
    #expect(r.c.place == .held)
    r.lift(); r.run(1)
    #expect(r.c.place == .onScreen)
}

@Test func flickGoesHomeOnlyWhenRoughlyAimed() {
    var r = Room()
    r.pullOut(); r.aim(SIMD3(0.35, -0.05, 0)); r.run(0.3); r.lift(flick: true)
    #expect(r.c.place == .flying)
    r = Room()
    r.pullOut(); r.aim(r.eye + SIMD3(0, 0.1, 1)); r.run(0.3); r.lift(flick: true)
    #expect(r.c.place == .floating)
}

@Test func neverTurnsIntoNonsense() {
    var r = Room()
    r.pullOut(); r.stage.screen = nil; r.run(0.3); r.lift(); r.run(0.5)
    _ = r.stage.sendHome(r.chair, time: r.now); r.run(0.5)
    #expect(r.c.place == .onScreen)
    #expect(r.stage.cancel(time: r.now) == nil)
    r.stage.setBoard([])
    #expect(r.stage.things.isEmpty)
}

@Test func newBoardKeepsWhatIsInTheRoom() {
    var r = Room()
    r.placeOnFloor()
    r.stage.setBoard([(UUID(), SIMD4(0, 0, 0.5, 0.5))])
    #expect(r.c.place == .placed && r.stage.things[r.lamp] == nil)
}

@Test func aimingRoughlyAtTheLaptopFromAcrossTheRoomCounts() {
    var r = Room()
    r.placeOnFloor(); r.eye = SIMD3(1.2, 0.6, 2.6)
    r.aim(r.c.center); r.press(); r.run(0.2)
    r.aim(SIMD3(0.1, 0.3, 0)); r.run(0.6); r.lift(); r.run(1)
    #expect(r.c.place == .onScreen)
}
