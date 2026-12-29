import Foundation
import simd
import Testing
@testable import PluckCore

private func part(_ json: String) throws -> Model.Part { try JSONDecoder().decode(Model.Part.self, from: Data(json.utf8)) }
private func build(_ json: String...) throws -> [Mesher.Piece] {
    Mesher.build(Model(name: "t", materials: [:], parts: try json.map { try part($0) }, camera: nil))
}
/// Positive and right only if every face points outward.
private func volume(_ m: Mesh) -> Float {
    stride(from: 0, to: m.positions.count, by: 3).reduce(0) { $0 + simd_dot(m.positions[$1], simd_cross(m.positions[$1 + 1], m.positions[$1 + 2])) / 6 }
}

@Test(arguments: [
    (#"{"name":"a","shape":"box","material":"m","size":[1,2,3]}"#, Float(6)),
    (#"{"name":"a","shape":"box","material":"m","size":[1,1,1],"radius":0.1}"#, 0.975),
    (#"{"name":"a","shape":"cylinder","material":"m","radius":0.5,"height":1}"#, 0.785),
    (#"{"name":"a","shape":"ellipsoid","material":"m","size":[1,1,1]}"#, 0.5236),
    (#"{"name":"a","shape":"lathe","material":"m","points":[[0,0],[0.5,0],[0.5,1],[0,1]],"smooth":false}"#, 0.785),
    (#"{"name":"a","shape":"lathe","material":"m","points":[[0,1],[0.5,1],[0.5,0],[0,0]],"smooth":false}"#, 0.785),
    (#"{"name":"a","shape":"extrude","material":"m","points":[[0,0],[1,0],[1,1],[0.5,0.5],[0,1]],"depth":2}"#, 1.5),
    (#"{"name":"a","shape":"extrude","material":"m","points":[[0,1],[0.5,0.5],[1,1],[1,0],[0,0]],"depth":2}"#, 1.5),
    (#"{"name":"a","shape":"tube","material":"m","points":[[0,0,0],[0,1,0]],"radius":0.1}"#, 0.0314),
    (#"{"name":"a","shape":"tube","material":"m","points":[[0,0,0],[1,0,0]],"radius":0.05,"flat":0.4}"#, 0.04),
    (#"{"name":"a","shape":"sheet","material":"m","rows":[[[0,0,0],[1,0,0]],[[0,0,1],[1,0,1]]],"thickness":0.1}"#, 0.1),
]) func shapesAreSolidAndTheRightSize(json: String, expected: Float) throws {
    let v = volume(try build(json)[0].mesh)
    #expect(abs(v - expected) / expected < 0.06, "\(v) should be \(expected)")
}

@Test func mirrorsKeepFacesOutward() throws {
    let leg = try build(#"{"name":"leg","shape":"box","material":"m","size":[0.1,1,0.1],"position":[1,0.5,1],"mirror":"xz"}"#)
    #expect(abs(volume(leg[0].mesh) - 0.04) < 0.001)
    let b = Mesher.bounds(leg)!
    #expect(abs(b.low.x + 1.05) < 1e-4 && abs(b.high.z - 1.05) < 1e-4)
}

@Test func badPartsAreSkipped() throws {
    let pieces = try build(
        #"{"name":"no size","shape":"box","material":"m"}"#,
        #"{"name":"negative","shape":"cylinder","material":"m","radius":-1,"height":1}"#,
        #"{"name":"ragged","shape":"sheet","material":"m","rows":[[[0,0,0]],[[0,0,1],[1,0,1]]]}"#,
        #"{"name":"huge","shape":"box","material":"m","size":[900,900,900]}"#,
        #"{"name":"short points","shape":"tube","material":"m","radius":0.1,"points":[[0],[1,2]]}"#,
        #"{"name":"ok","shape":"box","material":"m","size":[1,1,1]}"#)
    #expect(pieces.map(\.name) == ["ok"])
    #expect(pieces[0].mesh.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
}

@Test(.timeLimit(.minutes(1))) func aSmallMessageCannotBecomeMillionsOfTriangles() {
    let ring = (0..<400).map { [0.2 + 0.1 * sin(Float($0)), Float($0) * 0.004] }
    let bomb = Model.Part(name: "bomb", shape: .lathe, material: "m", mirror: "xz", points: ring)
    let m = Model(name: "Bomb", materials: ["m": .init(color: "#ffffff")], parts: Array(repeating: bomb, count: 300), camera: nil)
    #expect(Mesher.build(m).reduce(0) { $0 + $1.mesh.indices.count / 3 } <= Mesher.maxTriangles)
}
