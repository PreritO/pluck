import Foundation
import simd
import Testing
@testable import PluckCore

/// One triangle, as `workshop/bench.py` would write it.
private func file(points: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0], triangles: [UInt32] = [0, 1, 2], head: String? = nil, picture: Data = Data([0xff, 0xd8, 1])) -> Data {
    let n = points.count / 3, usual = """
        {"name":"Lamp","camera":{"yaw":20,"pitch":10},"parts":[{"name":"shade","points":\(n),"triangles":\(triangles.count / 3),"opacity":0.5,"glow":1.5,"height":0}],
        "images":[{"kind":"color","bytes":\(picture.count)}]}
        """
    let text = Data((head ?? usual).utf8)
    var d = Data("PLK1".utf8)
    func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    put(UInt32(text.count))
    d += text
    (points + [Float](repeating: 1, count: n * 3) + (0..<(n * 2)).map { Float($0) / 10 }).forEach { put($0.bitPattern) }
    triangles.forEach(put)
    return d + picture
}

@Test func aCraftIsReadAsItWasWritten() throws {
    // From the middle of something else too, as it comes off the network.
    for data in [file(), (Data([9, 9, 9]) + file()).dropFirst(3)] {
        let c = try #require(Craft(data)), p = try #require(c.parts.first)
        #expect(c.name == "Lamp" && c.camera == .init(yaw: 20, pitch: 10) && c.size == SIMD3(1, 1, 0))
        #expect(p.name == "shade" && p.opacity == 0.5 && p.glow == 1.5 && p.mesh.indices == [0, 1, 2])
        #expect(p.mesh.positions[1] == SIMD3(1, 0, 0) && p.mesh.normals[2] == SIMD3(1, 1, 1) && p.mesh.uvs[2] == SIMD2(0.4, 0.5))
        #expect(c.pictures[.color] == Data([0xff, 0xd8, 1]))
    }
}

@Test func aBrokenCraftIsTurnedAway() {
    #expect(Craft(Data()) == nil)
    #expect(Craft(file().dropLast()) == nil, "cut short")
    #expect(Craft(file() + Data([0])) == nil, "too long")
    #expect(Craft(file(triangles: [0, 1, 3])) == nil, "points at something that isn't there")
    #expect(Craft(file(points: [.nan, 0, 0, 1, 0, 0, 0, 1, 0])) == nil)
    #expect(Craft(file(points: [1e9, 0, 0, 1, 0, 0, 0, 1, 0])) == nil)
    for (from, to) in [("\"points\":3", "\"points\":-3"), ("\"points\":3", "\"points\":4000000000"), ("\"triangles\":1", "\"triangles\":9000000000000000000"), ("\"opacity\":0.5", "\"opacity\":7"),
                       ("\"kind\":\"color\"", "\"kind\":\"script\""), ("\"kind\":\"color\"", "\"kind\":\"rough\""), ("\"bytes\":3", "\"bytes\":-3")] {
        let usual = "{\"name\":\"Lamp\",\"camera\":{\"yaw\":20,\"pitch\":10},\"parts\":[{\"name\":\"shade\",\"points\":3,\"triangles\":1,\"opacity\":0.5,\"glow\":1.5}],\"images\":[{\"kind\":\"color\",\"bytes\":3}]}"
        #expect(Craft(file(head: usual)) != nil)
        #expect(Craft(file(head: usual.replacingOccurrences(of: from, with: to))) == nil, "\(to)")
    }
}
