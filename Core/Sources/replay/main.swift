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
