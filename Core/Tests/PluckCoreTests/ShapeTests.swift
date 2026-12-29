import Foundation
import simd
import Testing
@testable import PluckCore

private func file(points: [Float], uvs: [Float], triangles: [UInt32], claims: (UInt32, UInt32)? = nil) -> Data {
    var d = Data()
    func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    put(claims?.0 ?? UInt32(points.count / 3)); put(claims?.1 ?? UInt32(triangles.count / 3))
    (points + uvs).forEach { put($0.bitPattern) }
    triangles.forEach(put)
    return d
}
private let points: [Float] = [0, 0, 0, 1, 0, 0, 0, 1, 0], uvs: [Float] = [0, 0, 1, 0, 0, 1]

@Test func aShapeIsReadAsItWasWritten() throws {
    let s = try #require(Shape(file(points: points, uvs: uvs, triangles: [0, 1, 2])))
    #expect(s.mesh.positions[1] == SIMD3(1, 0, 0) && s.mesh.uvs[2] == SIMD2(0, 1) && s.mesh.indices == [0, 1, 2])
    #expect(s.mesh.normals[0] == SIMD3(0, 0, 1))
    #expect(s.low == .zero && s.high == SIMD3(1, 1, 0))
}

@Test func aBrokenShapeIsTurnedAway() {
    #expect(Shape(Data()) == nil)
    #expect(Shape(file(points: points, uvs: uvs, triangles: [0, 1, 3])) == nil, "points at something that isn't there")
    #expect(Shape(file(points: points, uvs: uvs, triangles: [0, 1, 2], claims: (4_000_000_000, 4_000_000_000))) == nil, "claims to be huge")
    #expect(Shape(file(points: points, uvs: uvs, triangles: [0, 1, 2]).dropLast()) == nil, "cut short")
    #expect(Shape(file(points: [.nan] + points.dropFirst(), uvs: uvs, triangles: [0, 1, 2])) == nil)
    #expect(Shape(file(points: [1e9] + points.dropFirst(), uvs: uvs, triangles: [0, 1, 2])) == nil)
}
