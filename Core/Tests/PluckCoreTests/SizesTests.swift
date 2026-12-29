import simd
import Testing
@testable import PluckCore

@Test(arguments: [
    ("Product Dimensions 16\"D x 16\"W x 61\"H", 1.549, 1.549),
    ("Item dimensions 11.8\"L x 11.8\"W x 20.5\"H", 0.521, 0.521),
    ("Size: 85W x 74H x 80D cm", 0.74, 0.85),
    ("Height: 155 cm. Cord length: 2 m", 1.55, 1.55),
    ("65-inch tall floor lamp", 1.651, 1.651),
]) func readsLabelledSizes(text: String, height: Float, longest: Float) throws {
    let s = try #require(Sizes(text))
    #expect(abs(try #require(s.height) - height) < 0.002)
    #expect(abs(s.longest - longest) < 0.002)
}

@Test func readsPlainSizesWithoutGuessingWhichIsTheHeight() throws {
    let s = try #require(Sizes("40 × 40 × 155 cm"))
    #expect(s.height == nil && abs(s.longest - 1.55) < 0.002)
}

@Test(arguments: ["$49.99 with 20 percent savings", "Page 3 x 4", "4.6 out of 5 stars, 1,204 ratings", "", "9999 x 9999 cm"])
func ignoresOtherNumbers(text: String) { #expect(Sizes(text) == nil) }

@Test func modelsTakeTheSizeOnThePage() throws {
    let lamp = Model(name: "Lamp", materials: ["m": .init(color: "#ffffff", roughness: nil, metallic: nil, pattern: nil)], parts: [
        .init(name: "base", shape: .box, material: "m", position: [0, 0.05, 0], size: [0.2, 0.1, 0.2]),
        .init(name: "shade", shape: .box, material: "m", position: [0, 0.25, 0], size: [0.2, 0.1, 0.2]),
    ], camera: nil)
    func tall(_ m: Model) throws -> Float { let b = try #require(Mesher.bounds(Mesher.build(m))); return b.high.y - b.low.y }
    #expect(abs(try tall(lamp) - 0.3) < 1e-3)
    let near = try #require(Sizes("12\"D x 12\"W x 16.5\"H")), fits = try #require(lamp.fitted(to: near))
    #expect(abs(try tall(fits) - 0.4191) < 1e-3)
    // A sofa's size on a lamp's page is somebody else's.
    let far = try #require(Sizes("Height: 2 m"))
    #expect(lamp.fitted(to: far) == nil)
    // Unless an earlier version of it already matched the page.
    let forced = try #require(lamp.fitted(to: far, sure: true))
    #expect(abs(try tall(forced) - 2) < 1e-3)
}
