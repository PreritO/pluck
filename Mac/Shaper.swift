import Foundation
import PluckCore

/// Turns a cut-out picture into a rough solid in about a second, all on this Mac, with TripoSR.
/// Optional: `bin/fast3d` installs it. Without it, things stay puffed up until Claude is done.
final class Shaper: @unchecked Sendable {
    static let home = URL.applicationSupportDirectory.appending(path: "Pluck/fast3d", directoryHint: .isDirectory)
    private static let python = home.appending(path: "env/bin/python")
    /// Below this the shape has little to do with the picture.
    private static let goodEnough = 0.5

    // Only touched on `queue`, which does one thing at a time.
    private let queue = DispatchQueue(label: "pluck.shaper", qos: .userInitiated)
    private var helper: Process?
    private var into: FileHandle?
    private var from: FileHandle?
    private var unread = Data()
    private var failures = 0

    /// Opening it takes a few seconds, so do that before anyone needs it.
    func warmUp() { queue.async { [self] in _ = ready() } }
    /// It takes a few GB of memory, so it isn't left open for nothing.
    func rest() { queue.async { [self] in stop() } }

    /// `picture` is a PNG of the object on a clear square.
    func shape(_ picture: Data) async -> Data? {
        await withCheckedContinuation { done in queue.async { [self] in done.resume(returning: make(picture)) } }
    }

    private struct Answer: Decodable { var ok: Bool; var match: Double? }

    private func make(_ picture: Data) -> Data? {
        guard ready() else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "pluck-shape-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appending(path: "in.png"), out = folder.appending(path: "out.bin")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try picture.write(to: png)
            try into?.write(contentsOf: Data("\(png.path)\t\(out.path)\n".utf8))
        } catch { stop(); return nil }
        guard let a = answer(within: 20) else { failures += 1; stop(); return nil }
        guard a.ok, a.match ?? 0 >= Self.goodEnough else { return nil }
        return try? Data(contentsOf: out)
    }

    private func ready() -> Bool {
        if helper?.isRunning == true { return true }
        stop()
        guard failures < 3, FileManager.default.isExecutableFile(atPath: Self.python.path), let script = Bundle.main.url(forResource: "serve", withExtension: "py") else { return false }
        let p = Process(), a = Pipe(), b = Pipe()
        p.executableURL = Self.python
        p.arguments = ["-I", script.path, Self.home.path]
        // Everything it needs is already here, so it never goes online.
        p.environment = ProcessInfo.processInfo.environment.merging(["HF_HUB_OFFLINE": "1"]) { $1 }
        p.standardInput = a
        p.standardOutput = b
        p.standardError = FileHandle.nullDevice
        // Without this, writing to a helper that has died would take the whole app down with it.
        _ = fcntl(a.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? p.run()) != nil else { failures += 1; return false }
        (helper, into, from) = (p, a.fileHandleForWriting, b.fileHandleForReading)
        guard answer(within: 90)?.ok == true else { failures += 1; stop(); return false }
        return true
    }

    /// The next line it says. One that takes too long is stopped, which ends the wait.
    private func answer(within seconds: Double) -> Answer? {
        guard let from, let p = helper else { return nil }
        let late = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: late)
        defer { late.cancel() }
        while true {
            if let end = unread.firstIndex(of: UInt8(ascii: "\n")) {
                defer { unread = Data(unread[(end + 1)...]) }
                return try? JSONDecoder().decode(Answer.self, from: unread[..<end])
            }
            let more = from.availableData
            guard !more.isEmpty else { return nil }
            unread += more
        }
    }

    /// It quits by itself once nobody can talk to it any more, even if this app crashes.
    private func stop() {
        try? into?.close()
        helper?.terminate()
        (helper, into, from, unread) = (nil, nil, nil, Data())
    }
}
