import AppKit
import CoreImage.CIFilterBuiltins
import PluckCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct PluckMacApp: App {
    @State private var model = Board()
    var body: some Scene {
        Window("Pluck", id: "main") {
            BoardView(model: model).frame(minWidth: 640, minHeight: 400).background(.black)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Photo…") { model.choose() }.keyboardShortcut("o")
                Button("Show Pairing Code") { model.showCode = true }.keyboardShortcut("k")
            }
        }
    }
}

@MainActor @Observable
final class Board {
    var photo: NSImage = SamplePhoto.make()
    var connected = false
    var showCode = true
    var problem: String?
    let code: PairingCode
    /// Where the photo sits on the display, in points.
    @ObservationIgnored var shown = CGSize.zero { didSet { if shown != oldValue { schedule() } } }
    @ObservationIgnored weak var window: NSWindow?

    private(set) var point = SIMD2<Float>(0.5, 0.5)
    private(set) var isOut = false
    private(set) var movedAt = Date.distantPast
    private(set) var splashAt: Date?

    @ObservationIgnored private let link: PeerLink
    @ObservationIgnored private var pending: DispatchWorkItem?

    init() {
        var code = PairingCode()
        #if DEBUG
        // Lets the end-to-end test know the code up front. Otherwise the app always makes a new one.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--code"), args.count > i + 1, let given = PairingCode(text: args[i + 1]) { code = given }
        #endif
        self.code = code
        link = PeerLink(code: code)
        link.onConnected = { [weak self] on in
            guard let self else { return }
            connected = on
            showCode = !on
            if on { schedule() } else { restore() }
        }
        link.onMessage = { [weak self] in self?.heard($0) }
        link.host()
    }

    static let pullTime = 0.26, returnTime = 0.16

    /// 0 when the photo is on screen, 1 when it's gone.
    func out(at now: Date) -> Float {
        let t = Float(min(max(now.timeIntervalSince(movedAt) / (isOut ? Self.pullTime : Self.returnTime), 0), 1))
        return isOut ? t : 1 - t
    }

    private func heard(_ message: LinkMessage) {
        switch message {
        case .plucked(let u, let v):
            point = SIMD2(u, v).clamped()
            isOut = true
            movedAt = .now
            splashAt = nil
        case .incoming(let u, let v, let after):
            let wait = min(max(after, 0), 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
                guard isOut else { return }
                point = SIMD2(u, v).clamped()
                isOut = false
                movedAt = .now
                splashAt = .now
            }
        case .photo: break
        }
    }

    private func restore() {
        if isOut { isOut = false; movedAt = .now }
        splashAt = nil
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        guard let image = NSImage(contentsOf: url), image.isValid else {
            problem = "Couldn't open that file as a photo."
            return
        }
        photo = image
        restore()
        schedule()
    }

    /// Resizing fires constantly, so wait for it to settle before telling the phone.
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sendPhoto() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func sendPhoto() {
        guard connected, shown.width > 10, !isOut, let screen = window?.screen ?? .main,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
        // The phone needs the photo's real size to judge distance, so ask the display how big it is.
        let mm = CGDisplayScreenSize(id)
        guard mm.width > 0 else { problem = "This display won't say how big it is, so the phone can't find it."; return }
        let metres = Float(mm.width / screen.frame.width / 1000)
        guard let jpeg = photo.jpeg(maxSide: 1600) else { problem = "Couldn't prepare that photo."; return }
        link.send(.photo(id: UUID(), jpeg: jpeg, width: Float(shown.width) * metres, height: Float(shown.height) * metres))
    }
}

struct BoardView: View {
    @Bindable var model: Board

    var body: some View {
        ZStack {
            Color.black
            PhotoSurface(model: model)
                .aspectRatio(model.photo.size.width / max(model.photo.size.height, 1), contentMode: .fit)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { model.shown = $0 }
                .padding(28)
            if model.showCode { PairingCard(model: model) }
        }
        .ignoresSafeArea()
        .background(WindowFinder { model.window = $0 })
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .alert("Pluck", isPresented: .init(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {} message: {
            Text(model.problem ?? "")
        }
    }
}

struct PairingCard: View {
    let model: Board
    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: Self.qr(model.code.text)).interpolation(.none).resizable().frame(width: 260, height: 260)
                .padding(16).background(.white, in: .rect(cornerRadius: 18))
            Text("Open Pluck on your iPhone and point it here").font(.title2.weight(.semibold))
            Text("Drop any photo on this window to use your own").foregroundStyle(.secondary)
            if model.connected { Button("Done") { model.showCode = false } }
        }
        .padding(34)
        .background(.ultraThickMaterial, in: .rect(cornerRadius: 28))
        .environment(\.colorScheme, .dark)
    }

    static func qr(_ text: String) -> NSImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage else { return NSImage() }
        let rep = NSCIImageRep(ciImage: ci)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

struct WindowFinder: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { found(v.window) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

extension SIMD2<Float> {
    func clamped() -> Self {
        SIMD2(x.isFinite ? Swift.min(Swift.max(x, 0), 1) : 0.5, y.isFinite ? Swift.min(Swift.max(y, 0), 1) : 0.5)
    }
}

extension NSImage {
    func jpeg(maxSide: CGFloat) -> Data? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let k = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
        let w = Int(CGFloat(cg.width) * k), h = Int(CGFloat(cg.height) * k)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) }
    }
}

/// A made-up scene, so there's something to grab on first launch. Busy and high contrast, because
/// that's what the phone finds most reliably.
enum SamplePhoto {
    static func make() -> NSImage {
        let w = 1536, h = 960
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var seed: UInt64 = 41
        func r(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return a + (b - a) * CGFloat(seed >> 40) / CGFloat(1 << 24)
        }
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        let space = c.colorSpace!
        let sky = CGGradient(colorsSpace: space, colors: [color(1, 0.62, 0.32), color(0.86, 0.24, 0.45), color(0.18, 0.1, 0.38)] as CFArray, locations: [0, 0.45, 1])!
        c.drawLinearGradient(sky, start: CGPoint(x: 0, y: 260), end: CGPoint(x: 0, y: h), options: [.drawsBeforeStartLocation])
        for _ in 0..<150 {
            let s = r(1, 4.5)
            c.setFillColor(color(1, 1, 1, r(0.4, 1)))
            c.fillEllipse(in: CGRect(x: r(0, 1536), y: r(560, 960), width: s, height: s))
        }
        c.setFillColor(color(1, 0.9, 0.62))
        c.fillEllipse(in: CGRect(x: 930, y: 420, width: 250, height: 250))
        let ridges: [(CGFloat, CGFloat, CGColor)] = [
            (470, 170, color(0.55, 0.2, 0.45)), (350, 150, color(0.33, 0.13, 0.4)), (220, 120, color(0.14, 0.08, 0.26)),
        ]
        for (base, height, fill) in ridges {
            c.move(to: .zero)
            var x: CGFloat = 0
            while x < 1536 { c.addLine(to: CGPoint(x: x, y: base + r(-height, height) * 0.6)); x += r(45, 130) }
            c.addLine(to: CGPoint(x: 1536, y: base)); c.addLine(to: CGPoint(x: 1536, y: 0)); c.closePath()
            c.setFillColor(fill); c.fillPath()
        }
        for _ in 0..<70 {
            let x = r(0, 1536), y = r(-10, 130), t = r(50, 150)
            c.setFillColor(color(0.03, r(0.05, 0.16), r(0.1, 0.2)))
            for k in 0..<3 {
                let f = CGFloat(k)
                c.move(to: CGPoint(x: x - t * (0.32 - f * 0.07), y: y + t * f * 0.28))
                c.addLine(to: CGPoint(x: x + t * (0.32 - f * 0.07), y: y + t * f * 0.28))
                c.addLine(to: CGPoint(x: x, y: y + t * (0.5 + f * 0.28))); c.closePath(); c.fillPath()
            }
        }
        for _ in 0..<26 {
            c.setFillColor(color(1, 0.85, 0.4, 0.95))
            let s = r(4, 9)
            c.fillEllipse(in: CGRect(x: r(0, 1536), y: r(20, 260), width: s, height: s))
        }
        return NSImage(cgImage: c.makeImage()!, size: NSSize(width: w, height: h))
    }
}
