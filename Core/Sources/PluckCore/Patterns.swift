import CoreGraphics
import Foundation

/// Repeating surface pictures, drawn on the device so nothing needs downloading. Each covers 0.5 m.
public enum Patterns {
    public static let metres: Float = 0.5

    public static func rgb(_ hex: String) -> (CGFloat, CGFloat, CGFloat) {
        guard let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) else { return (0.6, 0.6, 0.6) }
        return (CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255)
    }

    /// Nil for plain materials.
    public static func image(_ m: Model.Material, side: Int = 512) -> CGImage? {
        guard let pattern = m.pattern, pattern != .plain else { return nil }
        let (r, g, b) = rgb(m.color)
        var px = [UInt8](repeating: 255, count: side * side * 4)
        let tau = Double.pi * 2
        // Waves that repeat exactly at the edges, so tiles join without a seam.
        func noise(_ x: Double, _ y: Double, _ seed: Double) -> Double {
            (sin(tau * (3 * x + 2 * y) + seed) + sin(tau * (5 * y - 2 * x) + seed * 2.1) + sin(tau * (7 * x + 4 * y) + seed * 3.7)) / 3
        }
        func hash(_ x: Int, _ y: Int) -> Double {
            var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Double((h ^ (h >> 16)) & 0xffff) / 65535
        }
        for j in 0..<side {
            for i in 0..<side {
                let x = Double(i) / Double(side), y = Double(j) / Double(side)
                let shade: Double
                switch pattern {
                case .wood:
                    let bend = noise(x * 1, y, 1.3) * 0.035
                    let grain = sin(tau * (9 * (y + bend))) * 0.5 + sin(tau * (23 * (y + bend * 0.6))) * 0.3
                    shade = 1 + grain * 0.085 + (hash(i / 14, j) - 0.5) * 0.07
                case .fabric:
                    let over = (i / 3 + j / 3) % 2 == 0
                    shade = (over ? 1.05 : 0.92) + (hash(i / 3, j / 3) - 0.5) * 0.14 + noise(x, y, 4) * 0.02
                case .leather:
                    let cell = abs(sin(tau * 22 * (x + noise(x, y, 2) * 0.02))) * abs(sin(tau * 20 * (y + noise(y, x, 5) * 0.02)))
                    shade = 0.95 + cell * 0.09 + noise(x, y, 7) * 0.04 + (hash(i, j) - 0.5) * 0.03
                case .marble:
                    let v = abs(sin(tau * (x + 2 * y) + noise(x, y, 3) * 3.2))
                    shade = 1 - 0.28 * pow(1 - v, 9) + noise(x, y, 9) * 0.02
                case .wicker:
                    let a = (i / 16 + j / 16) % 2 == 0
                    let t = Double(a ? i % 16 : j % 16) / 16
                    shade = 0.72 + 0.36 * sin(t * .pi) + (hash(i / 4, j / 4) - 0.5) * 0.08
                case .plain: shade = 1
                }
                let k = (j * side + i) * 4
                for (c, v) in [r, g, b].enumerated() { px[k + c] = UInt8(min(max(v * shade, 0), 1) * 255) }
            }
        }
        return px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }
}
