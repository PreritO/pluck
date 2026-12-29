import AppKit
import PluckCore

// pluck3d <photo> <folder> [rounds] [effort]: builds the object, saving every version and comparison sheet.
let args = CommandLine.arguments
guard args.count > 2 else { print("usage: pluck3d <photo> <folder> [rounds] [effort]"); exit(2) }
if args[1] == "--design" {
    guard args.count > 3 else { print("usage: pluck3d --design <words> <folder>"); exit(2) }
    let folder = URL(fileURLWithPath: args[3])
    let m = try await Maker().design(args[2], workspace: folder)
    try JSONEncoder().encode(m).write(to: folder.appending(path: "final.json"))
    for (n, yaw) in [("a", Float(30)), ("b", 120), ("c", 215)] { if let i = Studio.picture(m, yaw: yaw, pitch: 14) { try Studio.save(i, to: folder.appending(path: "\(n).png")) } }
    print(m.name, m.parts.count, "parts")
    exit(0)
}
if args[1] == "--find" {
    // pluck3d --find <screenshot> <folder> <x> <y> ...: what would come out under a thumb at each spot, 0 to 1.
    guard args.count > 4, let screen = NSImage(contentsOfFile: args[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("usage: pluck3d --find <screenshot> <folder> <x> <y> ..."); exit(2) }
    let spots = args[4...].compactMap(Double.init)
    for i in stride(from: 0, to: spots.count - 1, by: 2) {
        let start = Date(), found = await Finder.find(at: SIMD2(spots[i], spots[i + 1]), in: screen)
        print(String(format: "%.2f %.2f in %.2f s:", spots[i], spots[i + 1], Date().timeIntervalSince(start)), found.map { "\(Int($0.rect.minX)),\(Int($0.rect.minY)),\(Int($0.rect.width)),\(Int($0.rect.height)), usually \(Finder.usualSize(of: $0.object).map { "\($0) m" } ?? "any size")" } ?? "nothing")
        if let found { print("  ", Finder.reading(Finder.words(screen), around: found.rect)) }
        if let found { try Studio.save(found.object, to: URL(fileURLWithPath: args[3]).appending(path: "found\(i / 2).png")) }
    }
    let words = Finder.read(screen).joined(separator: "\n")
    print(words.prefix(500), Sizes(words) as Any)
    exit(0)
}
if args[1] == "--craft" {
    // pluck3d --craft <photo> <folder> [what the page says] [effort]: the best version, made in the workshop.
    guard args.count > 3, let photo = NSImage(contentsOfFile: args[2])?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("usage: pluck3d --craft <photo> <folder> [size on the page] [effort]"); exit(2) }
    let folder = URL(fileURLWithPath: args[3]), says = args.count > 4 ? args[4] : "", start = Date()
    var maker = Maker()
    if args.count > 5 { maker.effort = args[5] }
    let tools = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../workshop").standardizedFileURL
    do {
        try await maker.craft(photo: photo, cutout: Finder.outline(photo), hint: says, size: Sizes(says), tools: tools, workspace: folder) { c, data in
            print(String(format: "after %.0f s: %@, %d parts, %.2f x %.2f x %.2f m, %d KB", Date().timeIntervalSince(start), c.name, c.parts.count, c.size.x, c.size.y, c.size.z, data.count / 1000))
        }
        print(String(format: "done in %.0f s", Date().timeIntervalSince(start)))
        exit(0)
    } catch { print("failed: \(error.localizedDescription)"); exit(1) }
}
let folder = URL(fileURLWithPath: args[2]), photo = URL(fileURLWithPath: args[1])
var maker = Maker()
if args.count > 3 { maker.refinements = Int(args[3]) ?? 1 }
if args.count > 4 { maker.effort = args[4] }
let start = Date()
do {
    let model = try await maker.make(photo: photo, workspace: folder) { m, round in
        let b = Mesher.bounds(Mesher.build(m))!, s = b.high - b.low
        print(String(format: "%@ version %d after %.0f s: %@, %d parts, %.2f x %.2f x %.2f m, lowest %.3f", photo.lastPathComponent, round,
                     Date().timeIntervalSince(start), m.name, m.parts.count, s.x, s.y, s.z, b.low.y))
        // Every version is kept, named by when it came.
        try? JSONEncoder().encode(m).write(to: folder.appending(path: String(format: "after%03.0f.json", Date().timeIntervalSince(start))))
    }
    try JSONEncoder().encode(model).write(to: folder.appending(path: "final.json"))
    if let image = NSImage(contentsOf: photo)?.cgImage(forProposedRect: nil, context: nil, hints: nil), let sheet = Studio.sheet(photo: image, model: model) {
        try Studio.save(sheet, to: folder.appending(path: "final.png"))
    }
} catch { print("\(photo.lastPathComponent) failed: \(error.localizedDescription)"); exit(1) }
