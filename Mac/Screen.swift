import AppKit
import MetalKit
import PluckCore
import ScreenCaptureKit
import VideoToolbox

/// Watches the display, so anything on it can be pulled out, whatever app it's in.
@MainActor final class Screen: NSObject {
    /// The display as it is right now.
    private(set) var picture: CGImage?
    /// The display settled on something new. Called after scrolling stops, not during.
    var onChange: (() -> Void)?
    var onFailure: ((String) -> Void)?
    private var stream: SCStream?
    /// Counts starts and stops, so a slow start can tell it's no longer wanted.
    private var wanted = 0
    private var told: [Float] = [], seen: [Float] = []
    private var settling: DispatchWorkItem?
    private var toldAt = Date.distantPast
    private let queue = DispatchQueue(label: "screen")

    /// macOS asks the user itself, once. After that it takes a visit to System Settings.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    static func ask() { CGRequestScreenCaptureAccess() }

    func start(_ display: CGDirectDisplayID, hiding window: NSWindow) {
        stop()
        let mine = wanted, hidden = CGWindowID(window.windowNumber)
        Task {
            do {
                let all = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard mine == wanted, let d = all.displays.first(where: { $0.displayID == display }) else { return }
                let filter = SCContentFilter(display: d, excludingWindows: all.windows.filter { $0.windowID == hidden })
                let c = SCStreamConfiguration(), k = CGFloat(filter.pointPixelScale)
                c.width = Int(CGFloat(d.width) * k)
                c.height = Int(CGFloat(d.height) * k)
                c.minimumFrameInterval = CMTime(value: 1, timescale: 5)
                c.showsCursor = false
                c.colorSpaceName = CGColorSpace.sRGB
                let s = SCStream(filter: filter, configuration: c, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                stream = s
                try await s.startCapture()
                if mine != wanted { try? await s.stopCapture() }
            } catch { if mine == wanted { stop(); onFailure?(error.localizedDescription) } }
        }
    }

    func stop() {
        wanted += 1
        settling?.cancel()
        settling = nil
        stream?.stopCapture { _ in }
        stream = nil
        picture = nil
        told = []
    }

    /// Takes in a new picture. A stream only sends one when something moved.
    func see(_ image: CGImage) {
        picture = image
        let now = Self.gist(image), moved = Self.apart(now, seen)
        seen = now
        guard told.isEmpty || Self.apart(now, told) > 0.012 else { settling?.cancel(); settling = nil; return }
        // Wait for scrolling to stop, but don't wait forever for a page with a video on it.
        guard moved > 0.004 || settling == nil else { return }
        settling?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, picture != nil else { return }
            settling = nil
            told = seen
            toldAt = .now
            onChange?()
        }
        settling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (Date.now.timeIntervalSince(toldAt) > 2.5 ? 0.1 : 0.45), execute: work)
    }

    /// The picture as a thousand greys, to tell a new page from a blinking cursor.
    private static func gist(_ image: CGImage) -> [Float] {
        let w = 40, h = 25
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return [] }
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        return (0..<w * h).map { Float(p[$0]) / 255 }
    }
    private static func apart(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return zip(a, b).map { abs($0 - $1) }.reduce(0, +) / Float(a.count)
    }
}

extension Screen: SCStreamOutput, SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let pixels = buffer.imageBuffer else { return }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        guard let image else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { if self.stream === stream { self.see(image) } } }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { MainActor.assumeIsolated {
            guard self.stream === stream else { return }
            self.stop()
            self.onFailure?(error.localizedDescription)
        } }
    }
}

/// A click-through patch over whatever is being pulled, so it stretches and leaves its page.
@MainActor final class Patch {
    let window: NSPanel
    private let painter: PageSurface.Painter
    private let view: MTKView
    private(set) var card: Card?
    private var page: Page?

    init(model: Board) {
        window = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        painter = PageSurface.Painter(model: model)
        view = MTKView(frame: .zero, device: painter.device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.delegate = painter
        view.isPaused = true
        window.contentView = view
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false
        painter.source = { [weak self] in (self?.page, self?.card.map { [$0] } ?? []) }
    }

    /// `at` is in screen points from the bottom left.
    func cover(_ card: Card, _ page: Page, at r: CGRect) {
        self.card = card
        self.page = page
        window.setFrame(r, display: false)
    }

    /// Shown only once something moves, so finding a thing never flickers the page.
    func show() {
        guard card != nil, view.isPaused else { return }
        view.isPaused = false
        view.draw()
        window.orderFrontRegardless()
    }

    /// Out of sight, but ready in case the same thing is pulled again.
    func view(hidden: Bool) { view.isPaused = hidden; if hidden { window.orderOut(nil) } }

    func hide() {
        view(hidden: true)
        card = nil
        page = nil
    }
}
