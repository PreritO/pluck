import Foundation
import ImageIO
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

    public static func halved(_ i: CGImage) -> CGImage { draw(i.width / 2, i.height / 2) { $0.draw(i, in: CGRect(x: 0, y: 0, width: i.width / 2, height: i.height / 2)) } ?? i }

    /// Reads a JPEG that came over the network. Anything else, or anything enormous, is turned away.
    public static func jpeg(_ data: Data, most: Int = 4096) -> CGImage? {
        guard data.starts(with: [0xff, 0xd8]), let s = CGImageSourceCreateWithData(Data(data) as CFData, nil), CGImageSourceGetType(s) as String? == "public.jpeg",
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              (1...most).contains(w), (1...most).contains(h) else { return nil }
        return CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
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
