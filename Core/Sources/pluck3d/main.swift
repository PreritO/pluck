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
    }
    try JSONEncoder().encode(model).write(to: folder.appending(path: "final.json"))
    if let image = NSImage(contentsOf: photo)?.cgImage(forProposedRect: nil, context: nil, hints: nil), let sheet = Studio.sheet(photo: image, model: model) {
        try Studio.save(sheet, to: folder.appending(path: "final.png"))
    }
} catch { print("\(photo.lastPathComponent) failed: \(error.localizedDescription)"); exit(1) }
