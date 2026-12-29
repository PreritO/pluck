import AppKit
import CoreVideo
import Testing
import simd
@testable import PluckCore

/// Draws a hand emoji the way the phone's sensor sees it (on its side) and reads it with real Vision.
@Suite struct HandReaderTests {
    /// `at` is the emoji's centre in the upright picture, 0 to 1 from the top left.
    private func sensorImage(_ emoji: String, at: CGPoint) -> CVPixelBuffer {
        let W = 1920, H = 1440
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, W, H, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer)
        let b = buffer!
        CVPixelBufferLockBaseAddress(b, [])
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        let c = CGContext(data: CVPixelBufferGetBaseAddress(b), width: W, height: H, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.setFillColor(CGColor(gray: 0.35, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        // Upright (H wide, W tall, y up) to sensor: turn a quarter anticlockwise.
        c.translateBy(x: CGFloat(W), y: 0)
        c.rotate(by: .pi / 2)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 620)])
        let s = text.size()
        text.draw(at: NSPoint(x: at.x * CGFloat(H) - s.width / 2, y: (1 - at.y) * CGFloat(W) - s.height / 2))
        return b
    }

    /// Vision doesn't recognise pinching emoji, so real pinches are covered by recorded clips instead.
    @Test func openHandIsFoundWhereItIsAndIsNotAPinch() throws {
        let high = try #require(try HandReader().read(sensorImage("🖐🏽", at: CGPoint(x: 0.5, y: 0.3)), time: 0))
        let low = try #require(try HandReader().read(sensorImage("🖐🏽", at: CGPoint(x: 0.5, y: 0.7)), time: 0))
        #expect(try #require(high.pinchRatio) > 0.6)
        let moved = try #require(low.pinchPixel) - #require(high.pinchPixel)
        // Down in the upright picture is right in the sensor image.
        #expect(simd_distance(moved, SIMD2(0.4 * 1920, 0)) < 15)
        #expect(try #require(high.pinchPixel).x < 0.3 * 1920, "fingertips sit above the palm")
    }

    @Test func borderIsUndoneExactly() {
        #expect(simd_distance(HandReader.removeBorder(SIMD2(0.5, 0.5)), SIMD2(0.5, 0.5)) < 1e-6)
        // The picture's corner sits a quarter of a picture in, on a canvas one and a half pictures wide.
        #expect(simd_distance(HandReader.removeBorder(SIMD2(0.25 / 1.5, 1.25 / 1.5)), SIMD2(0, 1)) < 1e-5)
    }
}
