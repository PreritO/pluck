#if os(macOS)
import CoreImage
import Vision

/// Finds the one object at a spot in a picture of the screen.
public struct Finder: Sendable {
    /// The object, cut out. `rect` is where it sits in the picture, in pixels from the top left.
    public struct Found: @unchecked Sendable { public var object: CGImage; public var rect: CGRect }

    /// `at` is 0 to 1 across and down. Looks close first, then steps back until the whole object fits.
    public static func find(at p: SIMD2<Double>, in screen: CGImage) async -> Found? {
        let w = CGFloat(screen.width), h = CGFloat(screen.height), spot = CGPoint(x: p.x * w, y: p.y * h)
        let looks = await withTaskGroup(of: (Int, Look?).self) { group in
            for (i, part) in [0.3, 0.55, 1.0].enumerated() {
                group.addTask {
                    let side = h * part, crop = CGRect(x: min(max(spot.x - side / 2, 0), max(w - side, 0)), y: min(max(spot.y - side / 2, 0), h - side), width: min(side, w), height: side).integral
                    return (i, look(at: spot, in: screen, crop))
                }
            }
            var all: [(Int, Look?)] = []
            for await one in group { all.append(one) }
            return all.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        guard let best = looks.first(where: \.whole) ?? looks.last else { return nil }
        return best.found()
    }

    private struct Look: @unchecked Sendable {
        var crop: CGRect, box: CGRect, label: Int, whole: Bool
        var seen: VNInstanceMaskObservation, handler: VNImageRequestHandler
        func found() -> Found? {
            guard let cut = try? seen.generateMaskedImage(ofInstances: IndexSet(integer: label), from: handler, croppedToInstancesExtent: false) else { return nil }
            let ci = CIImage(cvPixelBuffer: cut), b = box.integral.intersection(CGRect(origin: .zero, size: crop.size))
            guard let image = CIContext().createCGImage(ci, from: CGRect(x: b.minX, y: ci.extent.height - b.maxY, width: b.width, height: b.height)) else { return nil }
            return Found(object: image, rect: b.offsetBy(dx: crop.minX, dy: crop.minY))
        }
    }

    private static func look(at spot: CGPoint, in screen: CGImage, _ crop: CGRect) -> Look? {
        guard let part = screen.cropping(to: crop) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: part)
        try? handler.perform([request])
        guard let seen = request.results?.first else { return nil }
        let labels = seen.instanceMask
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(labels) else { return nil }
        let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels), row = CVPixelBufferGetBytesPerRow(labels)
        func label(_ x: Int, _ y: Int) -> Int { Int((base + y * row).load(fromByteOffset: x, as: UInt8.self)) }
        // A thumb is fat and lamps are thin: take the nearest object within about a thumb's width.
        let x = Int((spot.x - crop.minX) / crop.width * CGFloat(w)), y = Int((spot.y - crop.minY) / crop.height * CGFloat(h))
        let reach = Int(CGFloat(w) * min(0.05 * CGFloat(screen.height) / crop.width, 0.2))
        var near = Int.max, hit = 0
        for v in max(0, y - reach)...min(h - 1, max(y + reach, 0)) {
            for u in max(0, x - reach)...min(w - 1, max(x + reach, 0)) where label(u, v) > 0 {
                let d = (u - x) * (u - x) + (v - y) * (v - y)
                if d < near { near = d; hit = label(u, v) }
            }
        }
        guard hit > 0 else { return nil }
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for v in 0..<h { for u in 0..<w where label(u, v) == hit { x0 = min(x0, u); x1 = max(x1, u); y0 = min(y0, v); y1 = max(y1, v) } }
        let kx = crop.width / CGFloat(w), ky = crop.height / CGFloat(h)
        let box = CGRect(x: CGFloat(x0 - 1) * kx, y: CGFloat(y0 - 1) * ky, width: CGFloat(x1 - x0 + 3) * kx, height: CGFloat(y1 - y0 + 3) * ky)
        // Running into the edge of what we looked at means there's more of it.
        let edge = 2, more = (x0 < edge && crop.minX > 0) || (y0 < edge && crop.minY > 0)
            || (x1 > w - 1 - edge && crop.maxX < CGFloat(screen.width)) || (y1 > h - 1 - edge && crop.maxY < CGFloat(screen.height))
        return Look(crop: crop, box: box, label: hit, whole: !more, seen: seen, handler: handler)
    }

    /// The words on part of the screen, top to bottom.
    public static func read(_ image: CGImage) -> [String] {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([r])
        return (r.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }.compactMap { $0.topCandidates(1).first?.string }
    }
}
#endif
