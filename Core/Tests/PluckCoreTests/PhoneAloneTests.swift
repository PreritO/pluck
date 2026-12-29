import CoreGraphics
import Foundation
import simd
import Testing
@testable import PluckCore

private func picture(_ n: Int = 400, _ body: (CGContext) -> Void) -> CGImage {
    Canvas.draw(n, n) { $0.setFillColor(CGColor(gray: 0.5, alpha: 1)); body($0) }!
}

@Test func aDiscPuffsIntoABall() throws {
    let p = try #require(Puff(picture { $0.fillEllipse(in: CGRect(x: 100, y: 100, width: 200, height: 200)) }, feet: 0.25))
    // Half the picture wide, standing on the floor, and 0.8 as deep as it is wide.
    #expect(abs(p.low.y) < 0.015 && abs(p.high.y - 0.5) < 0.015)
    #expect(abs(p.high.x - 0.25) < 0.015 && abs(p.low.x + 0.25) < 0.015)
    #expect(abs(p.high.z - 0.2) < 0.015 && p.low.z == -p.high.z)
    // Front and back meet all the way round: every open edge of one side lies on the flat middle.
    var edges: [SIMD2<UInt32>: Int] = [:]
    for t in stride(from: 0, to: p.mesh.indices.count, by: 3) {
        for k in 0..<3 { let a = p.mesh.indices[t + k], b = p.mesh.indices[t + (k + 1) % 3]; edges[SIMD2(min(a, b), max(a, b)), default: 0] += 1 }
    }
    let open = edges.filter { $0.value == 1 }.keys
    #expect(!open.isEmpty && open.allSatisfy { p.mesh.positions[Int($0.x)].z == 0 && p.mesh.positions[Int($0.y)].z == 0 })
    #expect(open.allSatisfy { abs(simd_distance(p.mesh.positions[Int($0.x)], SIMD3(0, 0.25, 0)) - 0.25) < 0.006 })
    #expect(p.mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
}

@Test func thinPartsStayThin() throws {
    // A lamp: a wide shade on a pole.
    let p = try #require(Puff(picture { $0.fill(CGRect(x: 60, y: 200, width: 280, height: 150)); $0.fill(CGRect(x: 185, y: 40, width: 30, height: 160)) }, feet: 0.1))
    func depth(_ low: Float, _ high: Float) -> Float { p.mesh.positions.filter { (low...high).contains($0.y) }.map(\.z).max()! }
    #expect(depth(0.05, 0.3) < 0.08)
    #expect(depth(0.5, 0.7) > 0.15)
    // Triangles face outwards, front and back.
    let i = p.mesh.indices
    for t in stride(from: 0, to: i.count, by: 3) {
        let (a, b, c) = (Int(i[t]), Int(i[t + 1]), Int(i[t + 2]))
        let n = simd_cross(p.mesh.positions[b] - p.mesh.positions[a], p.mesh.positions[c] - p.mesh.positions[a])
        #expect(n.z * (a < p.mesh.positions.count / 2 ? 1 : -1) > -1e-7)
    }
    #expect(Puff(picture { _ in }, feet: 0) == nil)
}

@Test func aSpotInThePictureIsFoundInTheRoom() {
    // An upright phone, tipped and turned a bit, looking at something half a metre away.
    let turn = simd_quatf(angle: 0.4, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -0.3, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 0, 1))
    var camera = simd_float4x4(turn)
    camera.columns.3 = SIMD4(0.2, 1.3, 0.1, 1)
    let shot = Shot(camera: camera, focal: SIMD2(1450, 1450), middle: SIMD2(955, 725), size: SIMD2(1440, 1920))
    for p in [SIMD2<Float>(100, 200), SIMD2(720, 960), SIMD2(1300, 1700)] {
        #expect(simd_distance(shot.pixel(shot.ray(p).direction)!, p) < 0.1)
    }
    // Up in the picture is up in the room, and right is right.
    let middle = shot.ray(SIMD2(725, 955))
    #expect(shot.ray(SIMD2(725, 300)).direction.y > middle.direction.y)
    let right = turn.act(SIMD3(0, 1, 0))
    #expect(simd_dot(shot.ray(SIMD2(1300, 955)).direction, right) > 0.1)

    let region = CGRect(x: 500, y: 700, width: 400, height: 400), pose = shot.pose(of: region, through: middle.at(0.5))
    for (uv, p) in [(SIMD2<Float>(0, 0), SIMD2<Float>(500, 700)), (SIMD2(1, 0), SIMD2(900, 700)), (SIMD2(0, 1), SIMD2(500, 1100))] {
        #expect(simd_distance(shot.pixel(pose.world(uv) - middle.origin)!, p) < 1)
        #expect(simd_distance(pose.hit(shot.ray(p))!, uv) < 0.01)
    }
}

@Test func whatThePhoneFindsAloneVanishesOnceItsBack() {
    var r = Room()
    r.stage = Stage()
    let id = UUID()
    r.stage.add(id, rect: SIMD4(0, 0, 1, 1), kept: false)
    r.stage.screen = r.screen
    r.stage.setPicture(id, side: 0.8, feet: 0.12, foot: 0.2)
    r.aim(r.screen.center); r.press(); r.run(0.6, move: SIMD3(0, 0, 0.3))
    #expect(r.stage.things[id]?.place == .held)
    r.aim(SIMD3(1, -0.75, 1.8)); r.run(0.5); r.lift(); r.run(2.5)
    // It has a body, so it can be turned by its ring.
    #expect(r.stage.ringed?.id == id && r.stage.recent == id)
    _ = r.stage.sendHome(id, time: r.now)
    r.run(1)
    #expect(r.stage.things.isEmpty)
}

@Test func thePagesSizeSetsThePicturesSize() {
    func lifted(_ tall: Float) -> Finder.Lifted { Finder.Lifted(picture: picture { _ in }, region: .zero, feet: 0, tall: tall) }
    // A lamp, taller than wide, then a sofa.
    #expect(abs(lifted(0.76).side(Sizes("9.4\"D x 9.4\"W x 19.7\"H")!) - 0.5004 / 0.76) < 0.001)
    #expect(abs(lifted(0.3).side(Sizes("200 x 90 x 80 cm")!) - 2 / 0.76) < 0.001)
}

@Test func aPageWithoutMeasurementsStillSaysWhatItIs() {
    #expect(Finder.usualSize(saying: ["shopfront", "Mushroom Table Lamp, Glossy Orange"]) == 0.5)
    #expect(Finder.usualSize(saying: ["Velvet Loveseats"]) == 1.5)
    #expect(Finder.usualSize(saying: ["$48.99", "FREE delivery"]) == nil)
}
