import AVFoundation
import Foundation
import PluckCore

// Replays recorded clips through the same code the phone runs, and scores the grabs.
// Usage: replay <folder of .mov + .json pairs>

struct Result: Sendable { var name: String; var score: ClipScore; var seen: Double; var readMs: Double }

func run(_ json: URL) async throws -> Result {
    let script = try JSONDecoder().decode(ClipScript.self, from: Data(contentsOf: json))
    let asset = AVURLAsset(url: json.deletingPathExtension().appendingPathExtension("mov"))
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
    ])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

    let hands = HandReader()
    var readings: [(time: Double, ratio: Float?)] = []
    var spent = 0.0
    var next = 0.0
    while let sample = output.copyNextSampleBuffer() {
        let t = sample.presentationTimeStamp.seconds
        // The phone reads about 30 frames a second, so match it.
        guard t >= next, let buffer = sample.imageBuffer else { continue }
        next = t + 1.0 / 32
        let start = Date()
        readings.append((t, try hands.read(buffer, time: t)?.pinchRatio))
        spent += Date().timeIntervalSince(start)
    }
    if let error = reader.error { throw error }
    guard !readings.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    let seen = Double(readings.filter { $0.ratio != nil }.count) / Double(readings.count)
    return Result(name: json.deletingPathExtension().lastPathComponent,
                  score: .score(readings, script: script), seen: seen,
                  readMs: spent / Double(readings.count) * 1000)
}

/// `replay --log <session.jsonl>`: runs a real session's fingertips through the pinch rules twice, with
/// the palm required (as first shipped) and without, using that session's LiDAR distance.
func compare(log: URL) throws {
    var last: Float = 0.35
    var detectors = [PinchDetector(), PinchDetector()]
    var counts = [[String: Int]](repeating: [:], count: 2), held = [0.0, 0.0], before: Double?
    let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
    for line in lines {
        guard let r = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], r["k"] as? String == "look",
              let t = r["t"] as? Double, let raw = r["joints"] as? [String: [Double]] else { continue }
        var joints: [Joint: JointPoint] = [:]
        for (name, v) in raw { if let j = Joint(rawValue: name) { joints[j] = JointPoint(SIMD2(Float(v[0]), Float(v[1])), confidence: Float(v[2])) } }
        let sample = HandSample(time: t, joints: joints, imageSize: SIMD2(1920, 1440))
        if let d = (r["depth"] ?? r["lidar"]) as? Double, d < 0.6 { last = Float(d) }
        let old = (r["ratio"] as? Double).map(Float.init)
        for (i, ratio) in [old, sample.pinchRatio(pixelsPerMetre: 1450 / last)].enumerated() {
            if let e = detectors[i].update(ratio: ratio, time: t) { counts[i]["\(e)", default: 0] += 1 }
            if detectors[i].isPinching, let before { held[i] += t - before }
        }
        before = t
    }
    for (i, name) in ["as recorded", "palm not needed"].enumerated() {
        print("\(name): \(counts[i]["began"] ?? 0) pinches, \(counts[i]["released"] ?? 0) let go, \(counts[i]["lost"] ?? 0) lost, "
            + String(format: "%.1f s pinching", held[i]))
    }
}

/// `replay --trace <clip.json>`: what was seen at each moment, one line per read.
func trace(_ json: URL) async throws {
    let script = try JSONDecoder().decode(ClipScript.self, from: Data(contentsOf: json))
    let asset = AVURLAsset(url: json.deletingPathExtension().appendingPathExtension("mov"))
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .video)[0], outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
    reader.add(output)
    reader.startReading()
    let hands = HandReader()
    var detector = PinchDetector(), next = 0.0
    while let b = output.copyNextSampleBuffer() {
        let t = b.presentationTimeStamp.seconds
        guard t >= next, let image = b.imageBuffer else { continue }
        next = t + 1.0 / 32
        let s = try hands.read(image, time: t)
        let e = detector.update(ratio: s?.pinchRatio, time: t)
        func c(_ j: Joint) -> String { s?.joints[j].map { String(format: "%.2f", $0.confidence) } ?? "-" }
        let asked = script.pinches.contains { t >= $0.start && t < $0.end }
        print(String(format: "%.2f", t), asked ? "PINCH" : "open ", "ratio", s?.pinchRatio.map { String(format: "%.2f", $0) } ?? "nil",
              "conf thumb", c(.thumbTip), "index", c(.indexTip), "scale", s?.palmPixels == nil ? "bones" : "palm", detector.isPinching ? "HOLD" : "", e.map { "<\($0)>" } ?? "")
    }
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--trace" {
    try await trace(URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--log" {
    try compare(log: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "clips")
let scripts = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
    .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
guard !scripts.isEmpty else {
    print("SKIPPED: no recorded clips in \(folder.path). Record them in the app, then run bin/pull-clips.")
    exit(0)
}

var failed = false
await withTaskGroup(of: (String, Swift.Result<Result, Error>).self) { group in
    for s in scripts {
        group.addTask {
            do { return (s.lastPathComponent, .success(try await run(s))) }
            catch { return (s.lastPathComponent, .failure(error)) }
        }
    }
    for await (name, result) in group {
        switch result {
        case .failure(let error):
            failed = true
            print("FAIL \(name): \(error.localizedDescription)")
        case .success(let r):
            failed = failed || !r.score.passed
            let delay = r.score.delays.max().map { String(format: "%.0f ms", $0 * 1000) } ?? "-"
            print("\(r.score.passed ? "PASS" : "FAIL") \(r.name): \(r.score.expected - r.score.missed)/\(r.score.expected) grabs, "
                + "\(r.score.falseGrabs) false, \(r.score.drops) dropped, worst delay \(delay), "
                + "hand seen \(Int(r.seen * 100))%, \(String(format: "%.0f", r.readMs)) ms per read")
        }
    }
}
exit(failed ? 1 : 0)
