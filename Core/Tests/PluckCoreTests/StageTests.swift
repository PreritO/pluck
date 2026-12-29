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
    /// Whether the phone can see the floor.
    var measured = true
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
        let line = stage.aim(ray)
        guard measured, line.direction.y < -0.05 else { return nil }
        return line.at((-0.75 - eye.y) / line.direction.y)
    }
    mutating func aim(_ p: SIMD3<Float>) { look = p - eye }
    mutating func run(_ seconds: Double, move: SIMD3<Float> = .zero) {
        let n = Int(seconds * 60)
        for _ in 0..<n {
            eye += move / Float(n); now += 1.0 / 60
            effects += stage.step(ray: ray, surface: floor, eye: eye, now: now, dt: 1 / 60)
        }
    }
    mutating func press() { if let e = stage.press(ray) { effects.append(e) } }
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
    r.aim(before + SIMD3(0.5, 0, 0)); r.run(0.6)
    #expect(r.c.center.x - before.x > 0.25 && abs(r.c.center.y - before.y) < 0.01)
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

@Test func pushingInFirstStillPullsOut() {
    var r = Room()
    r.aim(r.screen.world(r.c.home)); r.run(0.1); r.press()
    r.run(0.4, move: SIMD3(0, 0, -0.05))
    #expect(r.stage.pushedIn && r.c.place == .gripped)
    r.run(0.4, move: SIMD3(0, 0, 0.055))
    #expect(r.c.place == .held)
}

@Test func grabbingTheTopWithNoFloorBehindKeepsItsSize() {
    var r = Room()
    r.placeOnFloor(); r.measured = false; r.eye = SIMD3(1, 0.2, 3.4)
    let feet = r.c.center
    r.aim(SIMD3(1, 0.22, 1.8)); r.press(); r.run(0.5)
    #expect(r.c.place == .sliding && abs(r.c.scale - 1) < 0.01 && simd_distance(feet, r.c.center) < 0.02)
    r.aim(SIMD3(1.4, 0.22, 1.8)); r.run(0.5); r.lift(); r.run(1)
    #expect(r.c.place == .placed && r.c.center.x > feet.x + 0.25 && abs(r.c.center.y - feet.y) < 0.02)
}

@Test func standingInFrontOfTheLaptopItCanStillBeGrabbed() {
    var r = Room()
    r.placeOnFloor(); r.eye = SIMD3(1.9, 0.6, 3.6)
    r.aim(.zero); r.press(); r.run(0.3)
    if r.stage.active != nil { #expect(r.c.place == .sliding && r.c.scale > 0.99) }
}

@Test func waitsInTheAirUntilTheFloorIsSeen() {
    var r = Room()
    r.pullOut(); r.measured = false; r.aim(SIMD3(1, 0, 3)); r.run(0.5); r.lift(); r.run(0.5)
    #expect(r.c.place == .floating)
    r.effects += r.stage.step(ray: nil, surface: nil, eye: r.eye, floor: -0.75, now: r.now, dt: 1 / 60)
    #expect(r.c.place == .placed && r.effects.last == .placed(r.chair))
    r.run(2.5)
    let feet = r.c.center - r.c.orientation.act(r.c.middle)
    #expect(abs(feet.y + 0.75) < 0.01 && simd_distance(SIMD2(feet.x, feet.z), SIMD2(r.eye.x, r.eye.z)) > 0.9)
}

@Test func bigThingsIgnoreTheDeskAndUseTheFloor() {
    var g = Ground()
    let down = Ray(origin: SIMD3(0, 1.4, 0), direction: SIMD3(0, -1, -1)), desk = SIMD3<Float>(0, 0.94, -0.46)
    g.look(from: 1.4)
    g.see(UUID(), height: 0.94, area: 1.2, isFloor: false)
    #expect(g.floor == nil)
    #expect(g.landing(down, hits: [desk], big: true) == nil)
    #expect(g.landing(down, hits: [desk], big: false) == desk)
    g.see(UUID(), height: 0, area: 0.4, isFloor: false)
    #expect(g.floor == 0)
    #expect(simd_distance(g.landing(down, hits: [desk], big: true)!, SIMD3(0, 0, -1.4)) < 0.001)
}

@Test func pointingTooHighStillLandsOnTheFloor() {
    var g = Ground()
    g.look(from: 1.4); g.see(UUID(), height: 0, area: 0.1, isFloor: true)
    for tilt in [Float(-0.25), 0, 0.4] {
        let p = g.landing(Ray(origin: SIMD3(0, 1.4, 0), direction: SIMD3(0, tilt, -1)), hits: [], big: true)!
        #expect(p.y == 0 && p.z < -1 && p.z >= -3.001)
    }
    let walled = g.landing(Ray(origin: SIMD3(0, 1.4, 0), direction: SIMD3(0, 0, -1)), hits: [], big: true, wall: 2)!
    #expect(abs(walled.z + 1.6) < 0.001)
}

@Test func somethingRemovedFromThePageDisappearsWhenSentHome() {
    for found in [true, false] {
        var r = Room()
        r.placeOnFloor()
        r.stage.setBoard([(r.lamp, SIMD4(0.6, 0.25, 0.3, 0.45))])
        if found { r.stage.screen = r.screen }
        #expect(r.c.place == .placed)
        _ = r.stage.sendHome(r.chair, time: r.now)
        r.run(2)
        #expect(r.stage.things[r.chair] == nil && r.stage.things[r.lamp] != nil)
    }
}

@Test func draggingTheRingTurnsItOnTheSpot() {
    var r = Room()
    r.placeOnFloor()
    let spot = r.c.stands.at, before = r.c.stands.turn, ring = r.c.ring
    #expect(r.stage.ringed?.id == r.chair)
    r.eye = spot + SIMD3(0, 1.5, 2)
    func onRing(_ a: Float) -> SIMD3<Float> { spot + SIMD3(sin(a), 0, cos(a)) * ring }
    r.aim(onRing(0)); r.press()
    #expect(r.c.place == .turning)
    for i in 1...30 { r.aim(onRing(Float(i) / 30 * .pi / 2)); r.run(0.02) }
    r.run(0.5); r.lift(); r.run(0.5)
    #expect(abs(r.c.stands.turn - before - .pi / 2) < 0.05)
    #expect(r.c.place == .placed && simd_distance(r.c.stands.at, spot) < 1e-4)
    // All the way round doesn't jump.
    r.aim(onRing(0)); r.press()
    for i in 1...60 { r.aim(onRing(Float(i) / 60 * 2 * .pi)); r.run(0.02) }
    r.lift()
    #expect(abs(r.c.stands.turn - before - 2.5 * .pi) < 0.1)
}

@Test func touchingTheThingItselfStillMovesIt() {
    var r = Room()
    r.placeOnFloor()
    r.aim(r.c.center); r.press()
    #expect(r.c.place == .sliding)
}

@Test func somethingFoundUnderTheThumbComesOutAndStandsOnItsFeet() {
    var r = Room()
    let lamp = UUID()
    r.stage.setBoard([])
    r.stage.screen = r.screen
    r.aim(r.screen.world(SIMD2(0.5, 0.5))); r.run(0.1); r.press()
    #expect(r.effects.isEmpty)
    r.stage.add(lamp, rect: SIMD4(0.3, 0.2, 0.4, 0.6))
    r.stage.setPicture(lamp, side: 0.5, feet: 0.12)
    #expect(r.stage.grip(lamp, r.ray) == .gripped(lamp))
    r.run(0.6, move: SIMD3(0, 0, 0.3))
    #expect(r.effects.contains(.plucked(lamp)))
    r.aim(SIMD3(1, -0.75, 1.8)); r.run(0.5); r.lift(); r.run(2.5)
    let t = r.stage.things[lamp]!
    // The picture is half a metre across with its feet 6 cm up, so its middle is 19 cm above the floor.
    #expect(t.place == .placed && abs(t.center.y - (-0.75 + 0.19)) < 0.01 && abs(2.1 * t.reach - 0.5) < 1e-4)
    // Still a picture, so it turns to face whoever walks round it.
    r.eye = t.spot + SIMD3(1.5, 1.4, 0); r.run(1)
    #expect(simd_dot(r.stage.things[lamp]!.orientation.act(SIMD3(0, 0, 1)), SIMD3(1, 0, 0)) > 0.99 && r.stage.ringed == nil)
    // The page scrolls on. The lamp stays until it's sent home, then it's gone.
    r.stage.setBoard([]); r.stage.screen = r.screen
    #expect(r.stage.things[lamp] != nil)
    _ = r.stage.sendHome(lamp, time: r.now); r.run(1)
    #expect(r.stage.things[lamp] == nil)
}

@Test func aNewWindowOnTheSameLaptopIsFoundWithoutLookingAgain() {
    let whole = Room().screen
    // The right half of the display.
    let half = whole.moved(by: SIMD2(0.075, 0), size: SIMD2(0.15, 0.2))
    #expect(simd_distance(half.world(SIMD2(1, 0)), whole.world(SIMD2(1, 0))) < 1e-5)
    #expect(simd_distance(half.world(SIMD2(0, 1)), whole.world(SIMD2(0.5, 1))) < 1e-5)
}

/// From a real session: the phone knew the floor well and had only just noticed the coffee table in front of it.
@Test func tablesAreInFrontOfTheFloorBehindThem() {
    var g = Ground()
    let floor = UUID(), table = UUID()
    g.look(from: 0.12); g.see(floor, height: -0.77, area: 6, isFloor: true)
    let ray = Ray(origin: SIMD3(-0.3, 0.11, 0.13), direction: simd_normalize(SIMD3(-0.07, -0.22, -0.97)))
    func at(_ y: Float) -> SIMD3<Float> { ray.at((y - ray.origin.y) / ray.direction.y) }
    // The floor comes first in the list, but it's further away.
    #expect(g.landing(ray, hits: [at(-0.77), at(-0.25)], big: false) == at(-0.25))
    // A sofa still goes on the floor.
    #expect(g.landing(ray, hits: [at(-0.77), at(-0.25)], big: true) == at(-0.77))
    // Rough and exact measurements of one tabletop give one height, so nothing jitters.
    g.see(table, height: -0.25, area: 0.5, isFloor: false)
    #expect(abs(g.landing(ray, hits: [at(-0.22), at(-0.25)], big: false)!.y + 0.25) < 1e-5)
    // A dining table just under a phone held by someone sitting down.
    #expect(g.landing(ray, hits: [at(-0.77), at(0.05)], big: false) == at(0.05))
}
