import Foundation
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

/// Every way of writing it that was missed or misread on a real page, or could be.
@Test(arguments: [
    ("Product Dimensions\n15.7\"D x 70.9\"W x 23.2\"H", 1.801, 0.589, 0.399),
    ("15.7\"D x 70.9'W x 23.2\"H", 1.801, 0.589, 0.399),
    ("Item Dimensions D x W x H\n15.7 x 70.9 x 23.2 inches", 1.801, 0.589, 0.399),
    ("W 180 x D 40 x H 59 cm", 1.8, 0.59, 0.4),
    ("Overall: 23 1/4\" H x 70 7/8\" W x 15¾\" D", 1.8, 0.591, 0.4),
    ("Width\n70.9 in\nDepth\n15.7 in\nHeight\n23.2 in", 1.801, 0.589, 0.399),
    ("Package Dimensions: 74 x 20 x 10 inches\n15.7\"D x 70.9\"W x 23.2\"H", 1.801, 0.589, 0.399),
    ("Customers also bought\n40\"D x 20\"W x 18\"H\nProduct Dimensions 15.7\"D x 70.9\"W x 23.2\"H", 1.801, 0.589, 0.399),
]) func readsEveryWayOfWritingIt(text: String, width: Float, height: Float, depth: Float) throws {
    let s = try #require(Sizes(text))
    let (w, h, d) = (try #require(s.width), try #require(s.height), try #require(s.depth))
    #expect(abs(w - width) < 0.003 && abs(h - height) < 0.003 && abs(d - depth) < 0.003, "\(w) \(h) \(d)")
}

@Test(arguments: [
    ("TV Stand for 75 Inch TV, 70.9 inch wide", 1.801), ("Size: 70.9\"", 1.801), ("70.9\" Mid Century TV Stand", 1.801), ("30 inch round coffee table", 0.762), ("5'3\" x 7'6\" rug", 2.286),
]) func readsOneSideOnItsOwn(text: String, longest: Float) throws { #expect(abs(try #require(Sizes(text)).longest - longest) < 0.003) }

@Test(arguments: ["TV Stand for 75 Inch TV", "Fits TVs up to 80 inch", "75 inch TV stand", "Cord length: 6 feet", "Seat height: 18 inches"])
func leavesOutSizesOfOtherThings(text: String) { #expect(Sizes(text)?.longest != 1.905 && Sizes(text)?.longest != 1.8288 && Sizes(text)?.longest != 0.4572) }

@Test func picksTheSizeThatFitsThePicture() throws {
    let page = ["40\"D x 20\"W x 61\"H", "15.7\"D x 70.9\"W x 23.2\"H"]
    #expect(abs(try #require(Sizes.best(in: page, tall: 0.5, usual: 1.5)).longest - 1.801) < 0.003)
    #expect(abs(try #require(Sizes.best(in: page, tall: 1.4, usual: 1.6)).longest - 1.549) < 0.003)
}

/// The labels on the coffee table from the first real test, where text recognition put them.
@Test func readsTheArrowsInADrawing() throws {
    let labels = [Sizes.Label("ø 30.0**", at: CGRect(x: 450, y: 60, width: 100, height: 25)), .init("9.4\"", at: CGRect(x: 20, y: 290, width: 50, height: 25)),
                  .init("16.3\"", at: CGRect(x: 910, y: 350, width: 60, height: 25)), .init("Click to see full view", at: CGRect(x: 370, y: 670, width: 260, height: 30))]
    let s = try #require(Sizes.drawn(labels, around: CGRect(x: 129, y: 77, width: 712, height: 557)))
    let (w, h) = (try #require(s.width), try #require(s.height))
    #expect(abs(w - 0.762) < 0.002 && abs(h - 0.414) < 0.002 && s.depth == s.width)
}

@Test func namesSayHowBigThingsAre() {
    #expect(Finder.usualSize(saying: ["Mid Century TV Stand for 75 Inch TV with Drawers, Walnut"]) == 1.5)
    #expect(Finder.usualSize(saying: ["Mushroom Table Lamp"]) == 0.5)
    #expect(Finder.usualSize(saying: ["Round Coffee Table with Sliding Doors"]) == 1.0)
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
