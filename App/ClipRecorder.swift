import AVFoundation
import Observation
import PluckCore
import UIKit

/// Records short camera clips while telling you when to pinch, for the replay test on the Mac.
@Observable
final class ClipRecorder: @unchecked Sendable {
    @MainActor private(set) var prompt: String?
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var take: Take?

    private struct Take {
        var writer: AVAssetWriter
        // Made on the first frame, once we know its size.
        var input: AVAssetWriterInput?
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        var start: Double?
    }

    static var folder: URL {
        URL.documentsDirectory.appending(path: "clips", directoryHint: .isDirectory)
    }

    @MainActor func recordAll() {
        guard prompt == nil else { return }
        Task { @MainActor in
            for script in ClipScript.guided {
                for n in ["3", "2", "1"] {
                    prompt = n
                    try? await Task.sleep(for: .seconds(0.7))
                }
                do { try await record(script) } catch {
                    prompt = "Couldn't save"
                    try? await Task.sleep(for: .seconds(2))
                    break
                }
            }
            prompt = nil
        }
    }

    @MainActor private func record(_ script: ClipScript) async throws {
        let files = FileManager.default
        try files.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let movie = Self.folder.appending(path: script.name + ".mov")
        try? files.removeItem(at: movie)
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        lock.withLock { take = Take(writer: writer) }
        let idle = script.pinches.isEmpty ? "Wave, don't pinch" : "Open hand"
        let began = CACurrentMediaTime()
        while true {
            let t = CACurrentMediaTime() - began
            guard t < script.length else { break }
            let pinching = script.pinches.contains { t >= $0.start && t < $0.end }
            let words = pinching ? (script.name == "carry" ? "PINCH and move" : "PINCH") : idle
            if words != prompt {
                prompt = words
                if pinching { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard let done = lock.withLock({ () -> Take? in defer { take = nil }; return take }), done.start != nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        done.input?.markAsFinished()
        await done.writer.finishWriting()
        if let error = done.writer.error { throw error }
        try JSONEncoder().encode(script).write(to: movie.deletingPathExtension().appendingPathExtension("json"))
    }

    /// Called for every camera frame, on the camera queue.
    func append(_ buffer: CVPixelBuffer, time: Double) {
        lock.withLock {
            guard var t = take else { return }
            if t.start == nil {
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.hevc,
                    AVVideoWidthKey: CVPixelBufferGetWidth(buffer), AVVideoHeightKey: CVPixelBufferGetHeight(buffer),
                    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000],
                ])
                input.expectsMediaDataInRealTime = true
                t.adaptor = .init(assetWriterInput: input)
                t.input = input
                t.writer.add(input)
                guard t.writer.startWriting() else { return }
                t.writer.startSession(atSourceTime: .zero)
                t.start = time
                take = t
            }
            guard let input = t.input, input.isReadyForMoreMediaData, let start = t.start else { return }
            t.adaptor?.append(buffer, withPresentationTime: CMTime(seconds: time - start, preferredTimescale: 90_000))
        }
    }
}
