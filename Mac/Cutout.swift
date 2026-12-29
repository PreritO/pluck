import AppKit
import CoreImage
import PluckCore
import Vision

/// A square card picture split in two: the object on its own, and what's left behind once it's gone.
struct Cutout: @unchecked Sendable {
    var object: CGImage
    var empty: CGImage
    static let side = 900

    /// Finds the main object in a photo and frames it the way our own pictures are framed.
    static func from(_ photo: CGImage) -> Cutout? {
        let photo = Maker.shrink(photo, to: 1600)
        let w = CGFloat(photo.width), h = CGFloat(photo.height), s = CGFloat(side)
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: photo)
        try? handler.perform([request])
        var cut: CGImage?, box = CGRect(x: 0, y: 0, width: w, height: h)
        if let found = request.results?.first, let mask = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler),
           let subject = try? found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: false),
           let b = bounds(of: mask), b.width * b.height > w * h * 0.02 {
            let ci = CIImage(cvPixelBuffer: subject)
            cut = CIContext().createCGImage(ci, from: ci.extent)
            box = b
        }
        guard let cut else {
            // Nothing stands out, so the whole photo is the thing.
            let k = s / min(w, h)
            guard let whole = canvas({ $0.draw(photo, in: CGRect(x: (s - w * k) / 2, y: (s - h * k) / 2, width: w * k, height: h * k)) }),
                  let plain = canvas({ $0.setFillColor(CGColor(gray: 0.16, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: s, height: s)) }) else { return nil }
            return Cutout(object: whole, empty: plain)
        }
        // Cropped tight, the photo itself fills the card. Otherwise leave air around the object.
        let tight = box.width > w * 0.9 && box.height > h * 0.9
        let k = tight ? s / min(w, h) : s * 0.76 / max(box.width, box.height), middle = tight ? CGPoint(x: w / 2, y: h / 2) : CGPoint(x: box.midX, y: box.midY)
        let place = CGRect(x: s / 2 - middle.x * k, y: s / 2 - middle.y * k, width: w * k, height: h * k)
        guard let object = canvas({ $0.draw(cut, in: place) }),
              // The background with an object-shaped hole, slightly enlarged so no edge of it is left.
              let holed = canvas({ c in
                  c.draw(photo, in: place)
                  c.setBlendMode(.destinationOut)
                  for dx in [-7, 0, 7] { for dy in [-7, 0, 7] { c.draw(cut, in: place.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy))) } }
              }), let empty = filled(holed) else { return nil }
        return Cutout(object: object, empty: empty)
    }

    /// Something found on the screen, framed the same way. `region` is the square it fills, in pixels from the top left.
    static func from(_ found: Finder.Found) -> (cutout: Cutout, region: CGRect, feet: Float)? {
        let big = max(found.rect.width, found.rect.height) / 0.76, s = CGFloat(side), k = s / big
        let region = CGRect(x: found.rect.midX - big / 2, y: found.rect.midY - big / 2, width: big, height: big)
        let place = CGRect(x: (s - found.rect.width * k) / 2, y: (s - found.rect.height * k) / 2, width: found.rect.width * k, height: found.rect.height * k)
        guard let object = canvas({ $0.draw(found.object, in: place) }),
              let plain = canvas({ $0.setFillColor(CGColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: s, height: s)) }) else { return nil }
        return (Cutout(object: object, empty: plain), region, Float(place.minY / s))
    }

    /// The part of the screen around something, with it and without it. `area` is in pixels from the top left.
    static func patch(_ screen: CGImage, _ found: Finder.Found, area: CGRect) -> (empty: CGImage, object: CGImage)? {
        func at(_ r: CGRect) -> CGRect { CGRect(x: r.minX - area.minX, y: area.maxY - r.maxY, width: r.width, height: r.height) }
        let w = Int(area.width), h = Int(area.height), spot = at(found.rect)
        guard let object = canvas(w, h, { $0.draw(found.object, in: spot) }), let part = screen.cropping(to: area),
              let holed = canvas(w, h, { c in
                  c.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
                  c.setBlendMode(.destinationOut)
                  for dx in [-6, 0, 6] { for dy in [-6, 0, 6] { c.draw(found.object, in: spot.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy))) } }
              }), let empty = filled(holed) else { return nil }
        return (empty, object)
    }

    static func from(_ model: Model, backdrop: SIMD3<Double>) -> Cutout? {
        let c = model.camera ?? .init(yaw: 30, pitch: 12), s = CGFloat(side)
        guard let picture = Studio.picture(model, yaw: c.yaw, pitch: c.pitch, side: side, clear: true),
              let object = canvas({ $0.draw(picture, in: CGRect(x: 0, y: 0, width: s, height: s)) }),
              let empty = canvas({ c in
                  func color(_ v: SIMD3<Double>) -> CGColor { CGColor(srgbRed: v.x, green: v.y, blue: v.z, alpha: 1) }
                  let g = CGGradient(colorsSpace: c.colorSpace, colors: [color(backdrop * 0.88), color(backdrop), color(backdrop * 0.82 + 0.18)] as CFArray, locations: [0, 0.32, 1])!
                  c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: s), options: [])
              }) else { return nil }
        return Cutout(object: object, empty: empty)
    }

    var png: Data? {
        let small = Self.canvas(side: 512) { $0.draw(object, in: CGRect(x: 0, y: 0, width: 512, height: 512)) }
        return small.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    static func canvas(side: Int = side, _ body: (CGContext) -> Void) -> CGImage? { canvas(side, side, body) }
    static func canvas(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        body(c)
        return c.makeImage()
    }

    /// Fills see-through parts by spreading in the colours around them.
    private static func filled(_ image: CGImage) -> CGImage? {
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return canvas(image.width, image.height) { c in
            for n in [2, 4, 8, 16, 32, 64, 128] {
                guard let small = canvas(side: n, { $0.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n)) }) else { continue }
                // Repeating turns half-covered pixels solid.
                for _ in 0..<(n == 2 ? 12 : 1) { c.draw(small, in: all) }
            }
            c.draw(image, in: all)
        }
    }

    /// The masked area in pixels, measured from the bottom left.
    private static func bounds(of mask: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent32Float, let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let w = CVPixelBufferGetWidth(mask), h = CVPixelBufferGetHeight(mask), row = CVPixelBufferGetBytesPerRow(mask)
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h {
            let line = (base + y * row).assumingMemoryBound(to: Float.self)
            for x in 0..<w where line[x] > 0.5 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
        }
        return x1 < x0 ? nil : CGRect(x: x0, y: h - 1 - y1, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
}
