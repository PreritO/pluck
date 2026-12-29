import CoreGraphics

/// Drawing that the phone and the Mac share.
public enum Canvas {
    public static func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        body(c)
        return c.makeImage()
    }

    /// Fills see-through parts by spreading in the colours around them.
    public static func filled(_ image: CGImage) -> CGImage? {
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return draw(image.width, image.height) { c in
            for n in [2, 4, 8, 16, 32, 64, 128] {
                guard let small = draw(n, n, { $0.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n)) }) else { continue }
                // Repeating turns half-covered pixels solid.
                for _ in 0..<(n == 2 ? 12 : 1) { c.draw(small, in: all) }
            }
            c.draw(image, in: all)
        }
    }
}
