import Foundation
import PluckCore

/// Saves what the tracking saw and did, so a bad session can be studied on the Mac: phone movement, and
/// the names of things pulled out. No pictures, and nothing leaves the phone unless `bin/pull-logs` copies it. One file per launch in Documents/logs; the newest five are kept.
final class FlightLog: @unchecked Sendable {
    static let shared = FlightLog()
    private let queue = DispatchQueue(label: "pluck.log", qos: .utility)
    private var file: FileHandle?
    private var buffer = Data()
    private var written = 0
    private static let limit = 60_000_000

    private init() {
        queue.async { [self] in
            let files = FileManager.default
            let folder = URL.documentsDirectory.appending(path: "logs", directoryHint: .isDirectory)
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            let old = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
            for f in old.dropFirst(4) { try? files.removeItem(at: f) }
            let url = folder.appending(path: "\(Int(Date.now.timeIntervalSince1970)).jsonl")
            files.createFile(atPath: url.path, contents: nil)
            file = try? FileHandle(forWritingTo: url)
        }
    }

    /// `kind` names the line. Values must be numbers, strings, bools, or arrays of numbers.
    func add(_ kind: String, _ t: Double, _ values: [String: Any?] = [:]) {
        var line: [String: Any] = ["k": kind, "t": t]
        for case let (key, value?) in values {
            if let f = value as? Float { line[key] = f.isFinite ? Double(f) : nil } else { line[key] = value }
        }
        guard JSONSerialization.isValidJSONObject(line), let data = try? JSONSerialization.data(withJSONObject: line) else { return }
        queue.async { [self] in
            guard written < Self.limit else { return }
            buffer += data
            buffer.append(10)
            written += data.count + 1
            if buffer.count > 16_000 || kind == "event" { flush() }
        }
    }

    private func flush() {
        try? file?.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}

extension SIMD3<Float> { var list: [Double] { [Double(x), Double(y), Double(z)] } }
extension SIMD2<Float> { var list: [Double] { [Double(x), Double(y)] } }
